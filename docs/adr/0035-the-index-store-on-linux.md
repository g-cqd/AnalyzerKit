---
status: accepted
date: 2026-12-07
---

# 0035 — The index store on Linux

## Context

`IndexStoreSupport` linked indexstore-db on macOS only, so on Linux, where most CI runs, no tool could read an index
store: arcleak, deadwood, litmus and swift-search ran without the compiler's identity there, and fcheck could not adopt
it. The Linux toolchain ships `libIndexStore.so`, a plain `swift build` writes a store, and indexstore-db reads it with the
same occurrences and roles as on macOS (probed on aarch64 with Swift 6.4.3). Two things stood in the way:

- ADR-0014's resolution order is all macOS: `DEVELOPER_DIR`, `xcode-select`, `xcrun`, toolchains under `~/Library`, the
  Command Line Tools.
- indexstore-db's C++ includes `<dispatch/dispatch.h>`, which the toolchain ships in `usr/lib/swift` but no compiler
  default searches on Linux. A manifest cannot pass flags for a dependency, and a package trait cannot gate the product
  (SwiftPM ignored a trait condition on a product that also carries a platform condition).

## Decision

1. On Linux, `ToolchainResolution.resolve()` tries, in order: the toolchain `SWIFTLY_TOOLCHAIN` names, swiftly's in-use
   toolchain (`config.json`), the other installed swiftly toolchains newest first (by version, `6.10.0` after `6.9.0`),
   then `/usr/lib/libIndexStore.so`. swiftly's directories follow `SWIFTLY_HOME_DIR`, `SWIFTLY_TOOLCHAINS_DIR` and
   `XDG_DATA_HOME`. A toolchain name with a separator, `.`, `..` or NUL is refused. Every candidate passes ADR-0014's
   trust policy; no `PATH` lookup and no process is involved.
2. `IndexStoreSupport` and its tests link indexstore-db on Linux as on macOS.
3. Every Linux build of a package that depends on `IndexStoreSupport` passes `-Xcxx -I<toolchain>/usr/lib/swift -Xcxx
   -I<toolchain>/usr/lib/swift/Block`. swift-ci adds them to each `swift build`, `test` and `run` it runs on Linux; a
   build outside swift-ci passes them itself.

## Consequences

- The tools can read an index store in Linux CI; each still decides whether to ask for one.
- A Linux build without the two flags fails in indexstore-db's `Logging.cpp`, naming `dispatch/dispatch.h`.
- The index-store tests run on Linux too: their fixture compiler is the `swiftc` beside the resolved library.
