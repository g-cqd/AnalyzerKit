# Changelog

Release history for `analyzerkit`. Each release has a note in [`release-notes/`](release-notes/),
which is also the body of its GitHub release.

- [`v0.9.0`](release-notes/v0.9.0.md) (2026-12-07) — The index store on Linux (ADR-0035), `IndexQueries.positions(inFile:)`, and writes through the sources' own `mutating` methods in `Summaries`.
- [`v0.8.3`](release-notes/v0.8.3.md) (2026-12-01) — Refresh `THIRD_PARTY_LICENSES.md` for Wave A–C Aemi ring (`1bd9267`/`187719d`/`05d5ec2`).
- [`v0.8.2`](release-notes/v0.8.2.md) (2026-12-01) — TOPO-BFL + O'Reach 64-hub `ReachabilityIndex` (`.fusedBFL`), `PostDominatorTree`, Aemi `1bd9267` / AemiJSON `187719d` / AemiProtobuf `05d5ec2` ring alignment.
- [`v0.8.1`](release-notes/v0.8.1.md) (2026-12-01) — `SectionBoundary.releasedRegions` for nested-lock precision; Aemi `cc43d16` / AemiJSON `6a621cb` / AemiProtobuf `25b8feb` ring alignment.
- [`v0.8.0`](release-notes/v0.8.0.md) (2026-12-01) — Renamed to `AnalyzerKit` (`g-cqd/Aemi`), full `AemiJSON` adoption, SIMD `LineIndex`, `CorpusResultCache`, `AemiRuntime` `LargeStack`/`AtomicBitmap`, `ControlFlow` parallel primitives, `solveWithConvergence`, `Mutex` in `Summaries`.
- [`v0.7.0`](release-notes/v0.7.0.md) (2026-11-30) — `Primitives` catalog (v4), `Summaries` (`SelfStoreCycles`, demand-driven, slice-parsed), `ControlFlow` (`#if` clauses, CHK `DominatorTree`, RPO dataflow, GRAIL `ReachabilityIndex`), shared `--identity`, precision ratchet (ADR-0034).
- [`v0.6.0`](release-notes/v0.6.0.md) (2026-11-29) — Bounded `ControlFlow` defer lowering, over-approximating `ProjectModel` test-target coverage (ADR-0033), `XcodeWorkspace`/`ReportScopeInput`/`AcceptanceFile`, security & disclosure docs.
- [`v0.5.7`](release-notes/v0.5.7.md) (2026-11-25) — Adds `PRIVACY.md`, `THIRD_PARTY_LICENSES.md`, GPG verification docs in `SECURITY.md`, and exact dependency pins in `Package.swift`.
- [`v0.5.6`](release-notes/v0.5.6.md) (2026-11-25) — `EmbeddingBundleLocator`: enforces directory owner and non-world-writable mode (`lstat`) trust verification before loading local embedding bundles.
- [`v0.5.0`](release-notes/v0.5.0.md) (2026-11-02) — Pull-request scope (ADR-0031): `ChangedLines` reads a unified diff into the new-side changed lines per file
- [`v0.3.0`](release-notes/v0.3.0.md) (2026-10-24) — `ControlFlow`: the control-flow graph of a function body, for analyzers that check a property on every path.
- [`v0.2.0`](release-notes/v0.2.0.md) (2026-10-24) — New libraries, each a component arcleak, dolly and deadwood carried as its own copy.
- [`v0.1.0`](release-notes/v0.1.0.md) (2026-10-09) — First tagged release of the shared library used by arcleak, dolly and deadwood.
