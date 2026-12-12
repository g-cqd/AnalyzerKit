#if canImport(FoundationEssentials)
    internal import FoundationEssentials
#else
    internal import Foundation
#endif

#if !hasFeature(Embedded)
    internal import AemiRuntime

    /// Thread-safe lock-free bitmap for parallel graph traversal (backed by `AemiRuntime.AtomicBitmap` so
    /// callers importing only `ControlFlow` work under `MemberImportVisibility`).
    public final class AtomicBitmap: Sendable {
        private let storage: AemiRuntime.AtomicBitmap

        /// Number of bits in the bitmap.
        public var size: Int { storage.size }

        /// Creates a bitmap with `size` bits, all initially unset.
        public init(size: Int) { self.storage = AemiRuntime.AtomicBitmap(size: size) }

        /// Atomically sets bit `index` and returns `true` iff it was previously unset.
        @inline(__always)
        public func testAndSet(_ index: Int) -> Bool { storage.testAndSet(index) }

        /// Checks whether bit `index` is set (relaxed atomic read).
        @inline(__always)
        public func test(_ index: Int) -> Bool { storage.test(index) }

        /// Count of set bits (per-word relaxed snapshot).
        public var popCount: Int { storage.popCount }

        /// Calls `body` with every set bit index in ascending order.
        public func forEachSetBit(_ body: (Int) -> Void) { storage.forEachSetBit(body) }

        /// All set bit indices in ascending order.
        public func allSetBits() -> [Int] { storage.allSetBits() }
    }
#endif

/// Verified bit-addressing & worker-clamping primitives for parallel graph kernels.
public enum ParallelGraphMath {
    /// Clamps requested worker concurrency into `1 ... 64`.
    ///
    /// @fc:proof realizes smt2:clampedGraphWorkers
    /// @fc:spec ensures: result >= 1
    /// @fc:spec ensures: result <= 64
    public static func clampedGraphWorkers(_ requested: Int) -> Int {
        if requested < 1 { return 1 }
        if requested > 64 { return 64 }
        return requested
    }

    /// Computes the 64-bit word index for `bitIndex`.
    ///
    /// @fc:proof realizes smt2:bitmapWordIndex
    /// @fc:spec requires: bitIndex >= 0
    /// @fc:spec ensures: result >= 0
    /// @fc:spec ensures: result * 64 <= bitIndex
    public static func bitmapWordIndex(_ bitIndex: Int) -> Int {
        bitIndex / 64
    }

    /// Computes the intra-word bit offset `0 ... 63` for `bitIndex`.
    ///
    /// @fc:proof realizes smt2:bitmapBitOffset
    /// @fc:spec requires: bitIndex >= 0
    /// @fc:spec ensures: result >= 0
    /// @fc:spec ensures: result < 64
    public static func bitmapBitOffset(_ bitIndex: Int) -> Int {
        bitIndex & 63
    }
}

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

/// Configuration for bounded parallel processing in analysis passes.
///
/// Setting `maxConcurrentFiles == 1` forces serial execution; ``ParallelProcessor`` keys off the cap alone.
public struct ConcurrencyConfiguration: Sendable {
    /// Default configuration based on the host's active processor count.
    public static let `default` = Self()

    /// Single-threaded configuration (for deterministic debugging or testing).
    public static let serial = Self(maxConcurrentFiles: 1, maxConcurrentTasks: 1)

    /// High-throughput configuration (`2 × activeProcessorCount`).
    public static let highThroughput = Self(
        maxConcurrentFiles: ProcessInfo.processInfo.activeProcessorCount * 2,
        maxConcurrentTasks: ProcessInfo.processInfo.activeProcessorCount * 2
    )

    /// Maximum number of files to process concurrently.
    public let maxConcurrentFiles: Int

    /// Maximum number of analysis tasks to run concurrently.
    public let maxConcurrentTasks: Int

    public init(maxConcurrentFiles: Int? = nil, maxConcurrentTasks: Int? = nil) {
        let processorCount = ProcessInfo.processInfo.activeProcessorCount
        self.maxConcurrentFiles = max(1, maxConcurrentFiles ?? processorCount)
        self.maxConcurrentTasks = max(1, maxConcurrentTasks ?? processorCount * 2)
    }
}

/// Streaming-bounded parallel map utilities (start up to `maxConcurrency` tasks; launch the next as each finishes).
public enum ParallelProcessor {
    /// Processes `items` in parallel with at most `maxConcurrency` in-flight tasks, preserving input order.
    public static func map<T: Sendable, R: Sendable>(
        _ items: [T],
        maxConcurrency: Int,
        operation: @Sendable @escaping (T) async -> R
    ) async -> [R] {
        guard !items.isEmpty else { return [] }
        let cap = max(1, maxConcurrency)

        return await withTaskGroup(of: (Int, R).self) { group in
            var iterator = items.enumerated().makeIterator()
            var inFlight = 0

            while inFlight < cap, let next = iterator.next() {
                let (index, item) = next
                group.addTask { (index, await operation(item)) }
                inFlight += 1
            }

            var indexedResults: [(Int, R)] = []
            indexedResults.reserveCapacity(items.count)
            while let result = await group.next() {
                indexedResults.append(result)
                inFlight -= 1
                if let next = iterator.next() {
                    let (index, item) = next
                    group.addTask { (index, await operation(item)) }
                    inFlight += 1
                }
            }
            return indexedResults.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// Processes `items` in parallel with at most `maxConcurrency` in-flight tasks, collecting non-`nil` results.
    public static func compactMap<T: Sendable, R: Sendable>(
        _ items: [T],
        maxConcurrency: Int,
        operation: @Sendable @escaping (T) async -> R?
    ) async -> [R] {
        guard !items.isEmpty else { return [] }
        let cap = max(1, maxConcurrency)

        return await withTaskGroup(of: R?.self) { group in
            var iterator = items.makeIterator()
            var inFlight = 0

            while inFlight < cap, let item = iterator.next() {
                group.addTask { await operation(item) }
                inFlight += 1
            }

            var results: [R] = []
            while let result = await group.next() {
                inFlight -= 1
                if let result { results.append(result) }
                if let item = iterator.next() {
                    group.addTask { await operation(item) }
                    inFlight += 1
                }
            }
            return results
        }
    }
}

/// Chunked parallel frontier expansion for BFS-like graph traversals with periodic cancellation checkpoints.
public enum ParallelFrontierExpansion {
    /// Expands `frontier` in parallel (top-down BFS: each frontier node pushes to its neighbors).
    public static func expandParallel(
        frontier: [Int],
        maxConcurrency: Int,
        getNeighbors: @escaping @Sendable (Int) -> [Int],
        testAndSetVisited: @escaping @Sendable (Int) -> Bool
    ) async -> [Int] {
        let frontier = frontier
        return await collectChunked(totalCount: frontier.count, maxConcurrency: maxConcurrency) { idx in
            var discovered: [Int] = []
            for neighbor in getNeighbors(frontier[idx]) where testAndSetVisited(neighbor) {
                discovered.append(neighbor)
            }
            return discovered
        }
    }

    /// Scans `0..<nodeCount` in parallel (bottom-up BFS: each unvisited node pulls from the frontier).
    public static func expandRangeParallel(
        nodeCount: Int,
        maxConcurrency: Int,
        shouldExpand: @escaping @Sendable (Int) -> Bool
    ) async -> [Int] {
        await collectChunked(totalCount: nodeCount, maxConcurrency: maxConcurrency) { node in
            shouldExpand(node) ? [node] : []
        }
    }

    private static func collectChunked(
        totalCount: Int,
        maxConcurrency: Int,
        discover: @escaping @Sendable (Int) -> [Int]
    ) async -> [Int] {
        guard totalCount > 0 else { return [] }
        let workers = max(1, maxConcurrency)
        let chunkSize = max(1, (totalCount + workers - 1) / workers)

        return await withTaskGroup(of: [Int].self) { group in
            var start = 0
            while start < totalCount {
                let end = min(start + chunkSize, totalCount)
                let range = start..<end
                start = end
                group.addTask {
                    var localNext: [Int] = []
                    var processed = 0
                    for index in range {
                        localNext.append(contentsOf: discover(index))
                        processed += 1
                        if processed & 0x3FF == 0 {
                            if Task.isCancelled { break }
                            await Task.yield()
                        }
                    }
                    return localNext
                }
            }

            var result: [Int] = []
            for await partial in group {
                result.append(contentsOf: partial)
                if Task.isCancelled { group.cancelAll() }
            }
            return result
        }
    }
}
