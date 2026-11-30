/// Immediate dominators, back-edges, and natural loops of a ``ControlFlowGraph``,
/// computed by the Cooper–Harvey–Kennedy iterative algorithm over reverse postorder (RPO).
///
/// Deterministic: successors are visited in their stored order, RPO numbering is fixed, and all
/// returned maps and loop sets are derived solely from node ids.
///
/// Reference: K. Cooper, T. Harvey, K. Kennedy, *A Simple, Fast Dominance Algorithm*, 2001.
public struct DominatorTree: Sendable, Equatable {
    /// Node ids reachable from `graph.entry`, in reverse postorder (`entry` is index 0).
    public let reversePostorder: [Int]
    /// Position of each reachable node in `reversePostorder` (`rpoNumber[entry] == 0`).
    public let rpoNumber: [Int: Int]
    /// Immediate dominator of each reachable node (`immediateDominator[entry] == entry`).
    public let immediateDominator: [Int: Int]

    /// Computes the dominator tree rooted at `graph.entry`.
    public init(_ graph: ControlFlowGraph) {
        let count = graph.nodes.count
        guard count > 0 else {
            self.reversePostorder = []
            self.rpoNumber = [:]
            self.immediateDominator = [:]
            return
        }

        // Iterative postorder DFS from entry to avoid stack overflow on deeply nested CFGs.
        var visited = [Bool](repeating: false, count: count)
        var postorder: [Int] = []
        postorder.reserveCapacity(count)
        var stack: [(node: Int, nextEdge: Int)] = [(graph.entry, 0)]
        visited[graph.entry] = true

        while !stack.isEmpty {
            let topIndex = stack.count - 1
            let node = stack[topIndex].node
            let edges = graph.nodes[node].successors
            if stack[topIndex].nextEdge < edges.count {
                let target = edges[stack[topIndex].nextEdge].target
                stack[topIndex].nextEdge += 1
                if !visited[target] {
                    visited[target] = true
                    stack.append((target, 0))
                }
            } else {
                stack.removeLast()
                postorder.append(node)
            }
        }

        let rpo = Array(postorder.reversed())
        var rpoIndex = [Int](repeating: -1, count: count)
        for (i, node) in rpo.enumerated() {
            rpoIndex[node] = i
        }

        // Predecessors restricted to reachable nodes, indexed by RPO number.
        let reachableCount = rpo.count
        var preds = [[Int]](repeating: [], count: reachableCount)
        for (uRPO, node) in rpo.enumerated() {
            for edge in graph.nodes[node].successors {
                let vRPO = rpoIndex[edge.target]
                if vRPO >= 0 {
                    preds[vRPO].append(uRPO)
                }
            }
        }

        // CHK iterative fixpoint: doms[i] is the RPO index of the immediate dominator of rpo[i]; -1 means undefined.
        var doms = [Int](repeating: -1, count: reachableCount)
        doms[0] = 0

        func intersect(_ b1: Int, _ b2: Int) -> Int {
            var f1 = b1
            var f2 = b2
            while f1 != f2 {
                while f1 > f2 { f1 = doms[f1] }
                while f2 > f1 { f2 = doms[f2] }
            }
            return f1
        }

        var changed = true
        while changed {
            changed = false
            for b in 1..<reachableCount {
                var newIdom = -1
                for p in preds[b] where doms[p] != -1 {
                    if newIdom == -1 {
                        newIdom = p
                    } else {
                        newIdom = intersect(p, newIdom)
                    }
                }
                if newIdom != -1, doms[b] != newIdom {
                    doms[b] = newIdom
                    changed = true
                }
            }
        }

        var numberMap: [Int: Int] = [:]
        numberMap.reserveCapacity(reachableCount)
        var idomMap: [Int: Int] = [:]
        idomMap.reserveCapacity(reachableCount)
        for (i, node) in rpo.enumerated() {
            numberMap[node] = i
            if doms[i] >= 0 {
                idomMap[node] = rpo[doms[i]]
            }
        }

        self.reversePostorder = rpo
        self.rpoNumber = numberMap
        self.immediateDominator = idomMap
    }

    /// True when `a` dominates `b` (every path from entry to `b` passes through `a`). False if either is unreachable.
    public func dominates(_ a: Int, _ b: Int) -> Bool {
        guard rpoNumber[a] != nil, rpoNumber[b] != nil else { return false }
        var current = b
        while true {
            if current == a { return true }
            guard let parent = immediateDominator[current], parent != current else { return false }
            current = parent
        }
    }

    /// Every back-edge `(tail, header)` in `graph` where `header` dominates `tail`, sorted canonically.
    public func backEdges(in graph: ControlFlowGraph) -> [(tail: Int, header: Int)] {
        var result: [(tail: Int, header: Int)] = []
        for tail in reversePostorder {
            for edge in graph.nodes[tail].successors {
                if dominates(edge.target, tail) {
                    result.append((tail: tail, header: edge.target))
                }
            }
        }
        return result.sorted { ($0.header, $0.tail) < ($1.header, $1.tail) }
    }

    /// Natural loop bodies keyed by loop header: all nodes that can reach a back-edge tail without passing through
    /// the header.
    public func naturalLoops(in graph: ControlFlowGraph) -> [Int: Set<Int>] {
        let edges = backEdges(in: graph)
        guard !edges.isEmpty else { return [:] }
        var preds: [Int: [Int]] = [:]
        for node in reversePostorder {
            for edge in graph.nodes[node].successors {
                preds[edge.target, default: []].append(node)
            }
        }
        var loops: [Int: Set<Int>] = [:]
        for (tail, header) in edges {
            var body = loops[header] ?? [header]
            if body.insert(tail).inserted {
                var worklist = [tail]
                while let node = worklist.popLast() {
                    for pred in preds[node] ?? [] where body.insert(pred).inserted {
                        worklist.append(pred)
                    }
                }
            }
            loops[header] = body
        }
        return loops
    }
}
