internal import AemiKernel

/// Scalable reachability index over a directed graph fusing:
/// 1. Tarjan SCC condensation (`AemiKernel.StronglyConnectedComponents`),
/// 2. **O'Reach 64-hub positive reachability bitmasks** (Hanauer, Schulz & Trummer, SEA 2020): top-64 highest-degree
///    SCCs propagate `hubReachOut[u]` / `hubReachIn[v]` in $O(V + E)$; if `(hubReachOut[u] & hubReachIn[v]) != 0`,
///    reachability is proved `true` in $O(1)$ without touching the DFS fallback!
/// 3. **TOPO-BFL**: longest-path topological level pruning (`topoLevel[u] >= topoLevel[v]` → `false` in 1 compare) plus
///    **bidirectional 128-bit Bloom Filter Labeling** (`outBloom[u]` and `inBloom[v]`, Su, Zhu, Wei & Yu, IEEE TKDE
///    2017),
/// 4. **GRAIL** randomized post-order intervals (Yildirim, Chaoji, Zaki, VLDB 2010) for complementary structural
///    pruning on deep/dense DAGs where Bloom filters saturate.
///
/// Callers can select ``PruningStrategy/fusedBFL`` (default — combines O'Reach 64-hub positive bitmasks + topo-level +
/// bidirectional 128-bit BFL + GRAIL), ``PruningStrategy/bfl`` (minimal index memory & build time), or
/// ``PruningStrategy/grail`` (classical GRAIL oracle).
///
/// Deterministic: SCC condensation sorts nodes and edges canonically and hash/shuffle seeds are fixed.
public struct ReachabilityIndex: Sendable {
    /// Configurable pruning filter applied before the pruned condensed-DAG DFS fallback.
    public enum PruningStrategy: Sendable, Equatable {
        /// Fuses O'Reach 64-hub positive bitmasks + topological level + bidirectional 128-bit BFL + GRAIL (default).
        case fusedBFL
        /// Topological level + bidirectional 128-bit BFL Bloom filter only (minimal memory & build time).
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
    /// Longest-path topological level (`u -> v` implies `topoLevel[u] < topoLevel[v]`, and a node at the same
    /// level can never reach another node at the same level!).
    private let topoLevel: [Int32]
    /// O'Reach 64-hub positive-cut masks: bit `k` set in `hubReachOut[u]` iff `u` reaches hub `k`,
    /// and in `hubReachIn[v]` iff hub `k` reaches `v`. Non-zero AND proves `u ->* v` in O(1)!
    private let hubReachOut: [UInt64]
    private let hubReachIn: [UInt64]
    /// 128-bit BFL outgoing Bloom filter per SCC (`outBloom[u]` covers every SCC reachable from `u`).
    private let outBloomLo: [UInt64]
    private let outBloomHi: [UInt64]
    /// 128-bit BFL incoming Bloom filter per SCC (`inBloom[v]` covers every SCC that can reach `v`).
    private let inBloomLo: [UInt64]
    private let inBloomHi: [UInt64]
    /// Each SCC's deterministic 1-bit signature in the 128-bit Bloom space.
    private let selfBitLo: [UInt64]
    private let selfBitHi: [UInt64]
    /// GRAIL interval pairs `(minPost, post)` flattened.
    private let minPost: [Int]
    private let post: [Int]
    private let dimensions: Int

    /// Clamps GRAIL interval label dimensions into `1 ... 8`.
    ///
    /// @fc:proof realizes smt2:clampedGrailDimensions
    /// @fc:spec ensures: result >= 1
    /// @fc:spec ensures: result <= 8
    static func clampedGrailDimensions(_ dimensions: Int) -> Int {
        if dimensions < 1 { return 1 }
        if dimensions > 8 { return 8 }
        return dimensions
    }

    /// O'Reach 64-hub positive-cut witness: non-zero intersection proves `u` reaches `v` through a shared hub.
    ///
    /// @fc:proof realizes smt2:oReachPositiveCut
    /// @fc:spec ensures: result == ((hubOut & hubIn) != 0)
    @inline(__always)
    static func oReachPositiveCut(hubOut: UInt64, hubIn: UInt64) -> Bool {
        (hubOut & hubIn) != 0
    }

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
        let dims = Self.clampedGrailDimensions(dimensions)
        self.dimensions = dims
        self.strategy = strategy
        guard self.nodeCount > 0 else {
            self.componentCount = 0
            self.componentOf = []
            self.dag = []
            self.topoLevel = []
            self.hubReachOut = []
            self.hubReachIn = []
            self.outBloomLo = []
            self.outBloomHi = []
            self.inBloomLo = []
            self.inBloomHi = []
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

        // 4. Longest-path topological level + bidirectional 128-bit BFL Bloom filters (O(V + E)).
        // Longest-path level is strictly stronger than arbitrary topo order: ANY two nodes with
        // topoLevel[u] >= topoLevel[v] (including entire incomparable antichains!) are pruned in 1 compare.
        var indegree = [Int](repeating: 0, count: sccCount)
        var revDag = [[Int]](repeating: [], count: sccCount)
        for u in 0..<sccCount {
            for v in condensed[u] {
                indegree[v] += 1
                revDag[v].append(u)
            }
        }
        var topoOrder: [Int] = []
        topoOrder.reserveCapacity(sccCount)
        var queue = (0..<sccCount).filter { indegree[$0] == 0 }
        var head = 0
        var inDegWork = indegree
        var levelBySCC = [Int32](repeating: 0, count: sccCount)
        while head < queue.count {
            let u = queue[head]
            head += 1
            topoOrder.append(u)
            let nextLevel = levelBySCC[u] + 1
            for v in condensed[u] {
                if nextLevel > levelBySCC[v] { levelBySCC[v] = nextLevel }
                inDegWork[v] -= 1
                if inDegWork[v] == 0 { queue.append(v) }
            }
        }

        var hubOut = [UInt64](repeating: 0, count: sccCount)
        var hubIn = [UInt64](repeating: 0, count: sccCount)
        var sLo = [UInt64](repeating: 0, count: sccCount)
        var sHi = [UInt64](repeating: 0, count: sccCount)
        var outLo = [UInt64](repeating: 0, count: sccCount)
        var outHi = [UInt64](repeating: 0, count: sccCount)
        var inLo = [UInt64](repeating: 0, count: sccCount)
        var inHi = [UInt64](repeating: 0, count: sccCount)

        if strategy != .grail {
            // O'Reach 64-hub positive-cut labeling: pick up to 64 highest-degree SCCs (deterministic tie-break).
            if strategy == .fusedBFL {
                let hubCount = min(64, sccCount)
                var ranked = Array(0..<sccCount)
                ranked.sort { a, b in
                    let da = indegree[a] + condensed[a].count
                    let db = indegree[b] + condensed[b].count
                    return da != db ? da > db : a < b
                }
                for bit in 0..<hubCount {
                    let h = ranked[bit]
                    let mask: UInt64 = 1 &<< UInt64(bit)
                    hubOut[h] = mask
                    hubIn[h] = mask
                }
            }

            for c in 0..<sccCount {
                var rng = SplitMix64(seed: UInt64(c) &* 0x9E37_79B9_7F4A_7C15 ^ 0xBF10_2026_0000_0001)
                let h = rng.next()
                let bit = Int(h & 127)
                if bit < 64 {
                    sLo[c] = 1 &<< UInt64(bit)
                } else {
                    sHi[c] = 1 &<< UInt64(bit - 64)
                }
                outLo[c] = sLo[c]
                outHi[c] = sHi[c]
                inLo[c] = sLo[c]
                inHi[c] = sHi[c]
            }
            func propagate(
                order: [Int],
                neighbors: [[Int]],
                lo: inout [UInt64],
                hi: inout [UInt64],
                hub: inout [UInt64]
            ) {
                for c in order {
                    var l = lo[c]
                    var h = hi[c]
                    var hb = hub[c]
                    for w in neighbors[c] {
                        l |= lo[w]
                        h |= hi[w]
                        hb |= hub[w]
                    }
                    lo[c] = l
                    hi[c] = h
                    hub[c] = hb
                }
            }
            propagate(order: Array(topoOrder.reversed()), neighbors: condensed, lo: &outLo, hi: &outHi, hub: &hubOut)
            propagate(order: topoOrder, neighbors: revDag, lo: &inLo, hi: &inHi, hub: &hubIn)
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
        self.topoLevel = levelBySCC
        self.hubReachOut = hubOut
        self.hubReachIn = hubIn
        self.outBloomLo = outLo
        self.outBloomHi = outHi
        self.inBloomLo = inLo
        self.inBloomHi = inHi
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

        // O(1) O'Reach 64-hub positive cut: if any hub h satisfies cs ->* h ->* ct, reachability is guaranteed!
        if strategy == .fusedBFL, (hubReachOut[cs] & hubReachIn[ct]) != 0 {
            return true
        }
        guard mayReach(cs, ct) else { return false }

        // Direct 1-hop fast path (zero allocation for immediate edges).
        for v in dag[cs] {
            if v == ct { return true }
        }

        // Pruned DFS on the condensed DAG (also checks O'Reach positive cut at each frontier hop).
        let useHubs = strategy == .fusedBFL
        let targetHubIn = useHubs ? hubReachIn[ct] : 0
        var visited: Set<Int> = [cs]
        var stack: [Int] = []
        stack.reserveCapacity(16)
        for v in dag[cs] where mayReach(v, ct) {
            if useHubs, Self.oReachPositiveCut(hubOut: hubReachOut[v], hubIn: targetHubIn) { return true }
            if visited.insert(v).inserted { stack.append(v) }
        }
        while let u = stack.popLast() {
            for v in dag[u] {
                if v == ct { return true }
                if useHubs, Self.oReachPositiveCut(hubOut: hubReachOut[v], hubIn: targetHubIn) { return true }
                if mayReach(v, ct), visited.insert(v).inserted {
                    stack.append(v)
                }
            }
        }
        return false
    }

    /// O(1) negative reachability filter combining longest-path topological level, bidirectional 128-bit BFL,
    /// and GRAIL post-order intervals.
    @inline(__always)
    private func mayReach(_ u: Int, _ v: Int) -> Bool {
        if strategy != .grail {
            if topoLevel[u] >= topoLevel[v] { return false }
            if ((outBloomLo[u] & selfBitLo[v]) | (outBloomHi[u] & selfBitHi[v])) == 0 { return false }
            if ((inBloomLo[v] & selfBitLo[u]) | (inBloomHi[v] & selfBitHi[u])) == 0 { return false }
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
