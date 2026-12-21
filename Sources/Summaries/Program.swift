import AemiKernel
import Primitives
public import ProjectModel
import SwiftParser
import SwiftSyntax

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A Boolean requirement of a protocol, documented as true exactly when the caller runs on the conforming value's own
/// executor (swift-nio's `EventLoop.inEventLoop`). Declared in the project's configuration, with the documentation that
/// states the contract: `{"protocol": "EventLoop", "requirement": "inEventLoop", "citation": "…"}`.
public struct ExecutorTest: Hashable, Sendable, Codable {
    public let `protocol`: String
    public let requirement: String
    public let citation: String

    public init(protocol: String, requirement: String, citation: String) {
        self.protocol = `protocol`
        self.requirement = requirement
        self.citation = citation
    }
}

/// A function of the analyzed sources, as calls name it.
public struct FunctionKey: Hashable, Sendable, Comparable, CustomStringConvertible {
    /// The fully qualified type it is a member of; nil for a free function.
    public let type: String?
    public let name: String
    /// The declaration's argument labels, `_` for an unlabelled one.
    public let labels: [String]

    public init(type: String?, name: String, labels: [String]) {
        self.type = type
        self.name = name
        self.labels = labels
    }

    public var description: String {
        (type.map { $0 + "." } ?? "") + name + "(" + labels.map { $0 + ":" }.joined() + ")"
    }

    public static func < (lhs: FunctionKey, rhs: FunctionKey) -> Bool { lhs.description < rhs.description }
}

/// A function's declaration: its parameters, and the body summaries are computed from.
struct FunctionDeclaration {
    struct Parameter {
        let label: String
        let name: String
        /// The declared type, normalized (``TypeName/normalize(_:)``) and resolved; nil when it is a closure type.
        var type: String?
        let isClosure: Bool
        let hasDefault: Bool
    }

    let key: FunctionKey
    var parameters: [Parameter]
    let isStatic: Bool
    /// `private` or `fileprivate`: only the analyzed file can call it.
    let isFilePrivate: Bool
    /// A computed property's getter, called by naming the property.
    var isGetter = false
    /// An initializer: summarized (what it stores of its parameters), but no method of its type's rules, since its
    /// object is not shared before it returns.
    var isInitializer = false
    /// A `mutating` method of a value type: a call writes the value it is called on, as a catalog mutation does.
    var isMutating = false
    /// Whether its body uses `self` as a value (an argument, an assigned value): where a store of `self` can begin.
    var passesSelf = false
    /// Where its body is: the UTF-8 offset of its declaration (a function) or binding (a getter) in the file's active
    /// source; nil without a body. Bodies are parsed again when walked (``Program/parse(_:)``), so no syntax tree
    /// outlives the walk of its file.
    let location: Int?
    /// The UTF-8 byte range of the body (`{ … }`) in its file's active source, so rounds can parse only the pending
    /// functions' slices instead of reparsing the entire file.
    var bodyRange: Range<Int>?
    let path: String
}

/// A stored property: its type when the source states it, and for a dispatch queue whether it is serial.
struct Member {
    let type: String?
    /// `weak` or `unowned`: the property does not keep its value alive.
    var isWeak = false
    /// `static` or `class`: a property of the type, not of each value.
    var isStatic = false
    /// `override`: observers on the superclass's property, whose storage and strength are the superclass's.
    var isOverride = false
    /// `@NSManaged` (Core Data) or a `@Model` property without `@Transient` (SwiftData): managed storage, not ARC.
    var isManaged = false
    /// Whether the property is initialized with a serial dispatch queue (``SerialQueue``): nil when it is not a queue
    /// or the source does not show which kind.
    let isSerialQueue: Bool?
}

/// What the analyzed sources declare: types by fully qualified name, their stored properties, their conformances and
/// supertypes, and every function with a body. Built once, in the files' sorted order.
public struct Program {
    var types: Set<String> = []
    var members: [String: [String: Member]] = [:]
    var supertypes: [String: [String]] = [:]
    var functions: [FunctionKey: FunctionDeclaration] = [:]
    /// Functions of one base name, for overload resolution; sorted.
    var byName: [String: [FunctionKey]] = [:]
    /// Functions indexed by `(declaring type, base name)`, so a method lookup checks only the receiver type and its
    /// supertypes instead of scanning every `init` or `update` across the whole corpus.
    var byTypeAndName: [TypeMethod: [FunctionKey]] = [:]
    struct TypeMethod: Hashable {
        let type: String?
        let name: String
    }
    /// Keys declared more than once (a redeclaration in another file): ambiguous, so never resolved.
    var ambiguous: Set<FunctionKey> = []
    /// How many times each name is referenced in the sources (an identifier in an expression, not a declaration's
    /// name): a function every reference of which is a resolved call has no caller the summaries did not see.
    var references: [String: Int] = [:]
    /// Each file's source with its inactive `#if` clauses blanked: what its functions' bodies are parsed from again.
    var activeSources: [String: String] = [:]
    /// Types whose code runs isolated, one call at a time between suspensions: `actor` for an actor, or the global
    /// actor (`MainActor`, or a `@globalActor` type of the sources) the type is annotated with.
    public private(set) var isolation: [String: String] = [:]
    var attributesByType: [String: [String]] = [:]
    /// The classes and actors the sources declare.
    public private(set) var referenceTypes: Set<String> = []
    /// The protocols the sources declare: their property requirements are not storage, so a store through one does not
    /// prove a strong property on the conforming class.
    public private(set) var protocols: Set<String> = []
    /// Stored properties a type clears (assigns `nil` to) in one of its own methods.
    var clearedMembers: [String: Set<String>] = [:]
    /// Boolean requirements of protocols that test whether the caller runs on the conforming value's own executor
    /// (`EventLoop.inEventLoop`). Declared by the project (``Program/init(sources:conditions:executorTests:)``), never
    /// inferred from a name: a conformance may implement the requirement any way, and only the protocol's contract says
    /// what it means.
    public let executorTests: [ExecutorTest]
    var globalActors: Set<String> = ["MainActor"]

    /// Collects `sources`, reading the `#if` clauses `conditions` make active (the host platform's by default, with its
    /// runtimes: a summary follows the code a build compiles, one clause per `#if`).
    public init(
        sources: [(path: String, source: String)],
        conditions: CompilationConditions = CompilationConditions(),
        executorTests: [ExecutorTest] = []
    ) {
        self.executorTests = executorTests
        // Files are parsed on every core, then merged in their paths' order: the result does not depend on scheduling.
        let sorted = sources.sorted(by: { $0.path < $1.path })
        let collected = concurrentMap(sorted) { path, source -> (DeclarationCollector, String) in
            let collector = DeclarationCollector(path: path)
            let bytes = Array(source.utf8)
            let tree = Parser.parse(source: source)
            let walked: SourceFileSyntax
            let activeText: String
            if let active = conditions.activeSource(bytes, tree: tree) {
                activeText = String(decoding: active, as: UTF8.self)
                walked = Parser.parse(source: activeText)
            } else {
                activeText = source
                walked = tree
            }
            collector.walk(walked)
            return (collector, activeText)
        }
        for (index, (collector, active)) in collected.enumerated() {
            let path = sorted[index].path
            activeSources[path] = active
            types.formUnion(collector.types)
            for (type, list) in collector.members {
                members[type, default: [:]].merge(list) { first, _ in first }
            }
            for (type, list) in collector.supertypes { supertypes[type, default: []] += list }
            for (type, list) in collector.attributes { attributesByType[type, default: []] += list }
            for type in collector.actors { isolation[type] = "actor" }
            referenceTypes.formUnion(collector.referenceTypes)
            protocols.formUnion(collector.protocols)
            for (type, names) in collector.clearedMembers { clearedMembers[type, default: []].formUnion(names) }

            globalActors.formUnion(collector.globalActors)
            references.merge(collector.references, uniquingKeysWith: +)
            for declaration in collector.functions {
                if functions[declaration.key] != nil {
                    ambiguous.insert(declaration.key)
                } else {
                    functions[declaration.key] = declaration
                }
            }
        }
        for key in functions.keys.sorted() {
            byName[key.name, default: []].append(key)
            byTypeAndName[TypeMethod(type: key.type, name: key.name), default: []].append(key)
        }
        resolveSpelledTypes()
        computeAncestors()
        typeNames = types.union(Catalog.typeNames)
        for (type, attributes) in attributesByType.sorted(by: { $0.key < $1.key }) where isolation[type] == nil {
            if let actor = attributes.sorted().first(where: { globalActors.contains($0) }) { isolation[type] = actor }
        }
    }

    /// Parses just `declaration`'s body slice (`{ … }`) from its file's active source, without reparsing the rest of
    /// the file. Returns the parsed `CodeBlockSyntax` and the base UTF-8 offset to add to node positions inside it.
    func parseBody(of declaration: FunctionDeclaration) -> (body: CodeBlockSyntax, baseOffset: Int)? {
        guard let range = declaration.bodyRange, let source = activeSources[declaration.path] else { return nil }
        let utf8 = source.utf8
        guard range.lowerBound >= 0, range.upperBound <= utf8.count else { return nil }
        let start = utf8.index(utf8.startIndex, offsetBy: range.lowerBound)
        let end = utf8.index(utf8.startIndex, offsetBy: range.upperBound)
        let slice = String(decoding: utf8[start..<end], as: UTF8.self)
        // Parse as a function body so `{ … }` parses directly into `CodeBlockSyntax` with matching relative offsets.
        let prefix = "func _()"
        let parsed = Parser.parse(source: prefix + slice)
        guard let item = parsed.statements.first?.item, case .decl(let decl) = item,
            let function = decl.as(FunctionDeclSyntax.self), let body = function.body
        else { return nil }
        return (body, range.lowerBound - prefix.utf8.count)
    }

    /// The parsed active source of `path`: its functions' bodies by ``FunctionDeclaration/location``. Held only while
    /// one file's functions are walked. Pass `withLineTable: true` only when line numbers are needed (`Accesses`).
    func parse(_ path: String, withLineTable: Bool = true) -> ParsedFile {
        let tree = Parser.parse(source: activeSources[path] ?? "")
        let finder = BodyFinder(viewMode: .sourceAccurate)
        finder.walk(tree)
        return ParsedFile(
            bodies: finder.bodies,
            converter: withLineTable ? SourceLocationConverter(fileName: path, tree: tree) : nil
        )
    }

    /// The keys of `keys` grouped by their file, files sorted, keys sorted within each.
    func byFile(_ keys: some Sequence<FunctionKey>) -> [(path: String, keys: [FunctionKey])] {
        let grouped = Dictionary(grouping: keys) { functions[$0]?.path ?? "" }
        return grouped.keys.sorted().map { ($0, grouped[$0]!.sorted()) }
    }

    /// The functions whose bodies use `self` as a value, sorted: where a store of `self` can begin.
    public var functionsPassingSelf: [FunctionKey] {
        functions.filter { $0.value.passesSelf }.map(\.key).sorted()
    }

    /// The instance methods of `type` the sources give a body, sorted: what a rule over a type's methods walks.
    public func methods(of type: String) -> [FunctionKey] {
        functions.keys.filter { key in
            guard key.type == type, let declaration = functions[key] else { return false }
            return !declaration.isStatic && !declaration.isGetter && !declaration.isInitializer
                && declaration.location != nil
        }
        .sorted()
    }

    /// A stored instance property of `type` or of a supertype the sources declare: its type (resolved, nil when the
    /// source does not state it) and whether it is `weak` or `unowned`. Nil for none, a `static` one, or an
    /// `override`, whose storage is the superclass's (UIKit's `weak var delegate`, observed).
    public func storedProperty(_ name: String, of type: String) -> (type: String?, isWeak: Bool)? {
        guard !protocols.contains(type), let found = member(name, of: type), !found.isStatic, !found.isOverride,
            !found.isManaged
        else { return nil }
        return (found.type, found.isWeak)
    }

    /// Whether any method of `type` clears `property` (sets it to `nil`), or releases it: breaks a cycle at teardown.
    public func clearsProperty(_ name: String, of type: String) -> Bool {
        clearedMembers[type]?.contains(name) == true
    }

    /// The file of a function and the line of a UTF-8 offset in its active source.
    public func location(of key: FunctionKey, offset: Int) -> (path: String, line: Int)? {
        guard let path = functions[key]?.path, let source = activeSources[path] else { return nil }
        let bytes = Array(source.utf8.prefix(offset))
        var line = 1
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "\r") {
                line += 1
                if index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "\n") { index += 1 }
            } else if bytes[index] == UInt8(ascii: "\n") {
                line += 1
            }
            index += 1
        }
        return (path, line)
    }

    /// Every type that has an instance method with a body, sorted.
    public var typesWithMethods: [String] {
        Set(functions.keys.compactMap { key in key.type }).sorted()
    }

    /// The type a spelled name means inside `scope` (fully qualified): `Storage` in `Pool` is `Pool.Storage` when the
    /// sources declare it, else `Storage` from the next scope out, as Swift resolves names. A name no scope declares is
    /// kept as spelled (a catalog type, another module's).
    func resolve(_ spelled: String, in scope: String?) -> String {
        var prefix = scope?.split(separator: ".").map(String.init) ?? []
        while !prefix.isEmpty {
            let candidate = (prefix + [spelled]).joined(separator: ".")
            if types.contains(candidate) { return candidate }
            prefix.removeLast()
        }
        return spelled
    }

    /// Members', supertypes' and parameters' types, resolved from their declaring scope.
    private mutating func resolveSpelledTypes() {
        var resolvedMembers: [String: [String: Member]] = [:]
        for (type, list) in members {
            for (name, member) in list {
                resolvedMembers[type, default: [:]][name] = Member(
                    type: member.type.map { resolve($0, in: type) },
                    isWeak: member.isWeak,
                    isStatic: member.isStatic,
                    isOverride: member.isOverride,
                    isManaged: member.isManaged,
                    isSerialQueue: member.isSerialQueue
                )
            }
        }
        members = resolvedMembers
        for (type, list) in supertypes {
            supertypes[type] = list.map {
                resolve($0, in: type.split(separator: ".").dropLast().joined(separator: "."))
            }
        }
        for (key, declaration) in functions {
            var resolved = declaration
            for index in resolved.parameters.indices {
                resolved.parameters[index].type = resolved.parameters[index].type.map { resolve($0, in: key.type) }
            }
            functions[key] = resolved
        }
    }

    /// The keys of every function, sorted.
    public var functionKeys: [FunctionKey] { functions.keys.sorted() }

    /// Each type with every supertype and conformance the sources declare for it, transitively; computed once.
    private(set) var ancestors: [String: Set<String>] = [:]
    /// Every type name the sources or the catalog declare: what a name must be to be read as a type.
    private(set) var typeNames: Set<String> = []

    /// Whether `type` is `owner`, conforms to it or inherits from it, through the sources and the catalog.
    func type(_ type: String, matches owner: String) -> Bool {
        Catalog.type(type, matches: owner) || (ancestors[type] ?? []).contains { Catalog.type($0, matches: owner) }
    }

    /// Every type `type` matches (itself and its ancestors in the sources and catalog), for indexed method lookup.
    func matchingOwners(of type: String) -> [String] {
        var result: [String] = [type]
        if let listed = ancestors[type] { result += listed }
        // Catalog protocols (e.g. `NSLocking` for `NSLock`) whose extensions may appear in the sources.
        var extra: [String] = []
        for candidate in result {
            for (protocolName, conformers) in Catalog.conformances where conformers.contains(candidate) {
                extra.append(protocolName)
            }
        }
        return result + extra
    }

    private mutating func computeAncestors() {
        for type in supertypes.keys.sorted() {
            var seen: Set<String> = []
            var queue = supertypes[type] ?? []
            while let next = queue.popLast() {
                guard seen.insert(next).inserted else { continue }
                queue += supertypes[next] ?? []
            }
            ancestors[type] = seen
        }
    }

    /// The type of `name` as a member of `type`, through supertypes declared in the sources.
    func member(_ name: String, of type: String) -> Member? {
        var seen: Set<String> = []
        var queue = [type]
        while let next = queue.first {
            queue.removeFirst()
            guard seen.insert(next).inserted else { continue }
            if let member = members[next]?[name] { return member }
            queue += supertypes[next] ?? []
        }
        return nil
    }
}

/// Type spellings reduced to the name a catalog or a declaration uses.
enum TypeName {
    /// `NSLock?` → `NSLock`, `Mutex<State>` → `Mutex`, `[Int]` → `Array`, `[K: V]` → `Dictionary`,
    /// `Swift.Array<T>` → `Array`; nil for a function type, a tuple, `some`/`any` existentials and the like.
    static func normalize(_ spelled: String) -> String? {
        // Horizontal whitespace off both ends, as Foundation's `.whitespaces` trims it, without Foundation.
        let horizontal: (Character) -> Bool = { $0.isWhitespace && !$0.isNewline }
        var text = String(spelled.drop(while: horizontal).reversed().drop(while: horizontal).reversed())
        while text.hasSuffix("?") || text.hasSuffix("!") { text.removeLast() }
        if text.hasPrefix("(") || text.contains("->") || text.hasPrefix("some ") || text.hasPrefix("any ") {
            return nil
        }
        if text.hasPrefix("[") {
            return text.contains(":") ? "Dictionary" : "Array"
        }
        if let open = text.firstIndex(of: "<") { text = String(text[..<open]) }
        for module in ["Swift.", "Foundation.", "Dispatch.", "os.", "Synchronization."] where text.hasPrefix(module) {
            text.removeFirst(module.count)
        }
        return text.isEmpty ? nil : text
    }
}

/// Collects one file's types, stored properties and functions.
private final class DeclarationCollector: SyntaxVisitor {
    let path: String
    var types: Set<String> = []
    var members: [String: [String: Member]] = [:]
    var supertypes: [String: [String]] = [:]
    var functions: [FunctionDeclaration] = []
    var references: [String: Int] = [:]
    var attributes: [String: [String]] = [:]
    var actors: Set<String> = []
    var globalActors: Set<String> = []
    /// Classes and actors: values held by reference.
    var referenceTypes: Set<String> = []
    /// Protocols the file declares.
    var protocols: Set<String> = []
    /// Members a type assigns `nil` to somewhere in its methods (lifecycle teardown).
    var clearedMembers: [String: Set<String>] = [:]

    private var stack: [String] = []

    init(path: String) {
        self.path = path
        super.init(viewMode: .sourceAccurate)
    }

    private func enter(_ name: String, inherits: InheritanceClauseSyntax?) {
        let qualified = stack.last.map { $0 + "." + name } ?? name
        stack.append(qualified)
        types.insert(qualified)
        let inherited = inherits?.inheritedTypes.compactMap { TypeName.normalize($0.type.trimmedDescription) } ?? []
        if !inherited.isEmpty { supertypes[qualified, default: []] += inherited }
    }

    /// A type declaration: entered with its supertypes and attributes.
    private func declare(
        _ name: String,
        inherits: InheritanceClauseSyntax?,
        attributes: AttributeListSyntax,
        isActor: Bool = false,
        isReference: Bool = false,
        isProtocol: Bool = false
    ) -> SyntaxVisitorContinueKind {
        enter(name, inherits: inherits)
        if isActor, let type = stack.last { actors.insert(type) }
        if isActor || isReference, let type = stack.last { referenceTypes.insert(type) }
        if isProtocol, let type = stack.last { protocols.insert(type) }
        recordAttributes(attributes)
        return .visitChildren
    }

    override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        declare(node.name.text, inherits: node.inheritanceClause, attributes: node.attributes, isReference: true)
    }
    override func visitPost(_ node: ClassDeclSyntax) { stack.removeLast() }
    override func visit(_ node: ActorDeclSyntax) -> SyntaxVisitorContinueKind {
        declare(node.name.text, inherits: node.inheritanceClause, attributes: node.attributes, isActor: true)
    }
    override func visitPost(_ node: ActorDeclSyntax) { stack.removeLast() }
    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        declare(node.name.text, inherits: node.inheritanceClause, attributes: node.attributes)
    }
    override func visitPost(_ node: StructDeclSyntax) { stack.removeLast() }
    override func visit(_ node: ProtocolDeclSyntax) -> SyntaxVisitorContinueKind {
        declare(node.name.text, inherits: node.inheritanceClause, attributes: node.attributes, isProtocol: true)
    }

    override func visitPost(_ node: ProtocolDeclSyntax) { stack.removeLast() }
    override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        declare(node.name.text, inherits: node.inheritanceClause, attributes: node.attributes)
    }
    override func visitPost(_ node: EnumDeclSyntax) { stack.removeLast() }
    override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        // An extension adds members to the type it names, which is at file scope: qualified as written.
        let name = node.extendedType.trimmedDescription.replacing(" ", with: "")
        stack.append(TypeName.normalize(name) ?? name)
        let inherited =
            node.inheritanceClause?.inheritedTypes.compactMap {
                TypeName.normalize($0.type.trimmedDescription)
            } ?? []
        if !inherited.isEmpty, let type = stack.last { supertypes[type, default: []] += inherited }
        return .visitChildren
    }
    override func visitPost(_ node: ExtensionDeclSyntax) { stack.removeLast() }

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        // Every reference counts, in initializers and accessors too: a call there is a caller.
        countReferences(in: node)

        // Stored properties only: a member of a type, not a local of a function or closure.
        guard let type = stack.last, node.parent?.is(MemberBlockItemSyntax.self) == true else { return .skipChildren }
        for binding in node.bindings {
            guard let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text else { continue }
            if Self.getterBody(binding.accessorBlock) != nil {
                // A computed property: its getter is a function named by the property.
                var declaration = FunctionDeclaration(
                    key: FunctionKey(type: type, name: name, labels: []),
                    parameters: [],
                    isStatic: Self.has(node.modifiers, "static", "class"),
                    isFilePrivate: Self.has(node.modifiers, "private", "fileprivate"),
                    location: binding.position.utf8Offset,
                    path: path
                )
                if let block = binding.accessorBlock {
                    switch block.accessors {
                    case .getter:
                        declaration.bodyRange = block.position.utf8Offset..<block.endPosition.utf8Offset
                    case .accessors(let list):
                        if let body = list.first(where: { $0.accessorSpecifier.text == "get" })?.body {
                            declaration.bodyRange = body.position.utf8Offset..<body.endPosition.utf8Offset
                        }
                    }
                }
                declaration.isGetter = true
                functions.append(declaration)
                continue
            }
            // A property with a `{ get set }` requirement in a protocol has no storage.
            if binding.accessorBlock != nil, protocols.contains(type) { continue }
            let annotated = binding.typeAnnotation.flatMap { TypeName.normalize($0.type.trimmedDescription) }
            let initializer = binding.initializer?.value
            let inferred = initializer.flatMap(Self.constructedType)
            let memberType = annotated ?? inferred
            members[type, default: [:]][name] = Member(
                type: memberType,
                isWeak: Self.has(node.modifiers, "weak", "unowned"),
                isStatic: Self.has(node.modifiers, "static", "class"),
                isOverride: Self.has(node.modifiers, "override"),
                isManaged: Self.hasAttribute(node.attributes, "NSManaged")
                    || (attributes[type]?.contains("Model") == true
                        && !Self.hasAttribute(node.attributes, "Transient")),
                isSerialQueue: memberType == "DispatchQueue" ? initializer.flatMap(Self.isSerialQueue) : nil
            )
        }
        return .skipChildren
    }

    /// Whether `attributes` names `target`.
    static func hasAttribute(_ attributes: AttributeListSyntax, _ target: String) -> Bool {
        attributes.contains { element in
            guard case .attribute(let attribute) = element else { return false }
            return attribute.attributeName.trimmedDescription == target
        }
    }

    /// Whether `modifiers` has one of `names`.
    static func has(_ modifiers: DeclModifierListSyntax, _ names: String...) -> Bool {
        modifiers.contains { names.contains($0.name.text) }
    }

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        declareFunction(node.name.text, node.signature, node.modifiers, node.body, at: node.position)
    }

    override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        declareFunction("init", node.signature, node.modifiers, node.body, at: node.position, isInitializer: true)
    }

    private func declareFunction(
        _ name: String,
        _ signature: FunctionSignatureSyntax,
        _ modifiers: DeclModifierListSyntax,
        _ body: CodeBlockSyntax?,
        at position: AbsolutePosition,
        isInitializer: Bool = false
    ) -> SyntaxVisitorContinueKind {
        let parameters = signature.parameterClause.parameters.map { parameter in
            let typeText = parameter.type.trimmedDescription
            let isClosure = typeText.contains("->")
            return FunctionDeclaration.Parameter(
                label: parameter.firstName.text,
                name: (parameter.secondName ?? parameter.firstName).text,
                type: isClosure ? nil : TypeName.normalize(typeText),
                isClosure: isClosure,
                hasDefault: parameter.defaultValue != nil
            )
        }
        var declaration = FunctionDeclaration(
            key: FunctionKey(type: stack.last, name: name, labels: parameters.map(\.label)),
            parameters: parameters,
            isStatic: Self.has(modifiers, "static", "class"),
            isFilePrivate: Self.has(modifiers, "private", "fileprivate"),
            location: body == nil ? nil : position.utf8Offset,
            path: path
        )
        declaration.isInitializer = isInitializer
        declaration.isMutating = Self.has(modifiers, "mutating")
        if let body { declaration.bodyRange = body.position.utf8Offset..<body.endPosition.utf8Offset }
        // The body's references count; nested functions in it are locals, not members.
        if let body {
            let (passes, cleared) = countReferences(in: body)
            declaration.passesSelf = passes
            if let owner = stack.last, !cleared.isEmpty { clearedMembers[owner, default: []].formUnion(cleared) }
        }
        functions.append(declaration)
        return .skipChildren
    }

    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        references[node.baseName.text, default: 0] += 1
        return .skipChildren
    }

    /// Counts the references in `node`; whether it uses `self` as a value, and which members it sets to `nil`.
    @discardableResult
    private func countReferences(in node: some SyntaxProtocol) -> (passesSelf: Bool, cleared: Set<String>) {
        let counter = ReferenceCounter(viewMode: .sourceAccurate)
        counter.walk(node)
        references.merge(counter.references, uniquingKeysWith: +)
        return (counter.passesSelf, counter.cleared)
    }

    /// A type's attributes (`@MainActor`), and a `@globalActor` declaration.
    private func recordAttributes(_ list: AttributeListSyntax) {
        guard let type = stack.last else { return }
        let names = list.compactMap { $0.as(AttributeSyntax.self)?.attributeName.trimmedDescription }
        attributes[type, default: []] += names
        if names.contains("globalActor") { globalActors.insert(type) }
    }

    /// The body of a computed property's getter: `{ expr }` or `get { … }`; nil for a stored property, or one with
    /// observers only.
    static func getterBody(_ block: AccessorBlockSyntax?) -> CodeBlockSyntax? {
        guard let block else { return nil }
        switch block.accessors {
        case .getter(let statements):
            return CodeBlockSyntax(statements: statements)
        case .accessors(let list):
            return list.first { $0.accessorSpecifier.text == "get" }?.body
        }
    }

    /// `T(…)` and `T.init(…)`: the type a call constructs, as spelled; nil for any other expression.
    static func constructedType(_ expression: ExprSyntax) -> String? {
        guard let call = expression.as(FunctionCallExprSyntax.self) else {
            // `DispatchQueue.main` and other catalog constants.
            if let access = expression.as(MemberAccessExprSyntax.self),
                let base = access.base?.as(DeclReferenceExprSyntax.self)?.baseName.text,
                Catalog.serialQueues.contains(where: { queue in
                    queue.constants.contains { $0.type == base && $0.name == access.declName.baseName.text }
                })
            {
                return base
            }
            return nil
        }
        if let reference = call.calledExpression.as(DeclReferenceExprSyntax.self) {
            let name = reference.baseName.text
            return name.first?.isUppercase == true ? name : nil
        }
        if let access = call.calledExpression.as(MemberAccessExprSyntax.self), access.declName.baseName.text == "init",
            let base = access.base?.as(DeclReferenceExprSyntax.self)?.baseName.text
        {
            return base
        }
        if let generic = call.calledExpression.as(GenericSpecializationExprSyntax.self),
            let base = generic.expression.as(DeclReferenceExprSyntax.self)?.baseName.text
        {
            return base
        }
        return nil
    }

    /// Whether a queue initializer makes a serial queue: `DispatchQueue(label:)` without `.concurrent` in its
    /// `attributes:`, and `DispatchQueue.main`. Nil when the attributes are not literal.
    static func isSerialQueue(_ expression: ExprSyntax) -> Bool? {
        if let access = expression.as(MemberAccessExprSyntax.self) {
            return access.declName.baseName.text == "main" ? true : nil
        }
        guard let call = expression.as(FunctionCallExprSyntax.self) else { return nil }
        guard let attributes = call.arguments.first(where: { $0.label?.text == "attributes" })?.expression else {
            return true
        }
        let text = attributes.trimmedDescription
        if text.contains("concurrent") { return false }
        // Literal attributes without `.concurrent`: `.initiallyInactive`, `[]`.
        let literal = attributes.is(MemberAccessExprSyntax.self) || attributes.is(ArrayExprSyntax.self)
        return literal ? true : nil
    }
}

/// Counts the identifiers an expression references.
private final class ReferenceCounter: SyntaxVisitor {
    var references: [String: Int] = [:]
    /// Whether `self` is used as a value (passed, assigned, or mentioned inside a closure): where a store of `self`
    /// or of a closure capturing it can begin.
    var passesSelf = false
    var cleared: Set<String> = []
    private var closureDepth = 0

    override func visit(_ node: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
        let elements = Array(node.elements)
        if elements.count == 3, elements[1].is(AssignmentExprSyntax.self), elements[2].is(NilLiteralExprSyntax.self) {
            if let name = elements[0].as(DeclReferenceExprSyntax.self)?.baseName.text {
                cleared.insert(name)
            } else if let access = elements[0].as(MemberAccessExprSyntax.self),
                access.base?.as(DeclReferenceExprSyntax.self)?.baseName.text == "self"
            {
                cleared.insert(access.declName.baseName.text)
            } else if let access = elements[0].as(MemberAccessExprSyntax.self),
                let inner = access.base?.as(MemberAccessExprSyntax.self),
                inner.base?.as(DeclReferenceExprSyntax.self)?.baseName.text == "self"
            {
                cleared.insert(inner.declName.baseName.text + "." + access.declName.baseName.text)
            } else if let access = elements[0].as(MemberAccessExprSyntax.self),
                let base = access.base?.as(DeclReferenceExprSyntax.self)?.baseName.text
            {
                cleared.insert(base + "." + access.declName.baseName.text)
            }
        }
        return .visitChildren
    }

    override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        closureDepth += 1
        return .visitChildren
    }

    override func visitPost(_ node: ClosureExprSyntax) { closureDepth -= 1 }

    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        references[node.baseName.text, default: 0] += 1
        if node.baseName.tokenKind == .keyword(.self), !passesSelf {
            if closureDepth > 0 {
                passesSelf = true
            } else if node.parent?.is(LabeledExprSyntax.self) == true {
                passesSelf = true
            } else if let list = node.parent?.as(ExprListSyntax.self),
                let index = list.firstIndex(where: {
                    $0.id == node.id
                }), index != list.startIndex, list[list.index(before: index)].is(AssignmentExprSyntax.self)
            {
                passesSelf = true
            }
        }
        return .skipChildren
    }
}

/// One file parsed again for a walk.
struct ParsedFile {
    let bodies: [Int: CodeBlockSyntax]
    let converter: SourceLocationConverter?

    func body(of declaration: FunctionDeclaration) -> CodeBlockSyntax? {
        declaration.location.flatMap { bodies[$0] }
    }
}

/// Finds the bodies ``DeclarationCollector`` located: functions by their declaration's offset, getters by their
/// binding's.
private final class BodyFinder: SyntaxVisitor {
    var bodies: [Int: CodeBlockSyntax] = [:]

    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        if let body = node.body { bodies[node.position.utf8Offset] = body }
        return .skipChildren
    }

    override func visit(_ node: InitializerDeclSyntax) -> SyntaxVisitorContinueKind {
        if let body = node.body { bodies[node.position.utf8Offset] = body }
        return .skipChildren
    }

    override func visit(_ node: PatternBindingSyntax) -> SyntaxVisitorContinueKind {
        if let getter = DeclarationCollector.getterBody(node.accessorBlock) {
            bodies[node.position.utf8Offset] = getter
        }
        return .skipChildren
    }
}
