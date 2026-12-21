/// The catalog of primitives (see ``Symbol``): what the platform documents about the calls whose bodies no project
/// shows. Versioned: a change to an entry changes ``Catalog/version``, which the analyzers put in their cache keys and
/// reports, so a result always says which catalog decided it.
public enum Catalog {
    /// Bumped with every change to an entry.
    public static let version = 4

    // MARK: - Lifetimes

    public static let lifetimes: [Lifetime] = [
        Lifetime(
            "unsafe-allocation",
            acquire: [
                Symbol("UnsafeMutablePointer", "allocate", labels: ["capacity"], isStatic: true),
                Symbol("UnsafeMutableBufferPointer", "allocate", labels: ["capacity"], isStatic: true),
                Symbol("UnsafeMutableRawPointer", "allocate", labels: ["byteCount", "alignment"], isStatic: true),
                Symbol(
                    "UnsafeMutableRawBufferPointer",
                    "allocate",
                    labels: ["byteCount", "alignment"],
                    isStatic: true
                ),
            ],
            held: .result,
            release: [
                Symbol("UnsafeMutablePointer", "deallocate", labels: []),
                Symbol("UnsafeMutableBufferPointer", "deallocate", labels: []),
                Symbol("UnsafeMutableRawPointer", "deallocate", labels: []),
                Symbol("UnsafeMutableRawBufferPointer", "deallocate", labels: []),
            ],
            released: .receiver,
            citation: "https://developer.apple.com/documentation/swift/unsafemutablepointer/allocate(capacity:)"
        ),
        Lifetime(
            "unmanaged-retain",
            acquire: [Symbol("Unmanaged", "passRetained", labels: ["_"], isStatic: true)],
            held: .result,
            release: [
                Symbol("Unmanaged", "release", labels: []), Symbol("Unmanaged", "takeRetainedValue", labels: []),
            ],
            released: .receiver,
            citation: "https://developer.apple.com/documentation/swift/unmanaged/passretained(_:)"
        ),
        Lifetime(
            "file-descriptor",
            acquire: [
                .function("open"), .function("openat"), .function("socket"), .function("accept"), .function("dup"),
                .function("dup2"), .function("creat"), .function("mkstemp"), .function("shm_open"),
                Symbol("FileDescriptor", "open", isStatic: true),
            ],
            held: .result,
            release: [.function("close"), Symbol("FileDescriptor", "close", labels: [])],
            released: .argument(0),
            citation:
                "https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/open.2.html"
        ),
        posixHandle(
            "file-stream",
            acquire: [.function("fopen"), .function("fdopen"), .function("popen"), .function("tmpfile")],
            release: [.function("fclose"), .function("pclose")],
            page: "man3/fopen.3"
        ),
        posixHandle(
            "directory-stream",
            acquire: [.function("opendir"), .function("fdopendir")],
            release: [.function("closedir")],
            page: "man3/opendir.3"
        ),
        posixHandle("memory-map", acquire: [.function("mmap")], release: [.function("munmap")], page: "man2/mmap.2"),
        Lifetime(
            "security-scoped-resource",
            acquire: [Symbol("URL", "startAccessingSecurityScopedResource", labels: [])],
            held: .receiver,
            release: [Symbol("URL", "stopAccessingSecurityScopedResource", labels: [])],
            released: .receiver,
            citation: "https://developer.apple.com/documentation/foundation/url/startaccessingsecurityscopedresource()"
        ),
        Lifetime(
            "semaphore-balance",
            acquire: [Symbol("DispatchSemaphore", "wait")],
            held: .receiver,
            release: [Symbol("DispatchSemaphore", "signal", labels: [])],
            released: .receiver,
            scope: .localValue,
            consequence: .crash,
            citation: "https://github.com/apple/swift-corelibs-libdispatch/blob/main/src/semaphore.c"
        ),
        Lifetime(
            "dispatch-group-balance",
            acquire: [Symbol("DispatchGroup", "enter", labels: [])],
            held: .receiver,
            release: [Symbol("DispatchGroup", "leave", labels: [])],
            released: .receiver,
            scope: .localValue,
            consequence: .crash,
            citation: "https://developer.apple.com/documentation/dispatch/dispatchgroup/enter()"
        ),
        Lifetime(
            "background-task",
            acquire: [Symbol("UIApplication", "beginBackgroundTask")],
            held: .result,
            release: [Symbol("UIApplication", "endBackgroundTask", labels: ["_"])],
            released: .argument(0),
            citation:
                "https://developer.apple.com/documentation/uikit/uiapplication/beginbackgroundtask(expirationhandler:)"
        ),
        // Changes take effect at the outermost commit: a configuration never committed leaves the session in it, and the
        // next `beginConfiguration()` nests inside.
        Lifetime(
            "capture-session-configuration",
            acquire: [Symbol("AVCaptureSession", "beginConfiguration", labels: [])],
            held: .receiver,
            release: [Symbol("AVCaptureSession", "commitConfiguration", labels: [])],
            released: .receiver,
            citation: "https://developer.apple.com/documentation/avfoundation/avcapturesession/beginconfiguration()"
        ),
        // "You must call unlockForConfiguration() when you are done", once the lock was obtained.
        Lifetime(
            "capture-device-configuration-lock",
            acquire: [Symbol("AVCaptureDevice", "lockForConfiguration", labels: [])],
            held: .receiver,
            release: [Symbol("AVCaptureDevice", "unlockForConfiguration", labels: [])],
            released: .receiver,
            consequence: .deadlock,
            citation: "https://developer.apple.com/documentation/avfoundation/avcapturedevice/lockforconfiguration()"
        ),
        Lifetime(
            "pixel-buffer-base-address",
            acquire: [.function("CVPixelBufferLockBaseAddress", labels: ["_", "_"])],
            held: .argument(0),
            release: [.function("CVPixelBufferUnlockBaseAddress", labels: ["_", "_"])],
            released: .argument(0),
            citation: "https://developer.apple.com/documentation/corevideo/cvpixelbufferlockbaseaddress(_:_:)"
        ),
        Lifetime(
            "lock-held",
            acquire: [Symbol("NSLock", "lock", labels: []), Symbol("NSRecursiveLock", "lock", labels: [])],
            held: .receiver,
            release: [Symbol("NSLock", "unlock", labels: []), Symbol("NSRecursiveLock", "unlock", labels: [])],
            released: .receiver,
            consequence: .deadlock,
            citation: "https://developer.apple.com/documentation/foundation/nslock"
        ),
        heldLock(
            "unfair-lock-held",
            acquire: "os_unfair_lock_lock",
            release: "os_unfair_lock_unlock",
            citation: "https://developer.apple.com/documentation/os/1646466-os_unfair_lock_lock"
        ),
        heldLock(
            "pthread-mutex-held",
            acquire: "pthread_mutex_lock",
            release: "pthread_mutex_unlock",
            citation: manPage("man3/pthread_mutex_lock.3")
        ),
        heldLock(
            "objc-sync-held",
            acquire: "objc_sync_enter",
            release: "objc_sync_exit",
            citation: "https://developer.apple.com/documentation/objectivec/1418722-objc_sync_enter"
        ),
        // Not an obligation: FileHandle's initializers from a URL or a path make a handle that closes its descriptor
        // when it is deinitialized. Listed so that no rule takes it for an unknown resource.
        Lifetime(
            "file-handle",
            acquire: [
                Symbol("FileHandle", "init", labels: ["forReadingFrom"]),
                Symbol("FileHandle", "init", labels: ["forWritingTo"]),
                Symbol("FileHandle", "init", labels: ["forUpdating"]),
                Symbol("FileHandle", "init", labels: ["forReadingAtPath"]),
                Symbol("FileHandle", "init", labels: ["forWritingAtPath"]),
                Symbol("FileHandle", "init", labels: ["forUpdatingAtPath"]),
            ],
            held: .result,
            release: [Symbol("FileHandle", "close", labels: [])],
            released: .receiver,
            endsOnDeinit: true,
            citation:
                "https://developer.apple.com/documentation/foundation/filehandle/init(filedescriptor:closeondealloc:)"
        ),
    ]

    // MARK: - Retentions

    public static let retentions: [Retention] = [
        Retention(
            "control-action",
            call: Symbol("UIControl", "addAction", labels: ["_", "for"]),
            retained: .argument(0),
            owner: .receiver,
            until: [Symbol("UIControl", "removeAction", labels: ["_", "for"])],
            citation: "https://developer.apple.com/documentation/uikit/uicontrol/addaction(_:for:)"
        ),
        Retention(
            "action-handler",
            call: Symbol("UIAction", "init"),
            retained: .labeled("handler"),
            owner: .result,
            citation:
                "https://developer.apple.com/documentation/uikit/uiaction/init(title:image:identifier:discoverabilitytitle:attributes:state:handler:)"
        ),
        Retention(
            "notification-block",
            call: Symbol("NotificationCenter", "addObserver", labels: ["forName", "object", "queue", "using"]),
            retained: .labeled("using"),
            owner: .process,
            until: [Symbol("NotificationCenter", "removeObserver", labels: ["_"])],
            citation:
                "https://developer.apple.com/documentation/foundation/notificationcenter/addobserver(forname:object:queue:using:)"
        ),
        Retention(
            "timer-block",
            call: Symbol("Timer", "scheduledTimer", labels: ["withTimeInterval", "repeats", "block"], isStatic: true),
            retained: .labeled("block"),
            owner: .process,
            until: [Symbol("Timer", "invalidate", labels: [])],
            citation:
                "https://developer.apple.com/documentation/foundation/timer/scheduledtimer(withtimeinterval:repeats:block:)"
        ),
        Retention(
            "timer-target",
            call: Symbol(
                "Timer",
                "scheduledTimer",
                labels: ["timeInterval", "target", "selector", "userInfo", "repeats"],
                isStatic: true
            ),
            retained: .labeled("target"),
            owner: .process,
            until: [Symbol("Timer", "invalidate", labels: [])],
            citation:
                "https://developer.apple.com/documentation/foundation/timer/scheduledtimer(timeinterval:target:selector:userinfo:repeats:)"
        ),
        Retention(
            "display-link-target",
            call: Symbol("CADisplayLink", "init", labels: ["target", "selector"]),
            retained: .labeled("target"),
            owner: .result,
            until: [Symbol("CADisplayLink", "invalidate", labels: [])],
            citation: "https://developer.apple.com/documentation/quartzcore/cadisplaylink/init(target:selector:)"
        ),
        Retention(
            "dispatch-source-handler",
            call: Symbol("DispatchSourceProtocol", "setEventHandler"),
            retained: .labeled("handler"),
            owner: .receiver,
            until: [Symbol("DispatchSourceProtocol", "cancel", labels: [])],
            citation:
                "https://developer.apple.com/documentation/dispatch/dispatchsourceprotocol/seteventhandler(qos:flags:handler:)"
        ),
        Retention(
            "stream-termination",
            call: Symbol("AsyncStream.Continuation", "onTermination"),
            retained: .argument(0),
            owner: .receiver,
            citation: "https://developer.apple.com/documentation/swift/asyncstream/continuation/ontermination"
        ),
        Retention(
            "url-session-delegate",
            call: Symbol("URLSession", "init", labels: ["configuration", "delegate", "delegateQueue"]),
            retained: .labeled("delegate"),
            owner: .result,
            until: [
                Symbol("URLSession", "invalidateAndCancel", labels: []),
                Symbol("URLSession", "finishTasksAndInvalidate", labels: []),
            ],
            citation:
                "https://developer.apple.com/documentation/foundation/urlsession/init(configuration:delegate:delegatequeue:)"
        ),
        Retention(
            "publisher-sink",
            call: Symbol("Publisher", "sink"),
            retained: .argument(0),
            owner: .result,
            until: [Symbol("AnyCancellable", "cancel", labels: [])],
            citation: "https://developer.apple.com/documentation/combine/publisher/sink(receivevalue:)"
        ),
        Retention(
            "publisher-assign",
            call: Symbol("Publisher", "assign", labels: ["to", "on"]),
            retained: .labeled("on"),
            owner: .result,
            until: [Symbol("AnyCancellable", "cancel", labels: [])],
            citation: "https://developer.apple.com/documentation/combine/publisher/assign(to:on:)"
        ),
        Retention(
            "key-value-observation",
            call: Symbol("NSObject", "observe", labels: ["_", "options", "changeHandler"]),
            retained: .labeled("changeHandler"),
            owner: .result,
            until: [Symbol("NSKeyValueObservation", "invalidate", labels: [])],
            citation: "https://developer.apple.com/documentation/swift/using-key-value-observing-in-swift"
        ),
        Retention(
            "task-operation",
            call: Symbol("Task", "init"),
            retained: .argument(0),
            owner: .process,
            citation: "https://developer.apple.com/documentation/swift/task/init(priority:operation:)"
        ),
    ]

    // MARK: - Mutual exclusion

    public static let exclusions: [Exclusion] = [
        nsLocking(
            "nslock",
            type: "NSLock",
            reentrant: false,
            citation: "https://developer.apple.com/documentation/foundation/nslocking/withlock(_:)"
        ),
        nsLocking(
            "nsrecursivelock",
            type: "NSRecursiveLock",
            reentrant: true,
            citation: "https://developer.apple.com/documentation/foundation/nsrecursivelock"
        ),
        nsLocking(
            "nscondition",
            type: "NSCondition",
            reentrant: false,
            citation: "https://developer.apple.com/documentation/foundation/nscondition"
        ),
        pairedFunctions(
            "os-unfair-lock",
            acquire: "os_unfair_lock_lock",
            release: "os_unfair_lock_unlock",
            reentrant: false,
            citation: "https://developer.apple.com/documentation/os/1646466-os_unfair_lock_lock"
        ),
        Exclusion(
            "os-allocated-unfair-lock",
            lockType: "OSAllocatedUnfairLock",
            acquire: [Symbol("OSAllocatedUnfairLock", "lock", labels: [])],
            release: [Symbol("OSAllocatedUnfairLock", "unlock", labels: [])],
            scoped: [
                Symbol("OSAllocatedUnfairLock", "withLock", labels: ["_"]),
                Symbol("OSAllocatedUnfairLock", "withLockUnchecked", labels: ["_"]),
            ],
            lock: .receiver,
            passesValue: true,
            citation: "https://developer.apple.com/documentation/os/osallocatedunfairlock"
        ),
        Exclusion(
            "mutex",
            lockType: "Mutex",
            scoped: [
                Symbol("Mutex", "withLock", labels: ["_"]), Symbol("Mutex", "withLockIfAvailable", labels: ["_"]),
            ],
            lock: .receiver,
            passesValue: true,
            citation: "https://developer.apple.com/documentation/synchronization/mutex"
        ),
        // @dl:disable near-clone -- Lock and Locked share the Mutex scoped-lock shape
        Exclusion(
            "aemi-lock",
            lockType: "Lock",
            scoped: [
                Symbol("Lock", "withLock", labels: ["_"]), Symbol("Lock", "withLockIfAvailable", labels: ["_"]),
            ],
            lock: .receiver,
            passesValue: true,
            citation: "https://github.com/g-cqd/Aemi"
        ),
        // @dl:disable near-clone -- Locked is the copyable reference counterpart to Lock
        Exclusion(
            "aemi-locked",
            lockType: "Locked",
            scoped: [
                Symbol("Locked", "withLock", labels: ["_"]), Symbol("Locked", "withLockIfAvailable", labels: ["_"]),
            ],
            lock: .receiver,
            passesValue: true,
            citation: "https://github.com/g-cqd/Aemi"
        ),
        pairedFunctions(
            "pthread-mutex",
            acquire: "pthread_mutex_lock",
            release: "pthread_mutex_unlock",
            reentrant: false,
            citation: manPage("man3/pthread_mutex_lock.3")
        ),
        pairedFunctions(
            "objc-sync",
            acquire: "objc_sync_enter",
            release: "objc_sync_exit",
            reentrant: true,
            citation: "https://developer.apple.com/documentation/objectivec/1418722-objc_sync_enter"
        ),
    ]

    // MARK: - Serial queues

    public static let serialQueues: [SerialQueue] = [
        SerialQueue(
            "dispatch-serial-queue",
            initializers: [Symbol("DispatchQueue", "init")],
            constants: [Symbol("DispatchQueue", "main", isStatic: true)],
            runs: [Symbol("DispatchQueue", "sync"), Symbol("DispatchQueue", "async")],
            citation: "https://developer.apple.com/documentation/dispatch/dispatchqueue/attributes"
        )
    ]

    // MARK: - Calls with no effect on program state

    /// Free functions of the standard library that read nothing and write nothing a rule tracks: they check, trap or
    /// convert. A call of one is resolved (not unknown), and claims no effect. A declaration of the same name in the
    /// sources shadows it.
    public static let inert: Set<String> = [
        "assert", "assertionFailure", "precondition", "preconditionFailure", "fatalError", "print", "debugPrint",
        "dump", "min", "max", "abs", "type", "MemoryLayout", "numericCast", "unsafeBitCast", "withExtendedLifetime",
        "zip", "stride", "repeatElement", "swap",
    ]

    /// Where ``inert`` is documented.
    public static let inertCitation = "https://developer.apple.com/documentation/swift/swift-standard-library"

    // MARK: - Mutation of values

    /// Methods that mutate the value they are called on: `items.append(x)` writes `items`. Typed: a call on a value
    /// whose type is not stated or known matches none.
    public static let mutations: [Symbol] = {
        let array = [
            "append", "insert", "remove", "removeAll", "removeFirst", "removeLast", "removeSubrange", "replaceSubrange",
            "sort", "reverse", "shuffle", "swapAt", "popLast", "reserveCapacity",
        ]
        let set = [
            "insert", "remove", "removeAll", "removeFirst", "update", "formUnion", "formIntersection",
            "formSymmetricDifference", "subtract", "reserveCapacity",
        ]
        let dictionary = ["updateValue", "removeValue", "removeAll", "merge", "reserveCapacity"]
        return array.map { Symbol("Array", $0) } + set.map { Symbol("Set", $0) }
            + dictionary.map { Symbol("Dictionary", $0) }
    }()

    /// Where ``mutations`` are documented.
    public static let mutationsCitation = "https://developer.apple.com/documentation/swift/rangereplaceablecollection"

    // MARK: - Thread identity

    /// Values that identify the calling thread: compared for equality with a stored identity, they test whether code
    /// runs on that thread (``Confinement``).
    public static let threadIdentities: [ThreadIdentity] = [
        ThreadIdentity(
            "thread-current",
            value: Symbol("Thread", "current", isStatic: true),
            citation: "https://developer.apple.com/documentation/foundation/thread/current"
        ),
        ThreadIdentity(
            "pthread-self",
            value: .function("pthread_self", labels: []),
            citation:
                "https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man3/pthread_self.3.html"
        ),
    ]

    /// `pthread_equal(a, b)`: non-zero when `a` and `b` identify the same thread.
    public static let threadEquality = Symbol(nil, "pthread_equal", labels: ["_", "_"])

    // MARK: - Projections

    public static let projections: [Projection] = [
        Projection(
            "managed-buffer-elements",
            call: Symbol("ManagedBuffer", "withUnsafeMutablePointerToElements", labels: ["_"]),
            of: .receiver,
            part: "elements",
            citation:
                "https://developer.apple.com/documentation/swift/managedbuffer/withunsafemutablepointertoelements(_:)"
        ),
        Projection(
            "managed-buffer-header",
            call: Symbol("ManagedBuffer", "withUnsafeMutablePointerToHeader", labels: ["_"]),
            of: .receiver,
            part: "header",
            citation:
                "https://developer.apple.com/documentation/swift/managedbuffer/withunsafemutablepointertoheader(_:)"
        ),
        Projection(
            "pointer-to-value",
            call: .function("withUnsafeMutablePointer", labels: ["to", "_"]),
            of: .labeled("to"),
            part: nil,
            citation: "https://developer.apple.com/documentation/swift/withunsafemutablepointer(to:_:)-8jdmj"
        ),
        Projection(
            "raw-pointer-to-value",
            call: .function("withUnsafeMutableBytes", labels: ["of", "_"]),
            of: .labeled("of"),
            part: nil,
            citation: "https://developer.apple.com/documentation/swift/withunsafemutablebytes(of:_:)-4oxx2"
        ),
    ]

    // MARK: - Confinement

    public static let confinements: [Confinement] = [
        Confinement(
            "dispatch-precondition",
            call: .function("dispatchPrecondition", labels: ["condition"]),
            to: .queue(.labeled("condition")),
            citation: "https://developer.apple.com/documentation/dispatch/dispatchprecondition(condition:)"
        ),
        Confinement(
            "main-actor-assert",
            call: Symbol("MainActor", "assertIsolated", isStatic: true),
            to: .main,
            citation: "https://developer.apple.com/documentation/swift/mainactor/assertisolated(_:file:line:)"
        ),
        Confinement(
            "main-actor-precondition",
            call: Symbol("MainActor", "preconditionIsolated", isStatic: true),
            to: .main,
            citation: "https://developer.apple.com/documentation/swift/mainactor/preconditionisolated(_:file:line:)"
        ),
        Confinement(
            "main-actor-assume",
            call: Symbol("MainActor", "assumeIsolated", isStatic: true),
            to: .main,
            citation: "https://developer.apple.com/documentation/swift/mainactor/assumeisolated(_:file:line:)"
        ),
        Confinement(
            "actor-assert",
            call: Symbol("Actor", "assertIsolated"),
            to: .actor(.receiver),
            citation: "https://developer.apple.com/documentation/swift/actor/assertisolated(_:file:line:)"
        ),
        Confinement(
            "actor-precondition",
            call: Symbol("Actor", "preconditionIsolated"),
            to: .actor(.receiver),
            citation: "https://developer.apple.com/documentation/swift/actor/preconditionisolated(_:file:line:)"
        ),
        Confinement(
            "unfair-lock-owner",
            call: .function("os_unfair_lock_assert_owner", labels: ["_"]),
            to: .lockOwner(.argument(0)),
            citation: "https://developer.apple.com/documentation/os/1646492-os_unfair_lock_assert_owner"
        ),
        Confinement(
            "main-thread-condition",
            call: Symbol("Thread", "isMainThread", isStatic: true),
            to: .main,
            citation: "https://developer.apple.com/documentation/foundation/thread/ismainthread"
        ),
    ]

    // MARK: - Shapes

    /// A page of the iOS manual pages.
    static func manPage(_ page: String) -> String {
        "https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/" + page
            + ".html"
    }

    /// A C library handle: returned by `acquire`, ended by passing it to `release`.
    static func posixHandle(_ id: String, acquire: [Symbol], release: [Symbol], page: String) -> Lifetime {
        Lifetime(id, acquire: acquire, held: .result, release: release, released: .argument(0), citation: manPage(page))
    }

    /// A lock taken and released by free functions on its address: still held at a path out, every later
    /// acquisition waits forever.
    static func heldLock(_ id: String, acquire: String, release: String, citation: String) -> Lifetime {
        Lifetime(
            id,
            acquire: [.function(acquire, labels: ["_"])],
            held: .argument(0),
            release: [.function(release, labels: ["_"])],
            released: .argument(0),
            consequence: .deadlock,
            citation: citation
        )
    }

    /// A Foundation lock (`NSLocking`): `lock()` and `unlock()` on it, or `withLock` around a closure.
    static func nsLocking(_ id: String, type: String, reentrant: Bool, citation: String) -> Exclusion {
        Exclusion(
            id,
            lockType: type,
            acquire: [Symbol(type, "lock", labels: [])],
            release: [Symbol(type, "unlock", labels: [])],
            scoped: [Symbol("NSLocking", "withLock", labels: ["_"])],
            lock: .receiver,
            reentrant: reentrant,
            citation: citation
        )
    }

    /// A lock taken and released by free functions on its address.
    static func pairedFunctions(
        _ id: String,
        acquire: String,
        release: String,
        reentrant: Bool,
        citation: String
    ) -> Exclusion {
        Exclusion(
            id,
            lockType: nil,
            acquire: [.function(acquire, labels: ["_"])],
            release: [.function(release, labels: ["_"])],
            lock: .argument(0),
            reentrant: reentrant,
            citation: citation
        )
    }

    /// The platform types that conform to a protocol the catalog names a member of: a call on a value of one of them
    /// matches the protocol's entry. A project's own type matches when it declares the conformance or inherits from one
    /// of these.
    public static let conformances: [String: Set<String>] = [
        "NSLocking": ["NSLock", "NSRecursiveLock", "NSCondition", "NSConditionLock"],
        "DispatchSourceProtocol": [
            "DispatchSourceTimer", "DispatchSourceRead", "DispatchSourceWrite", "DispatchSourceSignal",
            "DispatchSourceProcess", "DispatchSourceFileSystemObject", "DispatchSourceMemoryPressure",
            "DispatchSourceUserDataAdd", "DispatchSourceUserDataOr", "DispatchSourceUserDataReplace",
        ],
        "Actor": ["MainActor"],
        "UIControl": [
            "UIButton", "UISwitch", "UISlider", "UISegmentedControl", "UITextField", "UIStepper", "UIDatePicker",
            "UIPageControl", "UIRefreshControl", "UIColorWell",
        ],
    ]

    /// Whether a value of `type` can be the receiver of a member of `owner` (the same type, or a conformance above).
    public static func type(_ type: String, matches owner: String) -> Bool {
        type == owner || conformances[owner]?.contains(type) == true
    }

    /// Every symbol the catalog names, sorted: what a rule checks a call against first.
    public static let symbols: [Symbol] = {
        var all: Set<Symbol> = []
        for entry in lifetimes { all.formUnion(entry.acquire + entry.release) }
        for entry in retentions { all.insert(entry.call); all.formUnion(entry.until) }
        for entry in exclusions { all.formUnion(entry.acquire + entry.release + entry.scoped) }
        for entry in serialQueues { all.formUnion(entry.initializers + entry.constants + entry.runs) }
        for entry in confinements { all.insert(entry.call) }
        for entry in projections { all.insert(entry.call) }
        for entry in threadIdentities { all.insert(entry.value) }
        all.formUnion(mutations)
        all.insert(threadEquality)
        return all.sorted()
    }()

    /// The base names of ``symbols``: a call whose name is not among them is no primitive.
    public static let names: Set<String> = Set(symbols.map(\.name))

    /// ``symbols`` by base name, each list sorted.
    public static let symbolsByName: [String: [Symbol]] = Dictionary(grouping: symbols, by: \.name)

    /// Every type the catalog names: the types of its symbols, its lock types and the conforming types it lists.
    public static let typeNames: Set<String> = {
        var names = Set(symbols.compactMap(\.type))
        names.formUnion(exclusions.compactMap(\.lockType))
        for types in conformances.values { names.formUnion(types) }
        return names
    }()
}
