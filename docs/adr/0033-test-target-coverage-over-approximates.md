---
status: accepted
date: 2026-11-29
---

# 0033 — Test-target coverage is a closure over a graph that over-approximates, and says when it cannot

## Context

`ProjectClassification.testTargets(covering:)` (ADR-0030, item 8) answers which test targets can run a file's code.
Litmus narrows builds and test runs to that answer, so a test target it misses is a test that never runs: a mutant it
would have killed survives. The reading missed test targets in four ways:

1. A test target of another local package that uses the file's package through `.product(…)`: products of other
   packages were left out, and only Xcode targets got a cross-package edge.
2. A host named by its product (`TEST_HOST = …/Share.app/Share` for a target named `App`): hosts were matched by
   target name only.
3. A UI test bundle's application (`TEST_TARGET_NAME`): not read.
4. A local package product whose name is not its target's: Xcode targets' products were matched against target names.

Nothing at run time can catch such a miss: the build no longer contains the test target.

## Decision

`testTargetCoverage(covering:)` returns the test targets and why they may be fewer than all (`incomplete`);
`testTargets(covering:)` returns its targets. Both are the closure (`ReverseClosure.close`) of the targets compiling the
file under a dependency graph (`dependencyEdges()`) whose every unknown adds edges:

- Package targets: their literal dependencies. A name is a same-package target, else a product of a local dependency;
  `.product(name:package:)` resolves the package by identity (`name:` of `.package(name:path:)`, else the directory's
  last component, lowercased) and the product to its targets (`products:`). A product of a package whose `products:`
  is not literal, or that lacks it, stands for all of that package's libraries; a package no local dependency matches is
  remote, with no code in the project. Targets whose `dependencies:` is not literal, or a manifest whose local
  dependencies are not, depend on every non-test target of their package and every library of every local package.
- Xcode targets: `PBXTargetDependency`, and hosts from `TEST_HOST`, `BUNDLE_LOADER` and `TEST_TARGET_NAME` resolved by
  target or product name (`PRODUCT_NAME`); every application of the project when a host is not resolved. Linked
  products resolve to their package through `XCLocalSwiftPackageReference`: that package's non-test targets; a product
  with no package reference links every local package; remote packages hold no local code.
- `incomplete` says what the graph cannot hold: a manifest whose targets cannot be read and that may depend on the
  covered packages, a project that cannot be read, a local package outside the project, several Xcode projects (links
  between projects are not read). A caller narrowing on the answer must not narrow when it is incomplete.

The closure is proved exact over its graph, and monotone in its edges, in Litmus's `proofs/Litmus/Covering.lean`
(`close_exact`, `covers_mono`); `TestTargetCoverageTests` checks the Swift closure against reachability on random graphs
and holds a fixture for each of the four misses.

## Consequences

- More test targets count than strictly can run the code where the manifest is not literal, and every app's test bundles
  count when a host is not resolved. Narrowing is less sharp there, never wrong.
- Code reached only dynamically (loaded by name, plugins) is outside the model; a consumer says so.
