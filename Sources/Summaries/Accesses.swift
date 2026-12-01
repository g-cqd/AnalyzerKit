import SwiftSyntax

/// A read or a write of a stored property of `self` in a function, with what protects it and what it depends on: the
/// facts a check-then-act rule decides on (ADR-0034).
public struct Access: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable { case read, write }

    /// Its order in the function, from 0.
    public let id: Int
    /// The access path from `self`, without `self.`: `state` for `self.state`, `state.count` for a stored struct's
    /// field. Two accesses are of the same state when one path is the other or a prefix of it (``overlaps(_:)``).
    public let member: String

    /// The stored property of `self` the access is under: the first component of ``member``.
    public var root: String { member.split(separator: ".", maxSplits: 1).first.map(String.init) ?? member }

    /// Whether the two accesses reach the same state: the same path, or one inside the other.
    public func overlaps(_ other: Access) -> Bool {
        member == other.member || member.hasPrefix(other.member + ".") || other.member.hasPrefix(member + ".")
    }
    public let kind: Kind
    public let line: Int
    public let column: Int
    /// The section it is in: a function's code from one lock release or `await` to the next, along the paths that
    /// reach it. Sections form a tree (``SectionBoundary/parent``): a branch that always leaves the function returns
    /// the code after it to the section before it, so a boundary inside that branch is on no path to that code.
    public let section: Int
    /// The regions held at it.
    public let held: Set<Region>
    /// For a write, the reads its value or its execution depends on: a branch condition it is inside, a `guard`
    /// before it, a local derived from the read. A read of the same section as the write is current, so only the
    /// reads of earlier sections are listed.
    public let dependsOn: Set<Int>
    /// For a write, the reads of its own section it depends on: a re-check made where the write is, which it rests on.
    public let currentDependencies: Set<Int>
    /// For a write, the reads it runs after an exit on (a `guard`, an `if … { return }`), in any section: what it
    /// backs off on.
    public let guardedBy: Set<Int>
    /// Whether it is in a `defer` body: it runs when the function leaves.
    public let isDeferred: Bool
    /// Whether it sits inside a branch that always leaves the function (`guard … else { … }` or `if … { … return }`).
    /// A write inside an exiting branch runs on a mutually exclusive path from code after the branch, so it can never
    /// claim state for a later suspension point.
    public let inExitingBranch: Bool
}

/// Where a function's sections end: a lock released or an `await`.
public struct SectionBoundary: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable { case release, suspension }
    public let kind: Kind
    public let line: Int
    /// The section that starts after it.
    public let section: Int
    /// The section it was reached from.
    public let parent: Int
    /// What ends the section, shortened: the awaited expression (`fetch()`), or the call that releases.
    public let detail: String
    /// For `.release`, the regions released at this boundary (empty for `.suspension` or an unknown release).
    /// Lets callers distinguish releasing an inner lock (`nextID.withLock`) while an outer lock (`state.withLock`)
    /// remains continuously held across a read and write.
    public let releasedRegions: Set<Region>

    public init(
        kind: Kind,
        line: Int,
        section: Int,
        parent: Int,
        detail: String,
        releasedRegions: Set<Region> = []
    ) {
        self.kind = kind
        self.line = line
        self.section = section
        self.parent = parent
        self.detail = detail
        self.releasedRegions = releasedRegions
    }
}

extension FunctionAccesses {
    /// The boundaries on the path from the section of `from` to the section of `to`, nearest the read first; nil when
    /// no path leads from one to the other (the read is in a branch that left the function).
    public func boundaries(from read: Access, to write: Access) -> [SectionBoundary]? {
        let entering = Dictionary(uniqueKeysWithValues: boundaries.map { ($0.section, $0) })
        var crossed: [SectionBoundary] = []
        var section = write.section
        while section != read.section {
            guard let boundary = entering[section] else { return nil }
            crossed.append(boundary)
            section = boundary.parent
        }
        return crossed.reversed()
    }
}

/// The accesses of one function, with its confinement and the regions its callers hold.
public struct FunctionAccesses: Sendable {
    public let key: FunctionKey
    public let path: String
    public let accesses: [Access]
    public let boundaries: [SectionBoundary]
    /// Where the function is confined (``FunctionSummary/confinement``).
    public let confinement: Set<Domain>
    /// Regions every caller holds for it (``Summaries/heldByCallers``): held throughout.
    public let heldByCallers: Set<Region>
    /// Calls its facts depend on that resolve to nothing known.
    public let unresolvedCalls: Int
    /// Where calls to nothing known are, by the number of accesses recorded before each: such a call between two
    /// accesses may release a lock, or assert a confinement, the analysis cannot see.
    public let opaqueCalls: [OpaqueCall]
}

/// A call that resolves to nothing known, between accesses.
public struct OpaqueCall: Hashable, Sendable {
    /// How many accesses were recorded before it: it lies between access `after - 1` and access `after`.
    public let after: Int
    public let line: Int
}

extension Summaries {
    /// The accesses of the function `key`, walked with the final summaries.
    public func accesses(of key: FunctionKey, in corpus: Program) -> FunctionAccesses? {
        accesses(of: [key], in: corpus)[key]
    }

    /// The accesses of the functions `keys`, one file parsed at a time.
    public func accesses(of keys: [FunctionKey], in corpus: Program) -> [FunctionKey: FunctionAccesses] {
        let walked = concurrentMap(corpus.byFile(keys)) { group in
            let file = corpus.parse(group.path)
            return group.keys.compactMap { key -> FunctionAccesses? in
                guard let declaration = corpus.functions[key], let body = file.body(of: declaration) else { return nil }
                guard let converter = file.converter else { return nil }
                return accesses(of: key, declaration: declaration, body: body, converter: converter, in: corpus)
            }
        }
        var result: [FunctionKey: FunctionAccesses] = [:]
        for access in walked.joined() { result[access.key] = access }
        return result
    }

    private func accesses(
        of key: FunctionKey,
        declaration: FunctionDeclaration,
        body: CodeBlockSyntax,
        converter: SourceLocationConverter,
        in corpus: Program
    ) -> FunctionAccesses {
        let callersHold = heldByCallers[key] ?? []
        var walker = BodyWalker(
            corpus: corpus,
            summaries: summaries,
            resolver: Resolver(corpus: corpus, declaration: declaration)
        )
        walker.recording = AccessRecording(converter: converter)
        _ = walker.walk(body.statements, held: callersHold.sorted())
        let recording = walker.recording!
        return FunctionAccesses(
            key: key,
            path: declaration.path,
            accesses: recording.accesses,
            boundaries: recording.boundaries,
            confinement: summaries[key]?.confinement ?? [],
            heldByCallers: callersHold,
            unresolvedCalls: walker.summary.unresolvedCalls,
            opaqueCalls: recording.opaqueCalls
        )
    }
}

/// The state of a walk that records accesses.
struct AccessRecording {
    let converter: SourceLocationConverter
    var accesses: [Access] = []
    var boundaries: [SectionBoundary] = []
    var opaqueCalls: [OpaqueCall] = []
    /// Whether the walk is in a `defer` body.
    var inDefer = false
    /// Nesting depth inside branches that unconditionally exit (`guard … else`, `if … { return/throw }`).
    var exitingDepth = 0
    var section = 0
    /// The next section's number: sections are numbered in the order they start.
    var nextSection = 1
    /// Reads in the conditions of the branches being walked, innermost last.
    var conditions: [Set<Int>] = []
    /// Reads in `guard` conditions, which hold for the rest of their block, one frame per block.
    var guards: [Set<Int>] = [[]]
    /// The reads each local's value derives from.
    var derived: [String: Set<Int>] = [:]

    mutating func record(
        _ kind: Access.Kind,
        member: String,
        at node: some SyntaxProtocol,
        held: [Region],
        dependsOn: Set<Int> = []
    ) -> Int {
        let location = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        let id = accesses.count
        // A read of the write's own section is current; only reads of other sections can be stale.
        let earlier = Set(dependsOn.filter { accesses[$0].section != section })
        accesses.append(
            Access(
                id: id,
                member: member,
                kind: kind,
                line: location.line,
                column: location.column,
                section: section,
                held: Set(held),
                dependsOn: kind == .write ? earlier : [],
                currentDependencies: kind == .write ? dependsOn.subtracting(earlier) : [],
                guardedBy: kind == .write ? guards.reduce(into: Set<Int>()) { $0.formUnion($1) } : [],
                isDeferred: inDefer,
                inExitingBranch: exitingDepth > 0
            )
        )
        return id
    }

    mutating func opaque(at node: some SyntaxProtocol) {
        let line = converter.location(for: node.positionAfterSkippingLeadingTrivia).line
        opaqueCalls.append(OpaqueCall(after: accesses.count, line: line))
    }

    mutating func boundary(
        _ kind: SectionBoundary.Kind,
        at node: some SyntaxProtocol,
        detail: some SyntaxProtocol,
        releasedRegions: Set<Region> = []
    ) {
        let line = converter.location(for: node.positionAfterSkippingLeadingTrivia).line
        boundaries.append(
            SectionBoundary(
                kind: kind,
                line: line,
                section: nextSection,
                parent: section,
                detail: Self.short(detail),
                releasedRegions: releasedRegions
            )
        )
        section = nextSection
        nextSection += 1
    }

    /// An expression on one line, at most 40 characters.
    static func short(_ node: some SyntaxProtocol) -> String {
        let text = node.trimmedDescription.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.count > 40 ? String(text.prefix(39)) + "…" : text
    }

    /// The reads a write executed now depends on through control: enclosing conditions and earlier guards.
    var controlDependencies: Set<Int> {
        var all: Set<Int> = []
        for set in conditions { all.formUnion(set) }
        for set in guards { all.formUnion(set) }
        return all
    }
}
