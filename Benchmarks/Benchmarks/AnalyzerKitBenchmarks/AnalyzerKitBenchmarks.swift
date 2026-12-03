import Benchmark
import ControlFlow
import ProjectModel
import Summaries
import SwiftParser
import SwiftSyntax

/// A deterministic generator: the same graphs and queries on every run, so runs compare.
struct Generator {
    var state: UInt64
    mutating func next(_ bound: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(bound))
    }
}

/// A call-graph-like graph: `n` nodes, each calling one to three earlier ones, half chosen by preferential attachment
/// (hubs, as utilities are), half uniformly (so reach sets are deep, as layered code makes them); a few back edges make
/// cycles, as recursion does.
func scaleFreeGraph(nodes n: Int, seed: UInt64) -> [[Int]] {
    var random = Generator(state: seed)
    var adjacency = [[Int]](repeating: [], count: n)
    var targets: [Int] = [0]
    for u in 1..<n {
        for _ in 0..<(1 + random.next(3)) {
            let v = random.next(2) == 0 ? targets[random.next(targets.count)] : random.next(u)
            adjacency[u].append(v)
            targets.append(v)
        }
        targets.append(u)
        if random.next(50) == 0 { adjacency[random.next(u)].append(u) }
    }
    return adjacency
}

func bfs(_ adjacency: [[Int]], from source: Int, to target: Int) -> Bool {
    var seen = [Bool](repeating: false, count: adjacency.count)
    var queue = [source]
    seen[source] = true
    var head = 0
    while head < queue.count {
        let u = queue[head]
        head += 1
        if u == target { return true }
        for v in adjacency[u] where !seen[v] {
            seen[v] = true
            queue.append(v)
        }
    }
    return false
}

/// A long function: nested branches, loops, guards and early returns, the shapes dominators and control dependence
/// see in real code, `statements` deep.
func generatedFunction(statements: Int, seed: UInt64) -> ControlFlowGraph {
    var random = Generator(state: seed)
    var body = ""
    var depth = 0
    for i in 0..<statements {
        switch random.next(8) {
        case 0 where depth < 6:
            body += "if c\(i) {\n"
            depth += 1
        case 1 where depth < 6:
            body += "for x\(i) in xs {\n"
            depth += 1
        case 2 where depth > 0:
            body += "} else {\n_ = \(i)\n"
        case 3 where depth > 0:
            body += "}\n"
            depth -= 1
        case 4: body += "guard c\(i) else { return }\n"
        case 5 where depth > 0: body += "if c\(i) { continue }\n"
        default: body += "_ = \(i)\n"
        }
    }
    body += String(repeating: "}\n", count: depth)
    let file = Parser.parse(source: "func f() {\n\(body)}\n")
    let converter = SourceLocationConverter(fileName: "F.swift", tree: file)
    let function = file.statements.compactMap { $0.item.as(FunctionDeclSyntax.self) }.first!
    return ControlFlowGraph.build(function.body!, converter: converter)
}

let benchmarks: @Sendable () -> Void = {
    Benchmark.defaultConfiguration = .init(metrics: [.wallClock, .throughput], maxDuration: .seconds(2))

    // Reachability: 20 000 nodes, 10 000 queries; build once, query many (the impact graph's use).
    let graph = scaleFreeGraph(nodes: 20_000, seed: 42)
    var random = Generator(state: 7)
    let queries = (0..<10_000).map { _ in (random.next(graph.count), random.next(graph.count)) }
    for (name, strategy) in [
        ("fusedBFL", ReachabilityIndex.PruningStrategy.fusedBFL), ("bfl", .bfl), ("grail", .grail),
    ] {
        Benchmark("reachability build \(name) 20k nodes") { benchmark in
            for _ in benchmark.scaledIterations {
                blackHole(ReachabilityIndex(nodeCount: graph.count, adjacency: graph, strategy: strategy))
            }
        }
        let index = ReachabilityIndex(nodeCount: graph.count, adjacency: graph, strategy: strategy)
        Benchmark("reachability 10k queries \(name) 20k nodes") { benchmark in
            for _ in benchmark.scaledIterations {
                var hits = 0
                for (u, v) in queries where index.canReach(from: u, to: v) { hits += 1 }
                blackHole(hits)
            }
        }
    }
    // The baseline the index must beat: a BFS per query (1 000 queries, a tenth, so the run stays short).
    Benchmark("reachability 1k queries plain BFS 20k nodes") { benchmark in
        for _ in benchmark.scaledIterations {
            var hits = 0
            for (u, v) in queries.prefix(1_000) where bfs(graph, from: u, to: v) { hits += 1 }
            blackHole(hits)
        }
    }

    // Dominators (Cooper, Harvey & Kennedy 2001) and control dependence (Cytron et al. 1991) on a 20 000-statement
    // function.
    let function = generatedFunction(statements: 20_000, seed: 11)
    Benchmark("dominators CHK \(function.nodes.count)-node CFG") { benchmark in
        for _ in benchmark.scaledIterations { blackHole(DominatorTree(function)) }
    }
    Benchmark("post-dominators \(function.nodes.count)-node CFG") { benchmark in
        for _ in benchmark.scaledIterations { blackHole(PostDominatorTree(function)) }
    }
    // The worklist solver (Kildall 1973; Kam & Ullman 1976) on a gen/kill bit-vector problem over the same CFG.
    var bits = Generator(state: 5)
    let gen = function.nodes.map { _ in UInt64(1) << UInt64(bits.next(64)) }
    let kill = function.nodes.map { _ in UInt64(bits.next(1 << 16)) << UInt64(bits.next(48)) }
    Benchmark("dataflow gen/kill \(function.nodes.count)-node CFG") { benchmark in
        for _ in benchmark.scaledIterations {
            blackHole(
                function.solveWithConvergence(initial: UInt64(0), join: { $0 | $1 }) { node, _, state in
                    (state & ~kill[node.id]) | gen[node.id]
                }
            )
        }
    }
    let post = PostDominatorTree(function)
    Benchmark("control dependence \(function.nodes.count)-node CFG") { benchmark in
        for _ in benchmark.scaledIterations { blackHole(ControlDependenceGraph(graph: function, postDominators: post)) }
    }

    // Interprocedural summaries over a 300-method call chain with recursion every tenth method: the bottom-up SCC
    // schedule (Bourdoncle 1993) settles it in two rounds where round-synchronous iteration takes one per hop.
    var chain = "final class Box {\n    var cb: (() -> Void)?\n    func f0(_ x: @escaping () -> Void) { cb = x }\n"
    for f in 1..<300 {
        let back = f % 10 == 0 ? "; f\(f + 1 < 300 ? f + 1 : f)(x)" : ""
        chain += "    func f\(f)(_ x: @escaping () -> Void) { f\(f - 1)(x)\(back) }\n"
    }
    chain += "}\n"
    let program = Program(sources: [(path: "Chain.swift", source: chain)], conditions: .init())
    Benchmark("summaries 300-method chain with recursion") { benchmark in
        for _ in benchmark.scaledIterations { blackHole(Summaries(program).rounds) }
    }
}
