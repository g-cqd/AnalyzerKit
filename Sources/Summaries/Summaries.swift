internal import Dispatch
import Primitives
import SwiftSyntax
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A lock or a serial queue, named by the access path that reaches it from the function: `self.lock`,
/// `self._storage.lock`, `local:queue`.
public struct Region: Hashable, Sendable, Comparable, CustomStringConvertible {
    public let path: String
    /// The catalog entry that makes it exclusive (an ``Exclusion`` or a ``SerialQueue`` id).
    public let primitive: String

    public init(path: String, primitive: String) {
        self.path = path
        self.primitive = primitive
    }

    public var description: String { path + " (" + primitive + ")" }
    public static func < (lhs: Region, rhs: Region) -> Bool { lhs.description < rhs.description }
}

/// Where a parameter's value ends up.
public enum Storage: Hashable, Sendable, Comparable, CustomStringConvertible {
    /// In a stored property, by access path from the function's `self` (`self.onFinish`, `self.child.handlers`).
    case member(String)
    /// Kept by a retaining primitive (``Retention``), whose owner is at this access path (`self.button`), or the
    /// process.
    case retained(id: String, owner: String)

    public var description: String {
        switch self {
        case .member(let path): "member " + path
        case .retained(let id, let owner): "retained by " + owner + " (" + id + ")"
        }
    }

    public static func < (lhs: Storage, rhs: Storage) -> Bool { lhs.description < rhs.description }
}

/// Where a function's code is confined to run, by an assertion on every path from its entry.
public enum Domain: Hashable, Sendable, Comparable, CustomStringConvertible {
    case main
    case queue(String)
    case actor(String)
    case lockOwner(String)
    /// The thread whose identity is stored at the path (`self.thread`).
    case thread(String)
    /// The executor of the value at the path, by a requirement of its protocol that tests it (`EventLoop.inEventLoop`):
    /// the code runs on the one executor that value stands for, whatever conforming type it is.
    case executor(String)

    public var description: String {
        switch self {
        case .thread(let path): "thread " + path
        case .executor(let path): "executor " + path
        case .main: "main"
        case .queue(let path): "queue " + path
        case .actor(let path): "actor " + path
        case .lockOwner(let path): "lock " + path
        }
    }

    public static func < (lhs: Domain, rhs: Domain) -> Bool { lhs.description < rhs.description }
}

/// What a function does, reduced to primitives, as its callers see it. Paths are from the function's `self`.
public struct FunctionSummary: Hashable, Sendable {
    /// For each closure parameter it calls, the regions held at every one of those calls: `withStateLock` calls `body`
    /// holding `self.stateLock`. A parameter it never calls is absent.
    public var calledClosures: [Int: Set<Region>] = [:]
    /// The closure parameters it calls before any other effect: an assertion inside the closure confines its caller.
    public var callsClosureFirst: Set<Int> = []
    /// For each parameter, where its value is stored or retained.
    public var stores: [Int: Set<Storage>] = [:]
    /// Where it stores its own `self` (directly, as a closure capturing `self`, through a call that stores the
    /// argument, or through an initializer whose value it stores): each with how it is kept (direct or via a closure)
    /// and the UTF-8 offset of the first statement that does, in its file's active source.
    public var selfStores: [Storage: SelfStore] = [:]

    public struct SelfStore: Hashable, Sendable {
        public let offset: Int
        public let viaClosure: Bool

        public init(offset: Int, viaClosure: Bool) {
            self.offset = offset
            self.viaClosure = viaClosure
        }
    }
    /// Where the function's body is confined, by an assertion before anything else it does, or by one in a function
    /// it calls that way (`assertInEventLoop` → `preconditionInEventLoop` → `precondition(inEventLoop)`).
    public var confinement: Set<Domain> = []
    /// The regions it leaves held when it returns (`NIOLock.lock()` leaves its mutex held), by path from its `self`
    /// or from a parameter (`param:mutex`).
    public var acquires: Set<Region> = []
    /// The regions it releases that it did not take (`NIOLock.unlock()`).
    public var releases: Set<Region> = []
    /// For a function or getter returning a `Bool`, the domain it tests: true exactly when the calling code runs there
    /// (`var inEventLoop: Bool { Thread.current == self.thread }`). A `precondition` or `assert` on it confines.
    public var condition: Domain?
    /// The lifetimes it acquires and returns to its caller (``Lifetime`` ids).
    public var returnsLifetimes: Set<String> = []
    /// Stored properties of `self` this function reads (member paths without `self.`), propagated transitively
    /// through synchronous, non-releasing same-type helpers so condition calls like `if isStillPending(id)` register
    /// as reads of the underlying state.
    public var reads: Set<String> = []
    /// Whether this function executes an `await` directly or calls a function that does.
    public var suspends = false
    /// Calls its facts depend on that resolve to neither a summarized function nor a primitive: nothing above is
    /// claimed through them, and a rule that needs what they do counts the function as inconclusive.
    public var unresolvedCalls: Int = 0

    public init() {}
}

/// The summaries of every function of a ``Program``, computed bottom-up to a fixpoint.
///
/// Deterministic: functions are visited in their keys' order, every round recomputes every summary from the previous
/// round's, and the result does not depend on the files' order. A function whose summary still changes after
/// ``maximumRounds`` is reported in ``inconclusive``, with the summary of the last round.
public struct Summaries: Sendable {
    public static let maximumRounds = 32

    public let summaries: [FunctionKey: FunctionSummary]
    /// For a `private` or `fileprivate` function every reference of which in the sources is a call the summaries
    /// resolved to it, the regions held at every one of those calls: its callers hold them for it (Signal's
    /// `reportErrorWithLock`, called only inside `lock.withLock`). Absent when a caller may be unseen.
    public let heldByCallers: [FunctionKey: Set<Region>]
    /// Functions whose summary did not settle within ``maximumRounds``.
    public let inconclusive: Set<FunctionKey>
    public let rounds: Int
    /// For each round, how many functions it walked and how many files it parsed: what the fixpoint cost.
    public let roundSizes: [(functions: Int, files: Int)]

    /// - Parameter demand: when given, only these functions and the callees their walks reach are summarized (a rule
    ///   that needs few of them pays for those); every other function has no summary.
    public init(_ corpus: Program, demand: [FunctionKey]? = nil) {
        var current: [FunctionKey: FunctionSummary] = [:]
        var dependents: [FunctionKey: Set<FunctionKey>] = [:]
        var calleesOf: [FunctionKey: Set<FunctionKey>] = [:]
        // Round 1 summarizes the initial set and discovers call edges; subsequent rounds propagate in
        // bottom-up SCC level order (Bourdoncle 1993, `CallGraphSCC`) so acyclic call chains settle in one
        // round instead of one round per hop. Within each level, files are walked in parallel reading only
        // committed summaries from lower levels / prior rounds, keeping the fixpoint deterministic.
        var pending = demand.map { Array(Set($0).intersection(corpus.functions.keys)).sorted() } ?? corpus.functionKeys
        var round = 0
        var sizes: [(functions: Int, files: Int)] = []
        // Each function's call sites from its latest walk. A function is walked again only when a callee's summary
        // changed, so its latest walk used its callees' final summaries: these are the final call sites.
        var latestSites: [FunctionKey: [(callee: FunctionKey, held: Set<Region>)]] = [:]
        // Demand tracks which callees have already been queued, so each newly discovered callee is checked once.
        var queued = Set(pending)

        func walkBatch(_ keys: [FunctionKey], reading snapshot: [FunctionKey: FunctionSummary]) -> [Walked] {
            let groups = corpus.byFile(keys)
            sizes.append((keys.count, groups.count))
            return concurrentMap(groups) { group in
                // When only a few functions in a file are pending, slice-parse just those bodies instead of reparsing
                // the whole file; when many are pending, one whole-file parse avoids per-function parser setup.
                let wholeFile: ParsedFile? = group.keys.count > 8 ? corpus.parse(group.path, withLineTable: false) : nil
                return group.keys.compactMap { key -> Walked? in
                    guard let declaration = corpus.functions[key] else { return nil }
                    let body: CodeBlockSyntax?
                    let adjustment: Int
                    if let wholeFile {
                        body = wholeFile.body(of: declaration)
                        adjustment = 0
                    } else if let sliced = corpus.parseBody(of: declaration) {
                        body = sliced.body
                        adjustment = sliced.baseOffset
                    } else {
                        body = nil
                        adjustment = 0
                    }
                    let result = BodyWalker.summarize(
                        declaration,
                        body: body,
                        corpus: corpus,
                        summaries: snapshot,
                        offsetAdjustment: adjustment
                    )
                    return Walked(
                        key: key,
                        summary: result.summary,
                        callees: result.callees,
                        callSites: result.callSites
                    )
                }
            }.flatMap { $0 }
        }

        while !pending.isEmpty, round < Self.maximumRounds {
            round += 1
            // On round 1 we don't know call edges yet: walk everything in one parallel batch.
            // On later rounds, partition `pending` into bottom-up SCC levels and evaluate each level in
            // order so a callee's updated summary is already visible to its callers in the same round.
            // On round 1 we don't know call edges yet: walk everything in one parallel batch.
            // On later rounds, expand `pending` along known `dependents` into bottom-up SCC levels and
            // lazily walk only functions whose callee actually changed (or that started in `pending`).
            // That settles any acyclic call chain of depth d in a single round instead of d rounds.
            var changed: Set<FunctionKey> = []
            var newlyDiscovered: Set<FunctionKey> = []

            func record(_ walked: [Walked], onChange: (FunctionKey) -> Void) {
                for result in walked {
                    latestSites[result.key] = result.callSites
                    calleesOf[result.key] = result.callees
                    for callee in result.callees {
                        dependents[callee, default: []].insert(result.key)
                        if demand != nil, !queued.contains(callee), corpus.functions[callee] != nil {
                            queued.insert(callee)
                            newlyDiscovered.insert(callee)
                        }
                    }
                    if current[result.key] != result.summary {
                        current[result.key] = result.summary
                        changed.insert(result.key)
                        onChange(result.key)
                    } else if current[result.key] == nil {
                        current[result.key] = result.summary
                    }
                }
            }

            if round == 1 {
                let snapshot = current
                record(walkBatch(pending, reading: snapshot)) { _ in }
                var affected: Set<FunctionKey> = []
                for key in changed { affected.formUnion(dependents[key] ?? []) }
                affected.formUnion(newlyDiscovered)
                pending = affected.sorted()
            } else {
                // Expand `pending` upward along known `dependents` into bottom-up SCC levels and lazily walk
                // only functions whose callee actually changed (or that started in `pending`). Any acyclic call
                // chain settles in one round instead of one round per hop.
                var universe = Set(pending)
                var frontier = pending
                while let u = frontier.popLast() {
                    for caller in dependents[u] ?? [] where universe.insert(caller).inserted {
                        frontier.append(caller)
                    }
                }
                let sccs = CallGraphSCC.bottomUp(nodes: Array(universe), callees: calleesOf)
                let levels = CallGraphSCC.levels(components: sccs, callees: calleesOf).map {
                    $0.flatMap { $0 }.sorted()
                }
                var levelOf: [FunctionKey: Int] = [:]
                for (lv, batch) in levels.enumerated() {
                    for k in batch { levelOf[k] = lv }
                }
                var dirty = Set(pending)
                for (lv, batch) in levels.enumerated() {
                    let toWalk = batch.filter { dirty.contains($0) }
                    guard !toWalk.isEmpty else { continue }
                    let snapshot = current
                    record(walkBatch(toWalk, reading: snapshot)) { key in
                        for caller in dependents[key] ?? [] {
                            if let callerLv = levelOf[caller], callerLv > lv {
                                dirty.insert(caller)
                            }
                        }
                    }
                }
                var nextPending: Set<FunctionKey> = []
                for key in changed {
                    let keyLv = levelOf[key] ?? Int.max
                    for caller in dependents[key] ?? [] where (levelOf[caller] ?? -1) <= keyLv {
                        nextPending.insert(caller)
                    }
                }
                nextPending.formUnion(newlyDiscovered)
                pending = nextPending.sorted()
            }
        }
        summaries = current
        inconclusive = round == Self.maximumRounds && !pending.isEmpty ? Set(pending) : []
        rounds = round
        roundSizes = sizes
        // Functions still pending when the rounds ran out are walked once more with the last summaries.
        for (path, keys) in corpus.byFile(inconclusive) {
            let file = corpus.parse(path, withLineTable: false)
            for key in keys {
                guard let declaration = corpus.functions[key] else { continue }
                latestSites[key] =
                    BodyWalker.summarize(
                        declaration,
                        body: file.body(of: declaration),
                        corpus: corpus,
                        summaries: current
                    )
                    .callSites
            }
        }
        var sites: [FunctionKey: [Set<Region>]] = [:]
        for key in latestSites.keys.sorted() {
            for site in latestSites[key] ?? [] { sites[site.callee, default: []].append(site.held) }
        }
        var held: [FunctionKey: Set<Region>] = [:]
        for (key, list) in sites {
            guard let declaration = corpus.functions[key], declaration.isFilePrivate,
                list.count == corpus.references[key.name], var common = list.first
            else { continue }
            for regions in list.dropFirst() { common.formIntersection(regions) }
            held[key] = common
        }
        heldByCallers = held
    }

    public subscript(key: FunctionKey) -> FunctionSummary? { summaries[key] }
}

/// One function's walk in a round.
struct Walked {
    let key: FunctionKey
    let summary: FunctionSummary
    let callees: Set<FunctionKey>
    let callSites: [(callee: FunctionKey, held: Set<Region>)]
}

/// `body` applied to each element on the available cores; the results in the elements' order, so the outcome does not
/// depend on scheduling.
func concurrentMap<Element, Result>(_ elements: [Element], _ body: (Element) -> Result) -> [Result] {
    let slots = Slots<Result>(count: elements.count)
    withoutActuallyEscaping(body) { body in
        // Both are only read: the closure Linux's `concurrentPerform` takes is `@Sendable`.
        let shared = UncheckedSendable(body)
        let inputs = UncheckedSendable(elements)
        DispatchQueue.concurrentPerform(iterations: elements.count) { index in
            slots.set(index, shared.value(inputs.value[index]))
        }
    }
    return slots.values
}

/// Results written by index from several threads, synchronized with `Synchronization.Mutex`.
private final class Slots<Value>: @unchecked Sendable {
    private let storage: Mutex<[UncheckedSendable<Value>?]>

    init(count: Int) { storage = Mutex(Array(repeating: nil, count: count)) }

    func set(_ index: Int, _ value: Value) {
        let wrapped = UncheckedSendable(value)
        storage.withLock { $0[index] = wrapped }
    }

    var values: [Value] {
        storage.withLock { $0 }.map { $0!.value }
    }
}

/// A value read by several threads that never mutate it.
private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
