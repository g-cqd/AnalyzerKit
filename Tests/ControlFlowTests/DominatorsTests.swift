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
}
