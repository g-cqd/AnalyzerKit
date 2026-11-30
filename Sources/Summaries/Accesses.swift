import SwiftSyntax

/// A read or a write of a stored property of `self` in a function, with what protects it and what it depends on: the
/// facts a check-then-act rule decides on (ADR-0034).
public struct Access: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable { case read, write }

    /// Its order in the function, from 0.
    public let id: Int
    /// The stored property of `self` (the first component: a write to `self.state.count` writes `state`).
    public let member: String
    public let kind: Kind
    public let line: Int
    public let column: Int
    /// The section it is in: a function's code from one lock release or `await` to the next. Two accesses in one
    /// section run without a release or a suspension between them.
    public let section: Int
    /// The regions held at it.
    public let held: Set<Region>
    /// For a write, the reads its value or its execution depends on: a branch condition it is inside, a `guard`
    /// before it, a local derived from the read. A read of the same section as the write is current, so only the
    /// reads of earlier sections are listed.
    public let dependsOn: Set<Int>
}

/// Where a function's sections end: a lock released or an `await`.
public struct SectionBoundary: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable { case release, suspension }
    public let kind: Kind
    public let line: Int
    /// The section that starts after it.
    public let section: Int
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
                return accesses(of: key, declaration: declaration, body: body, converter: file.converter, in: corpus)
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
    var section = 0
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
        let current = Set(dependsOn.filter { accesses[$0].section < section })
        accesses.append(
            Access(
                id: id,
                member: member,
                kind: kind,
                line: location.line,
                column: location.column,
                section: section,
                held: Set(held),
                dependsOn: kind == .write ? current : []
            )
        )
        return id
    }

    mutating func opaque(at node: some SyntaxProtocol) {
        let line = converter.location(for: node.positionAfterSkippingLeadingTrivia).line
        opaqueCalls.append(OpaqueCall(after: accesses.count, line: line))
    }

    mutating func boundary(_ kind: SectionBoundary.Kind, at node: some SyntaxProtocol) {
        section += 1
        boundaries.append(
            SectionBoundary(
                kind: kind,
                line: converter.location(for: node.positionAfterSkippingLeadingTrivia).line,
                section: section
            )
        )
    }

    /// The reads a write executed now depends on through control: enclosing conditions and earlier guards.
    var controlDependencies: Set<Int> {
        var all: Set<Int> = []
        for set in conditions { all.formUnion(set) }
        for set in guards { all.formUnion(set) }
        return all
    }
}
