import Testing

@testable import Summaries

/// Accesses with their sections and dependencies, on the check-then-act shapes the old rules missed or misread.
@Suite struct AccessesTests {
    private func accesses(_ source: String, _ type: String, _ name: String, _ labels: [String] = [])
        -> FunctionAccesses?
    {
        let corpus = Program(sources: [("F.swift", source)])
        return Summaries(corpus).accesses(of: FunctionKey(type: type, name: name, labels: labels), in: corpus)
    }

    /// The writes of `member` that depend on a read of the same state with a boundary on the path between them.
    private func staleWrites(_ result: FunctionAccesses?, _ member: String) -> [Access] {
        guard let result else { return [] }
        return result.accesses.filter { write in
            write.kind == .write && write.member == member
                && write.dependsOn.contains { id in
                    let read = result.accesses[id]
                    return read.overlaps(write) && result.boundaries(from: read, to: write)?.isEmpty == false
                }
        }
    }

    @Test func `a check under one manual lock acquisition and a write under another`() {
        let result = accesses(
            """
            final class Cache {
                private let lock = NSLock()
                private var value: Int?
                func load() -> Int {
                    lock.lock()
                    let cached = value
                    lock.unlock()
                    if let cached { return cached }
                    let computed = 42
                    lock.lock()
                    value = computed
                    lock.unlock()
                    return computed
                }
            }
            """,
            "Cache",
            "load"
        )
        #expect(staleWrites(result, "value").count == 1)
        #expect(result?.boundaries.map(\.kind) == [.release, .release])
    }

    @Test func `the same check and write in one acquisition is not stale`() {
        let result = accesses(
            """
            final class Cache {
                private let lock = NSLock()
                private var value: Int?
                func load() -> Int {
                    lock.withLock {
                        if let cached = value { return cached }
                        value = 42
                        return 42
                    }
                }
            }
            """,
            "Cache",
            "load"
        )
        #expect(staleWrites(result, "value").isEmpty)
    }

    @Test func `two blocks on a serial queue are two sections`() {
        let result = accesses(
            """
            final class Store {
                private let queue = DispatchQueue(label: "store")
                private var items: [Int] = []
                func addIfMissing(_ x: Int) {
                    let present = queue.sync { items.contains(x) }
                    if !present { queue.sync { items.append(x) } }
                }
            }
            """,
            "Store",
            "addIfMissing",
            ["_"]
        )
        #expect(staleWrites(result, "items").count == 1)
    }

    @Test func `os_unfair_lock regions and a check across them`() {
        let result = accesses(
            """
            final class Counter {
                private var lock = os_unfair_lock()
                private var count = 0
                func incrementIfBelow(_ limit: Int) {
                    os_unfair_lock_lock(&lock); let current = count; os_unfair_lock_unlock(&lock)
                    if current < limit { os_unfair_lock_lock(&lock); count = current + 1; os_unfair_lock_unlock(&lock) }
                }
            }
            """,
            "Counter",
            "incrementIfBelow",
            ["_"]
        )
        #expect(staleWrites(result, "count").count == 1)
    }

    @Test func `an await between a check and a write is a boundary`() {
        let result = accesses(
            """
            actor Downloader {
                private var cache: [String: Int] = [:]
                func fetch(_ key: String) async -> Int {
                    if let hit = cache[key] { return hit }
                    let value = await download(key)
                    cache[key] = value
                    return value
                }
                private func download(_ key: String) async -> Int { 1 }
            }
            """,
            "Downloader",
            "fetch",
            ["_"]
        )
        #expect(staleWrites(result, "cache").count == 1)
        #expect(result?.boundaries.map(\.kind) == [.suspension])
    }

    @Test func `a write that re-reads after the boundary, under no stale condition, is current`() {
        let result = accesses(
            """
            @MainActor final class Store {
                private var state = 0
                func handle() async {
                    await work()
                    state = state + 1
                }
                private func work() async {}
            }
            """,
            "Store",
            "handle"
        )
        #expect(staleWrites(result, "state").isEmpty)
    }

    @Test func `a private function whose callers hold the lock starts with it held`() {
        let result = accesses(
            """
            final class Socket {
                private let lock = NSLock()
                private var shouldReport = true
                func fail() { lock.withLock { reportErrorWithLock() } }
                private func reportErrorWithLock() {
                    guard shouldReport else { return }
                    shouldReport = false
                }
            }
            """,
            "Socket",
            "reportErrorWithLock"
        )
        #expect(result?.heldByCallers == [Region(path: "self.lock", primitive: "nslock")])
        #expect(result?.accesses.allSatisfy { !$0.held.isEmpty } == true)
        #expect(staleWrites(result, "shouldReport").isEmpty)
    }

    @Test func `isolated types are actors and types of a global actor`() {
        let program = Program(sources: [
            (
                "F.swift",
                """
                actor A { func f() {} }
                @MainActor final class B { func f() {} }
                @globalActor actor Storage { static let shared = Storage() }
                @Storage final class C { func f() {} }
                final class D { func f() {} }
                """
            )
        ])
        #expect(program.isolation["A"] == "actor")
        #expect(program.isolation["B"] == "MainActor")
        #expect(program.isolation["C"] == "Storage")
        #expect(program.isolation["D"] == nil)
        #expect(program.methods(of: "B") == [FunctionKey(type: "B", name: "f", labels: [])])
    }

    @Test func `an await in a branch that returns is on no path to the write after it`() {
        // WordPress's ImageSaliencyService: coalescing on an in-flight task.
        let result = accesses(
            """
            actor Saliency {
                private var inflight: [String: Task<Int, Never>] = [:]
                func rect(_ url: String) async -> Int {
                    if let existing = inflight[url] {
                        return await existing.value
                    }
                    let task = Task { 1 }
                    inflight[url] = task
                    return await task.value
                }
            }
            """,
            "Saliency",
            "rect",
            ["_"]
        )
        #expect(staleWrites(result, "inflight").isEmpty)
    }

    @Test func `different fields of one stored struct are different state`() {
        let result = accesses(
            """
            actor Coordinator {
                struct State { var marked = false; var reglock = false }
                private var state = State()
                func run() async {
                    if !state.marked {
                        await work()
                        state.reglock = true
                    }
                    if !state.reglock {
                        await work()
                        state.reglock = true
                    }
                }
                private func work() async {}
            }
            """,
            "Coordinator",
            "run"
        )
        #expect(staleWrites(result, "state.reglock").count == 1)
        #expect(result?.accesses.contains { $0.member == "state.marked" } == true)
    }

    @Test func `each switch case starts where the switch does`() {
        // swift-package-manager's AsyncProcess.waitUntilExit: one case unlocks early, another holds the lock to its end.
        let result = accesses(
            """
            final class Process {
                enum State { case idle, done, ready }
                private let stateLock = NSLock()
                private var state = State.idle
                func wait() {
                    self.stateLock.lock()
                    switch self.state {
                    case .done:
                        self.stateLock.unlock()
                    case .ready:
                        defer { self.stateLock.unlock() }
                        self.state = .done
                    case .idle:
                        self.stateLock.unlock()
                    }
                }
            }
            """,
            "Process",
            "wait"
        )
        #expect(staleWrites(result, "state").isEmpty)
        #expect(result?.accesses.first { $0.kind == .write }?.held.isEmpty == false)
    }

    @Test func `a closure's parameter shadows the member of the same name`() {
        let result = accesses(
            """
            final class Manager {
                private let lock = NSLock()
                private var state: [Int: Int] = [:]
                func run(_ apply: (([Int: Int]) -> Void) -> Void) {
                    let busy = lock.withLock { state[1] != nil }
                    apply { state in _ = state[1] }
                    if !busy { lock.withLock { state[1] = 1 } }
                }
            }
            """,
            "Manager",
            "run",
            ["_"]
        )
        // Two reads of self.state (in withLock and in the condition's local), none inside the closure with `state in`.
        #expect(result?.accesses.filter { $0.member == "state" && $0.kind == .read }.count == 1)
    }

    @Test func `a lock that carries its value hands it to the closure, and two acquisitions leave a gap`() {
        // WordPress's EditorDependencyManager: check under one withLock, write under another.
        let result = accesses(
            """
            final class Manager {
                struct State { var tasks: [Int: Int] = [:] }
                private let state = OSAllocatedUnfairLock(initialState: State())
                func prefetch(_ key: Int) {
                    let shouldStart = state.withLock { state -> Bool in
                        if state.tasks[key] != nil { return false }
                        return true
                    }
                    guard shouldStart else { return }
                    state.withLock { state in
                        state.tasks[key] = 1
                    }
                }
            }
            """,
            "Manager",
            "prefetch",
            ["_"]
        )
        #expect(staleWrites(result, "state.tasks").count == 1)
    }

    @Test func `a lock's receiver is a handle, not a read of the state it protects`() {
        let result = accesses(
            """
            final class Holder {
                struct State { var held = 0; var waiter = 0 }
                private let state = Mutex(State())
                func take() {
                    state.withLock { state in state.waiter = 0 }
                }
            }
            """,
            "Holder",
            "take"
        )
        #expect(result?.accesses.map(\.member) == ["state.waiter"])
    }

    @Test func `a re-check where the write is, is a current dependency`() {
        let result = accesses(
            """
            final class Factory {
                private let instances = Mutex([Int: Int]())
                func make(_ key: Int) -> Int {
                    if let cached = instances.withLock({ $0[key] }) { return cached }
                    return instances.withLock { dict in
                        if let existing = dict[key] { return existing }
                        dict[key] = 1
                        return 1
                    }
                }
            }
            """,
            "Factory",
            "make",
            ["_"]
        )
        let write = result?.accesses.first { $0.kind == .write }
        #expect(write.map { !$0.currentDependencies.isEmpty } == true)
    }

    @Test func `a call of the project's own mutating method writes the member it is called on`() {
        // As `items.append(value)` writes `items`, `ledger.record(value)` writes `ledger` when `record` is a
        // `mutating func` of the sources: the check of `ledger` before the await is stale at that write.
        let result = accesses(
            """
            struct Ledger {
                var entries: [Int] = []
                mutating func record(_ value: Int) { entries.append(value) }
                var isEmpty: Bool { entries.isEmpty }
            }
            actor Book {
                var ledger = Ledger()
                func add() async {
                    if ledger.isEmpty {
                        let value = await fetch()
                        ledger.record(value)
                    }
                }
                private func fetch() async -> Int { 1 }
            }
            """,
            "Book",
            "add"
        )
        #expect(staleWrites(result, "ledger").count == 1)
    }

    @Test func `a call of a non-mutating method of the sources writes nothing`() {
        let result = accesses(
            """
            struct Ledger {
                var entries: [Int] = []
                func total() -> Int { entries.count }
                var isEmpty: Bool { entries.isEmpty }
            }
            actor Book {
                var ledger = Ledger()
                var sum = 0
                func add() async {
                    if ledger.isEmpty {
                        _ = await fetch()
                        sum = ledger.total()
                    }
                }
                private func fetch() async -> Int { 1 }
            }
            """,
            "Book",
            "add"
        )
        #expect(staleWrites(result, "ledger").isEmpty)
        #expect(result?.accesses.contains { $0.kind == .write && $0.member == "ledger" } == false)
    }

    @Test func `a write through nested subscripts writes the stored property`() {
        // swift-package-manager's dependenciesCache: checked under one withLock, written under another.
        let result = accesses(
            """
            final class Container {
                private let lock = NSLock()
                private var cache: [String: [Int: Int]] = [:]
                func dependencies(_ id: String, _ filter: Int) -> Int {
                    if let result = (self.lock.withLock { self.cache[id, default: [:]][filter] }) { return result }
                    let result = 1
                    self.lock.withLock { self.cache[id, default: [:]][filter] = result }
                    return result
                }
            }
            """,
            "Container",
            "dependencies",
            ["_", "_"]
        )
        #expect(staleWrites(result, "cache").count == 1)
    }

    @Test func `a project's lock helper releases its lock when the closure returns`() {
        let result = accesses(
            """
            extension NSLock {
                public func withLock<T>(_ body: () throws -> T) rethrows -> T {
                    lock()
                    defer { unlock() }
                    return try body()
                }
            }
            final class Container {
                private let lock = NSLock()
                private var cache: [Int: Int] = [:]
                func get(_ key: Int) -> Int {
                    if let hit = (lock.withLock { cache[key] }) { return hit }
                    lock.withLock { cache[key] = 1 }
                    return 1
                }
            }
            """,
            "Container",
            "get",
            ["_"]
        )
        #expect(staleWrites(result, "cache").count == 1)
        #expect(result?.boundaries.map(\.kind) == [.release, .release])
    }
    @Test func `synchronous helper predicate reads propagate into condition dependencies`() {
        let source = """
            actor Queue {
                private var pending: Set<Int> = []
                private func isStillPending(_ id: Int) -> Bool { pending.contains(id) }
                func process(_ id: Int) async {
                    guard isStillPending(id) else { return }
                    await work()
                    guard isStillPending(id) else { return }
                    pending.remove(id)
                }
                private func work() async {}
            }
            """
        let program = Program(sources: [("Q.swift", source)])
        let summaries = Summaries(program)
        let helperKey = FunctionKey(type: "Queue", name: "isStillPending", labels: ["_"])
        #expect(summaries[helperKey]?.reads == ["pending"])
        #expect(summaries[helperKey]?.suspends == false)
        let processKey = FunctionKey(type: "Queue", name: "process", labels: ["_"])
        let process = summaries.accesses(of: processKey, in: program)!
        let write = process.accesses.first { $0.kind == Access.Kind.write && $0.member == "pending" }!
        // The post-await `guard isStillPending(id)` records a current-section read of `pending`.
        #expect(write.currentDependencies.contains { process.accesses[$0].member == "pending" })
    }

    @Test func `write inside an early-return branch is marked inExitingBranch`() {
        let source = """
            actor Cache {
                private var count = 0
                func fetch() async {
                    if count == 0 {
                        count = 1
                        return
                    }
                    await work()
                    count = 2
                }
                private func work() async {}
            }
            """
        let program = Program(sources: [("C.swift", source)])
        let fetchKey = FunctionKey(type: "Cache", name: "fetch", labels: [])
        let fetch = Summaries(program).accesses(of: fetchKey, in: program)!
        let writes = fetch.accesses.filter { $0.kind == Access.Kind.write }
        #expect(writes.count == 2)
        #expect(writes[0].inExitingBranch == true)
        #expect(writes[1].inExitingBranch == false)
    }

    @Test func `a member named like a getter of the enclosing type is the value's member, not a call of the getter`() {
        let source = """
            import Synchronization
            final class Registry: Sendable {
                private struct Entry { var mailbox: [Int] = [] }
                private let entries = Mutex<[Int: Entry]>([:])
                func take(_ id: Int) -> [Int] {
                    entries.withLock { current in
                        guard var entry = current[id], !entry.mailbox.isEmpty else { return [] }
                        current[id] = entry
                        return []
                    }
                }
                var isEmpty: Bool { entries.withLock(\\.isEmpty) }
            }
            """
        let result = accesses(source, "Registry", "take", ["_"])
        let held: [Bool] = result?.accesses.map { !$0.held.isEmpty } ?? []
        #expect(held == [true, true])
        #expect(staleWrites(result, "entries").isEmpty)
    }

    @Test func `naming a value's member does not run the enclosing type's getter of that name`() {
        let source = """
            final class Queue {
                private var pending: [Int] = []
                var isEmpty: Bool { get async { await Task.yield(); return pending.isEmpty } }
                func drain(_ local: [Int]) -> Int { local.isEmpty ? 0 : local.count }
                func wait() async -> Bool { await isEmpty }
            }
            """
        let program = Program(sources: [("F.swift", source)])
        let summaries = Summaries(program)
        let summary = { (name: String) in program.functions.keys.first { $0.name == name }.flatMap { summaries[$0] } }
        #expect(summary("drain")?.suspends == false)
        #expect(summary("wait")?.suspends == true)
    }

    @Test func `a lock given a key path is held for the call and released after, as with a closure`() {
        let source = """
            import Synchronization
            final class Counter: Sendable {
                private let state = Mutex<[Int]>([])
                var count: Int { state.withLock(\\.count) }
                var first: Int? { state.withLock { $0.first } }
            }
            """
        let program = Program(sources: [("F.swift", source)])
        let summaries = Summaries(program)
        for name in ["count", "first"] {
            let summary = program.functions.keys.first { $0.name == name }.flatMap { summaries[$0] }
            #expect(summary?.releases.isEmpty == true, "\(name)")
            #expect(summary?.acquires.isEmpty == true, "\(name)")
        }
    }
}
