# Algorithm Survey for the Analyzer Family

This document maps the state of the art in static-analysis, graph, dataflow, clone-detection, and mutation-testing
algorithms onto the seven tools in the `g-cqd` family (`analyzerkit`, `arcleak`, `fcheck`, `dolly`, `deadwood`,
`swift-search`, `litmus`). For each area it names the current algorithm, the candidate algorithms from the literature,
what they buy in time, memory, or precision, and how to prototype and measure them against the 30-project corpus
(6.5 M lines of Swift) without weakening determinism or precision gates (ADR-0034).

---

## 1. Interprocedural Fixpoint & Demand-Driven Summaries (`analyzerkit/Summaries`, `arcleak`, `fcheck`)

### Current implementation
- **Data:** `Program` indexes files, types, stored properties, and method declarations `(type, name) -> [FunctionKey]`.
- **Engine:** Round-synchronous Jacobi iteration (`Summaries.init`, bounded at `maximumRounds = 32`). Every round
  groups pending functions by file, parses each file once on all cores (`concurrentMap`), walks every pending body
  reading only the previous round's summaries, and schedules callers of changed functions (plus newly discovered callees
  when `demand != nil`).
- **Cost observed on 30-project corpus (Telegram-iOS ~1.4 M LOC):**
  - Re-parsing files across rounds dominates wall time and RSS when many functions in large files are re-queued.
  - Jacobi rounds delay propagation along deep call chains by 1 round per call hop (a chain of depth $d$ takes $d$
    full rounds and $d$ re-parses of files along the chain).

### Candidate algorithms from the literature
1. **Bourdoncle Weak Topological Ordering (WTO) / SCC-ordered chaotic iteration** (Bourdoncle 1993, *Efficient Chaotic
   Iteration Strategies with Widenings*).
   - Decompose the call graph into Strongly Connected Components (Tarjan, $O(V + E)$), order SCCs bottom-up (callees
     before callers), and iterate *only* inside non-trivial SCCs (mutual recursion) using WTO heads.
   - **Why it wins:** Acyclic call chains (over 95% of real Swift code) converge in **1 pass** instead of $d$ rounds.
     Zero change to the mathematical least fixpoint (Tarski/Cousot); identical output on every input, deterministic when
     SCCs and their members are canonically sorted.
   - **Trade-off:** Needs an upfront approximate call-edge extraction (cheap: can piggyback on `DeclarationCollector`
     pass that already walks every file once). Within a single SCC, Gauss-Seidel/WTO is sequential across SCC members,
     while independent SCCs at the same DAG level run in parallel.
2. **IFDS / IDE** (Reps, Horwitz, Sagiv 1995, *Precise Interprocedural Dataflow Analysis via Graph Reachability*; Sagiv,
   Reps, Horwitz 1996).
   - Encodes distributive finite-domain problems (like "does parameter $p$ flow into `self.x`?" or "is lock $L$ held on
     every path to call $c$?") as CFL-reachability over an exploded supergraph, reusing path-edge summaries across call
     sites.
   - **Why it wins:** Eliminates redundant per-caller re-walks for polymorphic helpers; gives exact call-string
     context sensitivity without exponential blowup.
   - **Where it fits:** `SelfStoreCycles` (parameter-to-member store flow) and `ObligationCore` (acquire/release
     balance across helper calls).
3. **Demand-driven / Salsa-style memoized queries** (Salsa / rust-analyzer; Reps 1994 *Demand Interprocedural Dataflow
   Analysis*).
   - Already partially adopted via `demand: program.functionsPassingSelf`.
   - Next step: **parse-cache / lightweight IR per file** — lower each function body *once* during `Program` scan into a
     compact, `Sendable` instruction list (calls, assignments, closures, lock ops, returns, awaits) and drop the
     `SwiftSyntax` tree immediately. Fixpoint rounds then run in memory over dense integer IDs without touching
     `SwiftParser` again.
   - **Expected gain:** 5–15× speedup and 3–5× lower peak RSS on Telegram-iOS / Signal-iOS (eliminates repeated
     `SwiftParser.parse` and `BodyFinder` walks).
4. **Semi-naive Datalog evaluation** (Bancilhon 1986; Soufflé — Jordan, Scholz, Subotić 2016).
   - Maintain a *delta* set $\Delta R_i$ of newly derived facts (e.g., new `(fn, param -> storage)` tuples) per round
     instead of recomputing every fact of a function from scratch.
   - Fits naturally once the compact IR is in place: a rule only inspects the new storage facts of callees that changed.

### Prototype & benchmark plan (`analyzerkit` + `arcleak` + `fcheck`)
- **P1 (highest ROI, lowest risk):** Lower `Program` bodies once to a compact `BodyIR` (only for functions in `demand`
  or lazily cached per file) + Tarjan bottom-up SCC ordering on the approximate call graph.
- **Measure:** 30-project corpus time, peak RSS, and **byte-for-byte JSON identity** against current `arcleak` and
  `fcheck` outputs.

---

## 2. Control-Flow & Dataflow Analysis (`analyzerkit/ControlFlow`, `arcleak obligations`, `fcheck check`)

### Current implementation
- `ControlFlowGraph` represents a function body as basic blocks with structured `try`/`catch`/`defer`/loop edges.
- `ObligationCore` (`leak-on-exit`, `replace-not-durable`, `cut-then-decode`) and `CheckThenAct` run forward dataflow
  over the CFG.

### Candidate algorithms
1. **Cooper–Harvey–Kennedy (CHK) Iterative Dominators** (Cooper, Harvey, Kennedy 2001, *A Simple, Fast Dominance
   Algorithm*) vs **Lengauer–Tarjan** (1979).
   - CHK is ~30 lines of code over reverse-postorder (RPO) bitsets, faster than Lengauer–Tarjan on real CFGs (<10,000
     blocks), and gives immediate dominators and post-dominators in microseconds.
   - **What it unlocks:**
     - Exact post-dominance for `leak-on-exit` ("does a release post-dominate the acquire on every non-returning path?").
     - Exact dominance for `fcheck` check-then-act ("does an assertion or lock acquisition dominate the read and the
       write without an intervening `await` or unlock?").
     - Natural loop detection (back-edges $u \to h$ where $h$ dominates $u$) for `arcleak`'s unbounded-loop rules.
2. **RPO worklist with bitvector transfer functions** (Kildall 1973; Kam & Ullman 1976).
   - Represent tracked handles/locks/properties per function as a dense `0..<k` index into `UInt64` bitsets (usually
     $k \le 64$, single register word) instead of `Set<String>` / `[String: State]`.
   - **Why it wins:** Union/intersection/equality become 1-cycle bitwise ops (`|`, `&`, `==`), cutting per-function
     allocation to zero and speeding up `ObligationCore` and `CheckThenAct` by 3–10×.
3. **Sparse Value-Flow / SSA def-use chains** (Cytron et al. 1991; Sui & Xue 2016 SVF).
   - For `cut-then-decode` and handle aliasing (`let b = a; close(b)`), following SSA def-use edges avoids propagating
     unchanged facts through every unrelated block.

---

## 3. Reachability & Call-Graph Construction (`deadwood`, `swift-search`, `analyzerkit/ProjectModel`)

### Current implementation
- `deadwood` builds a dense `Int32` adjacency graph (`DenseGraph`) and runs `ParallelBFS` / `LeveledReachability` from
  entry points; `IndexBasedDependencyGraph` replaces syntactic edges when `--index-store` is enabled.
- `ProjectModel.ReverseClosure` runs a plain reverse BFS for target coverage.

### Candidate algorithms
1. **Call-graph precision (CHA → RTA → VTA)** (Dean, Grove, Chambers 1995; Bacon & Sweeney 1996; Sundaresan et al. 2000).
   - Under `--identity syntactic`, protocol existential calls fan out to *every* conformer (CHA). Rapid Type Analysis
     (RTA) restricts fan-out to types actually *instantiated* in reachable code — simple single-pass refinement that
     improves dead-code recall on protocol-heavy Swift codebases (TCA, VIPER, MVVM) without needing an index store.
   - Under `--identity index`, `IndexStoreDB` already resolves direct/override edges; RTA still helps for protocol
     requirements whose witnesses are only called through existentials.
2. **Direction-Optimizing BFS (Beamer 2012)** — already prototyped in `dolly` (`DirectionOptimizingBFS.swift`); worth
   benchmarking inside `deadwood` on graphs with >100k declarations where high-degree hubs (like `Equatable`, `View`,
   `Sendable`) cause frontier blowup.
3. **Reachability indexes for interactive queries (`swift-search`, IDE / MCP):**
   - **GRAIL** (Yildirim et al. 2010, *GRAIL: Scalable Reachability Index for Large Graphs*) or **2-hop / Pruned
     Landmark Labeling** (Akiba et al. 2013) over the condensed SCC DAG.
   - Answers "can target/symbol $A$ reach $B$?" in $O(1)$–$O(\log V)$ with tiny index size, ideal for repeated queries
     in `swift-search` and `litmus` impact checks.
4. **Points-to & Aliasing (Steensgaard 1996 vs Andersen 1994 with Wave Propagation — Pereira & Berlin 2009):**
   - For `arcleak` reference-graph cycles across local variables and containers (`let box = Box(); box.cb = { self.x }`),
     Steensgaard's almost-linear union-find gives cheap intra-file aliasing; field-sensitive Andersen over the compact
     IR handles multi-hop property stores with cycle detection (HCD/LCD).

---

## 4. Clone Detection (`dolly`)

### Current implementation
- Token/AST hashing with Jaccard similarity (`TokenJaccard.swift`), direction-optimizing BFS for cluster merging, and
  optional Core ML semantic embeddings.

### Candidate algorithms
1. **Winnowing / Rolling Rabin–Karp Fingerprinting** (Schleimer, Wilkerson, Aiken 2003, *Winnowing: Local Algorithms
   for Document Fingerprinting*).
   - Guarantees catching every match of length $\ge t$ while indexing only $2 / (w + 1)$ of positions, cutting inverted
     index memory by 4–8× on multi-million-line corpora.
2. **Suffix Array + Kasai LCP** (Manber & Myers 1993; Kasai et al. 2001; Kamiya et al. 2002 CCFinder).
   - Finds *all* maximal exact/parameterized token clones (Type-1 & Type-2) in $O(N \log N)$ time and $8N$ bytes of
     memory with zero hash collisions and naturally deterministic output order.
3. **MinHash / Odd-Sketch LSH** (Broder 1997; Mitzenmacher et al. 2014) for Type-3 near-clones.
   - Replaces quadratic pairwise Jaccard verification within large buckets with sub-linear candidate generation while
     verifying exact Jaccard on candidates so precision stays identical.

---

## 5. Mutation Testing Reduction (`litmus`)

### Current implementation
- Mutant schemata (one `@usableFromInline` check function per file, path-derived symbol — 1.4.14), over-approximating
  dependency closure (`ReverseClosure.close`, Lean-proved), per-test reach via Swift Testing event stream / Xcode test
  probe, staged runs (hostless → hosted), targeted kill confirmation, and sharded baseline across simulators.

### Candidate algorithms
1. **Static Mutant Subsumption & Trivial-Equivalent Pruning** (Kurtz et al. 2014; Papadakis et al. 2015, *Trivial
   Compiler Equivalence*).
   - Litmus already drops `!(a == b)` when `a != b` exists. Extend with standard relational/boolean subsumption sets
     (e.g., for `<`, `{<=, !=, false}` is the minimal dominating set per Kaminski–Ammann–Offutt 2013, cutting relational
     mutants by ~40% with zero loss in fault-revealing power) and **TCE** (compare compiled object/SIL hash of mutated
     function against original when available to drop equivalent mutants before running tests).
2. **Test Prioritization within Reaching Suites** (Zhang et al. 2013, *Faster Mutation Testing Inspired by Test
   Prioritization and Reduction* — FaMT).
   - Order `-only-testing` suites for each mutant by ascending `(duration / historical kill rate)` and fail-fast on the
     first failing suite (already partly done via hostless-before-hosted staging).
   - Even simpler: pass the fastest reaching suite alone first when a mutant has >3 reaching suites and the fastest runs
     in <2 s.
3. **Minimal-Impact Rebuilds & Incremental Control Reuse:**
   - Already achieved 3–4× warm build speedup via single per-file check function (1.4.14).
   - Next: key selection-control results on `(target_sources_hash, test_target_hash)` so untouched test targets reuse
     their passing control across pushes in narrow-blast-radius PRs.

---

## 6. Recommended Execution Order (Measure → Challenge → Fuse)

Every prototype is gated by: (a) **byte-identical determinism** (`Scripts/determinism.sh`), (b) **precision & recall
gates** (never drop below recorded per-rule precision on the 30-project corpus), and (c) **measured wall-time and peak
RSS improvement** on the corpus before fusing.

| Priority | Target | Prototype | Expected Win | Risk |
| --- | --- | --- | --- | --- |
| 1 | `analyzerkit/Summaries` | Compact `BodyIR` lowered once + Tarjan SCC bottom-up ordering | 5–10× faster, 3× less RSS on Telegram-iOS (`arcleak` / `fcheck`) | Low — exact same fixpoint |
| 2 | `analyzerkit/ControlFlow` | CHK dominators/post-dominators + `UInt64` bitvector dataflow | 3–5× faster `ObligationCore` & `CheckThenAct`; enables natural-loop checks | Low |
| 3 | `dolly` | Suffix array + Kasai LCP for Type-1/2 + MinHash LSH candidate filter | 3–6× faster, lower peak RAM on 6.5 M LOC | Medium |
| 4 | `deadwood` | RTA instantiation filter for syntactic protocol dispatch + Direction-Optimizing BFS | Higher recall under `--identity syntactic`; faster large-graph BFS | Low–Medium |
| 5 | `litmus` | Kaminski–Ammann–Offutt minimal relational subsumption + fastest-suite-first ordering | ~20–35% fewer mutant test runs without losing kills | Low (opt-in or Lean-proved) |
| 6 | `swift-search` | GRAIL reachability index over condensed SCC DAG | Sub-millisecond repeated reachability queries | Low |
