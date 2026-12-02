/// Shared Cooper–Harvey–Kennedy iterative immediate-dominator solver over a precomputed RPO ordering.
private func computeCooperIdoms(rpo: [Int], predsByRPO: [[Int]], totalNodes: Int) -> [Int] {
    let reachable = rpo.count
    var doms = [Int](repeating: -1, count: reachable)
    guard reachable > 0 else { return [Int](repeating: -1, count: totalNodes) }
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
        for b in 1..<reachable {
            var newIdom = -1
            for p in predsByRPO[b] where doms[p] != -1 {
                newIdom = newIdom == -1 ? p : intersect(p, newIdom)
            }
            if newIdom != -1, doms[b] != newIdom {
                doms[b] = newIdom
                changed = true
            }
        }
    }

    var dense = [Int](repeating: -1, count: totalNodes)
    for (i, node) in rpo.enumerated() where doms[i] >= 0 {
        dense[node] = rpo[doms[i]]
    }
    return dense
}

/// Immediate dominators, back-edges, and natural loops of a ``ControlFlowGraph``,
/// computed by the Cooper–Harvey–Kennedy iterative algorithm over reverse postorder (RPO).
///
/// Deterministic: successors are visited in their stored order, RPO numbering is fixed, and all
/// returned maps and loop sets are derived solely from node ids. Backed by flat `[Int]` arrays
/// indexed by node id (zero hash-table lookups during dominance queries).
///
/// Reference: K. Cooper, T. Harvey, K. Kennedy, *A Simple, Fast Dominance Algorithm*, 2001.
public struct DominatorTree: Sendable, Equatable {
    /// Node ids reachable from `graph.entry`, in reverse postorder (`entry` is index 0).
    public let reversePostorder: [Int]
    /// Dense array indexed by node id: position in `reversePostorder`, or `-1` if unreachable.
    private let rpoByNode: [Int]
    /// Dense array indexed by node id: immediate dominator node id, or `-1` if unreachable.
    private let idomByNode: [Int]

    /// Position of each reachable node in `reversePostorder` (`rpoNumber[entry] == 0`).
    public var rpoNumber: [Int: Int] {
        var map: [Int: Int] = [:]
        map.reserveCapacity(reversePostorder.count)
        for (i, node) in reversePostorder.enumerated() { map[node] = i }
        return map
    }

    /// Immediate dominator of each reachable node (`immediateDominator[entry] == entry`).
    public var immediateDominator: [Int: Int] {
        var map: [Int: Int] = [:]
        map.reserveCapacity(reversePostorder.count)
        for node in reversePostorder where idomByNode[node] >= 0 {
            map[node] = idomByNode[node]
        }
        return map
    }

    /// Computes the dominator tree rooted at `graph.entry`.
    public init(_ graph: ControlFlowGraph) {
        let count = graph.nodes.count
        guard count > 0 else {
            self.reversePostorder = []
            self.rpoByNode = []
            self.idomByNode = []
            return
        }

        let rpo = graph.reversePostorder()
        var rpoIndex = [Int](repeating: -1, count: count)
        for (i, node) in rpo.enumerated() {
            rpoIndex[node] = i
        }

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

        self.reversePostorder = rpo
        self.rpoByNode = rpoIndex
        self.idomByNode = computeCooperIdoms(rpo: rpo, predsByRPO: preds, totalNodes: count)
    }

    /// Immediate dominator of `node`, or `nil` if `node` is unreachable or out of range.
    public func immediateDominator(of node: Int) -> Int? {
        guard node >= 0, node < idomByNode.count else { return nil }
        let d = idomByNode[node]
        return d >= 0 ? d : nil
    }

    /// True when `a` dominates `b` (every path from entry to `b` passes through `a`). False if either is unreachable.
    public func dominates(_ a: Int, _ b: Int) -> Bool {
        guard a >= 0, b >= 0, a < rpoByNode.count, b < rpoByNode.count,
            rpoByNode[a] >= 0, rpoByNode[b] >= 0
        else { return false }
        var current = b
        while true {
            if current == a { return true }
            let parent = idomByNode[current]
            if parent < 0 || parent == current { return false }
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
        var preds = [[Int]](repeating: [], count: graph.nodes.count)
        for node in reversePostorder {
            for edge in graph.nodes[node].successors {
                preds[edge.target].append(node)
            }
        }
        var loops: [Int: Set<Int>] = [:]
        for (tail, header) in edges {
            var body = loops[header] ?? [header]
            if body.insert(tail).inserted {
                var worklist = [tail]
                while let node = worklist.popLast() {
                    for pred in preds[node] where body.insert(pred).inserted {
                        worklist.append(pred)
                    }
                }
            }
            loops[header] = body
        }
        return loops
    }

    /// Computes the **post-dominator tree** of `graph` rooted at a virtual super-exit connected from all exit nodes
    /// (returned, fellOff, threw, fatal).
    ///
    /// Node `a` post-dominates `b` iff every path from `b` to any function exit must pass through `a`
    /// (for example, proving a resource release/cleanup `a` is guaranteed to execute after acquisition `b`).
    public static func postDominators(_ graph: ControlFlowGraph) -> PostDominatorTree {
        PostDominatorTree(graph)
    }
}

/// Immediate post-dominators of a ``ControlFlowGraph`` (Cooper–Harvey–Kennedy over the reversed CFG rooted at a
/// virtual super-exit). Node `a` post-dominates `b` iff every path from `b` to any exit passes through `a`.
public struct PostDominatorTree: Sendable, Equatable {
    private let virtualExit: Int
    private let ipdomByNode: [Int]

    public init(_ graph: ControlFlowGraph) {
        let count = graph.nodes.count
        let superExit = count
        self.virtualExit = superExit
        guard count > 0 else {
            self.ipdomByNode = []
            return
        }

        let total = count + 1
        // Build reversed adjacency: for every edge u -> v in graph, add v -> u; plus superExit -> each exit node.
        var revSucc = [[Int]](repeating: [], count: total)
        var revPred = [[Int]](repeating: [], count: total)
        for u in 0..<count {
            if graph.nodes[u].successors.isEmpty {
                revSucc[superExit].append(u)
                revPred[u].append(superExit)
            } else {
                for edge in graph.nodes[u].successors {
                    let v = edge.target
                    revSucc[v].append(u)
                    revPred[u].append(v)
                }
            }
        }

        // Compute RPO on the reversed CFG from `superExit`.
        var visited = [Bool](repeating: false, count: total)
        var postorder: [Int] = []
        postorder.reserveCapacity(total)
        var work: [(Int, Int)] = [(superExit, 0)]
        visited[superExit] = true
        while let last = work.last {
            if last.1 < revSucc[last.0].count {
                work[work.count - 1].1 += 1
                let next = revSucc[last.0][last.1]
                if !visited[next] {
                    visited[next] = true
                    work.append((next, 0))
                }
            } else {
                work.removeLast()
                postorder.append(last.0)
            }
        }
        let rpo = Array(postorder.reversed())
        var rpoIndex = [Int](repeating: -1, count: total)
        for (i, node) in rpo.enumerated() { rpoIndex[node] = i }

        var preds = [[Int]](repeating: [], count: rpo.count)
        for (i, node) in rpo.enumerated() {
            preds[i] = revPred[node].compactMap { p in rpoIndex[p] >= 0 ? rpoIndex[p] : nil }
        }
        self.ipdomByNode = computeCooperIdoms(rpo: rpo, predsByRPO: preds, totalNodes: total)
    }

    /// Immediate post-dominator of `node`, or `nil` if `node` exits directly or cannot reach any exit.
    public func immediatePostDominator(of node: Int) -> Int? {
        guard node >= 0, node < virtualExit else { return nil }
        let d = ipdomByNode[node]
        return (d >= 0 && d < virtualExit) ? d : nil
    }

    /// True when `a` post-dominates `b` (every path from `b` to any exit passes through `a`).
    public func postDominates(_ a: Int, _ b: Int) -> Bool {
        guard a >= 0, b >= 0, a < virtualExit, b < virtualExit, ipdomByNode[b] >= 0 else { return false }
        var current = b
        while true {
            if current == a { return true }
            let parent = ipdomByNode[current]
            if parent < 0 || parent == virtualExit || parent == current { return false }
            current = parent
        }
    }

    /// Computes the Control Dependence Graph (Cytron, Ferrante, Rosen, Wegman & Zadeck, ACM TOPLAS 1991).
    ///
    /// Node `y` is control-dependent on branch `x` iff there exists an edge `x -> s` in `graph` such that
    /// `y` post-dominates `s`, and `y` does not strictly post-dominate `x` (equivalently, `y` lies on the
    /// post-dominator chain from `s` up to, and excluding, `ipdom(x)`).
    public func controlDependence(_ graph: ControlFlowGraph) -> ControlDependenceGraph {
        ControlDependenceGraph(graph: graph, postDominators: self)
    }
}

/// Control Dependence Graph over a ``ControlFlowGraph`` (Cytron et al., ACM TOPLAS 1991).
///
/// Answers both `controllers(of:)` (which branch nodes decide whether `node` executes) and
/// `controlled(by:)` (which nodes are directly control-dependent on branch `branch`).
public struct ControlDependenceGraph: Sendable, Equatable {
    private let controllersByNode: [[Int]]
    private let controlledByBranch: [[Int]]

    public init(graph: ControlFlowGraph, postDominators: PostDominatorTree? = nil) {
        let count = graph.nodes.count
        let pdom = postDominators ?? PostDominatorTree(graph)
        var controllers = [Set<Int>](repeating: [], count: count)
        var controlled = [Set<Int>](repeating: [], count: count)

        for x in 0..<count {
            let succs = graph.nodes[x].successors
            guard succs.count > 1 else { continue }
            let stop = pdom.immediatePostDominator(of: x)
            for edge in succs {
                var runner: Int? = edge.target
                while let y = runner, y != stop {
                    controllers[y].insert(x)
                    controlled[x].insert(y)
                    runner = pdom.immediatePostDominator(of: y)
                }
            }
        }
        self.controllersByNode = controllers.map { $0.sorted() }
        self.controlledByBranch = controlled.map { $0.sorted() }
    }

    /// Sorted branch node ids that directly control execution of `node`.
    public func controllers(of node: Int) -> [Int] {
        guard node >= 0, node < controllersByNode.count else { return [] }
        return controllersByNode[node]
    }

    /// Sorted node ids directly control-dependent on branch `branch`.
    public func controlled(by branch: Int) -> [Int] {
        guard branch >= 0, branch < controlledByBranch.count else { return [] }
        return controlledByBranch[branch]
    }

    /// True iff `node` is directly control-dependent on `branch`.
    public func isControlDependent(_ node: Int, on branch: Int) -> Bool {
        controllers(of: node).contains(branch)
    }
}
