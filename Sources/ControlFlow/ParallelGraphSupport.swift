#if !hasFeature(Embedded)
    internal import Synchronization

    /// Heap-allocated wrapper around a single `Atomic<UInt64>` (since `Atomic` is `~Copyable` and cannot live directly
    /// in an `Array`).
    private final class AtomicWord: Sendable {
        let value: Atomic<UInt64>

        init(_ initial: UInt64 = 0) {
            self.value = Atomic<UInt64>(initial)
        }
    }

    /// Thread-safe bitmap for parallel graph traversal (BFS visited sets, connected components): lock-free
    /// `testAndSet` via atomic fetch-or on 64-bit words.
    public final class AtomicBitmap: Sendable {
        /// Number of bits in the bitmap.
        public let size: Int

        private let storage: [AtomicWord]
        private let wordCount: Int

        /// Creates a bitmap with `size` bits, all initially unset.
        public init(size: Int) {
            precondition(size >= 0, "Bitmap size must be non-negative")
            self.size = size
            self.wordCount = (size + 63) / 64
            self.storage = (0..<wordCount).map { _ in AtomicWord() }
        }

        /// Atomically sets bit `index` and returns `true` iff it was previously unset.
        @inline(__always)
        public func testAndSet(_ index: Int) -> Bool {
            let (wordIndex, mask) = slot(of: index)
            let (oldValue, _) = storage[wordIndex].value.bitwiseOr(mask, ordering: .relaxed)
            return (oldValue & mask) == 0
        }

        /// Checks whether bit `index` is set (relaxed atomic read).
        @inline(__always)
        public func test(_ index: Int) -> Bool {
            let (wordIndex, mask) = slot(of: index)
            return (storage[wordIndex].value.load(ordering: .relaxed) & mask) != 0
        }

        @inline(__always)
        private func slot(of index: Int) -> (word: Int, mask: UInt64) {
            precondition(index >= 0 && index < size, "Bitmap index out of bounds")
            return (index / 64, 1 << (index % 64))
        }

        /// Count of set bits (per-word relaxed snapshot).
        public var popCount: Int {
            var count = 0
            for wordIndex in 0..<wordCount {
                count += storage[wordIndex].value.load(ordering: .relaxed).nonzeroBitCount
            }
            return count
        }

        /// Calls `body` with every set bit index in ascending order.
        public func forEachSetBit(_ body: (Int) -> Void) {
            for wordIndex in 0..<wordCount {
                var word = storage[wordIndex].value.load(ordering: .relaxed)
                let baseIndex = wordIndex * 64
                while word != 0 {
                    let bitIndex = word.trailingZeroBitCount
                    let globalIndex = baseIndex + bitIndex
                    if globalIndex < size { body(globalIndex) }
                    word &= word - 1
                }
            }
        }

        /// All set bit indices in ascending order.
        public func allSetBits() -> [Int] {
            var result: [Int] = []
            result.reserveCapacity(min(popCount, size))
            forEachSetBit { result.append($0) }
            return result
        }
    }
#endif

/// Direction-switching predicates for hybrid top-down / bottom-up BFS
/// (Beamer, Asanovic, Patterson 2012, *Direction-Optimizing Breadth-First Search*).
///
/// Switches between top-down expansion (push neighbors of frontier nodes) and bottom-up traversal (pull
/// frontier-adjacent neighbors of unvisited nodes) based on the frontier's share of remaining edges.
public enum DirectionOptimizingBFS {
    /// Switch from top-down to bottom-up when `frontierEdges * alpha > remainingEdges`.
    @inlinable
    public static func shouldSwitchToBottomUp(
        frontierEdges: Int,
        remainingEdges: Int,
        alpha: Int
    ) -> Bool {
        guard remainingEdges > 0 else { return false }
        return frontierEdges * alpha > remainingEdges
    }

    /// Switch back from bottom-up to top-down when `frontierSize * beta < nodeCount`.
    @inlinable
    public static func shouldSwitchToTopDown(
        frontierSize: Int,
        nodeCount: Int,
        beta: Int
    ) -> Bool {
        frontierSize * beta < nodeCount
    }
}
