/// Scalable reachability index over a directed graph: condenses strongly connected components via iterative Tarjan
/// SCC, assigns `k` deterministic randomized topological post-order intervals (GRAIL), and answers `canReach(from:to:)`
/// in O(1) for almost all non-reachable pairs and O(V + E) worst case on the condensed DAG with interval pruning.
///
/// Reference: H. Yildirim, V. Chaoji, M. J. Zaki, *GRAIL: Scalable Reachability Index for Large Graphs*, VLDB 2010.
///
/// Deterministic: SCC condensation sorts nodes and edges canonically, and the `k` label traversals use fixed seeded
/// permutations (SplitMix64) so identical graphs always produce identical indexes and answers.
public struct ReachabilityIndex: Sendable {
    /// Number of nodes in the original graph (`0..<nodeCount`).
    public let nodeCount: Int
    /// Number of strongly connected components in the condensed DAG.
    public let componentCount: Int
    /// Maps each original node id to its condensed SCC id.
    private let componentOf: [Int]
    /// Sorted outgoing edges of each condensed SCC.
    private let dag: [[Int]]
    /// GRAIL interval pairs `(minPost, post)` flattened as `labels[component * dimensions + d]`.
    private let minPost: [Int]
    private let post: [Int]
    private let dimensions: Int

    /// Builds a reachability index over `nodeCount` nodes with outgoing edges `adjacency`.
    /// - Parameters:
    ///   - nodeCount: Number of vertices `0..<nodeCount`.
    ///   - adjacency: `adjacency[u]` lists the outgoing neighbors of `u`.
    ///   - dimensions: Number of GRAIL interval label dimensions (default `3`; clamped to `1...8`).
    public init(nodeCount: Int, adjacency: [[Int]], dimensions: Int = 3) {
        self.nodeCount = max(0, nodeCount)
        let dims = max(1, min(dimensions, 8))
        self.dimensions = dims
        guard self.nodeCount > 0 else {
            self.componentCount = 0
            self.componentOf = []
            self.dag = []
            self.minPost = []
            self.post = []
            return
        }

        // 1. Canonical sorted adjacency per node.
        var sortedAdj = [[Int]](repeating: [], count: self.nodeCount)
        for u in 0..<self.nodeCount where u < adjacency.count {
            var seen: Set<Int> = []
            var list: [Int] = []
            for v in adjacency[u] where v >= 0 && v < self.nodeCount && seen.insert(v).inserted {
                list.append(v)
            }
            list.sort()
            sortedAdj[u] = list
        }

        // 2. Iterative Tarjan SCC.
        var disc = [Int](repeating: -1, count: self.nodeCount)
        var low = [Int](repeating: 0, count: self.nodeCount)
        var onStack = [Bool](repeating: false, count: self.nodeCount)
        var tarjanStack: [Int] = []
        var time = 0
        var sccOf = [Int](repeating: -1, count: self.nodeCount)
        var sccCount = 0

        for start in 0..<self.nodeCount where disc[start] == -1 {
            var dfs: [(node: Int, edgeIdx: Int)] = [(start, 0)]
            disc[start] = time
            low[start] = time
            time += 1
            tarjanStack.append(start)
            onStack[start] = true

            while !dfs.isEmpty {
                let top = dfs.count - 1
                let u = dfs[top].node
                let ei = dfs[top].edgeIdx
                if ei < sortedAdj[u].count {
                    dfs[top].edgeIdx = ei + 1
                    let v = sortedAdj[u][ei]
                    if disc[v] == -1 {
                        disc[v] = time
                        low[v] = time
                        time += 1
                        tarjanStack.append(v)
                        onStack[v] = true
                        dfs.append((v, 0))
                    } else if onStack[v], disc[v] < low[u] {
                        low[u] = disc[v]
                    }
                } else {
                    dfs.removeLast()
                    if let parentIdx = dfs.indices.last {
                        let p = dfs[parentIdx].node
                        if low[u] < low[p] { low[p] = low[u] }
                    }
                    if low[u] == disc[u] {
                        let id = sccCount
                        sccCount += 1
                        while let w = tarjanStack.popLast() {
                            onStack[w] = false
                            sccOf[w] = id
                            if w == u { break }
                        }
                    }
                }
            }
        }

        // 3. Build condensed DAG with sorted deduplicated edges.
        var dagSets = [Set<Int>](repeating: [], count: sccCount)
        for u in 0..<self.nodeCount {
            let cu = sccOf[u]
            for v in sortedAdj[u] {
                let cv = sccOf[v]
                if cu != cv { dagSets[cu].insert(cv) }
            }
        }
        let condensed = dagSets.map { $0.sorted() }

        // 4. Compute `dims` GRAIL post-order interval labelings using deterministic permutations.
        var indegree = [Int](repeating: 0, count: sccCount)
        for u in 0..<sccCount {
            for v in condensed[u] { indegree[v] += 1 }
        }
        let roots = (0..<sccCount).filter { indegree[$0] == 0 }

        var allMin = [Int](repeating: Int.max, count: sccCount * dims)
        var allPost = [Int](repeating: 0, count: sccCount * dims)

        for d in 0..<dims {
            var order = roots
            if d > 0 { Self.deterministicShuffle(&order, seed: UInt64(d) &* 0x9E37_79B9_7F4A_7C15) }
            var visited = [Bool](repeating: false, count: sccCount)
            var rank = 1

            func orderedNeighbors(_ node: Int) -> [Int] {
                var list = condensed[node]
                if d > 0, list.count > 1 {
                    Self.deterministicShuffle(&list, seed: UInt64(d) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(node))
                }
                return list
            }
            for root in order where !visited[root] {
                visited[root] = true
                var dfs: [(node: Int, neighbors: [Int], idx: Int)] = [(root, orderedNeighbors(root), 0)]

                while !dfs.isEmpty {
                    let top = dfs.count - 1
                    let u = dfs[top].node
                    let ei = dfs[top].idx
                    if ei < dfs[top].neighbors.count {
                        dfs[top].idx = ei + 1
                        let v = dfs[top].neighbors[ei]
                        if !visited[v] {
                            visited[v] = true
                            dfs.append((v, orderedNeighbors(v), 0))
                        }
                    } else {
                        dfs.removeLast()
                        var minVal = rank
                        for v in condensed[u] {
                            let childMin = allMin[v * dims + d]
                            if childMin < minVal { minVal = childMin }
                        }
                        allMin[u * dims + d] = minVal
                        allPost[u * dims + d] = rank
                        rank += 1
                    }
                }
            }
        }

        self.componentCount = sccCount
        self.componentOf = sccOf
        self.dag = condensed
        self.minPost = allMin
        self.post = allPost
    }

    /// Whether there is a directed path from `source` to `target` (including `source == target`).
    public func canReach(from source: Int, to target: Int) -> Bool {
        guard source >= 0, source < nodeCount, target >= 0, target < nodeCount else { return false }
        let cs = componentOf[source]
        let ct = componentOf[target]
        if cs == ct { return true }
        guard containsInterval(cs, ct) else { return false }

        // Pruned DFS on the condensed DAG: only enter neighbors whose interval contains `ct`.
        var visited: Set<Int> = [cs]
        var stack: [Int] = [cs]
        while let u = stack.popLast() {
            for v in dag[u] {
                if v == ct { return true }
                if !visited.contains(v), containsInterval(v, ct) {
                    visited.insert(v)
                    stack.append(v)
                }
            }
        }
        return false
    }

    /// True if every GRAIL dimension's interval for `u` contains `v`'s interval.
    /// A false result is an exact proof that `v` is NOT reachable from `u`.
    private func containsInterval(_ u: Int, _ v: Int) -> Bool {
        let baseU = u * dimensions
        let baseV = v * dimensions
        for d in 0..<dimensions {
            if minPost[baseV + d] < minPost[baseU + d] || post[baseV + d] > post[baseU + d] {
                return false
            }
        }
        return true
    }

    /// Deterministic Fisher–Yates shuffle using SplitMix64.
    private static func deterministicShuffle(_ array: inout [Int], seed: UInt64) {
        var state = seed
        func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        if array.count <= 1 { return }
        for i in stride(from: array.count - 1, through: 1, by: -1) {
            let j = Int(next() % UInt64(i + 1))
            if i != j { array.swapAt(i, j) }
        }
    }
}
