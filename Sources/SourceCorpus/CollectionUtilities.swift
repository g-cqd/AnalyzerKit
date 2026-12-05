/// Small, dependency-free collection helpers shared across analyzer engines.
public enum CollectionUtilities {
    /// Splits `0 ..< count` into contiguous ranges of at most `chunkSize` elements (clamped to `>= 1`).
    public static func chunkedRanges(count: Int, chunkSize: Int) -> [Range<Int>] {
        guard count > 0 else { return [] }
        let size = max(1, chunkSize)
        var ranges: [Range<Int>] = []
        ranges.reserveCapacity((count + size - 1) / size)
        var start = 0
        while start < count {
            let end = min(start + size, count)
            ranges.append(start..<end)
            start = end
        }
        return ranges
    }
}

/// FIFO queue over a plain array with a moving head index: amortized O(1) `append` and `popFirst`.
public struct ArrayQueue<Element>: Sendable where Element: Sendable {
    private var storage: [Element] = []
    private var head = 0

    public init() {}

    public init(_ elements: some Sequence<Element>) {
        storage = Array(elements)
    }

    public var isEmpty: Bool { head >= storage.count }
    public var count: Int { storage.count - head }

    public mutating func append(_ element: Element) {
        storage.append(element)
    }

    public mutating func popFirst() -> Element? {
        guard head < storage.count else { return nil }
        let element = storage[head]
        head += 1
        if head > 64, head * 2 > storage.count {
            storage.removeFirst(head)
            head = 0
        }
        return element
    }

    public mutating func reserveCapacity(_ capacity: Int) {
        storage.reserveCapacity(capacity)
    }
}

/// Array-backed binary min-heap with O(log *n*) `insert` and `popMin`.
public struct BinaryHeap<Element: Comparable>: Sendable where Element: Sendable {
    private var elements: [Element] = []

    public init() {}

    public var isEmpty: Bool { elements.isEmpty }
    public var count: Int { elements.count }

    public mutating func reserveCapacity(_ capacity: Int) {
        elements.reserveCapacity(capacity)
    }

    public mutating func insert(_ element: Element) {
        elements.append(element)
        siftUp(from: elements.count - 1)
    }

    public mutating func popMin() -> Element? {
        guard let first = elements.first else { return nil }
        let last = elements.removeLast()
        if !elements.isEmpty {
            elements[0] = last
            siftDown(from: 0)
        }
        return first
    }

    private mutating func siftUp(from index: Int) {
        var child = index
        while child > 0 {
            let parent = (child - 1) / 2
            guard elements[child] < elements[parent] else { break }
            elements.swapAt(child, parent)
            child = parent
        }
    }

    private mutating func siftDown(from index: Int) {
        var parent = index
        while true {
            let left = parent * 2 + 1
            let right = left + 1
            var smallest = parent
            if left < elements.count, elements[left] < elements[smallest] { smallest = left }
            if right < elements.count, elements[right] < elements[smallest] { smallest = right }
            guard smallest != parent else { return }
            elements.swapAt(parent, smallest)
            parent = smallest
        }
    }
}
