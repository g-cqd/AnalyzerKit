internal import AemiKernel

/// Scalable reachability index over a directed graph fusing:
/// 1. Tarjan SCC condensation (`AemiKernel.StronglyConnectedComponents`),
/// 2. Topological rank pruning (`topoRank[u] > topoRank[v]` → `false` in 1 cycle),
/// 3. **BFL — 128-bit Bloom Filter Labeling** (Su, Zhu, Wei, Yu, *Reachability Querying: Can It Be Even Faster?*,
///    ACM TODS 2017 / TOPO-BFL 2022): `(outBloomLo, outBloomHi)` propagated bottom-up over the condensed DAG so
///    `(outBloom[u] & selfBit[v]) == 0` prunes >95% of non-reachable pairs in 2 bitwise instructions,
/// 4. **GRAIL** randomized post-order intervals (Yildirim, Chaoji, Zaki, VLDB 2010) for complementary structural pruning.
///
/// Callers can select ``PruningStrategy/fusedBFL`` (default — strictly dominates either filter alone),
/// ``PruningStrategy/bfl`` (zero GRAIL overhead), or ``PruningStrategy/grail`` (benchmark oracle).
///
/// Deterministic: SCC condensation sorts nodes and edges canonically and hash/shuffle seeds are fixed.
public struct ReachabilityIndex: Sendable {
    /// Configurable pruning filter applied before the pruned condensed-DAG DFS fallback.
    public enum PruningStrategy: Sendable, Equatable {
        /// Fuses topological rank + 128-bit BFL Bloom filter + GRAIL intervals (default).
        case fusedBFL
        /// Topological rank + 128-bit BFL Bloom filter only (minimal index memory & build time).
        case bfl
        /// Classical GRAIL post-order intervals only.
        case grail
    }

    /// Number of nodes in the original graph (`0..<nodeCount`).
    public let nodeCount: Int
    /// Number of strongly connected components in the condensed DAG.
    public let componentCount: Int
    /// Active pruning strategy.
    public let strategy: PruningStrategy
    /// Maps each original node id to its condensed SCC id.
    private let componentOf: [Int]
    /// Sorted outgoing edges of each condensed SCC.
    private let dag: [[Int]]
    /// Topological level/order (`u -> v` implies `topoRank[u] < topoRank[v]`).
    private let topoRank: [Int32]
    /// 128-bit BFL outgoing Bloom filter per SCC (`outBloom[u]` contains every bit of every SCC reachable from `u`).
    private let outBloomLo: [UInt64]
    private let outBloomHi: [UInt64]
    /// Each SCC's deterministic 1-bit signature `(selfLo[c], selfHi[c])` in the 128-bit Bloom space.
    private let selfBitLo: [UInt64]
    private let selfBitHi: [UInt64]
    /// GRAIL interval pairs `(minPost, post)` flattened as `labels[component * dimensions + d]`.
    private let minPost: [Int]
    private let post: [Int]
    private let dimensions: Int

    /// Builds a reachability index over `nodeCount` nodes with outgoing edges `adjacency`.
    /// - Parameters:
    ///   - nodeCount: Number of vertices `0..<nodeCount`.
    ///   - adjacency: `adjacency[u]` lists the outgoing neighbors of `u`.
    ///   - dimensions: Number of GRAIL interval label dimensions (default `3`; clamped to `1...8`).
    ///   - strategy: Pruning filter strategy (default `.fusedBFL`).
    public init(
        nodeCount: Int,
        adjacency: [[Int]],
        dimensions: Int = 3,
        strategy: PruningStrategy = .fusedBFL
    ) {
        self.nodeCount = max(0, nodeCount)
        let dims = max(1, min(dimensions, 8))
        self.dimensions = dims
        self.strategy = strategy
        guard self.nodeCount > 0 else {
            self.componentCount = 0
            self.componentOf = []
            self.dag = []
            self.topoRank = []
            self.outBloomLo = []
            self.outBloomHi = []
            self.selfBitLo = []
            self.selfBitHi = []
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

        // 2. Iterative Tarjan SCC via AemiKernel.
        // Note: Tarjan emits SCCs in REVERSE topological order: for edge u -> v, sccOf[v] < sccOf[u]!
        let components = StronglyConnectedComponents.find(nodeCount: self.nodeCount, adjacency: sortedAdj)
        let sccCount = components.count
        var sccOf = [Int](repeating: 0, count: self.nodeCount)
        for (id, members) in components.enumerated() {
            for member in members { sccOf[member] = id }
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

        // 4. Topological order + 128-bit BFL Bloom filters (O(V + E), 32 bytes/SCC).
        // Compute longest-path topological rank (u -> v implies rank[u] < rank[v]) and bottom-up Bloom propagation.
        var indegree = [Int](repeating: 0, count: sccCount)
        for u in 0..<sccCount {
            for v in condensed[u] { indegree[v] += 1 }
        }
        var topoOrder: [Int] = []
        topoOrder.reserveCapacity(sccCount)
        var queue = (0..<sccCount).filter { indegree[$0] == 0 }
        var head = 0
        var inDegWork = indegree
        while head < queue.count {
            let u = queue[head]
            head += 1
            topoOrder.append(u)
            for v in condensed[u] {
                inDegWork[v] -= 1
                if inDegWork[v] == 0 { queue.append(v) }
            }
        }
        var rankBySCC = [Int32](repeating: 0, count: sccCount)
        for (i, c) in topoOrder.enumerated() { rankBySCC[c] = Int32(i) }

        var sLo = [UInt64](repeating: 0, count: sccCount)
        var sHi = [UInt64](repeating: 0, count: sccCount)
        var bLo = [UInt64](repeating: 0, count: sccCount)
        var bHi = [UInt64](repeating: 0, count: sccCount)

        if strategy != .grail {
            for c in 0..<sccCount {
                var rng = SplitMix64(seed: UInt64(c) &* 0x9E37_79B9_7F4A_7C15 ^ 0xBF10_2026_0000_0001)
                let h = rng.next()
                let bit = Int(h & 127)
                if bit < 64 {
                    sLo[c] = 1 &<< UInt64(bit)
                } else {
                    sHi[c] = 1 &<< UInt64(bit - 64)
                }
                bLo[c] = sLo[c]
                bHi[c] = sHi[c]
            }
            // Bottom-up propagation in reverse topological order: each parent absorbs all reachable descendants' bits.
            for c in topoOrder.reversed() {
                var lo = bLo[c]
                var hi = bHi[c]
                for v in condensed[c] {
                    lo |= bLo[v]
                    hi |= bHi[v]
                }
                bLo[c] = lo
                bHi[c] = hi
            }
        }

        // 5. Optional GRAIL interval labelings (built for `.fusedBFL` and `.grail`).
        var allMin: [Int] = []
        var allPost: [Int] = []
        if strategy != .bfl {
            let roots = (0..<sccCount).filter { indegree[$0] == 0 }
            allMin = [Int](repeating: Int.max, count: sccCount * dims)
            allPost = [Int](repeating: 0, count: sccCount * dims)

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
        }

        self.componentCount = sccCount
        self.componentOf = sccOf
        self.dag = condensed
        self.topoRank = rankBySCC
        self.outBloomLo = bLo
        self.outBloomHi = bHi
        self.selfBitLo = sLo
        self.selfBitHi = sHi
        self.minPost = allMin
        self.post = allPost
    }

    /// Whether there is a directed path from `source` to `target` (including `source == target`).
    public func canReach(from source: Int, to target: Int) -> Bool {
        guard source >= 0, source < nodeCount, target >= 0, target < nodeCount else { return false }
        let cs = componentOf[source]
        let ct = componentOf[target]
        if cs == ct { return true }
        guard mayReach(cs, ct) else { return false }

        // Pruned DFS on the condensed DAG: only enter neighbors that pass topo + BFL + GRAIL filters.
        var visited = [Bool](repeating: false, count: componentCount)
        visited[cs] = true
        var stack: [Int] = [cs]
        while let u = stack.popLast() {
            for v in dag[u] {
                if v == ct { return true }
                if !visited[v], mayReach(v, ct) {
                    visited[v] = true
                    stack.append(v)
                }
            }
        }
        return false
    }

    /// O(1) negative reachability filter combining topological rank, 128-bit BFL Bloom filter, and GRAIL intervals.
    @inline(__always)
    private func mayReach(_ u: Int, _ v: Int) -> Bool {
        if topoRank[u] >= topoRank[v] { return false }
        if strategy != .grail {
            if ((outBloomLo[u] & selfBitLo[v]) | (outBloomHi[u] & selfBitHi[v])) == 0 {
                return false
            }
        }
        if strategy != .bfl {
            let uBase = u * dimensions
            let vBase = v * dimensions
            for d in 0..<dimensions {
                if minPost[vBase + d] < minPost[uBase + d] || post[vBase + d] > post[uBase + d] {
                    return false
                }
            }
        }
        return true
    }

    private static func deterministicShuffle(_ array: inout [Int], seed: UInt64) {
        var rng = SplitMix64(seed: seed)
        var i = array.count - 1
        while i > 0 {
            let j = Int(rng.next() % UInt64(i + 1))
            if i != j { array.swapAt(i, j) }
            i -= 1
        }
    }
}
