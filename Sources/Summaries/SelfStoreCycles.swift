/// A method stores its own `self` in an object its `self` holds: `self.child.owner = self`, `child.attach(self)` on a
/// child it keeps, `self.child = Child(owner: self)`. When every link of the path is a strong stored property, the two
/// objects keep each other alive: a reference cycle, proven from the stores the summaries record, whatever the
/// properties' declared types say (a protocol, `AnyObject`, a generic).
public struct SelfStoreCycle: Hashable, Sendable, Comparable {
    /// The method whose `self` is stored.
    public let function: FunctionKey
    /// The stored properties from `self` to the one that keeps it: `["child", "owner"]`. Empty when a primitive of
    /// `self`'s own keeps it.
    public let hops: [String]
    /// The type each hop is declared in, as resolved from the method's type: `["Owner", "Child"]`.
    public let declaringTypes: [String]
    /// Intermediate declaring types along the chain that are value types (structs/enums) rather than classes/actors.
    /// A struct stored on a class holds its strong reference fields inline, so the cycle is still real; callers can
    /// explain this in diagnostic notes.
    public let valueTypeHops: [String]
    /// The declared type of the property that keeps `self`, nil when the source does not state it.
    public let keptAs: String?
    /// The retaining primitive (``Retention`` id) when one keeps `self`, owned at the end of `hops`.
    public let retention: String?
    /// Whether `self` is kept through a closure (`true`, e.g. `onTap = { self.f() }`) or directly (`false`).
    public let viaClosure: Bool
    /// Whether the declaring type clears one of the cycle's properties to `nil` in a method (teardown).
    public let cleared: Bool
    /// The UTF-8 offset, in the method's file, of the first statement that stores `self` this way.
    public let offset: Int

    public static func < (lhs: SelfStoreCycle, rhs: SelfStoreCycle) -> Bool {
        (lhs.function, lhs.offset, lhs.hops.joined(separator: ".")) < (
            rhs.function, rhs.offset, rhs.hops.joined(separator: ".")
        )
    }
}

public enum SelfStoreCycles {
    /// The cycles of `program`, sorted, and how many stores of `self` could not be decided: a link whose declaring
    /// type is not in the sources, or whose property the sources do not declare. A weak or unowned link is no cycle.
    public static func find(_ program: Program, _ summaries: Summaries) -> (cycles: [SelfStoreCycle], inconclusive: Int)
    {
        var cycles: [SelfStoreCycle] = []
        var inconclusive = 0
        for key in summaries.summaries.keys.sorted() {
            guard let type = key.type, program.referenceTypes.contains(type),
                let declaration = program.functions[key], !declaration.isStatic,
                let summary = summaries[key], !summary.selfStores.isEmpty
            else { continue }
            for (storage, info) in summary.selfStores.sorted(by: { $0.key < $1.key }) {
                let path: String
                let retention: String?
                switch storage {
                case .member(let member):
                    guard member.hasPrefix("self.") else { continue }
                    path = member
                    retention = nil
                case .retained(let id, let owner):
                    guard owner == "self" || owner.hasPrefix("self.") else { continue }
                    path = owner
                    retention = id
                }
                let hops = path.split(separator: ".").dropFirst().map(String.init)
                switch follow(hops, from: type, in: program) {
                case .strong(let declaring, let keptAs):
                    cycles.append(
                        SelfStoreCycle(
                            function: key,
                            hops: hops,
                            declaringTypes: declaring,
                            valueTypeHops: declaring.dropFirst().filter { !program.referenceTypes.contains($0) },
                            keptAs: retention == nil ? keptAs : nil,
                            retention: retention,
                            viaClosure: info.viaClosure,
                            cleared: Self.isCleared(hops, declaring: declaring, owner: type, in: program),
                            offset: info.offset
                        )
                    )
                case .weak:
                    continue
                case .unknown:
                    inconclusive += 1
                }
            }
        }
        return (cycles.sorted(), inconclusive)
    }

    /// Whether any hop of the cycle is set to `nil` by its declaring type, or through `owner` (`self.parser.delegate = nil`).
    private static func isCleared(_ hops: [String], declaring: [String], owner: String, in program: Program) -> Bool {
        for (hop, host) in zip(hops, declaring) where program.clearsProperty(hop, of: host) { return true }
        if hops.count >= 2, program.clearsProperty(hops[0] + "." + hops[1], of: owner) { return true }
        return false
    }

    private enum Link {
        case strong(declaring: [String], keptAs: String?)
        case weak
        case unknown
    }

    /// Whether every hop from `type` is a strong stored instance property, each resolved from the previous one's type.
    private static func follow(_ hops: [String], from type: String, in program: Program) -> Link {
        var current = type
        var declaring: [String] = []
        var keptAs: String?
        for (index, hop) in hops.enumerated() {
            guard let property = program.storedProperty(hop, of: current) else { return .unknown }
            if property.isWeak { return .weak }
            declaring.append(current)
            keptAs = property.type
            if index < hops.count - 1 {
                guard let next = property.type, program.types.contains(next) else { return .unknown }
                current = next
            }
        }
        return .strong(declaring: declaring, keptAs: keptAs)
    }
}
