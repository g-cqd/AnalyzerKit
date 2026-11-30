internal import AemiKernel

/// Strongly connected components of a call graph (`AemiKernel.StronglyConnectedComponents`), ordered bottom-up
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
        guard !sortedNodes.isEmpty else { return [] }
        let indexOf = Dictionary(uniqueKeysWithValues: sortedNodes.enumerated().map { ($1, $0) })
        var adjacency = [[Int]](repeating: [], count: sortedNodes.count)
        for (i, node) in sortedNodes.enumerated() {
            if let targets = callees[node] {
                adjacency[i] = targets.compactMap { indexOf[$0] }.sorted()
            }
        }
        // Tarjan emits SCCs in reverse topological order: for edge u -> w (u calls w),
        // w's SCC is emitted before u's SCC — i.e. callees before callers.
        return StronglyConnectedComponents.find(nodeCount: sortedNodes.count, adjacency: adjacency)
            .map { component in component.sorted().map { sortedNodes[$0] } }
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
