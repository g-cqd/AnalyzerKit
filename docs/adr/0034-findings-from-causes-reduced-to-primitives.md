---
status: accepted
date: 2026-11-30
---

# 0034 — Findings come from causes, reduced to the platform's primitives

## Context

Running arcleak and fcheck on 30 large open-source Swift projects (6.5 million lines) and on deliberate bugs showed two
failures with one origin.

- **False positives.** A random sample of 18 findings was about 65% right. Every wrong one matched a name or a shape
  instead of a behaviour: a stored closure property called `sink` read as Combine's `sink`, a project's own `observe(…)`
  read as KVO, a stored property read as a method reference, a method confined to one thread taken for shared, an
  explicit `_ =` discard taken for an accident. Name rules that happened to be right (`withStateLock`,
  `reportErrorWithLock`) were right by coincidence: the code's reason is in its body (a lock taken on every path, an
  ownership assertion, every caller holding the lock).
- **Missed bugs.** Of 21 deliberate bugs, 8 were reported. The misses were the same behaviours in shapes the rules did
  not spell out: a closure stored through the type's own setter method, a closure stored two levels down, a lock taken
  with `lock()` instead of `withLock`, a serial queue used as a lock, `os_unfair_lock`, and every manual lifetime other
  than file descriptors.

## Decision

1. **Primitives.** `Primitives.Catalog` states what the platform documents about the calls whose bodies no project
   shows: lifetimes (acquire, release, what holds the resource, whether deinitialization ends it, the consequence),
   retentions (a call that keeps a strong reference, its owner, what ends it), mutual exclusion, serial queues, and
   confinement assertions. Every entry cites its source and is tested; the catalog is versioned and the version is part
   of every cache key and report.
2. **Summaries.** Every other function is understood from its body, reduced to primitives: which parameters it stores
   and where, which locks it takes and over which closures, which resources it acquires or releases, which confinement
   it asserts. Summaries are computed bottom-up to a fixpoint over the analyzed files and the dependencies' checked-out
   sources. A call to neither a summarized function nor a primitive is unknown.
3. **Causal rules.** A finding is reported only when every link of its cause is proven: a cycle whose every edge is a
   proven strong reference; a write that depends on a read across a region boundary on state proven shared; an acquired
   lifetime not ended on a path out and not handed on. An unknown link reports nothing, and is counted as inconclusive
   in the run's summary, so what was not decided stays visible.
4. **Identity.** `--identity syntactic` (the default) lets a rule fire only where the source proves which declaration a
   call or a type name means; the index store, when given, adds what it resolves. `--identity index` requires the
   index store and fails (exit 78) without one.
5. **Determinism.** Same inputs (sources, dependency sources, catalog version, tool version), same output, byte for
   byte: canonical order everywhere, and no budget or time limit that changes a result. A bound that is reached ends in
   an explicit inconclusive, never a partial answer. CI runs each analyzer twice, and once with the file order shuffled,
   and compares.
6. **Precision, measured.** Every rule is enabled. Each rule's precision is measured on a labelled corpus of the 30
   projects and published; a rule may never fall below its last measured precision, and 90% is the target each rule is
   worked toward. Recall is measured on fixtures: a positive and a negative case for every catalog entry and rule.

## Consequences

- Name heuristics are removed as the causal rules replace them (fcheck 0.5.1's lock helpers named `with…Lock`, methods
  named `…WithLock`).
- Projects analyzed without an index store, or whose dependencies' sources are missing, get fewer findings: what cannot
  be proven is not reported, and the summary says how much was inconclusive.
- A behaviour the catalog lacks is a missed finding until an entry is added; adding one is a reviewed change with a
  citation and tests.
