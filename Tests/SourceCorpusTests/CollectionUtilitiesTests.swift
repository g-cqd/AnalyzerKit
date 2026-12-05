import SourceCorpus
import Testing

@Suite
struct CollectionUtilitiesTests {
    @Test func `chunkedRanges splits ranges and clamps chunk size`() {
        #expect(CollectionUtilities.chunkedRanges(count: 0, chunkSize: 3) == [])
        #expect(CollectionUtilities.chunkedRanges(count: 5, chunkSize: 2) == [0..<2, 2..<4, 4..<5])
        #expect(CollectionUtilities.chunkedRanges(count: 3, chunkSize: 0) == [0..<1, 1..<2, 2..<3])
    }

    @Test func `ArrayQueue maintains FIFO order across compactions`() {
        var queue = ArrayQueue<Int>()
        for i in 0..<200 { queue.append(i) }
        var drained: [Int] = []
        while let next = queue.popFirst() { drained.append(next) }
        #expect(drained == Array(0..<200))
        #expect(queue.isEmpty)
    }

    @Test func `BinaryHeap yields elements in ascending order`() {
        var heap = BinaryHeap<Int>()
        for v in [9, 3, 7, 1, 5, 2, 8, 4, 6] { heap.insert(v) }
        var sorted: [Int] = []
        while let m = heap.popMin() { sorted.append(m) }
        #expect(sorted == [1, 2, 3, 4, 5, 6, 7, 8, 9])
    }
}
