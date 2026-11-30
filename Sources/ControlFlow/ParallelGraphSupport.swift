#if !hasFeature(Embedded)
    internal import Synchronization

    /// Single contiguous allocation holding `header` (word count) + `Atomic<UInt64>` elements inline.
    /// Avoids per-word heap boxing (1 allocation total, 8 B per 64 bits instead of 32 B + N/64 mallocs)
    /// while remaining StrictMemorySafety-clean (no unsafe stored properties).
    private final class AtomicWordBuffer: ManagedBuffer<Int, Atomic<UInt64>> {
        static func make(wordCount: Int) -> AtomicWordBuffer {
            let buffer = create(minimumCapacity: wordCount) { _ in wordCount }
            unsafe buffer.withUnsafeMutablePointerToElements { base in
                for i in 0..<wordCount {
                    unsafe (base + i).initialize(to: Atomic<UInt64>(0))
                }
            }
            return unsafe unsafeDowncast(buffer, to: AtomicWordBuffer.self)
        }

        deinit {
            unsafe withUnsafeMutablePointers { header, elements in
                let count = unsafe header.pointee
                if count > 0 { unsafe elements.deinitialize(count: count) }
            }
        }
    }

    /// Thread-safe bitmap for parallel graph traversal (BFS visited sets, connected components): lock-free
    /// `testAndSet` via atomic fetch-or on a single contiguous buffer of 64-bit `Atomic<UInt64>` words.
    public final class AtomicBitmap: @unchecked Sendable {
        /// Number of bits in the bitmap.
        public let size: Int

        // SAFETY: `buffer` is allocated and initialized once in `init`, mutated exclusively through atomic
        // operations on its `Atomic<UInt64>` elements, and deinitialized once in `AtomicWordBuffer.deinit`.
        private let buffer: AtomicWordBuffer
        private let wordCount: Int

        /// Creates a bitmap with `size` bits, all initially unset.
        public init(size: Int) {
            precondition(size >= 0, "Bitmap size must be non-negative")
            self.size = size
            let count = (size + 63) / 64
            self.wordCount = count
            self.buffer = AtomicWordBuffer.make(wordCount: count)
        }

        /// Atomically sets bit `index` and returns `true` iff it was previously unset.
        @inline(__always)
        public func testAndSet(_ index: Int) -> Bool {
            let (wordIndex, mask) = slot(of: index)
            return unsafe buffer.withUnsafeMutablePointerToElements { base in
                let (oldValue, _) = unsafe base[wordIndex].bitwiseOr(mask, ordering: .relaxed)
                return (oldValue & mask) == 0
            }
        }

        /// Checks whether bit `index` is set (relaxed atomic read).
        @inline(__always)
        public func test(_ index: Int) -> Bool {
            let (wordIndex, mask) = slot(of: index)
            return unsafe buffer.withUnsafeMutablePointerToElements { base in
                return (unsafe base[wordIndex].load(ordering: .relaxed) & mask) != 0
            }
        }

        @inline(__always)
        private func slot(of index: Int) -> (word: Int, mask: UInt64) {
            precondition(index >= 0 && index < size, "Bitmap index out of bounds")
            return (index / 64, 1 << (index % 64))
        }

        /// Count of set bits (per-word relaxed snapshot).
        public var popCount: Int {
            guard wordCount > 0 else { return 0 }
            return unsafe buffer.withUnsafeMutablePointerToElements { base in
                var count = 0
                for wordIndex in 0..<wordCount {
                    count += unsafe base[wordIndex].load(ordering: .relaxed).nonzeroBitCount
                }
                return count
            }
        }

        /// Calls `body` with every set bit index in ascending order.
        public func forEachSetBit(_ body: (Int) -> Void) {
            guard wordCount > 0 else { return }
            unsafe buffer.withUnsafeMutablePointerToElements { base in
                for wordIndex in 0..<wordCount {
                    var word = unsafe base[wordIndex].load(ordering: .relaxed)
                    let baseIndex = wordIndex * 64
                    while word != 0 {
                        let bitIndex = word.trailingZeroBitCount
                        let globalIndex = baseIndex + bitIndex
                        if globalIndex < size { body(globalIndex) }
                        word &= word - 1
                    }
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
