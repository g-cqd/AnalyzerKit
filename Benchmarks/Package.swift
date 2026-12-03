// swift-tools-version: 6.1
import PackageDescription

// Benchmarks of the graph algorithms the research register cites (docs/research.md): reachability strategies (O'Reach
// hubs, BFL, GRAIL) against a plain BFS, dominators (Cooper, Harvey & Kennedy) and control dependence (Cytron et al.)
// on large generated functions, call-graph SCC levels (Bourdoncle). A package of its own, on this checkout (`..`), so
// the main build never depends on package-benchmark.
//
//     cd Benchmarks && BENCHMARK_DISABLE_JEMALLOC=true swift package benchmark
let package = Package(
    name: "benchmarks",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: ".."),
        .package(url: "https://github.com/swiftlang/swift-syntax.git", exact: "604.0.0"),
        .package(url: "https://github.com/ordo-one/package-benchmark", from: "1.38.0"),
    ],
    targets: [
        .executableTarget(
            name: "AnalyzerKitBenchmarks",
            dependencies: [
                .product(name: "Benchmark", package: "package-benchmark"),
                .product(name: "ControlFlow", package: "analyzerkit"),
                .product(name: "ProjectModel", package: "analyzerkit"),
                .product(name: "Summaries", package: "analyzerkit"),
                .product(name: "SwiftParser", package: "swift-syntax"),
                .product(name: "SwiftSyntax", package: "swift-syntax"),
            ],
            path: "Benchmarks/AnalyzerKitBenchmarks",
            plugins: [.plugin(name: "BenchmarkPlugin", package: "package-benchmark")]
        )
    ]
)
