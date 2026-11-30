import Testing

@testable import ControlFlow

@Suite struct ParallelGraphSupportTests {
    @Test func `AtomicBitmap testAndSet is idempotent and reports set bits in order`() {
        let bitmap = AtomicBitmap(size: 130)
        #expect(bitmap.popCount == 0)
        #expect(bitmap.testAndSet(0))
        #expect(!bitmap.testAndSet(0))
        #expect(bitmap.testAndSet(63))
        #expect(bitmap.testAndSet(64))
        #expect(bitmap.testAndSet(129))
        #expect(bitmap.test(64))
        #expect(!bitmap.test(65))
        #expect(bitmap.popCount == 4)
        #expect(bitmap.allSetBits() == [0, 63, 64, 129])
    }

    @Test func `DirectionOptimizingBFS predicates match Beamer thresholds`() {
        #expect(!DirectionOptimizingBFS.shouldSwitchToBottomUp(frontierEdges: 10, remainingEdges: 0, alpha: 14))
        #expect(!DirectionOptimizingBFS.shouldSwitchToBottomUp(frontierEdges: 5, remainingEdges: 100, alpha: 14))
        #expect(DirectionOptimizingBFS.shouldSwitchToBottomUp(frontierEdges: 8, remainingEdges: 100, alpha: 14))
        #expect(DirectionOptimizingBFS.shouldSwitchToTopDown(frontierSize: 4, nodeCount: 100, beta: 24))
        #expect(!DirectionOptimizingBFS.shouldSwitchToTopDown(frontierSize: 5, nodeCount: 100, beta: 24))
    }
}
