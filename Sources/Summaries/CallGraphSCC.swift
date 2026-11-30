/// Strongly connected components of a call graph (Tarjan's algorithm), ordered bottom-up
/// (callees before callers) with deterministic tie-breaking by canonical `FunctionKey` order.
///
/// Used to schedule interprocedural summary refinement (`Summaries`) in topological SCC order
/// (Bourdoncle 1993): acyclic call chains converge in a single pass instead of one round per hop,
/// while cyclic SCCs iterate locally to their least fixpoint.
enum CallGraphSCC {
    /// Returns the strongly connected components of `nodes` with directed edges `callees[u]`,
    /// ordered so every callee SCC appears before any caller SCC. Within each SCC, members are
    /// sorted by `FunctionKey`.
    static func bottomUp(
        nodes: [FunctionKey],
        callees: [FunctionKey: Set<FunctionKey>]
    ) -> [[FunctionKey]] {
        let sortedNodes = nodes.sorted()
        let nodeSet = Set(sortedNodes)
        var index = 0
        var indices: [FunctionKey: Int] = [:]
        var lowlink: [FunctionKey: Int] = [:]
        var onStack: Set<FunctionKey> = []
        var stack: [FunctionKey] = []
        var components: [[FunctionKey]] = []

        // Iterative Tarjan so deep call chains never overflow the stack.
        enum Frame {
            case enter(FunctionKey)
            case step(FunctionKey, [FunctionKey], Int)
            case afterChild(FunctionKey, FunctionKey)
        }

        for start in sortedNodes where indices[start] == nil {
            var frames: [Frame] = [.enter(start)]
            while let frame = frames.popLast() {
                switch frame {
                case .enter(let v):
                    guard indices[v] == nil else { continue }
                    indices[v] = index
                    lowlink[v] = index
                    index += 1
                    stack.append(v)
                    onStack.insert(v)
                    let neighbors = (callees[v] ?? []).filter { nodeSet.contains($0) }.sorted()
                    frames.append(.step(v, neighbors, 0))

                case .step(let v, let neighbors, let i):
                    if i < neighbors.count {
                        let w = neighbors[i]
                        frames.append(.step(v, neighbors, i + 1))
                        if indices[w] == nil {
                            frames.append(.afterChild(v, w))
                            frames.append(.enter(w))
                        } else if onStack.contains(w) {
                            lowlink[v] = min(lowlink[v]!, indices[w]!)
                        }
                    } else if lowlink[v] == indices[v] {
                        var component: [FunctionKey] = []
                        while let w = stack.popLast() {
                            onStack.remove(w)
                            component.append(w)
                            if w == v { break }
                        }
                        components.append(component.sorted())
                    }

                case .afterChild(let v, let w):
                    lowlink[v] = min(lowlink[v]!, lowlink[w]!)
                }
            }
        }
        // Tarjan emits SCCs in reverse topological order: for edge u -> w (u calls w),
        // w's SCC is emitted before u's SCC — i.e. callees before callers.
        return components
    }

    /// Groups SCCs into parallel-safe topological levels: level 0 has SCCs with no callees in
    /// other SCCs; level `k` has SCCs whose cross-SCC callees all lie in levels `< k`.
    static func levels(
        components: [[FunctionKey]],
        callees: [FunctionKey: Set<FunctionKey>]
    ) -> [[[FunctionKey]]] {
        guard !components.isEmpty else { return [] }
        var compOf: [FunctionKey: Int] = [:]
        for (i, comp) in components.enumerated() {
            for node in comp { compOf[node] = i }
        }
        var levelOf = [Int](repeating: 0, count: components.count)
        var maxLevel = 0
        for (i, comp) in components.enumerated() {
            var lv = 0
            for u in comp {
                for w in callees[u] ?? [] {
                    if let j = compOf[w], j != i {
                        lv = max(lv, levelOf[j] + 1)
                    }
                }
            }
            levelOf[i] = lv
            maxLevel = max(maxLevel, lv)
        }
        var buckets = Array(repeating: [[FunctionKey]](), count: maxLevel + 1)
        for (i, comp) in components.enumerated() {
            buckets[levelOf[i]].append(comp)
        }
        return buckets
    }
}
