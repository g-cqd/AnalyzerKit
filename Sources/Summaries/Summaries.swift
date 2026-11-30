import Primitives
import SwiftSyntax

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

    public var description: String {
        switch self {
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
    /// For each parameter, where its value is stored or retained.
    public var stores: [Int: Set<Storage>] = [:]
    /// Where the function's body is confined, by an assertion before anything else it does, or by one in a function
    /// it calls that way (`assertInEventLoop` → `preconditionInEventLoop` → `precondition(inEventLoop)`).
    public var confinement: Set<Domain> = []
    /// The regions it leaves held when it returns (`NIOLock.lock()` leaves its mutex held), by path from its `self`
    /// or from a parameter (`param:mutex`).
    public var acquires: Set<Region> = []
    /// The regions it releases that it did not take (`NIOLock.unlock()`).
    public var releases: Set<Region> = []
    /// The lifetimes it acquires and returns to its caller (``Lifetime`` ids).
    public var returnsLifetimes: Set<String> = []
    /// Calls its facts depend on that resolve to neither a summarized function nor a primitive: nothing above is
    /// claimed through them, and a rule that needs what they do counts the function as inconclusive.
    public var unresolvedCalls: Int = 0

    public init() {}
}

/// The summaries of every function of a ``Corpus``, computed bottom-up to a fixpoint.
///
/// Deterministic: functions are visited in their keys' order, every round recomputes every summary from the previous
/// round's, and the result does not depend on the files' order. A function whose summary still changes after
/// ``maximumRounds`` is reported in ``inconclusive``, with the summary of the last round.
public struct Summaries: Sendable {
    public static let maximumRounds = 32

    public let summaries: [FunctionKey: FunctionSummary]
    /// Functions whose summary did not settle within ``maximumRounds``.
    public let inconclusive: Set<FunctionKey>
    public let rounds: Int

    public init(_ corpus: Corpus) {
        var current: [FunctionKey: FunctionSummary] = [:]
        let keys = corpus.functionKeys
        var changed: Set<FunctionKey> = Set(keys)
        var round = 0
        while !changed.isEmpty, round < Self.maximumRounds {
            round += 1
            var next: [FunctionKey: FunctionSummary] = [:]
            var nowChanged: Set<FunctionKey> = []
            for key in keys {
                guard let declaration = corpus.functions[key] else { continue }
                let summary = BodyWalker.summarize(declaration, corpus: corpus, summaries: current)
                next[key] = summary
                if current[key] != summary { nowChanged.insert(key) }
            }
            current = next
            changed = nowChanged
        }
        summaries = current
        inconclusive = changed
        rounds = round
    }

    public subscript(key: FunctionKey) -> FunctionSummary? { summaries[key] }
}
