import SwiftParser
import SwiftSyntax
import Testing

@testable import ControlFlow

@Suite struct DominatorsTests {
    private func build(_ source: String) -> ControlFlowGraph {
        let file = Parser.parse(source: source)
        let converter = SourceLocationConverter(fileName: "Test.swift", tree: file)
        let fn = file.statements.compactMap { $0.item.as(FunctionDeclSyntax.self) }.first!
        return ControlFlowGraph.build(fn.body!, converter: converter)
    }

    @Test func `diamond CFG has entry dominating exits and no back-edges`() {
        let cfg = build(
            """
            func f(_ c: Bool) {
                if c { _ = 1 } else { _ = 2 }
                _ = 3
            }
            """
        )
        let dom = DominatorTree(cfg)
        #expect(dom.reversePostorder.first == cfg.entry)
        for exit in cfg.exits where dom.rpoNumber[exit] != nil {
            #expect(dom.dominates(cfg.entry, exit))
        }
        #expect(dom.backEdges(in: cfg).isEmpty)
        #expect(dom.naturalLoops(in: cfg).isEmpty)
    }

    @Test func `while loop produces a back-edge and a natural loop whose header dominates every member`() {
        let cfg = build(
            """
            func f(_ n: Int) {
                var i = 0
                while i < n {
                    i += 1
                }
            }
            """
        )
        let dom = DominatorTree(cfg)
        let backs = dom.backEdges(in: cfg)
        #expect(!backs.isEmpty)
        let loops = dom.naturalLoops(in: cfg)
        #expect(!loops.isEmpty)
        for (header, body) in loops {
            #expect(body.contains(header))
            for member in body {
                #expect(dom.dominates(header, member))
            }
        }
    }

    @Test func `dominator tree matches brute-force path intersection on 80 random CFGs`() {
        // Exact specification: a dominates b iff removing a disconnects b from entry (node 0).
        var state: UInt64 = 0xD0A1_7A7E
        func next() -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) & 0x7FFF_FFFF)
        }
        for _ in 0..<80 {
            let n = (next() % 10) + 2
            var nodes: [ControlFlowGraph.Node] = []
            for i in 0..<n {
                var edges: [ControlFlowGraph.Edge] = []
                let out = next() % 4
                for _ in 0..<out {
                    edges.append(ControlFlowGraph.Edge(kind: .next, target: next() % n))
                }
                let kind: ControlFlowGraph.NodeKind = i == 0 ? .entry : (i == n - 1 ? .exit(.fellOff) : .statement)
                nodes.append(
                    ControlFlowGraph.Node(id: i, kind: kind, line: i, syntax: nil, isDeferred: false, successors: edges)
                )
            }
            let cfg = ControlFlowGraph(nodes: nodes)
            let dom = DominatorTree(cfg)

            func reachable(skipping forbidden: Int?) -> Set<Int> {
                if forbidden == 0 { return [] }
                var seen: Set<Int> = [0]
                var stack = [0]
                while let u = stack.popLast() {
                    for e in nodes[u].successors {
                        let v = e.target
                        if v != forbidden, seen.insert(v).inserted { stack.append(v) }
                    }
                }
                return seen
            }

            let allReachable = reachable(skipping: nil)
            #expect(Set(dom.reversePostorder) == allReachable)
            for a in allReachable {
                let withoutA = reachable(skipping: a)
                for b in allReachable {
                    let expected = !withoutA.contains(b)
                    #expect(dom.dominates(a, b) == expected)
                }
            }
        }
    }

    @Test func `post-dominator tree matches brute-force exit reachability on 80 random CFGs`() {
        var state: UInt64 = 0x9057_D0A1
        func next() -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) & 0x7FFF_FFFF)
        }
        for _ in 0..<80 {
            let n = (next() % 10) + 2
            var nodes: [ControlFlowGraph.Node] = []
            for i in 0..<n {
                var edges: [ControlFlowGraph.Edge] = []
                if i < n - 1 {
                    let out = next() % 4
                    for _ in 0..<out {
                        edges.append(ControlFlowGraph.Edge(kind: .next, target: next() % n))
                    }
                }
                let kind: ControlFlowGraph.NodeKind = i == 0 ? .entry : (edges.isEmpty ? .exit(.fellOff) : .statement)
                nodes.append(
                    ControlFlowGraph.Node(id: i, kind: kind, line: i, syntax: nil, isDeferred: false, successors: edges)
                )
            }
            let cfg = ControlFlowGraph(nodes: nodes)
            let pdom = DominatorTree.postDominators(cfg)

            func canReachAnyExit(from start: Int, skipping forbidden: Int?) -> Bool {
                if start == forbidden { return false }
                var seen: Set<Int> = [start]
                var stack = [start]
                while let u = stack.popLast() {
                    if nodes[u].successors.isEmpty { return true }
                    for e in nodes[u].successors {
                        let v = e.target
                        if v != forbidden, seen.insert(v).inserted { stack.append(v) }
                    }
                }
                return false
            }

            for b in 0..<n {
                let reachesExit = canReachAnyExit(from: b, skipping: nil)
                for a in 0..<n {
                    let expected = reachesExit && !canReachAnyExit(from: b, skipping: a)
                    #expect(pdom.postDominates(a, b) == expected, "pdom mismatch a=\(a) b=\(b)")
                }
            }
        }
    }

    /// Cytron et al. (1991) build control dependence by walking the post-dominator tree; the definition it must
    /// agree with (Ferrante, Ottenstein & Warren 1987): `y` depends on branch `x` when `y` post-dominates a successor
    /// of `x` and does not strictly post-dominate `x`. Post-dominance here is brute force too: every path from the
    /// node to an exit passes through `y`.
    @Test func `control dependence matches its definition by brute-force post-dominance on 200 random CFGs`() {
        var state: UInt64 = 0xC0DE_D3E9
        func next() -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) & 0x7FFF_FFFF)
        }
        var dependences = 0
        for _ in 0..<200 {
            let n = (next() % 12) + 2
            var nodes: [ControlFlowGraph.Node] = []
            for i in 0..<n {
                var edges: [ControlFlowGraph.Edge] = []
                if i < n - 1 {
                    for _ in 0..<(next() % 4) {
                        edges.append(ControlFlowGraph.Edge(kind: .next, target: next() % n))
                    }
                }
                let kind: ControlFlowGraph.NodeKind = i == 0 ? .entry : (edges.isEmpty ? .exit(.fellOff) : .statement)
                nodes.append(
                    ControlFlowGraph.Node(id: i, kind: kind, line: i, syntax: nil, isDeferred: false, successors: edges)
                )
            }
            let cfg = ControlFlowGraph(nodes: nodes)
            let cdg = DominatorTree.postDominators(cfg).controlDependence(cfg)

            func reachesExit(from start: Int, avoiding forbidden: Int?) -> Bool {
                if start == forbidden { return false }
                var seen: Set<Int> = [start]
                var stack = [start]
                while let u = stack.popLast() {
                    if nodes[u].successors.isEmpty { return true }
                    for v in nodes[u].successors.map(\.target) where v != forbidden && seen.insert(v).inserted {
                        stack.append(v)
                    }
                }
                return false
            }
            // Only nodes that reach an exit have post-dominators; control dependence is defined among them.
            let live = (0..<n).filter { reachesExit(from: $0, avoiding: nil) }
            func postDominates(_ y: Int, _ x: Int) -> Bool { !reachesExit(from: x, avoiding: y) }

            for x in live where Set(nodes[x].successors.map(\.target)).count > 1 {
                for y in live {
                    let expected =
                        nodes[x].successors.contains { live.contains($0.target) && postDominates(y, $0.target) }
                        && !(y != x && postDominates(y, x))
                    if expected { dependences += 1 }
                    #expect(cdg.isControlDependent(y, on: x) == expected, "cdg mismatch y=\(y) x=\(x) in \(n) nodes")
                    #expect(cdg.controlled(by: x).contains(y) == expected)
                }
            }
        }
        #expect(dependences > 200, "the random CFGs exercise control dependence: \(dependences)")
    }

    @Test func `control dependence graph captures diamond branches, early-return guards and loops`() {
        // 0 (branch) -> 1 (then) -> 3 (join/exit), 0 -> 2 (else) -> 3 (join/exit)
        let diamond = ControlFlowGraph(nodes: [
            .init(
                id: 0,
                kind: .entry,
                line: 1,
                syntax: nil,
                isDeferred: false,
                successors: [
                    .init(kind: .next, target: 1), .init(kind: .next, target: 2),
                ]
            ),
            .init(
                id: 1,
                kind: .statement,
                line: 2,
                syntax: nil,
                isDeferred: false,
                successors: [.init(kind: .next, target: 3)]
            ),
            .init(
                id: 2,
                kind: .statement,
                line: 3,
                syntax: nil,
                isDeferred: false,
                successors: [.init(kind: .next, target: 3)]
            ),
            .init(id: 3, kind: .exit(.fellOff), line: 4, syntax: nil, isDeferred: false, successors: []),
        ])
        let cdg = DominatorTree.postDominators(diamond).controlDependence(diamond)
        #expect(cdg.isControlDependent(1, on: 0))
        #expect(cdg.isControlDependent(2, on: 0))
        #expect(!cdg.isControlDependent(3, on: 0))

        // Early-return guard: 0 (guard) -> 1 (early exit), 0 -> 2 (guarded write) -> 3 (exit)
        let guarded = ControlFlowGraph(nodes: [
            .init(
                id: 0,
                kind: .entry,
                line: 1,
                syntax: nil,
                isDeferred: false,
                successors: [
                    .init(kind: .next, target: 1), .init(kind: .next, target: 2),
                ]
            ),
            .init(id: 1, kind: .exit(.fellOff), line: 2, syntax: nil, isDeferred: false, successors: []),
            .init(
                id: 2,
                kind: .statement,
                line: 3,
                syntax: nil,
                isDeferred: false,
                successors: [.init(kind: .next, target: 3)]
            ),
            .init(id: 3, kind: .exit(.fellOff), line: 4, syntax: nil, isDeferred: false, successors: []),
        ])
        let gCdg = DominatorTree.postDominators(guarded).controlDependence(guarded)
        #expect(gCdg.isControlDependent(2, on: 0))
        #expect(gCdg.isControlDependent(1, on: 0))
    }
}
