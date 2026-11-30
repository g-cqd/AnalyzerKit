import Testing

@testable import Primitives

/// The catalog's own invariants: what every rule built on it relies on.
@Suite struct CatalogTests {
    @Test func `every entry has a unique id and cites an https source`() {
        let ids =
            Catalog.lifetimes.map(\.id) + Catalog.retentions.map(\.id) + Catalog.exclusions.map(\.id)
            + Catalog.serialQueues.map(\.id) + Catalog.confinements.map(\.id) + Catalog.projections.map(\.id)
            + Catalog.threadIdentities.map(\.id)
        #expect(Set(ids).count == ids.count)
        let citations =
            Catalog.lifetimes.map(\.citation) + Catalog.retentions.map(\.citation)
            + Catalog.exclusions.map(\.citation) + Catalog.serialQueues.map(\.citation)
            + Catalog.confinements.map(\.citation)
        #expect(citations.allSatisfy { $0.hasPrefix("https://") })
    }

    @Test func `every lifetime can be ended, and acquisitions and releases are distinct`() {
        for lifetime in Catalog.lifetimes {
            #expect(!lifetime.acquire.isEmpty && !lifetime.release.isEmpty, "\(lifetime.id)")
            #expect(Set(lifetime.acquire).isDisjoint(with: lifetime.release), "\(lifetime.id)")
        }
    }

    @Test func `only a lifetime held by a created value may be scoped to its function`() {
        for lifetime in Catalog.lifetimes where lifetime.scope == .localValue {
            #expect(lifetime.held == .receiver, "\(lifetime.id)")
        }
    }

    @Test func `an exclusion is either paired or scoped, and pairs come together`() {
        for exclusion in Catalog.exclusions {
            #expect(!exclusion.scoped.isEmpty || (!exclusion.acquire.isEmpty && !exclusion.release.isEmpty))
            #expect(exclusion.acquire.isEmpty == exclusion.release.isEmpty, "\(exclusion.id)")
            // A lock named by an argument has no type to match a receiver against.
            #expect((exclusion.lockType == nil) == (exclusion.lock != .receiver), "\(exclusion.id)")
        }
    }

    @Test func `the symbol list is sorted, complete and deterministic`() {
        #expect(Catalog.symbols == Catalog.symbols.sorted())
        #expect(
            Catalog.symbols.contains(Symbol("UnsafeMutablePointer", "allocate", labels: ["capacity"], isStatic: true))
        )
        #expect(Catalog.names.contains("os_unfair_lock_lock") && !Catalog.names.contains("sink2"))
    }

    @Test func `a value ARC ends is listed, and marked as no obligation`() {
        let handle = Catalog.lifetimes.first { $0.id == "file-handle" }
        #expect(handle?.endsOnDeinit == true)
        #expect(Catalog.lifetimes.filter(\.endsOnDeinit).map(\.id) == ["file-handle"])
    }

    @Test func `every member a lifetime, retention or exclusion names is typed: no name matches any receiver`() {
        var members: [Symbol] = []
        for entry in Catalog.lifetimes { members += entry.acquire + entry.release }
        for entry in Catalog.retentions { members += [entry.call] + entry.until }
        for entry in Catalog.exclusions { members += entry.acquire + entry.release + entry.scoped }
        // A free function has no type and is called bare; every other symbol names its type.
        let untypedMembers = members.filter { $0.type == nil && $0.isStatic }
        #expect(untypedMembers.isEmpty)
        #expect(Catalog.type("NSRecursiveLock", matches: "NSLocking"))
        #expect(!Catalog.type("Mutex", matches: "NSLocking"))
    }
}
