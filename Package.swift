// swift-tools-version: 6.4
import PackageDescription

let strictSwiftSettings: [SwiftSetting] = [
    .treatAllWarnings(as: .error),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .strictMemorySafety(),
]

let package = Package(
    name: "AnalyzerKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AnalyzerCLI", targets: ["AnalyzerCLI"]),
        .library(name: "AnalyzerConfiguration", targets: ["AnalyzerConfiguration"]),
        .library(name: "Suppression", targets: ["Suppression"]),
        .library(name: "IndexStoreSupport", targets: ["IndexStoreSupport"]),
        .library(name: "ProcessSupport", targets: ["ProcessSupport"]),
        .library(name: "ProjectModel", targets: ["ProjectModel"]),
        .library(name: "SourceCorpus", targets: ["SourceCorpus"]),
        .library(name: "CorpusScan", targets: ["CorpusScan"]),
        .library(name: "ReportSupport", targets: ["ReportSupport"]),
        .library(name: "WordPiece", targets: ["WordPiece"]),
        .library(name: "SemanticEmbedding", targets: ["SemanticEmbedding"]),
        .library(name: "ControlFlow", targets: ["ControlFlow"]),
        .library(name: "SymbolFacts", targets: ["SymbolFacts"]),
        .library(name: "Primitives", targets: ["Primitives"]),
        .library(name: "Summaries", targets: ["Summaries"]),
        .library(name: "AnalyzerTestKit", targets: ["AnalyzerTestKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "604.0.0"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
        .package(url: "https://github.com/apple/swift-collections.git", from: "1.7.7"),
        .package(url: "https://github.com/g-cqd/Aemi.git", from: "0.1.14"),
        .package(url: "https://github.com/swiftlang/swift-subprocess.git", exact: "1.0.3", traits: []),
        .package(url: "https://github.com/apple/swift-system.git", exact: "1.9.1"),
        .package(
            url: "https://github.com/swiftlang/indexstore-db.git",
            revision: "0390867818c28241af4650eb4ef29af5669335a3"
        ),
        .package(
            url: "https://github.com/g-cqd/AemiProtobuf.git",
            from: "0.1.6"
        ),
        .package(url: "https://github.com/g-cqd/AemiJSON.git", from: "0.2.12"),
        .package(url: "https://github.com/g-cqd/ProjectKit.git", from: "0.1.0"),
    ],
    targets: [
        .target(
            name: "AnalyzerConfiguration",
            dependencies: [
                "SourceCorpus",
                .product(name: "AemiText", package: "Aemi"),
                .product(name: "AemiJSONCore", package: "AemiJSON"),
                .product(name: "OrderedCollections", package: "swift-collections"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AnalyzerConfigurationTests",
            dependencies: ["AnalyzerConfiguration"],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "AnalyzerCLI",
            dependencies: [
                "ProjectModel", "SourceCorpus", "ReportSupport", "AnalyzerConfiguration",
                .product(name: "AemiText", package: "Aemi"), .product(name: "AemiIO", package: "Aemi"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "AnalyzerCLITests",
            dependencies: [
                "AnalyzerCLI", "ProjectModel", .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            exclude: ["Goldens"],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "Suppression",
            dependencies: [
                "CorpusScan", .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "AemiKernels", package: "Aemi"),
                .product(name: "AemiProtobuf", package: "AemiProtobuf"),
                .product(name: "AemiProtobufCore", package: "AemiProtobuf"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "SuppressionTests",
            dependencies: [
                "Suppression", "CorpusScan", .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "AemiProtobuf", package: "AemiProtobuf"),
                .product(name: "AemiProtobufCore", package: "AemiProtobuf"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "IndexStoreSupport",
            dependencies: [
                "SourceCorpus", "ProjectModel", "ReportSupport", "ProcessSupport",
                .product(name: "AemiKernel", package: "Aemi"),
                .product(name: "AemiProcess", package: "Aemi"),
                .product(name: "SwiftIfConfig", package: "swift-syntax"),
                .product(
                    name: "IndexStoreDB",
                    package: "indexstore-db",
                    condition: .when(platforms: [.macOS, .linux])
                ),
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system", condition: .when(platforms: [.linux])),
            ],
            swiftSettings: strictSwiftSettings
        ),
        // A subprocess with a deadline, an output cap and a scrubbed environment (``BoundedProcess``), without the
        // index store: what a tool that only runs processes links.
        .target(
            name: "ProcessSupport",
            dependencies: [
                .product(name: "AemiProcess", package: "Aemi"),
                .product(name: "Subprocess", package: "swift-subprocess"),
                .product(name: "SystemPackage", package: "swift-system", condition: .when(platforms: [.linux])),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "ProcessSupportTests",
            dependencies: ["ProcessSupport", .product(name: "AemiProcess", package: "Aemi")],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "IndexStoreSupportTests",
            dependencies: [
                "IndexStoreSupport", "ProjectModel", "ReportSupport",
                .product(
                    name: "IndexStoreDB",
                    package: "indexstore-db",
                    condition: .when(platforms: [.macOS, .linux])
                ),
                .product(name: "SwiftIfConfig", package: "swift-syntax"),
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "AemiProcess", package: "Aemi"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "ProjectModel",
            dependencies: [
                "SourceCorpus",
                .product(name: "ProjectKit", package: "ProjectKit"),
                .product(name: "AemiFileSystem", package: "Aemi"),
                .product(name: "AemiText", package: "Aemi"),
                .product(name: "AemiJSON", package: "AemiJSON"),
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftIfConfig", package: "swift-syntax"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "SourceCorpus",
            dependencies: [
                .product(name: "AemiKernel", package: "Aemi"),
                .product(name: "AemiText", package: "Aemi"),
                .product(name: "AemiKernels", package: "Aemi"),
                .product(name: "AemiIO", package: "Aemi"),
                .product(name: "AemiFileSystem", package: "Aemi"),
                .product(name: "AemiRuntime", package: "Aemi"),
                .product(name: "AemiDigest", package: "Aemi"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "CorpusScan",
            dependencies: [
                "SourceCorpus",
                .product(name: "AemiRuntime", package: "Aemi"),
                .product(name: "AemiKernel", package: "Aemi"),
                .product(name: "AemiIO", package: "Aemi"),
                .product(name: "AemiJSON", package: "AemiJSON"),
                .product(name: "AemiProtobufCore", package: "AemiProtobuf"),
                .product(name: "AemiProtobuf", package: "AemiProtobuf"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "ReportSupport",
            dependencies: [
                "SourceCorpus",
                "ProjectModel",
                "AnalyzerConfiguration",
                .product(name: "AemiJSON", package: "AemiJSON"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "ControlFlow",
            dependencies: [
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "AemiKernel", package: "Aemi"),
                .product(name: "AemiRuntime", package: "Aemi"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "ControlFlowTests",
            dependencies: ["ControlFlow", .product(name: "SwiftParser", package: "swift-syntax")],
            swiftSettings: strictSwiftSettings
        ),
        // What the platform documents about the calls no project's source shows (SDK, standard library).
        .target(name: "Primitives", swiftSettings: strictSwiftSettings),
        .testTarget(name: "PrimitivesTests", dependencies: ["Primitives"], swiftSettings: strictSwiftSettings),
        // What each function does, reduced to primitives, to a fixpoint (ADR-0034).
        .target(
            name: "Summaries",
            dependencies: [
                "Primitives",
                "ProjectModel",
                .product(name: "AemiKernel", package: "Aemi"),
                .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "SwiftParser", package: "swift-syntax"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "SummariesTests",
            dependencies: ["Summaries", "Primitives"],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "SymbolFacts",
            dependencies: [
                "CorpusScan", .product(name: "SwiftSyntax", package: "swift-syntax"),
                .product(name: "AemiText", package: "Aemi"),
                .product(name: "AemiProtobuf", package: "AemiProtobuf"),
                .product(name: "AemiProtobufCore", package: "AemiProtobuf"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "SymbolFactsTests",
            dependencies: [
                "SymbolFacts", .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "AemiProtobuf", package: "AemiProtobuf"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "WordPiece",
            dependencies: [.product(name: "AemiJSON", package: "AemiJSON")],
            swiftSettings: strictSwiftSettings
        ),
        .target(
            name: "SemanticEmbedding",
            dependencies: ["WordPiece", .product(name: "AemiJSON", package: "AemiJSON")],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "SemanticEmbeddingTests",
            dependencies: ["SemanticEmbedding"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "ReportSupportTests",
            dependencies: ["ReportSupport", "ProjectModel"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "SourceCorpusTests",
            dependencies: ["SourceCorpus"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "CorpusScanTests",
            dependencies: [
                "CorpusScan", "SourceCorpus", .product(name: "AemiProtobuf", package: "AemiProtobuf"),
                .product(name: "AemiProtobufCore", package: "AemiProtobuf"),
            ],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(name: "RepositoryTests", swiftSettings: strictSwiftSettings),
        .target(
            name: "AnalyzerTestKit",
            dependencies: ["ProjectModel", "ReportSupport", "Suppression", "AnalyzerConfiguration"],
            swiftSettings: strictSwiftSettings
        ),
        .testTarget(
            name: "ProjectModelTests",
            dependencies: [
                "ProjectModel",
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftIfConfig", package: "swift-syntax"),
            ],
            swiftSettings: strictSwiftSettings
        ),
    ],
    swiftLanguageModes: [.v6]
)

let aemiLockTargets: Set<String> = [
    "AnalyzerCLI", "ControlFlow", "CorpusScan", "IndexStoreSupport", "ProcessSupport",
    "SourceCorpus", "Summaries", "CorpusScanTests", "IndexStoreSupportTests",
    "ProcessSupportTests", "SourceCorpusTests", "SummariesTests",
]
for target in package.targets where aemiLockTargets.contains(target.name) {
    let hasKernel = target.dependencies.contains {
        if case .productItem(name: "AemiKernel", _, _, _) = $0 { return true }
        return false
    }
    if !hasKernel {
        target.dependencies.append(.product(name: "AemiKernel", package: "Aemi"))
    }
}
