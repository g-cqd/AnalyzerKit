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
}
