import Testing

@testable import ControlFlow

@Suite struct ReachabilityIndexTests {
    @Test func `exact reachability on a DAG with diamonds and disconnected components`() {
        // 0 -> 1, 0 -> 2, 1 -> 3, 2 -> 3, 3 -> 4; separate: 5 -> 6
        let adj = [[1, 2], [3], [3], [4], [], [6], []]
        let index = ReachabilityIndex(nodeCount: 7, adjacency: adj)
        #expect(index.componentCount == 7)
        for u in 0..<7 { #expect(index.canReach(from: u, to: u)) }
        let pairs: [(Int, Int, Bool)] = [
            (0, 4, true), (1, 4, true), (1, 2, false), (4, 0, false), (0, 6, false), (5, 6, true), (6, 5, false),
        ]
        for (u, v, expected) in pairs { #expect(index.canReach(from: u, to: v) == expected) }
    }

    @Test func `cycles collapse into one SCC so mutual reachability is O(1)`() {
        // 0 -> 1 -> 2 -> 0 (cycle), 2 -> 3 -> 4 -> 3 (cycle)
        let adj = [[1], [2], [0, 3], [4], [3]]
        let index = ReachabilityIndex(nodeCount: 5, adjacency: adj)
        #expect(index.componentCount == 2)
        for u in 0...2 {
            for v in 0...4 { #expect(index.canReach(from: u, to: v)) }
        }
        #expect(index.canReach(from: 3, to: 4))
        #expect(index.canReach(from: 4, to: 3))
        #expect(!index.canReach(from: 3, to: 0))
    }

    @Test func `matches exact BFS on every pair of a random 120-node graph with cycles`() {
        let n = 120
        var adj = [[Int]](repeating: [], count: n)
        var state: UInt64 = 0xCAFE_BABE_1234_5678
        func rand(_ bound: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int((z ^ (z >> 31)) % UInt64(bound))
        }
        for _ in 0..<240 {
            let u = rand(n)
            let v = rand(n)
            adj[u].append(v)
        }
        let fused = ReachabilityIndex(nodeCount: n, adjacency: adj, dimensions: 4, strategy: .fusedBFL)
        let bflOnly = ReachabilityIndex(nodeCount: n, adjacency: adj, dimensions: 4, strategy: .bfl)
        let grailOnly = ReachabilityIndex(nodeCount: n, adjacency: adj, dimensions: 4, strategy: .grail)
        for u in 0..<n {
            var seen = Set<Int>([u])
            var queue = [u]
            while let cur = queue.popLast() {
                for next in adj[cur] where seen.insert(next).inserted { queue.append(next) }
            }
            for v in 0..<n {
                let truth = seen.contains(v)
                #expect(fused.canReach(from: u, to: v) == truth, "fused mismatch \(u) -> \(v)")
                #expect(bflOnly.canReach(from: u, to: v) == truth, "bfl mismatch \(u) -> \(v)")
                #expect(grailOnly.canReach(from: u, to: v) == truth, "grail mismatch \(u) -> \(v)")
            }
        }
    }

    @Test func `fusedBFL with O'Reach 64-hub positive cut matches grail on 3000-node scale-free DAG`() {
        let n = 3_000
        var adj = [[Int]](repeating: [], count: n)
        var state: UInt64 = 0x5EED_C0DE_2026_0001
        func rand(_ bound: Int) -> Int {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Int((z ^ (z >> 31)) % UInt64(bound))
        }
        // Layered call-graph DAG with high-degree utility hubs (typical Swift module graph).
        for u in 0..<(n - 1) {
            let deg = 1 + rand(3)
            for _ in 0..<deg {
                // 35% of calls hit one of 40 shared utility hubs in a higher layer
                if rand(100) < 35 {
                    let hub = min(n - 1, u + 1 + rand(max(1, n - 1 - u)))
                    let hv = (hub / 75) * 75 + 74
                    if hv < n && hv > u {
                        adj[u].append(hv)
                        continue
                    }
                }
                let span = min(n - 1 - u, 1 + rand(min(400, n - 1 - u)))
                adj[u].append(u + span)
            }
        }
        let fused = ReachabilityIndex(nodeCount: n, adjacency: adj, dimensions: 3, strategy: .fusedBFL)
        let grail = ReachabilityIndex(nodeCount: n, adjacency: adj, dimensions: 3, strategy: .grail)

        var queries: [(Int, Int)] = []
        queries.reserveCapacity(10_000)
        for _ in 0..<10_000 { queries.append((rand(n), rand(n))) }

        var posCount = 0
        for (u, v) in queries {
            let a = fused.canReach(from: u, to: v)
            let b = grail.canReach(from: u, to: v)
            #expect(a == b, "mismatch \(u)->\(v)")
            if a { posCount += 1 }
        }

        let t0 = ContinuousClock.now
        var sF = 0
        for (u, v) in queries { if fused.canReach(from: u, to: v) { sF &+= 1 } }
        let dF = t0.duration(to: .now)

        let t1 = ContinuousClock.now
        var sG = 0
        for (u, v) in queries { if grail.canReach(from: u, to: v) { sG &+= 1 } }
        let dG = t1.duration(to: .now)
        #expect(sF == sG && sF == posCount)
        let msF = Double(dF.components.seconds) * 1e3 + Double(dF.components.attoseconds) * 1e-15
        let msG = Double(dG.components.seconds) * 1e3 + Double(dG.components.attoseconds) * 1e-15
        let ratio = msG / max(msF, 1e-6)
        print(
            "REACHABILITY 3000-node DAG (10k queries, \(posCount) pos / \(10_000 - posCount) neg): "
                + "GRAIL=\(Double(Int(msG * 100)) / 100) ms  "
                + "Fused(O'Reach+BFL+GRAIL)=\(Double(Int(msF * 100)) / 100) ms "
                + "(\(Double(Int(ratio * 100)) / 100)x)"
        )
    }

    /// The pruning filters can only answer "yes" from a proof (a shared hub, a reached interval) and "no" from a
    /// refutation (a level, a Bloom bit, an interval); a filter wrong in either direction shows on graphs larger than
    /// its bit budget (64 hubs, 128 Bloom bits). 60 graphs of 50 to 900 nodes, sparse to dense, layered or random,
    /// every strategy at 1, 3 and 8 GRAIL dimensions, against BFS on 400 sampled pairs each.
    @Test func `every strategy matches BFS on 60 random graphs past the hub and Bloom budgets`() {
        var state: UInt64 = 0x5EED_0F_6EA9
        func rand(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(bound))
        }
        var positives = 0
        var checked = 0
        for round in 0..<60 {
            let n = 50 + rand(850)
            let edges = n * (1 + rand(4)) / (1 + rand(2))
            var adj = [[Int]](repeating: [], count: n)
            let layered = round % 2 == 0
            for _ in 0..<edges {
                let u = rand(n)
                // Layered: mostly forward edges, a deep DAG with a few cycles; otherwise uniform.
                let v = layered && rand(20) != 0 ? min(n - 1, u + 1 + rand(8)) : rand(n)
                adj[u].append(v)
            }
            let indexes = [ReachabilityIndex.PruningStrategy.fusedBFL, .bfl, .grail].flatMap { strategy in
                [1, 3, 8].map {
                    (strategy, $0, ReachabilityIndex(nodeCount: n, adjacency: adj, dimensions: $0, strategy: strategy))
                }
            }
            for _ in 0..<400 {
                let u = rand(n)
                let v = rand(n)
                var seen = [Bool](repeating: false, count: n)
                seen[u] = true
                var queue = [u]
                while let cur = queue.popLast() {
                    for next in adj[cur] where !seen[next] {
                        seen[next] = true
                        queue.append(next)
                    }
                }
                if seen[v] { positives += 1 }
                checked += 1
                for (strategy, dimensions, index) in indexes {
                    #expect(
                        index.canReach(from: u, to: v) == seen[v],
                        "\(strategy) d=\(dimensions) n=\(n) round \(round): \(u) -> \(v)"
                    )
                }
            }
        }
        // Both answers are exercised: neither all-reachable nor all-disconnected graphs.
        #expect(positives > checked / 10 && positives < checked * 9 / 10, "\(positives) of \(checked) reachable")
    }
}
