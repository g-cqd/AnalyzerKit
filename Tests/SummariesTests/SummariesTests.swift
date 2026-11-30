import Primitives
import Testing

@testable import Summaries

/// Summaries computed from bodies, on the code the name heuristics only matched by coincidence.
@Suite struct SummariesTests {
    private func summaries(_ sources: [String]) -> (Corpus, Summaries) {
        let corpus = Corpus(sources: sources.enumerated().map { ("F\($0.offset).swift", $0.element) })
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
}
