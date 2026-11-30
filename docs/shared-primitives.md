# Shared Algorithms & Data Structures Across the g-cqd Tools

This inventory tracks which general algorithms and data structures live in shared libraries (`AemiKernel`, `analyzerkit`) vs tool-specific code, so improvements and bug fixes land once and propagate everywhere.

## Tier 1: `AemiKernel` (zero-dependency, Embedded-Swift-compatible)

| Primitive | File | Consumers |
| --- | --- | --- |
| `StronglyConnectedComponents` (iterative Tarjan + `Digraph` protocol) | `AemiKernel/StronglyConnectedComponents.swift` | `analyzerkit/ControlFlow` (`ReachabilityIndex`), `analyzerkit/Summaries` (`CallGraphSCC`), `arcleak` (`OwnershipGraph`), `deadwood` (`DeadCodeGroups`) |
| `DisjointSets` (union-find with path compression & rank) | `AemiKernel/StronglyConnectedComponents.swift` | `dolly` (`EmbeddingCloneDiscovery`) |
| `SplitMix64` (deterministic 64-bit PRNG) | `AemiKernel/SplitMix64.swift` | `analyzerkit/ControlFlow` (`ReachabilityIndex`), `dolly` (`MinHash`, `HNSWIndex`) |
| `RingQueue`, `SparseSet`, `BoundedTopK`, `WyHash`, `XXH64`, `Popcount` | `AemiKernel/*.swift` | `AemiSearch`, `AemiJSON`, `analyzerkit`, `dolly` |

## Tier 2: `analyzerkit` (Swift-analyzer shared layer)

| Module | Primitive | Consumers |
| --- | --- | --- |
| `ControlFlow` | `ControlFlowGraph` (with `#if` clause lowering, active-clause filtering, RPO forward dataflow solver `solve`) | `arcleak` (`ObligationCore`: `ResourceRule`, `DurabilityRule`) |
| `ControlFlow` | `DominatorTree` (Cooper–Harvey–Kennedy immediate dominators, dominance frontiers, natural loops) | Available to `arcleak`, `fcheck`, `deadwood` |
| `ControlFlow` | `ReachabilityIndex` (GRAIL post-order intervals over Tarjan-condensed SCC DAG) | Available to `deadwood`, `arcleak`, `fcheck` for repeated reachability queries |
| `ControlFlow` | `AtomicBitmap`, `DirectionOptimizingBFS` (Beamer 2012 top-down / bottom-up predicates) | `deadwood` (`ParallelBFS`, `DenseGraph`), `dolly` (`ParallelConnectedComponents`) |
| `Primitives` | Platform lifetime/retention/exclusion/confinement/conformance catalog (v4, ADR-0034) | `analyzerkit/Summaries`, `arcleak` (`ObligationCore`), `fcheck` |
| `Summaries` | `Program`, `Summaries` (SCC-ordered + demand-driven + slice-parsed), `Accesses`, `SelfStoreCycles` | `fcheck` (`CheckThenAct`), `arcleak` (`SelfStoreCycleRule`) |
| `ProjectModel` | `TestTargetCoverage` / `ReverseClosure` (Lean-verified over-approximation), `CompilationConditions`, `ProjectClassification`, `CodeRegion` | `litmus`, `arcleak`, `fcheck`, `deadwood`, `dolly` |
| `AnalyzerCLI` | Shared `IndexOptions` (`--identity syntactic|index`), `ExitStatus`, `InputOptions`, `OutputOptions`, `RuleOptions`, `CacheOptions` | `arcleak`, `fcheck`, `deadwood`, `dolly` |

## Still Tool-Specific (kept local intentionally or queued)

- **`dolly`**: `SuffixArray` (SA-IS), `LCPArray` (Kasai), `MinHash` (Mersenne-61), `HNSWIndex` — specific to clone detection today; promote to `analyzerkit` if another tool needs substring indexing or ANN search.
- **`deadwood`**: `LeveledReachability` (multi-level region BFS), `ReachingDefinitions` / `LiveVariableAnalysis` (statement-level SSA/block dataflow) — currently uses local `BinaryHeap`; could migrate to `swift-collections`' `Heap` or a shared `ControlFlow` backward solver if another tool needs liveness.
- **`litmus`**: FaMT-style fastest-first per-test reach ordering (`Judge.selected`) and session-wide verified selection-control reuse (`Judge.passingControls(..., reusing:)`).
