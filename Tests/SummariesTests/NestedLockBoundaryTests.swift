import ProjectModel
import Testing

@testable import Summaries

@Suite struct NestedLockBoundaryTests {
    @Test func `nested withLock on another mutex records only the inner region as released`() {
        let source = """
            import Synchronization

            final class Socket {
                private let state = Mutex<Int>(0)
                private let nextID = Mutex<Int>(0)

                func claim() -> Int? {
                    state.withLock { current -> Int? in
                        guard current == 1 else { return nil }
                        let id = nextID.withLock { value -> Int in
                            value += 1
                            return value
                        }
                        current = id
                        return id
                    }
                }
            }
            """
        let program = Program(sources: [(path: "Socket.swift", source: source)], conditions: .init())
        let summaries = Summaries(program)
        let key = FunctionKey(type: "Socket", name: "claim", labels: [])
        let accesses = summaries.accesses(of: [key], in: program)[key]!
        let stateReads = accesses.accesses.filter { $0.kind == .read && $0.root == "state" }
        let stateWrites = accesses.accesses.filter { $0.kind == .write && $0.root == "state" }
        #expect(!stateReads.isEmpty)
        #expect(!stateWrites.isEmpty)
        let read = stateReads[0]
        let write = stateWrites[0]
        let sharedHeld = read.held.intersection(write.held)
        #expect(sharedHeld.contains { $0.path == "self.state" })
        let crossed = accesses.boundaries(from: read, to: write) ?? []
        #expect(!crossed.isEmpty)
        // Every crossed release only released `self.nextID`, never `self.state`.
        let released = crossed.reduce(into: Set<Region>()) { $0.formUnion($1.releasedRegions) }
        #expect(released.contains { $0.path == "self.nextID" })
        #expect(sharedHeld.subtracting(released).contains { $0.path == "self.state" })
    }
}
