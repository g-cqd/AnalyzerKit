import Testing

@testable import ControlFlow

/// The reverse-postorder worklist solver (Kildall 1973; Kam & Ullman 1976) against the definition of its answer: the
/// least fixpoint of the equations, which chaotic iteration in any order reaches for a monotone framework.
struct DataflowSolverTests {
    struct Generator {
        var state: UInt64
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(bound))
        }
    }

    /// A random CFG: any edge, so loops nest, share headers and are irreducible.
    static func randomGraph(_ random: inout Generator) -> ControlFlowGraph {
        let n = 2 + random.next(24)
        var nodes: [ControlFlowGraph.Node] = []
        for i in 0..<n {
            var edges: [ControlFlowGraph.Edge] = []
            if i < n - 1 {
                for _ in 0..<(1 + random.next(3)) {
                    edges.append(ControlFlowGraph.Edge(kind: .next, target: random.next(n)))
                }
            }
            let kind: ControlFlowGraph.NodeKind = i == 0 ? .entry : (edges.isEmpty ? .exit(.fellOff) : .statement)
            nodes.append(
                ControlFlowGraph.Node(id: i, kind: kind, line: i, syntax: nil, isDeferred: false, successors: edges)
            )
        }
        return ControlFlowGraph(nodes: nodes)
    }

    /// Chaotic iteration, sweeping the nodes in id order until nothing changes: the oracle.
    static func chaotic(
        _ graph: ControlFlowGraph,
        initial: UInt64,
        join: (UInt64, UInt64) -> UInt64,
        transfer: (ControlFlowGraph.Node, UInt64) -> UInt64
    ) -> [UInt64?] {
        var states = [UInt64?](repeating: nil, count: graph.nodes.count)
        states[graph.entry] = initial
        var changed = true
        while changed {
            changed = false
            for node in graph.nodes {
                guard let state = states[node.id] else { continue }
                for edge in node.successors {
                    let merged = states[edge.target].map { join($0, transfer(node, state)) } ?? transfer(node, state)
                    if states[edge.target] != merged {
                        states[edge.target] = merged
                        changed = true
                    }
                }
            }
        }
        return states
    }

    @Test(arguments: [false, true])
    func `the solver reaches the least fixpoint chaotic iteration does, on 300 random CFGs`(must: Bool) {
        // Gen/kill bit-vector problems: a may problem (union, like reaching definitions or open handles) and a must
        // problem (intersection, like available expressions or held locks).
        var random = Generator(state: must ? 0xA11 : 0x3A7)
        var looped = 0
        for _ in 0..<300 {
            let graph = Self.randomGraph(&random)
            let gen = graph.nodes.map { _ in UInt64(random.next(1 << 16)) << random.next(48) }
            let kill = graph.nodes.map { _ in UInt64(random.next(1 << 16)) << random.next(48) }
            let join: (UInt64, UInt64) -> UInt64 = must ? { $0 & $1 } : { $0 | $1 }
            let transfer: (ControlFlowGraph.Node, UInt64) -> UInt64 = { node, state in
                (state & ~kill[node.id]) | gen[node.id]
            }
            let initial: UInt64 = must ? 0xFFFF_0000_FFFF_0000 : 0
            let solved = graph.solveWithConvergence(initial: initial, join: join) { node, _, state in
                transfer(node, state)
            }
            #expect(solved.converged)
            #expect(solved.states == Self.chaotic(graph, initial: initial, join: join, transfer: transfer))
            if graph.nodes.contains(where: { node in node.successors.contains { $0.target <= node.id } }) {
                looped += 1
            }
        }
        #expect(looped > 150, "most random CFGs have a loop: \(looped)")
    }

    @Test func `a lattice too tall for the visit bound reports that it did not converge`() {
        // A counter that climbs by one per trip around a self-loop never stabilises: the bound must say so rather
        // than return a partial answer as if it were the fixpoint.
        let nodes = [
            ControlFlowGraph.Node(
                id: 0,
                kind: .entry,
                line: 1,
                syntax: nil,
                isDeferred: false,
                successors: [.init(kind: .next, target: 1)]
            ),
            ControlFlowGraph.Node(
                id: 1,
                kind: .statement,
                line: 2,
                syntax: nil,
                isDeferred: false,
                successors: [.init(kind: .next, target: 1), .init(kind: .next, target: 2)]
            ),
            ControlFlowGraph.Node(
                id: 2,
                kind: .exit(.fellOff),
                line: 3,
                syntax: nil,
                isDeferred: false,
                successors: []
            ),
        ]
        let graph = ControlFlowGraph(nodes: nodes)
        let solved = graph.solveWithConvergence(initial: 0, maxVisitsPerNode: 8, join: { max($0, $1) }) { node, _, s in
            node.id == 1 ? s + 1 : s
        }
        #expect(!solved.converged)
        let bounded = graph.solveWithConvergence(initial: 0, maxVisitsPerNode: 8, join: { max($0, $1) }) { _, _, s in
            min(s + 1, 3)
        }
        #expect(bounded.converged)
        #expect(bounded.states == [0, 3, 3])
    }
}
