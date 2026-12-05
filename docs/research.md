# Research register

Every paper analyzerkit's sources and documents cite, what became of it, and the evidence. `swift-ci research`
checks this file: each citation needs an entry, each entry the evidence its status needs, and every path and quoted
text must exist (`repo:path` is another repository of the family). `docs/algorithms-survey.md` is the survey these
entries come from; the family reports in `~/Public` (graph-algorithm audit, missed papers, reconciled plan) add the
rest.

An **applied** entry names the code, a test against an independent oracle, a challenge (a bug planted in the code that
the test catches, with the count it reported), a benchmark, and the production caller. **Rejected** gives the reason
and the measurement or test behind it; **not-applicable** why the problem does not arise; **open** what is missing.

## Dominators and control dependence

### Cooper, Harvey & Kennedy 2001, A Simple, Fast Dominance Algorithm

- status: applied
- applied: `Sources/ControlFlow/Dominators.swift` "Cooper"
- test: `Tests/ControlFlowTests/DominatorsTests.swift` "post-dominator tree matches brute-force exit reachability on 80 random CFGs"
- challenge: `Tests/ControlFlowTests/DominatorsTests.swift` "dominator tree matches brute-force path intersection": an immediate dominator taken from the first processed predecessor instead of the intersection of all of them fails it with 22 issues.
- benchmark: `Benchmarks/Benchmarks/AnalyzerKitBenchmarks/AnalyzerKitBenchmarks.swift` "dominators CHK"
- leveraged: `arcleak:Sources/ObligationCore/Analysis/ResourceRule.swift` "naturalLoops"
- recommends: the survey (§2) over Lengauer–Tarjan for CFGs under 10,000 blocks.

### Lengauer & Tarjan 1979, A Fast Algorithm for Finding Dominators in a Flowgraph

- status: rejected
- reason: Lengauer–Tarjan's better bound only pays on graphs far larger than a function's CFG. CHK computes the dominators of a 3,388-node CFG (generated from a 20,000-statement function) in 515 µs p50 and its post-dominators in 691 µs, so there is no cost left for a harder algorithm to save.
- benchmark: `Benchmarks/Benchmarks/AnalyzerKitBenchmarks/AnalyzerKitBenchmarks.swift` "dominators CHK"

### Cytron, Ferrante, Rosen, Wegman & Zadeck 1991, Efficiently Computing Static Single Assignment Form and the Control Dependence Graph

- status: rejected
- reason: the control-dependence graph is built and tested here (`Sources/ControlFlow/Dominators.swift` "ControlDependence"; a truncated post-dominator walk fails its brute-force test with 602 issues), but no rule needs it. It was proposed for arcleak's guarded releases. There, a release on one branch already kills the handle on that edge alone in the per-edge transfer, and the leak's witness now labels each branch on its route with the direction taken. arcleak computed the graph and discarded the result (`_ = controllingBranchLine`); that code is removed. The witness test checks that the labelled directions alone force a run that leaks at the reported exit: forcing the opposite direction, or reading the merged state at each node, fails it. The SSA half is rejected in deadwood: `deadwood:docs/research.md` "Braun, Buchwald".
- test: `arcleak:Tests/ObligationCoreTests/LeakWitnessDifferentialTests.swift` "Each leak's witness, its conditions forced as labeled, is a run that leaks there"
- challenge: `Tests/ControlFlowTests/DominatorsTests.swift` "control dependence matches its definition by brute-force post-dominance on 200 random CFGs"

## Dataflow

### Kildall 1973, A Unified Approach to Global Program Optimization

- status: applied
- applied: `Sources/ControlFlow/ControlFlowGraph.swift` "solveWithConvergence"
- test: `Tests/ControlFlowTests/DataflowSolverTests.swift` "the solver reaches the least fixpoint chaotic iteration does, on 300 random CFGs"
- challenge: `Tests/ControlFlowTests/DataflowSolverTests.swift` "least fixpoint": a worklist that skips back-edge targets (targetPos < pos) fails it with 19 issues; "a lattice too tall for the visit bound reports that it did not converge" covers the bound.
- benchmark: `Benchmarks/Benchmarks/AnalyzerKitBenchmarks/AnalyzerKitBenchmarks.swift` "dataflow gen/kill"
- leveraged: `arcleak:Sources/ObligationCore/Analysis/DurabilityRule.swift` "import ControlFlow"

### Kam & Ullman 1976, Monotone Data Flow Analysis Frameworks

- status: applied
- applied: `Sources/ControlFlow/ControlFlowGraph.swift` "reverse-postorder (Kam & Ullman 1976)"
- test: `Tests/ControlFlowTests/DataflowSolverTests.swift` "the solver reaches the least fixpoint chaotic iteration does, on 300 random CFGs"
- challenge: `Tests/ControlFlowTests/DataflowSolverTests.swift` "least fixpoint": the targetPos < pos bug in the reverse-postorder worklist fails it with 19 issues.
- benchmark: `Benchmarks/Benchmarks/AnalyzerKitBenchmarks/AnalyzerKitBenchmarks.swift` "dataflow gen/kill"
- leveraged: `arcleak:Sources/ObligationCore/Analysis/DurabilityRule.swift` "import ControlFlow"
- recommends: dense `UInt64` bitset states (survey §2.2) instead of `Set<String>`; the solver is generic over `State`, and the callers' states are still sets.

### Bourdoncle 1993, Efficient Chaotic Iteration Strategies with Widenings

- status: applied
- applied: `Sources/Summaries/CallGraphSCC.swift` "Bourdoncle"
- test: `Tests/SummariesTests/CallGraphSCCTests.swift` "random call graphs with recursion reach the fixpoint a BFS over the calls predicts"
- challenge: `Tests/SummariesTests/CallGraphSCCTests.swift` "random call graphs with recursion": scheduling bugs planted in `Sources/Summaries/Summaries.swift` fail it (77 and 15 issues).
- benchmark: `Benchmarks/Benchmarks/AnalyzerKitBenchmarks/AnalyzerKitBenchmarks.swift` "summaries 300-method chain with recursion"
- leveraged: `arcleak:Sources/ArcLeakCore/Rules/SelfStoreCycleRule.swift` "Summaries(program, demand: demand)"
- recommends: SCC-ordered iteration; widening is not needed (the summary lattices are finite).

### Tarjan 1972, Depth-First Search and Linear Graph Algorithms

- status: applied
- applied: `Sources/Summaries/CallGraphSCC.swift` "Tarjan emits SCCs in reverse topological order"
- test: `Tests/SummariesTests/CallGraphSCCTests.swift` "mutual recursion collapses into one SCC below its caller"
- challenge: `Tests/SummariesTests/CallGraphSCCTests.swift` "independent callees share level 0": putting a callee's SCC in its caller's level (levelOf[j] for levelOf[j] + 1) fails three of the suite's tests and crashes the summaries run out of range.
- benchmark: `Benchmarks/Benchmarks/AnalyzerKitBenchmarks/AnalyzerKitBenchmarks.swift` "summaries 300-method chain with recursion"
- leveraged: `fcheck:Sources/FCheckCore/Analysis/CheckThenAct.swift` "Summaries(program)"
- recommends: the SCC search itself is `AemiKernel.StronglyConnectedComponents`; analyzerkit orders and levels its components.

## Interprocedural analysis not taken

### Reps, Horwitz & Sagiv 1995, Precise Interprocedural Dataflow Analysis via Graph Reachability (IFDS)

- status: rejected
- reason: IFDS mainly gains by reusing one summary per function across call sites, and the summaries already do that. Its exploded supergraph would add call-string precision to the parameter-to-storage and lock-held facts. Measured against fcheck, whose rules read those facts, over 77 packages (the family's sources and the 44 packages it checks out): 17 findings. The two false positives traced came from intraprocedural resolution, not from merged calling contexts. A value's member (`entry.mailbox.isEmpty`) was taken for a call of the enclosing type's own `isEmpty` getter; that getter ran `withLock(\.isEmpty)`, and a lock given a key path rather than a closure was released without being held. With both fixed, the two findings are gone and the other 15 are unchanged.
- test: `Tests/SummariesTests/AccessesTests.swift` "naming a value's member does not run the enclosing type's getter of that name"
- challenge: `Tests/SummariesTests/AccessesTests.swift` "a lock given a key path is held for the call and released after, as with a closure"

### Sagiv, Reps & Horwitz 1996, Precise Interprocedural Dataflow Analysis with Applications to Constant Propagation (IDE)

- status: not-applicable
- reason: IDE extends IFDS to value environments (constant propagation, typestate with values); no family rule tracks values through calls, only finite facts.

### Reps 1994, Demand Interprocedural Dataflow Analysis

- status: applied
- applied: `Sources/Summaries/Summaries.swift` "demand: [FunctionKey]? = nil"
- test: `Tests/SummariesTests/SelfStoreCyclesTests.swift` "demand summarizes only what it needs"
- challenge: `Tests/SummariesTests/SelfStoreCyclesTests.swift` "demand summarizes only what it needs": dropping the callees a demanded walk discovers (removing each from newlyDiscovered instead of inserting it) fails it with 2 issues.
- benchmark: n/a: the demand is a rule's choice of functions; its cost is the summaries benchmark's.
- leveraged: `arcleak:Sources/ArcLeakCore/Rules/SelfStoreCycleRule.swift` "Summaries(program, demand: demand)"

### Bancilhon 1986, An Amateur's Introduction to Recursive Query Processing Strategies (semi-naive evaluation)

- status: rejected
- reason: Summaries re-walk only the functions whose callee's summary changed (`Sources/Summaries/Summaries.swift` "dependents"), the per-function form of semi-naive evaluation; a per-fact delta would need a lowered IR (survey §1, P1) that profiling has not justified: the summaries benchmark settles a 300-method chain with recursion in 49 ms.
- benchmark: `Benchmarks/Benchmarks/AnalyzerKitBenchmarks/AnalyzerKitBenchmarks.swift` "summaries 300-method chain with recursion"

### Jordan, Scholz & Subotić 2016, Soufflé: On Synthesis of Program Analyzers

- status: rejected
- reason: a Datalog engine would replace the Swift rule code with relations and a C++ toolchain dependency, to speed up joins; the family's fixpoints are small and not join-bound (a 300-method chain with recursion settles in 49 ms, a 3,388-node gen/kill problem in 948 µs).
- benchmark: `Benchmarks/Benchmarks/AnalyzerKitBenchmarks/AnalyzerKitBenchmarks.swift` "summaries 300-method chain with recursion"

### Sui & Xue 2016, SVF: Interprocedural Static Value-Flow Analysis in LLVM

- status: not-applicable
- reason: SVF works on LLVM IR in SSA form with memory SSA; the family analyses source syntax without SSA, and arcleak's handle aliasing (`let b = a; close(b)`) is resolved by its own alias table. The sparse-value-flow idea would need SSA (Cytron 1991's other half), which no rule needs yet.

## Call graphs and points-to

### Dean, Grove & Chambers 1995, Optimization of Object-Oriented Programs Using Static Class Hierarchy Analysis (CHA)

- status: not-applicable
- reason: call-graph construction is deadwood's, not analyzerkit's; its entry is in `deadwood:docs/research.md` "Dean, Grove & Chambers 1995".

### Bacon & Sweeney 1996, Fast Static Analysis of C++ Virtual Function Calls (RTA)

- status: not-applicable
- reason: call-graph construction is deadwood's, not analyzerkit's; its entry is in `deadwood:docs/research.md` "Bacon & Sweeney 1996".

### Sundaresan et al. 2000, Practical Virtual Method Call Resolution for Java (VTA)

- status: not-applicable
- reason: VTA refines RTA with type propagation through assignments, and RTA is rejected for deadwood (instantiation is not visible in Swift syntax): `deadwood:docs/research.md` "Bacon & Sweeney 1996".

### Steensgaard 1996, Points-to Analysis in Almost Linear Time

- status: rejected
- reason: proposed for arcleak's reference-graph cycles. A points-to pass can only remove type-level cycles that no instances form, and there are none to remove. Over 77 packages and a 2,899-file iOS app, `mutual-strong-properties` reports one finding, a real cycle (an initializer hands `self` to a strong `let` of an object it owns). The cycles the type graph missed were through properties typed by a protocol or a superclass. Type-based alias analysis covers them (`arcleak:docs/research.md` "Diwan, McKinley & Moss 1998") with no new findings on that corpus.
- test: `arcleak:Tests/ArcLeakCoreTests/OwnershipSubtypingTests.swift` "Each strong property links its owner to every class its type admits, as a brute-force model says"

### Andersen 1994, Program Analysis and Specialization for the C Programming Language

- status: rejected
- reason: the inclusion-based counterpart of Steensgaard (above), rejected on the same measurement: no type-level cycle finding is a false positive for it to remove.
- test: `arcleak:Tests/ArcLeakCoreTests/OwnershipSubtypingTests.swift` "Each strong property links its owner to every class its type admits, as a brute-force model says"

### Pereira & Berlin 2009, Wave Propagation and Deep Propagation for Pointer Analysis

- status: not-applicable
- reason: a solver technique for Andersen's analysis, which is rejected (above).

## Reachability

### Beamer, Asanović & Patterson 2012, Direction-Optimizing Breadth-First Search

- status: applied
- applied: `Sources/ControlFlow/ParallelGraphSupport.swift` "AtomicBitmap"
- test: `deadwood:Tests/DeadwoodCoreTests/ParallelBFSTests.swift` "Random graphs reach what plain BFS reaches, in every switching regime"
- challenge: `deadwood:Tests/DeadwoodCoreTests/ParallelBFSTests.swift` "in every switching regime": a bottom-up step that reads only the first predecessor fails it with 142 issues; the 34 other BFS tests passed with that bug.
- benchmark: `deadwood:Benchmarks/Benchmarks/DeadwoodBenchmarks/DeadwoodBenchmarks.swift` "direction-optimizing parallel"
- leveraged: `deadwood:Sources/DeadwoodCore/Engine/Reachability/ParallelBFS.swift` "Beamer"
- recommends: 500k nodes, degree 8: 19 ms wall p50 against 45 ms for the sequential BFS (about the same CPU time, 41 against 46 ms).

### Yildirim, Chaoji & Zaki 2010, GRAIL: Scalable Reachability Index for Large Graphs

- status: applied
- applied: `Sources/ControlFlow/ReachabilityIndex.swift` "GRAIL"
- test: `Tests/ControlFlowTests/ReachabilityIndexTests.swift` "every strategy matches BFS on 60 random graphs past the hub and Bloom budgets"
- challenge: `Tests/ControlFlowTests/ReachabilityIndexTests.swift` "every strategy matches BFS": an interval containment off by one (<= for < on minPost) fails it with 5,188 issues.
- benchmark: `Benchmarks/Benchmarks/AnalyzerKitBenchmarks/AnalyzerKitBenchmarks.swift` "reachability 10k queries"
- leveraged: `swift-search:Sources/SwiftSearch/Resolution/ImpactGraph.swift` "ReachabilityIndex"

### Su, Zhu, Wei & Yu 2017, Reachability Querying: Can It Be Even Faster? (BFL)

- status: applied
- applied: `Sources/ControlFlow/ReachabilityIndex.swift` "BFL"
- test: `Tests/ControlFlowTests/ReachabilityIndexTests.swift` "every strategy matches BFS on 60 random graphs past the hub and Bloom budgets"
- challenge: `Tests/ControlFlowTests/ReachabilityIndexTests.swift` "every strategy matches BFS": the wrong Bloom bit fails it with 2,340 issues.
- benchmark: `Benchmarks/Benchmarks/AnalyzerKitBenchmarks/AnalyzerKitBenchmarks.swift` "reachability 10k queries"
- leveraged: `swift-search:Sources/SwiftSearch/Resolution/ImpactGraph.swift` "ReachabilityIndex"
- recommends: IEEE TKDE 29(3), 2017 (doi 10.1109/TKDE.2016.2631160); the source once said ACM TODS.

### Hanauer, Schulz & Trummer 2020, O'Reach: Even Faster Reachability in Large Graphs (SEA 2020; ACM JEA 2022)

- status: applied
- applied: `Sources/ControlFlow/ReachabilityIndex.swift` "O'Reach"
- test: `Tests/ControlFlowTests/ReachabilityIndexTests.swift` "every strategy matches BFS on 60 random graphs past the hub and Bloom budgets"
- challenge: `Tests/ControlFlowTests/ReachabilityIndexTests.swift` "every strategy matches BFS": the level off-by-one (3,831 issues) and the hub OR for AND (32,793) fail it.
- benchmark: `Benchmarks/Benchmarks/AnalyzerKitBenchmarks/AnalyzerKitBenchmarks.swift` "reachability 10k queries"
- leveraged: `swift-search:Sources/SwiftSearch/Resolution/ImpactGraph.swift` "ReachabilityIndex"
- recommends: the fused BFL-with-O'Reach-filters strategy answers 10k queries on a 20k-node graph in 468 µs p50, against 899 µs for BFL, 1,546 µs for GRAIL and 8,151 µs for 1k plain BFS queries.

## Clone detection and mutation testing (cited by the survey, applied elsewhere)

### Schleimer, Wilkerson & Aiken 2003, Winnowing: Local Algorithms for Document Fingerprinting

- status: not-applicable
- reason: a clone-detection pre-filter, dolly's; its entry is in `dolly:docs/research.md` "Schleimer, Wilkerson & Aiken 2003".

### Mitzenmacher, Pagh & Pham 2014, Efficient Estimation for High Similarities using Odd Sketches

- status: not-applicable
- reason: a MinHash signature compression, dolly's; its entry is in `dolly:docs/research.md` "Mitzenmacher, Pagh & Pham 2014".

### Kurtz, Ammann, Delamaro, Offutt & Deng 2014, Mutant Subsumption Graphs

- status: not-applicable
- reason: mutation testing is litmus's; its entry is in `litmus:docs/research.md` "Kurtz, Ammann, Delamaro, Offutt & Deng 2014".

### Papadakis, Jia, Harman & Le Traon 2015, Trivial Compiler Equivalence

- status: not-applicable
- reason: litmus's; its entry is in `litmus:docs/research.md` "Papadakis, Jia, Harman & Le Traon 2015".

### Kaminski, Ammann & Offutt 2013, Improving Logic-Based Testing

- status: not-applicable
- reason: litmus's; its entry is in `litmus:docs/research.md` "Kaminski, Ammann & Offutt 2013".

### Zhang, Hao, Zhang, Rothermel & Mei 2013, Faster Mutation Testing Inspired by Test Prioritization and Reduction (FaMT)

- status: not-applicable
- reason: litmus's; its entry is in `litmus:docs/research.md` "Zhang, Hao, Zhang, Rothermel & Mei 2013".

## Incremental computation

### Hammer, Phang, Hicks & Foster 2014, Adapton: Composable, Demand-Driven Incremental Computation

- status: rejected
- reason: proposed (with Salsa) for re-analysis after edits. The analyzers run as batch CI tools whose facts cache (`Sources/CorpusScan/CacheLocation.swift`), keyed by file content, already skips unchanged files: deadwood's 200-file run takes 152 ms cold and 108 ms warm. A demand-driven dependency graph would pay off in an editor session, which no family tool runs.
- benchmark: `deadwood:Benchmarks/Benchmarks/DeadwoodBenchmarks/DeadwoodBenchmarks.swift` "analyze end-to-end warm cache 200 files"
