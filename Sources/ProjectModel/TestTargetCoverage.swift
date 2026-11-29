/// The test targets that can run a file's code, and whether the project says enough to know them all.
public struct TestTargetCoverage: Sendable, Equatable {
    /// Every test target from which a target compiling the file is reachable in the dependency graph. Sorted.
    public let targets: [ProjectTarget]
    /// Why other test targets may run the file's code although the project does not say so (a manifest or project
    /// that cannot be read, several Xcode projects): empty when `targets` is all of them.
    public let incomplete: [String]

    public init(targets: [ProjectTarget], incomplete: [String]) {
        self.targets = targets
        self.incomplete = incomplete
    }

    /// Whether `targets` holds every test target that can run the file's code.
    public var isComplete: Bool { incomplete.isEmpty }
}

/// The nodes from which a source is reachable: start from the sources and add, round after round, every node with an
/// edge into the set, until a round adds nothing.
///
/// The function `Covering.close` of Litmus's `proofs/Litmus/Covering.lean`, round for round: proved exact there
/// (`Covering.close_exact`: it holds a node if and only if a source is reachable from it), and monotone in the edges
/// (`Covering.covers_mono`). Litmus's `ProofVectorTests` checks this function against the Lean one on generated graphs.
// @fc:proof realizes lean:Litmus.Covering.close
// @fc:proof relies lean:Litmus.Covering.close_exact
public enum ReverseClosure {
    /// `edges` are `(a, b)` when `a` depends on `b`.
    public static func close<Node: Hashable>(edges: [(Node, Node)], sources: some Sequence<Node>) -> Set<Node> {
        var dependents: [Node: [Node]] = [:]
        for (a, b) in edges { dependents[b, default: []].append(a) }
        var closed = Set(sources)
        var frontier = Array(closed)
        // Each round adds the dependents of the last round's nodes; a node enters once, so the rounds end.
        while !frontier.isEmpty {
            var next: [Node] = []
            for node in frontier {
                for dependent in dependents[node] ?? [] where closed.insert(dependent).inserted {
                    next.append(dependent)
                }
            }
            frontier = next
        }
        return closed
    }
}

extension ProjectClassification {
    /// The test targets that can run the code of the file at `path` (canonical), read from the manifests and
    /// `project.pbxproj` without building (ADR-0030), and what may make them fewer than all.
    ///
    /// A test target counts when a target compiling the file is reachable from it in the dependency graph
    /// (``dependencyEdges()``). Where the project does not say what depends on what, the graph has more edges, never
    /// fewer: more test targets count, none is lost. What the graph cannot hold is said in `incomplete`.
    public func testTargetCoverage(covering path: String) -> TestTargetCoverage {
        guard case .targets(let compiling) = classify(path).provenance else {
            return TestTargetCoverage(targets: [], incomplete: [])
        }
        let graph = dependencyEdges()
        let closed = ReverseClosure.close(edges: graph.edges, sources: compiling)
        var incomplete = graph.incomplete
        // A package whose targets are unknown may hold test targets that depend on the covered packages.
        let coveredPackages = Set(closed.map(\.container).filter { $0.hasSuffix("/Package.swift") })
        for (directory, package) in packages.sorted(by: { $0.key < $1.key }) where package.targets == nil {
            let dependsOnCovered =
                package.localDependencies.map { deps in
                    deps.contains { coveredPackages.contains($0 + "/Package.swift") }
                } ?? true
            if dependsOnCovered { incomplete.append("\(directory)/Package.swift cannot be read without running it") }
        }
        return TestTargetCoverage(targets: closed.filter(\.isTest).sorted(), incomplete: incomplete)
    }

    /// The dependency graph: `(a, b)` when running `a` can execute `b`'s code. Where the project does not say, edges are
    /// added, never left out: by `Covering.covers_mono`, that keeps every test target that can run the code.
    ///
    /// - A package target depends on the targets its `dependencies:` name in its package; on every target of its
    ///   package but its test targets when they are not literal (nothing depends on a test target).
    /// - Every target of a package depends on every non-test target of the local packages its manifest depends on
    ///   (`.package(path:)`), or of every local package when those are not literal: `.product(…)` uses are not read,
    ///   so the package is the unit.
    /// - An Xcode target depends on its `PBXTargetDependency` targets and its hosts (`TEST_HOST`, `BUNDLE_LOADER`,
    ///   `TEST_TARGET_NAME`, by target or product name), on every application of its project when a host is not
    ///   resolved, on the non-test targets of the local packages whose products it links, and on those of every local
    ///   package when a product's package is not resolved.
    // @fc:proof relies lean:Litmus.Covering.covers_mono -- unknowns add edges, never remove them
    func dependencyEdges() -> (edges: [(ProjectTarget, ProjectTarget)], incomplete: [String]) {
        var edges: [(ProjectTarget, ProjectTarget)] = []
        var incomplete: [String] = []
        let directories = packages.keys.sorted()
        func libraries(of directory: String) -> [ProjectTarget] {
            (packages[directory]?.targets ?? []).map(\.target).filter { !$0.isTest }
        }
        let everyLibrary = directories.flatMap(libraries(of:))
        for directory in directories {
            guard let package = packages[directory], let targets = package.targets else { continue }
            let byName = Dictionary(
                targets.map { ($0.target.name, $0.target) },
                uniquingKeysWith: { first, _ in first }
            )
            let dependencies = package.localDependencies ?? directories.filter { $0 != directory }
            for missing in dependencies where packages[missing] == nil {
                incomplete.append("\(directory)/Package.swift depends on \(missing), outside the project")
            }
            let external = dependencies.flatMap(libraries(of:))
            for resolved in targets {
                let target = resolved.target
                guard let names = resolved.dependencies, package.localDependencies != nil else {
                    // Not literal: every non-test target of its package (SwiftPM lets nothing depend on a test
                    // target), and every library of every local package it may use.
                    for other in targets where other.target != target && !other.target.isTest {
                        edges.append((target, other.target))
                    }
                    for dependency in external { edges.append((target, dependency)) }
                    continue
                }
                var uses = resolved.products
                for name in names {
                    if let dependency = byName[name] {
                        edges.append((target, dependency))
                    } else {
                        // A bare name no target of the package has: a product of a dependency, by name.
                        uses.append(ProductUse(name: name, package: ""))
                    }
                }
                for use in uses {
                    for dependency in productTargets(use, of: package, dependencies: dependencies) {
                        edges.append((target, dependency))
                    }
                }
            }
        }
        if projects.count > 1 {
            incomplete.append("\(projects.count) Xcode projects: what links one to another is not read")
        }
        func productTargets(_ use: ProductUse, of package: Package, dependencies: [String]) -> [ProjectTarget] {
            // The local packages it can name: by identity, or any for a bare name. None: a remote package, whose code
            // is not in the project.
            let candidates = dependencies.filter { directory in
                use.package.isEmpty || package.dependencyIdentities[directory] == use.package.lowercased()
            }
            var found: [ProjectTarget] = []
            for directory in candidates {
                guard let candidate = packages[directory], let targets = candidate.targets else { continue }
                guard let products = candidate.products else {
                    // Its products are not literal: any of its libraries.
                    found += libraries(of: directory)
                    continue
                }
                guard let names = products[use.name] else {
                    // Named by identity but without that product: what it means is not known, so all of its libraries.
                    if !use.package.isEmpty { found += libraries(of: directory) }
                    continue
                }
                found += targets.map(\.target).filter { !$0.isTest && names.contains($0.name) }
            }
            return found
        }
        for project in projects {
            guard let model = project.model else {
                incomplete.append("\(project.container) cannot be read")
                continue
            }
            let applications = project.targets.enumerated().filter {
                model.targets[$0.offset].productType.contains("application")
            }.map(\.element)
            for (index, target) in project.targets.enumerated() {
                let declared = model.targets[index]
                for dependency in declared.dependencies where dependency < project.targets.count {
                    edges.append((target, project.targets[dependency]))
                }
                if declared.unresolvedHost {
                    for application in applications where application != target { edges.append((target, application)) }
                }
                for directory in declared.localPackages {
                    if packages[directory]?.targets != nil {
                        for library in libraries(of: directory) { edges.append((target, library)) }
                    } else {
                        // An unknown or outside package may depend on any other.
                        for library in everyLibrary { edges.append((target, library)) }
                        if packages[directory] == nil {
                            incomplete.append("\(project.container) links \(directory), outside the project")
                        }
                    }
                }
                if declared.unresolvedProducts {
                    for library in everyLibrary { edges.append((target, library)) }
                }
            }
        }
        return (edges, incomplete)
    }
}
