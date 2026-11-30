import Primitives
import Testing

@testable import Summaries

/// Summaries computed from bodies, on the code the name heuristics only matched by coincidence.
@Suite struct SummariesTests {
    private func summaries(_ sources: [String]) -> (Program, Summaries) {
        let corpus = Program(sources: sources.enumerated().map { ("F\($0.offset).swift", $0.element) })
        return (corpus, Summaries(corpus))
    }

    private func key(_ type: String?, _ name: String, _ labels: [String]) -> FunctionKey {
        FunctionKey(type: type, name: name, labels: labels)
    }

    @Test func `a helper that takes a lock around its closure is known from its body, not its name`() {
        // swift-package-manager: `withStateLock` passes `body` to `stateLock.withLock`.
        let (_, result) = summaries([
            """
            final class Storage {
                private let stateLock = NSLock()
                private func withStateLock<T>(_ body: () throws -> T) throws -> T {
                    try self.stateLock.withLock(body)
                }
                private func unlocked<T>(_ body: () throws -> T) rethrows -> T { try body() }
                private func lockedByHand<T>(_ body: () throws -> T) rethrows -> T {
                    stateLock.lock()
                    defer { stateLock.unlock() }
                    return try body()
                }
            }
            """
        ])
        let region = Region(path: "self.stateLock", primitive: "nslock")
        #expect(result[key("Storage", "withStateLock", ["_"])]?.calledClosures[0] == [region])
        #expect(result[key("Storage", "unlocked", ["_"])]?.calledClosures[0] == [])
        #expect(result[key("Storage", "lockedByHand", ["_"])]?.calledClosures[0] == [region])
    }

    @Test func `a lock taken on one path only is not held over the closure`() {
        let (_, result) = summaries([
            """
            final class Cache {
                private let lock = NSLock()
                var inMemory = true
                func with<T>(_ body: () -> T) -> T {
                    if inMemory {
                        return lock.withLock { body() }
                    } else {
                        return body()
                    }
                }
            }
            """
        ])
        #expect(result[key("Cache", "with", ["_"])]?.calledClosures[0] == [])
    }

    @Test func `lock helpers built on other helpers are followed through their summaries`() {
        // swift-nio: `withLockWaitingForWork` takes `self._storage.lock` by hand around `body`.
        let (_, result) = summaries([
            """
            final class Storage { let lock = NSLock() }
            final class WorkAvailable {
                let _storage = Storage()
                func withLockWaitingForWork<R>(_ body: () -> R) -> R {
                    self._storage.lock.lock()
                    let result = body()
                    self._storage.lock.unlock()
                    return result
                }
                func drain() -> Int { withLockWaitingForWork { 1 } }
            }
            """
        ])
        #expect(
            result[key("WorkAvailable", "withLockWaitingForWork", ["_"])]?.calledClosures[0]
                == [Region(path: "self._storage.lock", primitive: "nslock")]
        )
    }

    @Test func `confinement asserted through a chain of functions reaches the caller`() {
        // swift-nio: `assertInEventLoop` → `preconditionInEventLoop` → `precondition(inEventLoop)`; here with a
        // catalog assertion at the end of the chain.
        let (_, result) = summaries([
            """
            final class Loop {
                let queue = DispatchQueue(label: "loop")
                func preconditionOnQueue() { dispatchPrecondition(condition: .onQueue(queue)) }
                func assertOnQueue(file: StaticString = #fileID, line: UInt = #line) { preconditionOnQueue() }
                func tick() {
                    assertOnQueue()
                    work()
                }
                func late() {
                    work()
                    assertOnQueue()
                }
                func work() {}
                func notOnQueue() {
                    dispatchPrecondition(condition: .notOnQueue(queue))
                    work()
                }
                func mainOnly() {
                    precondition(Thread.isMainThread)
                    work()
                }
            }
            """
        ])
        #expect(result[key("Loop", "tick", [])]?.confinement == [.queue("self.queue")])
        #expect(result[key("Loop", "late", [])]?.confinement == [])
        #expect(result[key("Loop", "mainOnly", [])]?.confinement == [.main])
        #expect(result[key("Loop", "notOnQueue", [])]?.confinement == [])
    }

    @Test func `a parameter stored by the type's own method, or two levels down, is followed`() {
        let (_, result) = summaries([
            """
            final class Grandchild {
                var onTap: (() -> Void)?
                func setOnTap(_ handler: @escaping () -> Void) { onTap = handler }
            }
            final class Child { let grandchild = Grandchild() }
            final class Player {
                private var onFinish: (() -> Void)?
                let child = Child()
                var handlers: [String: () -> Void] = [:]
                func setOnFinish(_ handler: @escaping () -> Void) { onFinish = handler }
                func forward(_ handler: @escaping () -> Void) { setOnFinish(handler) }
                func deep(_ handler: @escaping () -> Void) { child.grandchild.setOnTap(handler) }
                func register(_ handler: @escaping () -> Void) { handlers["x"] = handler }
            }
            """
        ])
        #expect(result[key("Player", "setOnFinish", ["_"])]?.stores[0] == [.member("self.onFinish")])
        #expect(result[key("Player", "forward", ["_"])]?.stores[0] == [.member("self.onFinish")])
        #expect(result[key("Player", "deep", ["_"])]?.stores[0] == [.member("self.child.grandchild.onTap")])
        #expect(result[key("Player", "register", ["_"])]?.stores[0] == [.member("self.handlers")])
    }

    @Test func `a parameter handed to a retaining primitive is kept by its owner`() {
        let (_, result) = summaries([
            """
            final class Screen {
                let button = UIControl()
                func bind(_ action: UIAction) { button.addAction(action, for: .touchUpInside) }
            }
            """
        ])
        #expect(
            result[key("Screen", "bind", ["_"])]?.stores[0] == [.retained(id: "control-action", owner: "self.button")]
        )
    }

    @Test func `a function returning a fresh lifetime is an acquirer`() {
        let (_, result) = summaries([
            """
            func makeBuffer(_ count: Int) -> UnsafeMutablePointer<UInt8> {
                return UnsafeMutablePointer<UInt8>.allocate(capacity: count)
            }
            func makeHandle(_ path: String) throws -> FileHandle {
                return try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            }
            """
        ])
        #expect(result[key(nil, "makeBuffer", ["_"])]?.returnsLifetimes == ["unsafe-allocation"])
        // FileHandle closes on deinit: no obligation.
        #expect(result[key(nil, "makeHandle", ["_"])]?.returnsLifetimes == [])
    }

    @Test func `a stored closure property named like a primitive is not that primitive`() {
        // supabase-swift and Telegram: `open(…)` and `sink(…)` called on closure properties.
        let (_, result) = summaries([
            """
            final class Transport {
                let open: (String) -> Int32
                let sink: (String) -> Void
                init(open: @escaping (String) -> Int32, sink: @escaping (String) -> Void) {
                    self.open = open
                    self.sink = sink
                }
                func connect(_ path: String) -> Int32 { return open(path) }
            }
            """
        ])
        #expect(result[key("Transport", "connect", ["_"])]?.returnsLifetimes == [])
    }

    @Test func `the result does not depend on the order of the files`() {
        let a = "final class A { let lock = NSLock(); func w(_ b: () -> Void) { lock.withLock { b() } } }"
        let b = "final class B { let a = A(); func x(_ b: () -> Void) { a.w(b) } }"
        let (_, first) = summaries([a, b])
        let (_, second) = summaries([b, a])
        #expect(first.summaries == second.summaries)
        // Rounds run on every core: repeated runs give the same summaries and the same held-by-callers facts.
        let sources = (0..<40).map {
            "final class C\($0) { let lock = NSLock(); func f\($0)(_ b: () -> Void) { lock.withLock { b() } } }"
        }
        let runs = (0..<4).map { _ in
            Summaries(Program(sources: sources.enumerated().map { ("F\($0.offset).swift", $0.element) }))
        }
        #expect(runs.allSatisfy { $0.summaries == runs[0].summaries && $0.heldByCallers == runs[0].heldByCallers })
        #expect(
            first[key("B", "x", ["_"])]?.calledClosures[0] == [Region(path: "self.a.lock", primitive: "nslock")]
        )
        #expect(first.inconclusive.isEmpty)
    }

    @Test func `a project's own lock is reduced to the platform mutex it wraps, through #if and a pointer projection`()
    {
        // swift-nio's NIOLock: NIOLock.lock → LockStorage.lock → withUnsafeMutablePointerToElements →
        // LockOperations.lock → pthread_mutex_lock, the Windows clause inactive.
        let (_, result) = summaries([
            """
            enum LockOperations {
                static func lock(_ mutex: UnsafeMutablePointer<pthread_mutex_t>) {
                    #if os(Windows)
                    AcquireSRWLockExclusive(mutex)
                    #else
                    let err = pthread_mutex_lock(mutex)
                    precondition(err == 0, "failed")
                    #endif
                }
                static func unlock(_ mutex: UnsafeMutablePointer<pthread_mutex_t>) {
                    #if os(Windows)
                    ReleaseSRWLockExclusive(mutex)
                    #else
                    let err = pthread_mutex_unlock(mutex)
                    precondition(err == 0, "failed")
                    #endif
                }
            }
            final class LockStorage<Value>: ManagedBuffer<Value, pthread_mutex_t> {
                func lock() { self.withUnsafeMutablePointerToElements { lockPtr in LockOperations.lock(lockPtr) } }
                func unlock() { self.withUnsafeMutablePointerToElements { lockPtr in LockOperations.unlock(lockPtr) } }
            }
            public struct NIOLock {
                internal let _storage: LockStorage<Void>
                public func lock() { self._storage.lock() }
                public func unlock() { self._storage.unlock() }
                public func withLock<T>(_ body: () throws -> T) rethrows -> T {
                    self.lock()
                    defer { self.unlock() }
                    return try body()
                }
            }
            final class Pool {
                final class Storage { let lock = NIOLock() }
                let _storage = Storage()
                func withLockWaitingForWork<R>(_ body: () -> R) -> R {
                    self._storage.lock.lock()
                    let result = body()
                    self._storage.lock.unlock()
                    return result
                }
            }
            """
        ])
        let mutex = Region(path: "self._storage.elements", primitive: "pthread-mutex")
        #expect(
            result[key("LockOperations", "lock", ["_"])]?.acquires == [
                Region(path: "param:mutex", primitive: "pthread-mutex")
            ]
        )
        #expect(
            result[key("LockStorage", "lock", [])]?.acquires == [
                Region(path: "self.elements", primitive: "pthread-mutex")
            ]
        )
        #expect(result[key("NIOLock", "lock", [])]?.acquires == [mutex])
        #expect(result[key("NIOLock", "unlock", [])]?.releases == [mutex])
        #expect(result[key("NIOLock", "withLock", ["_"])]?.calledClosures[0] == [mutex])
        #expect(result[key("NIOLock", "withLock", ["_"])]?.acquires == [])
        #expect(
            result[key("Pool", "withLockWaitingForWork", ["_"])]?.calledClosures[0]
                == [Region(path: "self._storage.lock._storage.elements", primitive: "pthread-mutex")]
        )
    }

    @Test func `a private function whose every caller holds the lock has it held by its callers`() {
        // Signal: `reportErrorWithLock` is called only inside `lock.withLock`.
        let (_, result) = summaries([
            """
            final class Socket {
                private let lock = NSLock()
                private var shouldReport = true
                func fail() { lock.withLock { reportErrorWithLock() } }
                func close() { lock.withLock { self.reportErrorWithLock() } }
                private func reportErrorWithLock() {
                    guard shouldReport else { return }
                    shouldReport = false
                }
                private func sometimesLocked() {}
                func a() { lock.withLock { sometimesLocked() } }
                func b() { sometimesLocked() }
                private func escapes() {}
                func c() {
                    lock.withLock { escapes() }
                    Task { self.escapes() }
                }
                func publicHelper() {}
                func d() { lock.withLock { publicHelper() } }
            }
            """
        ])
        let lock = Region(path: "self.lock", primitive: "nslock")
        #expect(result.heldByCallers[key("Socket", "reportErrorWithLock", [])] == [lock])
        #expect(result.heldByCallers[key("Socket", "sometimesLocked", [])] == [])
        // A call the walk does not enter (an escaping closure) may run unlocked: no claim.
        #expect(result.heldByCallers[key("Socket", "escapes", [])] == nil)
        // Code outside the analyzed files may call a non-private function: no claim.
        #expect(result.heldByCallers[key("Socket", "publicHelper", [])] == nil)
    }

    @Test func `a getter testing the calling thread confines the code that asserts it`() {
        let (_, result) = summaries([
            """
            final class Loop {
                let thread: Thread
                let owner: pthread_t
                init(thread: Thread, owner: pthread_t) { self.thread = thread; self.owner = owner }
                var inLoop: Bool { Thread.current == self.thread }
                var onOwner: Bool { return pthread_equal(pthread_self(), owner) != 0 }
                func preconditionInLoop() { precondition(self.inLoop, "not on the loop") }
                func run() {
                    preconditionInLoop()
                    work()
                }
                func runOwner() {
                    assert(onOwner)
                    work()
                }
                func work() {}
            }
            """
        ])
        #expect(result[key("Loop", "inLoop", [])]?.condition == .thread("self.thread"))
        #expect(result[key("Loop", "onOwner", [])]?.condition == .thread("self.owner"))
        #expect(result[key("Loop", "run", [])]?.confinement == [.thread("self.thread")])
        #expect(result[key("Loop", "runOwner", [])]?.confinement == [.thread("self.owner")])
    }

    @Test func `a getter that takes a lock is summarized like a function`() {
        let (_, result) = summaries([
            """
            final class Counter {
                private let lock = NSLock()
                private var _count = 0
                var count: Int { lock.withLock { _count } }
            }
            """
        ])
        #expect(result[key("Counter", "count", [])]?.unresolvedCalls == 0)
    }

    @Test func `a protocol requirement is a member of its protocol, never a free function`() {
        let (corpus, _) = summaries([
            """
            protocol Opener { func open(_ path: String) -> Int32 }
            """
        ])
        #expect(!corpus.functionKeys.contains(key(nil, "open", ["_"])))
    }

    @Test
    func `a declared executor test confines through a protocol extension's assertion chain, and nothing is inferred`() {
        let source = """
            public protocol EventLoop: AnyObject { var inEventLoop: Bool { get } }
            extension EventLoop {
                public func assertInEventLoop(file: StaticString = #fileID, line: UInt = #line) {
                    debugOnly { self.preconditionInEventLoop(file: file, line: line) }
                }
                public func preconditionInEventLoop(file: StaticString = #fileID, line: UInt = #line) {
                    precondition(self.inEventLoop, "Not on the expected EventLoop", file: file, line: line)
                }
            }
            @inlinable func debugOnly(_ body: () -> Void) { assert({ body(); return true }()) }
            final class Selector {
                let eventLoop: EventLoop
                init(eventLoop: EventLoop) { self.eventLoop = eventLoop }
                func whenReady() {
                    self.eventLoop.assertInEventLoop()
                    work()
                }
                func work() {}
            }
            """
        let declared = [
            ExecutorTest(
                protocol: "EventLoop",
                requirement: "inEventLoop",
                citation: "https://swiftpackageindex.com/apple/swift-nio/documentation/niocore/eventloop/ineventloop"
            )
        ]
        let program = Program(sources: [("F.swift", source)], executorTests: declared)
        let result = Summaries(program)
        #expect(
            result[key("EventLoop", "preconditionInEventLoop", ["file", "line"])]?.confinement == [.executor("self")]
        )
        #expect(result[key("Selector", "whenReady", [])]?.confinement == [.executor("self.eventLoop")])
        // Undeclared, the same code confines nothing: no contract is inferred from a name.
        let (_, plain) = summaries([source])
        #expect(plain[key("Selector", "whenReady", [])]?.confinement == [])
    }

    @Test func `a project's own withLock on NSLock is summarized from its body`() {
        // swift-package-manager's Basics/NSLock+Extensions.swift, with an unrelated `lock()` elsewhere in the sources.
        let (_, result) = summaries([
            """
            extension NSLock {
                @discardableResult public func withLock<T>(_ body: () throws -> T) rethrows -> T {
                    lock()
                    defer { unlock() }
                    return try body()
                }
            }
            final class FileLock { func lock() {} }
            final class Container {
                private var lock = NSLock()
                func run(_ body: () -> Void) { self.lock.withLock { body() } }
            }
            """
        ])
        #expect(
            result[key("NSLock", "withLock", ["_"])]?.calledClosures[0] == [Region(path: "self", primitive: "nslock")]
        )
        #expect(
            result[key("Container", "run", ["_"])]?.calledClosures[0] == [
                Region(path: "self.lock", primitive: "nslock")
            ]
        )
    }
}
