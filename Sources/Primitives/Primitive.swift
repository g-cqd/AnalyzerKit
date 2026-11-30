/// What the analyzers know of the platform's primitives: the calls whose meaning no source in a project shows, because
/// their bodies are in the SDK or the standard library. Every other function is understood from its body, reduced to
/// these (function summaries); a call to neither is unknown, and a rule that needs it reports nothing.
///
/// Each entry states one behaviour the platform documents, cites where, and is tested: a rule built on the catalog is
/// only as right as the entry, so an entry never guesses.

/// A declaration of the SDK or the standard library, as a call names it.
public struct Symbol: Hashable, Sendable, Comparable, CustomStringConvertible {
    /// The type the declaration is a member of (`NSLock`, `UnsafeMutablePointer`); nil for a free function.
    public let type: String?
    /// The base name (`lock`, `allocate`, `os_unfair_lock_lock`; `init` for an initializer).
    public let name: String
    /// The argument labels, `_` for none; nil when every overload of the name has the behaviour.
    public let labels: [String]?
    /// Whether it is a static member (`UnsafeMutablePointer.allocate`), called on the type.
    public let isStatic: Bool

    public init(_ type: String?, _ name: String, labels: [String]? = nil, isStatic: Bool = false) {
        self.type = type
        self.name = name
        self.labels = labels
        self.isStatic = isStatic
    }

    /// A free function.
    public static func function(_ name: String, labels: [String]? = nil) -> Symbol {
        Symbol(nil, name, labels: labels)
    }

    public var description: String {
        let base = (type.map { $0 + "." } ?? "") + name
        guard let labels else { return base }
        return base + "(" + labels.map { $0 + ":" }.joined() + ")"
    }

    public static func < (lhs: Symbol, rhs: Symbol) -> Bool { lhs.description < rhs.description }
}

/// The value a call's behaviour is about.
public enum Subject: Hashable, Sendable, CustomStringConvertible {
    /// What the call returns.
    case result
    /// What the call is made on (`lock` in `lock.lock()`).
    case receiver
    /// The argument at this position, counted from 0 (`&lock` in `os_unfair_lock_lock(&lock)`).
    case argument(Int)
    /// The argument with this label (`handler:` in `addObserver(forName:object:queue:using:)`).
    case labeled(String)
    /// A process-wide owner: the run loop, the notification center, the concurrency runtime.
    case process

    public var description: String {
        switch self {
        case .result: "result"
        case .receiver: "receiver"
        case .argument(let index): "argument \(index)"
        case .labeled(let label): "\(label):"
        case .process: "process"
        }
    }
}

/// What happens when a lifetime is not ended.
public enum Consequence: String, Hashable, Sendable {
    /// The resource stays held until the process ends.
    case leak
    /// The process traps (a semaphore freed below its starting value).
    case crash
    /// Every later acquisition waits forever.
    case deadlock
}

/// A resource the program must end itself: an acquisition, and the calls that end it.
public struct Lifetime: Hashable, Sendable {
    public let id: String
    public let acquire: [Symbol]
    /// What holds the resource: the result (a descriptor), the receiver (`url` of
    /// `startAccessingSecurityScopedResource`), an argument (the buffer of `CVPixelBufferLockBaseAddress`).
    public let held: Subject
    /// The calls that end it, on `released` of each: `close(fd)`, `pointer.deallocate()`.
    public let release: [Symbol]
    /// What the releasing call names the resource by.
    public let released: Subject
    /// Whether the deinitialization of the value ends it (`FileHandle` closes its descriptor): then losing the value is
    /// no obligation, and no rule reports it.
    public let endsOnDeinit: Bool
    /// A precondition the rules apply before calling an unended lifetime a finding (see ``Scope``).
    public let scope: Scope
    public let consequence: Consequence
    /// Where the platform documents it.
    public let citation: String

    /// When an unended lifetime is the function's fault.
    public enum Scope: Hashable, Sendable {
        /// Wherever it is acquired.
        case any
        /// Only when the held value is created in the same function: a member semaphore waited on here may be signalled
        /// by another method by design.
        case localValue
    }

    public init(
        _ id: String,
        acquire: [Symbol],
        held: Subject,
        release: [Symbol],
        released: Subject,
        endsOnDeinit: Bool = false,
        scope: Scope = .any,
        consequence: Consequence = .leak,
        citation: String
    ) {
        self.id = id
        self.acquire = acquire
        self.held = held
        self.release = release
        self.released = released
        self.endsOnDeinit = endsOnDeinit
        self.scope = scope
        self.consequence = consequence
        self.citation = citation
    }
}

/// A call that keeps a strong reference to one of its values until something ends it.
public struct Retention: Hashable, Sendable {
    public let id: String
    public let call: Symbol
    /// The value kept: a closure argument, a delegate, a target.
    public let retained: Subject
    /// What keeps it: the receiver (`button` keeps its `UIAction`), the result (`AnyCancellable`), the process (the
    /// notification center keeps the block).
    public let owner: Subject
    /// The calls that end the retention; empty when only the owner's deinitialization does.
    public let until: [Symbol]
    public let citation: String

    public init(_ id: String, call: Symbol, retained: Subject, owner: Subject, until: [Symbol] = [], citation: String) {
        self.id = id
        self.call = call
        self.retained = retained
        self.owner = owner
        self.until = until
        self.citation = citation
    }
}

/// A primitive of mutual exclusion: code between its acquisition and release, or inside its scoped closure, runs on
/// one thread at a time with respect to the same lock.
public struct Exclusion: Hashable, Sendable {
    public let id: String
    /// The type of the lock value; nil for a lock named by an argument of free functions (`os_unfair_lock_lock(&l)`).
    public let lockType: String?
    public let acquire: [Symbol]
    public let release: [Symbol]
    /// Calls that hold the lock for the closure they are given (`withLock`), by the closure's position.
    public let scoped: [Symbol]
    /// What names the lock in the calls above.
    public let lock: Subject
    /// Whether a thread that holds it may acquire it again (`NSRecursiveLock`).
    public let reentrant: Bool
    /// Whether its scoped calls give the closure the value the lock protects (`Mutex.withLock { (state: inout State)
    /// in … }`): the closure's first parameter is then the lock's storage, not a value of its own.
    public let passesValue: Bool
    public let citation: String

    public init(
        _ id: String,
        lockType: String?,
        acquire: [Symbol] = [],
        release: [Symbol] = [],
        scoped: [Symbol] = [],
        lock: Subject,
        reentrant: Bool = false,
        passesValue: Bool = false,
        citation: String
    ) {
        self.id = id
        self.lockType = lockType
        self.acquire = acquire
        self.release = release
        self.scoped = scoped
        self.lock = lock
        self.reentrant = reentrant
        self.passesValue = passesValue
        self.citation = citation
    }
}

/// A call that traps unless the code runs where it says: on a queue, on the main actor, holding a lock. Code after it
/// in the same function is confined there.
public struct Confinement: Hashable, Sendable {
    public let id: String
    public let call: Symbol
    /// What it confines to.
    public let to: Domain
    public let citation: String

    /// Where code may run.
    public enum Domain: Hashable, Sendable {
        /// The main thread, the main actor.
        case main
        /// The queue named by the argument.
        case queue(Subject)
        /// The actor the call is made on.
        case actor(Subject)
        /// Holding the lock named by the subject.
        case lockOwner(Subject)
    }

    public init(_ id: String, call: Symbol, to: Domain, citation: String) {
        self.id = id
        self.call = call
        self.to = to
        self.citation = citation
    }
}

/// A value that identifies the calling thread (`Thread.current`, `pthread_self()`).
public struct ThreadIdentity: Hashable, Sendable {
    public let id: String
    public let value: Symbol
    public let citation: String

    public init(_ id: String, value: Symbol, citation: String) {
        self.id = id
        self.value = value
        self.citation = citation
    }
}

/// A call that runs its closure at once with a pointer into a value's storage: the closure's first parameter is that
/// storage, so a lock taken through the pointer is the value's (`ManagedBuffer.withUnsafeMutablePointerToElements`).
public struct Projection: Hashable, Sendable {
    public let id: String
    public let call: Symbol
    /// Whose storage the pointer reaches.
    public let of: Subject
    /// The part of it, appended to its access path (`elements`, `header`); nil for the value itself.
    public let part: String?
    public let citation: String

    public init(_ id: String, call: Symbol, of: Subject, part: String?, citation: String) {
        self.id = id
        self.call = call
        self.of = of
        self.part = part
        self.citation = citation
    }
}

/// A dispatch queue that runs one block at a time: `DispatchQueue(label:)` without `.concurrent` in its attributes, and
/// `DispatchQueue.main`. A block it runs with `sync` or `async` excludes the others it runs.
public struct SerialQueue: Hashable, Sendable {
    public let id: String
    /// Initializers that make a serial queue unless their `attributes:` contains `.concurrent`.
    public let initializers: [Symbol]
    /// Values that are always serial queues.
    public let constants: [Symbol]
    /// The calls that run a block on the queue, by the block's label or position.
    public let runs: [Symbol]
    public let citation: String

    public init(_ id: String, initializers: [Symbol], constants: [Symbol], runs: [Symbol], citation: String) {
        self.id = id
        self.initializers = initializers
        self.constants = constants
        self.runs = runs
        self.citation = citation
    }
}
