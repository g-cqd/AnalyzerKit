import Foundation
import Testing

@testable import ProjectModel

/// The covering test targets lose none that can run a file's code: each test is a way the old reading missed one.
@Suite struct TestTargetCoverageTests {
    static let kitManifest = """
        // swift-tools-version: 6.0
        import PackageDescription

        let package = Package(
            name: "Kit",
            products: [.library(name: "KitLib", targets: ["Kit"])],
            targets: [.target(name: "Kit"), .testTarget(name: "KitTests", dependencies: ["Kit"])]
        )
        """

    @Test func `another local package's test targets cover a package they may use, through its products`() throws {
        try ProjectFixture.with { f in
            try f.file(
                "Package.swift",
                """
                // swift-tools-version: 6.0
                import PackageDescription

                let package = Package(
                    name: "App",
                    dependencies: [.package(path: "Kit")],
                    targets: [
                        .target(name: "AppCore", dependencies: [.product(name: "KitLib", package: "Kit")]),
                        .testTarget(name: "AppTests", dependencies: ["AppCore"]),
                        .testTarget(name: "UnrelatedTests"),
                    ]
                )
                """
            )
            try f.file("Kit/Package.swift", Self.kitManifest)
            let kit = try f.file("Kit/Sources/Kit/Kit.swift")
            let app = try f.file("Sources/AppCore/App.swift")
            try f.file("Tests/AppTests/T.swift")
            try f.file("Tests/UnrelatedTests/U.swift")
            try f.file("Kit/Tests/KitTests/K.swift")
            let classification = try f.classification(of: [kit, app])
            // AppCore uses Kit's product `KitLib`, whose target is `Kit`: AppTests counts through AppCore; UnrelatedTests
            // depends on nothing and does not.
            let coverage = classification.testTargetCoverage(covering: kit)
            #expect(coverage.targets.map(\.name).sorted() == ["AppTests", "KitTests"])
            #expect(coverage.isComplete)
            // Nothing in Kit depends on App.
            #expect(classification.testTargets(covering: app).map(\.name) == ["AppTests"])
        }
    }

    @Test func `a test bundle covers its host, named by product or not resolved at all`() throws {
        try ProjectFixture.with { f in
            var xcode = XcodeFixture()
            let app = xcode.folder("App")
            let byProduct = xcode.folder("ByProductTests")
            let unresolved = xcode.folder("UnresolvedTests")
            let ui = xcode.folder("UITests")
            let free = xcode.folder("FreeTests")
            xcode.target("App", type: ProductType.application, folders: [app], settings: [("PRODUCT_NAME", "Share")])
            xcode.target(
                "ByProductTests",
                type: ProductType.unitTest,
                folders: [byProduct],
                settings: [("TEST_HOST", "$(BUILT_PRODUCTS_DIR)/Share.app/Share")]
            )
            xcode.target(
                "UnresolvedTests",
                type: ProductType.unitTest,
                folders: [unresolved],
                settings: [("BUNDLE_LOADER", "$(TEST_HOST_PATH)")]
            )
            xcode.target("UITests", type: ProductType.uiTest, folders: [ui], settings: [("TEST_TARGET_NAME", "App")])
            xcode.target("FreeTests", type: ProductType.unitTest, folders: [free])
            try f.project("App", xcode)
            let files = try [
                "App/A.swift", "ByProductTests/B.swift", "UnresolvedTests/U.swift", "UITests/I.swift",
                "FreeTests/F.swift",
            ]
            .map { try f.file($0) }
            let classification = try f.classification(of: files)
            let coverage = classification.testTargetCoverage(covering: files[0])
            #expect(coverage.targets.map(\.name).sorted() == ["ByProductTests", "UITests", "UnresolvedTests"])
            #expect(coverage.isComplete)
        }
    }

    @Test
    func `a project target covers the local packages whose products it links, by package, or all when unresolved`()
        throws
    {
        try ProjectFixture.with { f in
            try f.file("Kit/Package.swift", Self.kitManifest)
            let kit = try f.file("Kit/Sources/Kit/Kit.swift")
            try f.file("Kit/Tests/KitTests/K.swift")
            var xcode = XcodeFixture()
            let app = xcode.folder("App")
            let tests = xcode.folder("AppTests")
            let other = xcode.folder("Other")
            let otherTests = xcode.folder("OtherTests")
            // The product's name is not its target's: the package reference decides.
            xcode.target("App", type: ProductType.application, folders: [app], localProducts: [("KitLib", "Kit")])
            xcode.target("AppTests", type: ProductType.unitTest, folders: [tests], dependencies: ["App"])
            xcode.target("Other", type: ProductType.framework, folders: [other], unresolvedProducts: ["Mystery"])
            xcode.target("OtherTests", type: ProductType.unitTest, folders: [otherTests], dependencies: ["Other"])
            try f.project("App", xcode)
            let files = try ["App/A.swift", "AppTests/T.swift", "Other/O.swift", "OtherTests/OT.swift"].map {
                try f.file($0)
            }
            let classification = try f.classification(of: files + [kit])
            let coverage = classification.testTargetCoverage(covering: kit)
            #expect(coverage.targets.map(\.name).sorted() == ["AppTests", "KitTests", "OtherTests"])
            #expect(coverage.isComplete)
        }
    }

    @Test func `what the project cannot tell makes the coverage incomplete`() throws {
        try ProjectFixture.with { f in
            try f.file("Kit/Package.swift", Self.kitManifest)
            let kit = try f.file("Kit/Sources/Kit/Kit.swift")
            // A manifest whose targets are computed may hold tests that use Kit.
            try f.file(
                "Tool/Package.swift",
                """
                // swift-tools-version: 6.0
                import PackageDescription

                let names = ["A", "B"]
                let package = Package(
                    name: "Tool",
                    dependencies: [.package(path: "../Kit")],
                    targets: names.map { .target(name: $0) }
                )
                """
            )
            let tool = try f.file("Tool/Sources/A/A.swift")
            // Discovered from their common root, as Litmus discovers from the subject's.
            let classification = try f.classification(of: [kit, tool])
            let coverage = classification.testTargetCoverage(covering: kit)
            #expect(coverage.targets.map(\.name) == ["KitTests"])
            #expect(!coverage.isComplete)
            #expect(coverage.incomplete.contains { $0.contains("Tool/Package.swift") })
        }
    }

    @Test func `products resolve by package identity, by bare name, and widen where they are not known`() throws {
        try ProjectFixture.with { f in
            try f.file(
                "Package.swift",
                """
                // swift-tools-version: 6.0
                import PackageDescription

                let package = Package(
                    name: "App",
                    dependencies: [
                        .package(path: "Kit"), .package(name: "Shared", path: "Vendor/SharedThing"),
                        .package(path: "Loose"), .package(url: "https://example.com/remote.git", from: "1.0.0"),
                    ],
                    targets: [
                        .target(name: "UsesOther", dependencies: [.product(name: "Other", package: "kit")]),
                        .testTarget(name: "UsesOtherTests", dependencies: ["UsesOther"]),
                        .testTarget(name: "BareNameTests", dependencies: ["KitLib"]),
                        .testTarget(name: "NamedPackageTests", dependencies: [.product(name: "SharedLib", package: "Shared")]),
                        .testTarget(name: "LooseTests", dependencies: [.product(name: "Anything", package: "loose")]),
                        .testTarget(name: "RemoteTests", dependencies: [.product(name: "KitLib", package: "remote")]),
                    ]
                )
                """
            )
            try f.file(
                "Kit/Package.swift",
                """
                // swift-tools-version: 6.0
                import PackageDescription

                let package = Package(
                    name: "Kit",
                    products: [.library(name: "KitLib", targets: ["Kit"]), .library(name: "Other", targets: ["Other"])],
                    targets: [.target(name: "Kit"), .target(name: "Other")]
                )
                """
            )
            try f.file(
                "Vendor/SharedThing/Package.swift",
                """
                // swift-tools-version: 6.0
                import PackageDescription

                let package = Package(
                    name: "SharedThing",
                    products: [.library(name: "SharedLib", targets: ["Shared"])],
                    dependencies: [.package(path: "../../Kit")],
                    targets: [.target(name: "Shared", dependencies: [.product(name: "KitLib", package: "kit")])]
                )
                """
            )
            // Its products are computed: a use of any of them may reach any of its libraries.
            try f.file(
                "Loose/Package.swift",
                """
                // swift-tools-version: 6.0
                import PackageDescription

                let names = ["Anything"]
                let package = Package(
                    name: "Loose",
                    products: names.map { .library(name: $0, targets: ["Loose"]) },
                    dependencies: [.package(path: "../Kit")],
                    targets: [.target(name: "Loose", dependencies: [.product(name: "KitLib", package: "kit")])]
                )
                """
            )
            let kit = try f.file("Kit/Sources/Kit/Kit.swift")
            let other = try f.file("Kit/Sources/Other/Other.swift")
            let files = try [
                "Sources/UsesOther/U.swift", "Tests/UsesOtherTests/T.swift", "Tests/BareNameTests/T.swift",
                "Tests/NamedPackageTests/T.swift", "Tests/LooseTests/T.swift", "Tests/RemoteTests/T.swift",
                "Vendor/SharedThing/Sources/Shared/S.swift", "Loose/Sources/Loose/L.swift",
            ].map { try f.file($0) }
            let classification = try f.classification(of: files + [kit, other])
            // Kit's code: through `KitLib` by bare name, through SharedLib (named package `Shared`), through Loose
            // (whose products are not literal); not through `Other`, not through the remote package's product.
            let coverage = classification.testTargetCoverage(covering: kit)
            #expect(coverage.targets.map(\.name).sorted() == ["BareNameTests", "LooseTests", "NamedPackageTests"])
            #expect(classification.testTargets(covering: other).map(\.name) == ["UsesOtherTests"])
        }
    }

    @Test func `the closure holds exactly the nodes a source is reachable from, on random graphs`() {
        var generator = SplitMix(seed: 0x5EED)
        for _ in 0..<400 {
            let nodes = Int(generator.next() % 12) + 1
            let edgeCount = Int(generator.next() % 30)
            let edges = (0..<edgeCount).map { _ in
                (Int(generator.next() % UInt64(nodes)), Int(generator.next() % UInt64(nodes)))
            }
            let sources = (0..<nodes).filter { _ in generator.next() % 4 == 0 }
            let closed = ReverseClosure.close(edges: edges, sources: sources)
            // The specification: `a` covers when a source is reachable from it (depth-first, from each node).
            func covers(_ start: Int) -> Bool {
                var seen: Set<Int> = [start]
                var stack = [start]
                while let node = stack.popLast() {
                    if sources.contains(node) { return true }
                    for (a, b) in edges where a == node && seen.insert(b).inserted { stack.append(b) }
                }
                return false
            }
            #expect(closed == Set((0..<nodes).filter(covers)))
            // More edges, never fewer nodes.
            let more = edges + [(Int(generator.next() % UInt64(nodes)), Int(generator.next() % UInt64(nodes)))]
            #expect(closed.isSubset(of: ReverseClosure.close(edges: more, sources: sources)))
        }
    }
}

/// A small deterministic generator, so a failing graph can be found again.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
