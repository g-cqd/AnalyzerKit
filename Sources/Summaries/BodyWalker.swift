import Primitives
import SwiftSyntax

/// What a call resolves to, from the source alone (``Resolver``).
enum Callee: Equatable {
    /// A function of the analyzed sources, called on the value at `receiver` (an access path; nil when the receiver
    /// is not a path, `self` for an implicit or explicit `self`).
    case function(FunctionKey, receiver: String?)
    /// A primitive of the catalog, called on the value at `receiver` (nil for a free function).
    case primitive(Symbol, receiver: String?)
    /// The closure parameter at this index of the function being summarized.
    case closureParameter(Int)
    /// A call that claims no effect: a standard-library check or conversion (``Catalog/inert``), or a construction of
    /// a value (`T(…)`, `.some(x)`, `.init(…)`).
    case inert
    /// Nothing the source proves.
    case unknown
}

/// Syntactic identity: which declaration a name or a call means, only where the source proves it.
struct Resolver {
    let corpus: Program
    let declaration: FunctionDeclaration
    /// Locals bound in the function, by name: their type when stated or constructed.
    var locals: [String: String?] = [:]
    /// Names that stand for an access path: a projection's pointer (`lockPtr` → `self.elements`).
    var aliases: [String: String] = [:]

    var enclosingType: String? { declaration.key.type }

    /// The type of `expression`: `self`, a parameter or local with a stated or constructed type, a stored property of
    /// a known type, a construction `T(…)`; nil otherwise.
    func type(of expression: ExprSyntax) -> String? {
        if let reference = expression.as(DeclReferenceExprSyntax.self) {
            let name = reference.baseName.text
            if name == "self" { return enclosingType }
            if let parameter = declaration.parameters.first(where: { $0.name == name }) { return parameter.type }
            if let local = locals[name] { return local }
            if let type = enclosingType { return corpus.member(name, of: type)?.type }
            return nil
        }
        if let access = expression.as(MemberAccessExprSyntax.self), let base = access.base {
            let name = access.declName.baseName.text
            if let typeName = base.as(DeclReferenceExprSyntax.self)?.baseName.text, isTypeName(typeName) {
                // `DispatchQueue.main`: a catalog constant of its own type.
                let constant = Catalog.serialQueues.contains { queue in
                    queue.constants.contains { $0.type == typeName && $0.name == name }
                }
                return constant ? typeName : nil
            }
            guard let baseType = type(of: base) else { return nil }
            return corpus.member(name, of: baseType)?.type
        }
        if let call = expression.as(FunctionCallExprSyntax.self) {
            if let reference = call.calledExpression.as(DeclReferenceExprSyntax.self),
                isTypeName(reference.baseName.text)
            {
                return reference.baseName.text
            }
            return nil
        }
        return Self.unwrapped(expression).map { type(of: $0) } ?? nil
    }

    /// The expression inside `&x`, `x!` and `x?`, which name the same value; nil for any other.
    static func unwrapped(_ expression: ExprSyntax) -> ExprSyntax? {
        expression.as(InOutExprSyntax.self)?.expression ?? expression.as(ForceUnwrapExprSyntax.self)?.expression
            ?? expression.as(OptionalChainingExprSyntax.self)?.expression
    }

    /// A type name the sources or the catalog declare.
    func isTypeName(_ name: String) -> Bool {
        corpus.typeNames.contains(name)
    }

    /// The access path of `expression` from the function: `self`, `self.a.b`, `local:x`, `param:x`; nil otherwise.
    func path(of expression: ExprSyntax) -> String? {
        if let reference = expression.as(DeclReferenceExprSyntax.self) {
            let name = reference.baseName.text
            if name == "self" { return "self" }
            if let alias = aliases[name] { return alias }
            if declaration.parameters.contains(where: { $0.name == name }) { return "param:" + name }
            if locals[name] != nil { return "local:" + name }
            if let type = enclosingType, corpus.member(name, of: type) != nil { return "self." + name }
            return nil
        }
        if let access = expression.as(MemberAccessExprSyntax.self), let base = access.base,
            let basePath = path(of: base)
        {
            return basePath + "." + access.declName.baseName.text
        }
        // An element is part of the value it is in: `self.cache[a][b]` is in `self.cache`.
        if let subscriptCall = expression.as(SubscriptCallExprSyntax.self) {
            return path(of: subscriptCall.calledExpression)
        }
        return Self.unwrapped(expression).map { path(of: $0) } ?? nil
    }

    /// The labels of a call as the declaration matches them: each argument's label, `_` for none, then one `_` per
    /// trailing closure (the declaration's labels decide which parameters they fill).
    static func labels(of call: FunctionCallExprSyntax) -> (explicit: [String], trailing: Int) {
        let explicit = call.arguments.map { $0.label?.text ?? "_" }
        let trailing = (call.trailingClosure == nil ? 0 : 1) + call.additionalTrailingClosures.count
        return (explicit, trailing)
    }

    /// Whether a call's labels can fill a declaration's: the explicit ones in order, skipping parameters with defaults,
    /// then the trailing closures in the last parameters.
    static func matches(
        _ call: (explicit: [String], trailing: Int),
        _ declared: [String],
        defaults: [Bool]
    ) -> Bool {
        let fixed = declared.count - call.trailing
        guard fixed >= 0 else { return false }
        var index = 0
        for label in call.explicit {
            while index < fixed, declared[index] != label {
                guard defaults[index] else { return false }
                index += 1
            }
            guard index < fixed else { return false }
            index += 1
        }
        while index < fixed {
            guard defaults[index] else { return false }
            index += 1
        }
        return true
    }

    /// The computed property `expression` names, when it is one of the sources' (`self.inEventLoop`, `inEventLoop`):
    /// naming it runs its getter.
    func resolveGetter(_ expression: ExprSyntax) -> Callee {
        let noArguments: (explicit: [String], trailing: Int) = ([], 0)
        if let reference = expression.as(DeclReferenceExprSyntax.self) {
            let name = reference.baseName.text
            guard locals[name] == nil, !declaration.parameters.contains(where: { $0.name == name }),
                let type = enclosingType, let key = uniqueFunction(type: type, name: name, labels: noArguments),
                corpus.functions[key]?.isGetter == true
            else { return .unknown }
            return .function(key, receiver: "self")
        }
        if let access = expression.as(MemberAccessExprSyntax.self), let base = access.base,
            let baseType = type(of: base),
            let key = uniqueFunction(type: baseType, name: access.declName.baseName.text, labels: noArguments),
            corpus.functions[key]?.isGetter == true
        {
            return .function(key, receiver: path(of: base))
        }
        return .unknown
    }

    /// Whether `expression` names a declared executor test (``Program/executorTests``) on a value whose type conforms to
    /// its protocol: the path of that value, or nil.
    func executorTest(_ expression: ExprSyntax) -> String? {
        let base: ExprSyntax?
        let name: String
        if let access = expression.as(MemberAccessExprSyntax.self) {
            base = access.base
            name = access.declName.baseName.text
        } else if let reference = expression.as(DeclReferenceExprSyntax.self) {
            base = nil
            name = reference.baseName.text
        } else {
            return nil
        }
        let receiverType = base.map { type(of: $0) } ?? enclosingType
        guard let receiverType,
            corpus.executorTests.contains(where: {
                $0.requirement == name && corpus.type(receiverType, matches: $0.protocol)
            })
        else { return nil }
        return base.map { path(of: $0) } ?? "self"
    }

    /// What `call` resolves to.
    func resolve(_ call: FunctionCallExprSyntax) -> Callee {
        let labels = Self.labels(of: call)
        if let reference = call.calledExpression.as(DeclReferenceExprSyntax.self) {
            return resolveBare(reference.baseName.text, labels: labels)
        }
        guard let access = call.calledExpression.as(MemberAccessExprSyntax.self) else { return .unknown }
        // `.some(x)`, `.init(…)`, `.failure(e)`: an implicit member constructs a value of the contextual type.
        guard let base = access.base else { return .inert }
        let name = access.declName.baseName.text
        let receiver = path(of: base)
        // A static member on a type name: `UnsafeMutablePointer<UInt8>.allocate(capacity:)`, `Unmanaged.passRetained`.
        let typeName =
            base.as(DeclReferenceExprSyntax.self)?.baseName.text
            ?? base.as(GenericSpecializationExprSyntax.self)?.expression.as(DeclReferenceExprSyntax.self)?.baseName.text
        if let typeName, isTypeName(typeName), receiver == nil {
            if let key = uniqueFunction(type: typeName, name: name, labels: labels) {
                return .function(key, receiver: nil)
            }
            if let symbol = primitive(type: typeName, name: name, labels: labels, isStatic: true) {
                return .primitive(symbol, receiver: nil)
            }
            return .unknown
        }
        guard let receiverType = type(of: base) else { return .unknown }
        if let key = uniqueFunction(type: receiverType, name: name, labels: labels) {
            return .function(key, receiver: receiver)
        }
        if let symbol = primitive(type: receiverType, name: name, labels: labels, isStatic: false) {
            return .primitive(symbol, receiver: receiver)
        }
        return .unknown
    }

    private func resolveBare(_ name: String, labels: (explicit: [String], trailing: Int)) -> Callee {
        if let index = declaration.parameters.firstIndex(where: { $0.name == name && $0.isClosure }) {
            return .closureParameter(index)
        }
        if Catalog.inert.contains(name), corpus.byName[name] == nil, locals[name] == nil { return .inert }
        // A local or a stored property of that name is a closure value, not a function.
        if locals[name] != nil { return .unknown }
        if let type = enclosingType {
            if corpus.member(name, of: type) != nil { return .unknown }
            if let key = uniqueFunction(type: type, name: name, labels: labels) {
                return .function(key, receiver: "self")
            }
            // A member of the type's catalog entry, called on `self` implicitly (`lock()` in `extension NSLock`).
            if let symbol = primitive(type: type, name: name, labels: labels, isStatic: false) {
                return .primitive(symbol, receiver: "self")
            }
        }
        if let key = uniqueFunction(type: nil, name: name, labels: labels) { return .function(key, receiver: nil) }
        // `T(…)`: a value constructed. What its initializer stores is followed only where the value is stored
        // (``recordStore``): a dependency on every initializer would make the fixpoint walk most functions again.
        if name.first?.isUppercase == true { return .inert }
        // A catalog free function, unless the sources declare anything of that name.
        if corpus.byName[name] == nil, let symbol = primitive(type: nil, name: name, labels: labels, isStatic: false) {
            return .primitive(symbol, receiver: nil)
        }
        return .unknown
    }

    /// The initializer of the sources `T(…)` or `T.init(…)` runs, for a type `T` the sources declare; nil otherwise.
    func initializer(_ call: FunctionCallExprSyntax) -> FunctionKey? {
        var called = call.calledExpression
        if let access = called.as(MemberAccessExprSyntax.self), access.declName.baseName.text == "init",
            let base = access.base
        {
            called = base
        }
        guard let name = called.as(DeclReferenceExprSyntax.self)?.baseName.text, name.first?.isUppercase == true,
            locals[name] == nil
        else { return nil }
        let type = corpus.resolve(name, in: enclosingType)
        guard corpus.types.contains(type) else { return nil }
        return uniqueFunction(type: type, name: "init", labels: Self.labels(of: call))
    }

    /// The one function of the sources the call can mean; nil for none or several.
    private func uniqueFunction(type: String?, name: String, labels: (explicit: [String], trailing: Int))
        -> FunctionKey?
    {
        let pool: [FunctionKey]
        if let type {
            var found: [FunctionKey] = []
            var seen: Set<String> = []
            for owner in corpus.matchingOwners(of: type) where seen.insert(owner).inserted {
                if let list = corpus.byTypeAndName[.init(type: owner, name: name)] { found += list }
            }
            pool = found
        } else {
            pool = corpus.byTypeAndName[.init(type: nil, name: name)] ?? []
        }
        var matched: FunctionKey?
        for key in pool {
            guard !corpus.ambiguous.contains(key), let declaration = corpus.functions[key],
                Self.matches(labels, key.labels, defaults: declaration.parameters.map(\.hasDefault))
            else { continue }
            if matched != nil { return nil }
            matched = key
        }
        return matched
    }

    /// The catalog symbol the call means: same name, a receiver type that matches, labels that fit.
    private func primitive(
        type: String?,
        name: String,
        labels: (explicit: [String], trailing: Int),
        isStatic: Bool
    ) -> Symbol? {
        let candidates = (Catalog.symbolsByName[name] ?? []).filter { symbol in
            guard symbol.isStatic == isStatic else { return false }
            if let type {
                guard let owner = symbol.type, corpus.type(type, matches: owner) else { return false }
            } else if symbol.type != nil {
                return false
            }
            guard let declared = symbol.labels else { return true }
            return Self.matches(labels, declared, defaults: declared.map { _ in true })
        }
        return candidates.first
    }
}

/// Computes one function's summary from its body, the catalog, and the callees' summaries of the previous round.
///
/// The walk is structural: statements in order, branches joined by intersection (what is held on every path), a
/// `defer` run at the end of its scope, a loop body walked once. Closures passed to calls run where the callee's
/// summary or the catalog says; other closure literals are not entered.
struct BodyWalker {
    let corpus: Program
    let summaries: [FunctionKey: FunctionSummary]
    var resolver: Resolver
    var summary = FunctionSummary()
    /// Whether an effect other than an assertion has happened: a confinement asserted after one does not cover the
    /// whole body.
    var acted = false
    /// What is held at each `return`, for ``FunctionSummary/acquires``.
    var exits: [[Region]] = []
    /// The functions of the sources it calls: what its summary depends on.
    var callees: Set<FunctionKey> = []
    /// The domain each returned value tests (nil for one that tests none).
    var conditions: [Domain?] = []
    /// Set when the walk records accesses (``Summaries/accesses(of:in:)``).
    var recording: AccessRecording?
    /// Added to UTF-8 positions inside `body` when `body` was parsed from a slice rather than the whole file.
    var offsetAdjustment = 0
    /// Each call of a function of the sources, with the regions held there that the callee can name (paths from its
    /// `self`).
    var callSites: [(callee: FunctionKey, held: Set<Region>)] = []

    static func summarize(
        _ declaration: FunctionDeclaration,
        body: CodeBlockSyntax?,
        corpus: Program,
        summaries: [FunctionKey: FunctionSummary],
        offsetAdjustment: Int = 0
    ) -> (summary: FunctionSummary, callees: Set<FunctionKey>, callSites: [(callee: FunctionKey, held: Set<Region>)]) {
        var walker = BodyWalker(
            corpus: corpus,
            summaries: summaries,
            resolver: Resolver(corpus: corpus, declaration: declaration)
        )
        walker.offsetAdjustment = offsetAdjustment
        if let body {
            let end = walker.walk(body.statements, held: [])
            // `{ expr }`: a single expression is the returned value.
            if body.statements.count == 1, let expression = body.statements.first?.item.as(ExprSyntax.self) {
                walker.conditions.append(walker.condition(of: expression))
            }
            walker.exits.append(end)
            // Held on every path out: left to the caller.
            var acquired = Set(walker.exits[0])
            for exit in walker.exits.dropFirst() { acquired.formIntersection(exit) }
            walker.summary.acquires = acquired
            // The tested domain, when every returned value tests the same one.
            if let first = walker.conditions.first, walker.conditions.allSatisfy({ $0 == first }) {
                walker.summary.condition = first
            }
        }
        return (walker.summary, walker.callees, walker.callSites)
    }

    /// Walks statements holding `held`, and returns what is held after them.
    mutating func walk(_ statements: CodeBlockItemListSyntax, held: [Region]) -> [Region] {
        recording?.guards.append([])
        defer { recording?.guards.removeLast() }
        var held = held
        var deferred: [CodeBlockSyntax] = []
        for item in statements {
            if let deferStatement = item.item.as(DeferStmtSyntax.self) {
                deferred.append(deferStatement.body)
                continue
            }
            held = walk(item.item, held: held)
        }
        let wasDeferred = recording?.inDefer ?? false
        recording?.inDefer = true
        for body in deferred.reversed() { held = walk(body.statements, held: held) }
        recording?.inDefer = wasDeferred
        return held
    }

    private mutating func walk(_ item: CodeBlockItemSyntax.Item, held: [Region]) -> [Region] {
        if let declaration = item.as(VariableDeclSyntax.self) {
            var held = held
            for binding in declaration.bindings {
                let firstRead = recording?.accesses.count ?? 0
                if let value = binding.initializer?.value { held = evaluate(value, held: held) }
                if let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
                    let value = binding.initializer?.value
                {
                    derive(name, readsFrom: firstRead, in: value)
                }
                if let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text {
                    let annotated = binding.typeAnnotation.flatMap { TypeName.normalize($0.type.trimmedDescription) }
                    let constructed = binding.initializer.flatMap { resolver.type(of: $0.value) }
                    resolver.locals[name] = .some(annotated ?? constructed)
                }
            }
            return held
        }
        if let statement = item.as(StmtSyntax.self) { return walk(statement, held: held) }
        if let expression = item.as(ExprSyntax.self) { return evaluate(expression, held: held) }
        // `#if`: the inactive clauses were blanked (``Program``), so walking every clause walks the active one.
        if let ifConfig = item.as(IfConfigDeclSyntax.self) {
            var held = held
            for clause in ifConfig.clauses {
                if case .statements(let statements) = clause.elements { held = walk(statements, held: held) }
            }
            return held
        }
        return held
    }

    private mutating func walk(_ statement: StmtSyntax, held: [Region]) -> [Region] {
        if let expression = statement.as(ExpressionStmtSyntax.self) {
            return walkExpressionStatement(expression.expression, held: held)
        }
        if let returnStatement = statement.as(ReturnStmtSyntax.self) {
            guard let value = returnStatement.expression else {
                exits.append(held)
                return held
            }
            let after = evaluate(value, held: held)
            if let id = acquiredLifetime(value) { summary.returnsLifetimes.insert(id) }
            conditions.append(condition(of: value))
            exits.append(after)
            return after
        }
        if let guardStatement = statement.as(GuardStmtSyntax.self) {
            let (after, reads) = evaluateConditions(guardStatement.conditions, held: held)
            // A `guard`'s body leaves the scope: a boundary inside it is on no path to what follows.
            let sectionBefore = recording?.section
            recording?.exitingDepth += 1
            _ = walk(guardStatement.body.statements, held: after)
            recording?.exitingDepth -= 1
            if let sectionBefore { recording?.section = sectionBefore }
            // The rest of the block runs only when the guard passed.
            if recording != nil { recording!.guards[recording!.guards.count - 1].formUnion(reads) }
            return after
        }
        if let throwStatement = statement.as(ThrowStmtSyntax.self) {
            return evaluate(throwStatement.expression, held: held)
        }
        if let loop = statement.as(ForStmtSyntax.self) {
            let after = evaluate(loop.sequence, held: held)
            return intersect(after, walk(loop.body.statements, held: after))
        }
        if let loop = statement.as(WhileStmtSyntax.self) {
            let (after, reads) = evaluateConditions(loop.conditions, held: held)
            recording?.conditions.append(reads)
            defer { recording?.conditions.removeLast() }
            return intersect(after, walk(loop.body.statements, held: after))
        }
        if let loop = statement.as(RepeatStmtSyntax.self) {
            let after = walk(loop.body.statements, held: held)
            return evaluate(loop.condition, held: after)
        }
        if let doStatement = statement.as(DoStmtSyntax.self) {
            var result = walk(doStatement.body.statements, held: held)
            for clause in doStatement.catchClauses {
                result = intersect(result, walk(clause.body.statements, held: held))
            }
            return result
        }
        return held
    }

    /// An expression used as a statement: `if` and `switch` expressions branch, everything else evaluates.
    private mutating func walkExpressionStatement(_ expression: ExprSyntax, held: [Region]) -> [Region] {
        if let ifExpression = expression.as(IfExprSyntax.self) { return walkIf(ifExpression, held: held) }
        if let switchExpression = expression.as(SwitchExprSyntax.self) {
            let firstRead = recording?.accesses.count ?? 0
            let after = evaluate(switchExpression.subject, held: held)
            let reads = readsSince(firstRead)
            recording?.conditions.append(reads)
            defer { recording?.conditions.removeLast() }
            var result: [Region]?
            // Each case starts where the switch does; what follows continues from a case that does not leave.
            let entry = recording?.section
            var continuing = entry
            for case .switchCase(let switchCase) in switchExpression.cases {
                if let entry { recording?.section = entry }
                let branch = walk(switchCase.statements, held: after)
                result = result.map { intersect($0, branch) } ?? branch
                if !Self.leaves(switchCase.statements) { continuing = recording?.section }
            }
            if let continuing { recording?.section = continuing }
            return result ?? after
        }
        return evaluate(expression, held: held)
    }

    private mutating func walkIf(_ ifExpression: IfExprSyntax, held: [Region]) -> [Region] {
        let (after, conditionReads) = evaluateConditions(ifExpression.conditions, held: held)
        recording?.conditions.append(conditionReads)
        defer {
            recording?.conditions.removeLast()
            // `if c { return }` without `else`: what follows runs only when `c` was false, as after a `guard`.
            if recording != nil, ifExpression.elseBody == nil, Self.exits(ifExpression.body) {
                recording!.guards[recording!.guards.count - 1].formUnion(conditionReads)
            }
        }
        // A branch that always leaves, without an `else`: what follows the `if` runs only when it was not taken, so a
        // boundary inside it is on no path to that code.
        let sectionBefore = recording?.section
        let thenExitsWithoutElse = ifExpression.elseBody == nil && Self.exits(ifExpression.body)
        if thenExitsWithoutElse { recording?.exitingDepth += 1 }
        let then = walk(ifExpression.body.statements, held: after)
        if thenExitsWithoutElse { recording?.exitingDepth -= 1 }
        if let sectionBefore, thenExitsWithoutElse {
            recording?.section = sectionBefore
        }
        // The `else` starts where the `if` does; what follows continues from a branch that does not leave.
        let thenEnd = recording?.section
        let thenLeaves = Self.leaves(ifExpression.body.statements)
        switch ifExpression.elseBody {
        case .none: return intersect(after, then)
        case .codeBlock(let block)?:
            if let sectionBefore { recording?.section = sectionBefore }
            let otherwise = walk(block.statements, held: after)
            if let thenEnd, !thenLeaves || Self.leaves(block.statements) { recording?.section = thenEnd }
            return intersect(then, otherwise)
        case .ifExpr(let nested)?:
            if let sectionBefore { recording?.section = sectionBefore }
            let otherwise = walkIf(nested, held: after)
            if let thenEnd, !thenLeaves { recording?.section = thenEnd }
            return intersect(then, otherwise)
        }
    }

    /// Whether statements always leave the function: they end with `return` or `throw`.
    static func leaves(_ statements: CodeBlockItemListSyntax) -> Bool {
        guard let last = statements.last?.item else { return false }
        return last.is(ReturnStmtSyntax.self) || last.is(ThrowStmtSyntax.self)
    }

    /// Evaluates an expression: its calls in evaluation order (arguments before the call), and assignments.
    private mutating func evaluate(_ node: some SyntaxProtocol, held: [Region]) -> [Region] {
        var held = held
        if let call = Syntax(node).as(FunctionCallExprSyntax.self),
            let closure = call.calledExpression.as(ClosureExprSyntax.self)
        {
            // `{ … }()`: the closure runs here.
            for argument in call.arguments { held = evaluate(argument.expression, held: held) }
            let saved = resolver.locals
            defer { resolver.locals = saved }
            for name in Self.parameterNames(of: closure) { resolver.locals[name] = .some(nil) }
            return walk(closure.statements, held: held)
        }
        if let call = Syntax(node).as(FunctionCallExprSyntax.self) {
            // The arguments of an assertion are what it checks, not effects before it.
            let actedBefore = acted
            if let base = call.calledExpression.as(MemberAccessExprSyntax.self)?.base, !isHandleCall(call, base: base) {
                held = evaluate(base, held: held)
            }
            for argument in call.arguments where !argument.expression.is(ClosureExprSyntax.self) {
                held = evaluate(argument.expression, held: held)
            }
            if isConfinementCall(call) || isAssertionName(call) { acted = actedBefore }
            return apply(call, held: held)
        }
        if let awaitExpression = Syntax(node).as(AwaitExprSyntax.self) {
            summary.suspends = true
            held = evaluate(awaitExpression.expression, held: held)
            // The function may be suspended here: another task can run before what follows.
            recording?.boundary(.suspension, at: awaitExpression, detail: awaitExpression.expression)
            return held
        }
        if let sequence = Syntax(node).as(SequenceExprSyntax.self) {
            // Sequences are not folded: `x = a + 1` is five elements, the target, `=`, and the value after it.
            let elements = Array(sequence.elements)
            let isAssignment = elements.count >= 3 && elements[1].is(AssignmentExprSyntax.self)
            let compound =
                elements.count >= 3
                && (elements[1].as(BinaryOperatorExprSyntax.self).map {
                    Self.compoundOperators.contains($0.operator.text)
                } ?? false)
            if isAssignment || compound {
                let firstRead = recording?.accesses.count ?? 0
                let value = elements.dropFirst(2)
                for element in value { held = evaluate(element, held: held) }
                // `x += 1` reads x first, in the same section.
                if compound { held = evaluate(elements[0], held: held) }
                if value.count == 1 { recordStore(target: elements[0], value: elements[2]) }
                recordWrite(target: elements[0], valueReadsFrom: firstRead, value: Array(value), held: held)
                acted = true
                return held
            }
        }
        if let expression = Syntax(node).as(ExprSyntax.self), let member = selfMember(expression) {
            if case .unknown = resolver.resolveGetter(expression) {
                summary.reads.insert(member)
                // `self.x` is read, and through it `x`; a subscript of it (`x[k]`) is walked by its parent.
                _ = recording?.record(.read, member: member, at: expression, held: held)
                return held
            }
        }
        // `x[k]` reads `x` and `k`: the key is a read the access depends on, like the base.
        if recording != nil, let subscriptCall = Syntax(node).as(SubscriptCallExprSyntax.self) {
            for argument in subscriptCall.arguments { held = evaluate(argument.expression, held: held) }
            return evaluate(subscriptCall.calledExpression, held: held)
        }
        // Closures not passed to a call are values: their bodies run elsewhere.
        if Syntax(node).is(ClosureExprSyntax.self) { return held }
        // Naming a computed property runs its getter.
        if let expression = Syntax(node).as(ExprSyntax.self),
            expression.is(DeclReferenceExprSyntax.self) || expression.is(MemberAccessExprSyntax.self),
            case .function(let key, let receiver) = resolver.resolveGetter(expression)
        {
            if let base = expression.as(MemberAccessExprSyntax.self)?.base { held = evaluate(base, held: held) }
            return applyFunction(key, receiver: receiver, call: nil, held: held)
        }
        // `x.name` evaluates `x`: `name` is a member of `x`'s value, not a reference to anything here (an
        // `entry.items.isEmpty` read is not a call of the enclosing type's own `isEmpty` getter).
        if let access = Syntax(node).as(MemberAccessExprSyntax.self) {
            return access.base.map { evaluate($0, held: held) } ?? held
        }
        for child in Syntax(node).children(viewMode: .sourceAccurate) {
            held = evaluate(child, held: held)
        }
        return held
    }

    /// What a resolved call does to the held regions and the summary.
    private mutating func apply(_ call: FunctionCallExprSyntax, held: [Region]) -> [Region] {
        anchors.append(Syntax(call))
        defer { anchors.removeLast() }
        let callee = resolver.resolve(call)
        let closures = closureArguments(of: call)
        switch callee {
        case .closureParameter(let index):
            record(called: index, held: held)
            if !acted { summary.callsClosureFirst.insert(index) }
            acted = true
            return held
        case .primitive(let symbol, let receiver):
            return applyPrimitive(symbol, receiver: receiver, call: call, closures: closures, held: held)
        case .function(let key, let receiver):
            return applyFunction(key, receiver: receiver, call: call, held: held)
        case .inert:
            if !isAssertion(call), !call.calledExpression.is(MemberAccessExprSyntax.self) {
                // A construction `T(…)` acts (it runs an initializer); a check does not.
                if call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text.first?.isUppercase == true {
                    acted = true
                }
            }
            return held
        case .unknown:
            summary.unresolvedCalls += 1
            recording?.opaque(at: call)
            acted = true
            return held
        }
    }

    /// A call of a function of the sources (`call` nil for a getter): its summary's effects, as seen from here.
    private mutating func applyFunction(
        _ key: FunctionKey,
        receiver: String?,
        call: FunctionCallExprSyntax?,
        held: [Region]
    ) -> [Region] {
        do {
            callees.insert(key)
            callSites.append((key, Self.inCalleeFrame(held, receiver: receiver)))
            // A `mutating` method of the sources writes the stored property it is called on, as a catalog mutation
            // (`items.append`) does, whether or not its own summary is ready.
            if corpus.functions[key]?.isMutating == true, let call, let receiver,
                let member = Self.member(ofPath: receiver)
            {
                let deps = argumentDerivations(call)
                _ = recording?.record(.write, member: member, at: call, held: held, dependsOn: deps)
            }
            guard let calleeSummary = summaries[key] else {
                // Not summarized yet (an earlier round) or not at all: nothing is claimed through it.
                summary.unresolvedCalls += 1
                acted = true
                return held
            }
            // A callee that asserts at its entry, called before anything else, confines this body too; the call is an
            // effect either way.
            // Its domains are named from its `self`: seen from here, through the receiver.
            let wasActing = acted
            if !wasActing {
                for domain in calleeSummary.confinement.sorted() {
                    if let seen = rebase(domain, receiver: receiver ?? "self") { summary.confinement.insert(seen) }
                }
            }
            acted = true
            let arguments = call.map { argumentPaths(of: $0, key: key) } ?? [:]
            if let call {
                for (position, argument) in closureArguments(of: call) {
                    guard let regions = calleeSummary.calledClosures[position] else { continue }
                    let rebased = rebase(regions, receiver: receiver, arguments: arguments)
                    let inside = held + rebased.sorted()
                    // A callee whose first act is to call the closure (`debugOnly { … }`) runs it at once: what the
                    // closure asserts first, the caller asserts.
                    if !wasActing, calleeSummary.callsClosureFirst.contains(position) { acted = false }
                    _ = walkArgument(argument, held: inside)
                    acted = true
                    // The callee releases what it held over the closure when the closure returns: a boundary here,
                    // as for a catalog `withLock`.
                    if !rebased.isEmpty, recording != nil {
                        recording!.boundary(.release, at: call, detail: call, releasedRegions: rebased)
                    }
                }
                for (position, expression) in parameterArguments(of: call, key: key) {
                    guard let stored = calleeSummary.stores[position] else { continue }
                    if let captured = selfCaptureKind(expression) {
                        storeSelf(rebase(stored, receiver: receiver), at: call, viaClosure: captured.viaClosure)
                    } else if let parameter = parameterIndex(expression) {
                        summary.stores[parameter, default: []].formUnion(rebase(stored, receiver: receiver))
                    }
                }
            }
            if calleeSummary.suspends { summary.suspends = true }
            // A synchronous, non-releasing helper on `self` (e.g. `isStillPending(id)` or a computed getter):
            // its member reads propagate to callers and count as current-section reads at the call site.
            if receiver == "self", !calleeSummary.reads.isEmpty, !calleeSummary.suspends,
                calleeSummary.releases.isEmpty
            {
                summary.reads.formUnion(calleeSummary.reads)
                if recording != nil, let anchor = call.map(Syntax.init) ?? anchors.last {
                    for member in calleeSummary.reads.sorted() {
                        _ = recording!.record(.read, member: member, at: anchor, held: held)
                    }
                }
            }
            // A method of `self` that stores its `self` stores this one.
            if receiver == "self", !calleeSummary.selfStores.isEmpty, let anchor = anchors.last ?? call.map(Syntax.init)
            {
                for (storage, info) in calleeSummary.selfStores {
                    storeSelf([storage], at: anchor, viaClosure: info.viaClosure)
                }
            }
            // What the callee leaves held, or releases.
            var after = held + rebase(calleeSummary.acquires, receiver: receiver, arguments: arguments).sorted()
            for region in rebase(calleeSummary.releases, receiver: receiver, arguments: arguments).sorted() {
                after = release(region, from: after)
            }
            return after
        }
    }

    private mutating func applyPrimitive(
        _ symbol: Symbol,
        receiver: String?,
        call: FunctionCallExprSyntax,
        closures: [(Int, ExprSyntax)],
        held: [Region]
    ) -> [Region] {
        // Confinement: an assertion before any other effect confines the whole body.
        if let confinement = Catalog.confinements.first(where: { $0.call == symbol }) {
            if !acted, let domain = domain(confinement.to, call: call, receiver: receiver) {
                summary.confinement.insert(domain)
            }
            return held
        }
        acted = true
        // A mutating method on a stored property writes it.
        if Catalog.mutations.contains(symbol), let receiver, let member = Self.member(ofPath: receiver) {
            let deps = argumentDerivations(call)
            _ = recording?.record(.write, member: member, at: call, held: held, dependsOn: deps)
            return held
        }
        // Mutual exclusion.
        for exclusion in Catalog.exclusions {
            guard let lockPath = lockPath(exclusion.lock, call: call, receiver: receiver) else { continue }
            let region = Region(path: lockPath, primitive: exclusion.id)
            if exclusion.acquire.contains(symbol) { return held + [region] }
            if exclusion.release.contains(symbol) { return release(region, from: held) }
            if exclusion.scoped.contains(symbol) {
                // Held for the call whatever it is given: a closure, or a key path (`state.withLock(\.count)`).
                var after = held + [region]
                // A lock that carries its value hands it to the closure: its first parameter is the lock's storage.
                let storage = exclusion.passesValue ? lockPath : nil
                for (_, argument) in closures {
                    after = walkArgument(argument, held: held + [region], firstParameterPath: storage)
                }
                return release(region, from: after)
            }
        }
        // A pointer into a value's storage, given to the closure: its parameter is that storage.
        if let projection = Catalog.projections.first(where: { $0.call == symbol }) {
            let base: String?
            switch projection.of {
            case .receiver: base = receiver
            default: base = argument(projection.of, of: call).flatMap { resolver.path(of: $0) }
            }
            let projected = base.map { path in projection.part.map { path + "." + $0 } ?? path }
            var after = held
            for (_, argument) in closures {
                after = walkArgument(argument, held: held, firstParameterPath: projected)
            }
            return after
        }
        // A block run on a serial queue: `sync` now, `async` later; both inside the queue's region.
        for queue in Catalog.serialQueues where queue.runs.contains(symbol) {
            guard let receiver, isSerialQueue(receiver) else { break }
            let region = Region(path: receiver, primitive: queue.id)
            if symbol.name == "sync" {
                var after = held + [region]
                for (_, argument) in closures { after = walkArgument(argument, held: held + [region]) }
                return release(region, from: after)
            }
            return held
        }
        // Retention: a parameter handed to a retaining primitive is kept by its owner.
        for retention in Catalog.retentions where retention.call == symbol {
            guard let argument = argument(retention.retained, of: call) else { continue }
            let owner: String
            switch retention.owner {
            case .receiver: owner = receiver ?? "unknown"
            case .process: owner = "process"
            default: owner = "result"
            }
            if let captured = selfCaptureKind(argument) {
                storeSelf([.retained(id: retention.id, owner: owner)], at: call, viaClosure: captured.viaClosure)
            } else if let parameter = parameterIndex(argument) {
                summary.stores[parameter, default: []].insert(.retained(id: retention.id, owner: owner))
            }
        }
        return held
    }

    // MARK: - Pieces

    private mutating func record(called index: Int, held: [Region]) {
        let regions = Set(held)
        if let existing = summary.calledClosures[index] {
            summary.calledClosures[index] = existing.intersection(regions)
        } else {
            summary.calledClosures[index] = regions
        }
    }

    /// A closure argument runs: a literal is walked; a closure parameter passed on is called there. Returns what is held
    /// after it. `firstParameterPath` is the access path the closure's first parameter stands for (a projection).
    private mutating func walkArgument(
        _ argument: ExprSyntax,
        held: [Region],
        firstParameterPath: String? = nil
    ) -> [Region] {
        if let closure = argument.as(ClosureExprSyntax.self) {
            let savedLocals = resolver.locals
            let savedAliases = resolver.aliases
            defer {
                resolver.locals = savedLocals
                resolver.aliases = savedAliases
            }
            // The closure's parameters are its locals: `state` in `withLock { state in … }` is not `self.state`.
            for name in Self.parameterNames(of: closure) { resolver.locals[name] = .some(nil) }
            if let firstParameterPath, let name = Self.firstParameterName(of: closure) {
                resolver.locals[name] = nil
                resolver.aliases[name] = firstParameterPath
            }
            return walk(closure.statements, held: held)
        }
        if let index = parameterIndex(argument), resolver.declaration.parameters[index].isClosure {
            record(called: index, held: held)
        }
        return held
    }

    /// The names a closure's parameters bind.
    static func parameterNames(of closure: ClosureExprSyntax) -> [String] {
        switch closure.signature?.parameterClause {
        case .simpleInput(let list)?: return list.map(\.name.text)
        case .parameterClause(let clause)?: return clause.parameters.map { ($0.secondName ?? $0.firstName).text }
        case nil: return []
        }
    }

    /// The name of a closure's first parameter: `{ lockPtr in … }`, `{ (lockPtr) in … }`, `$0`.
    private static func firstParameterName(of closure: ClosureExprSyntax) -> String? {
        guard let signature = closure.signature else { return "$0" }
        switch signature.parameterClause {
        case .simpleInput(let list)?: return list.first?.name.text
        case .parameterClause(let clause)?: return clause.parameters.first.map { ($0.secondName ?? $0.firstName).text }
        case nil: return "$0"
        }
    }

    /// Releases `region`: the last hold of it, or, when none is held, a release of the caller's.
    private mutating func release(_ region: Region, from held: [Region]) -> [Region] {
        if recording != nil, let anchor = currentAnchor {
            recording!.boundary(.release, at: anchor, detail: anchor, releasedRegions: [region])
        }
        var remaining = held
        if let index = remaining.lastIndex(of: region) {
            remaining.remove(at: index)
        } else {
            summary.releases.insert(region)
        }
        return remaining
    }

    /// The access paths of a call's arguments, by the callee's parameter names: what a callee's `param:` paths mean
    /// here.
    private func argumentPaths(of call: FunctionCallExprSyntax, key: FunctionKey) -> [String: String] {
        guard let declaration = corpus.functions[key] else { return [:] }
        var paths: [String: String] = [:]
        var index = 0
        for argument in call.arguments {
            while index < declaration.parameters.count {
                let parameter = declaration.parameters[index]
                index += 1
                if parameter.label == (argument.label?.text ?? "_") {
                    if let path = resolver.path(of: argument.expression) { paths[parameter.name] = path }
                    break
                }
            }
        }
        return paths
    }

    /// The closure arguments of a call, by the parameter position they fill (trailing closures last).
    private func closureArguments(of call: FunctionCallExprSyntax) -> [(Int, ExprSyntax)] {
        Self.allArguments(of: call).filter { _, expression in
            expression.is(ClosureExprSyntax.self)
                || parameterIndex(expression).map({ resolver.declaration.parameters[$0].isClosure }) == true
        }
    }

    private func parameterIndex(_ expression: ExprSyntax) -> Int? {
        guard let name = expression.as(DeclReferenceExprSyntax.self)?.baseName.text,
            resolver.locals[name] == nil
        else { return nil }
        return resolver.declaration.parameters.firstIndex { $0.name == name }
    }

    private func argument(_ subject: Subject, of call: FunctionCallExprSyntax) -> ExprSyntax? {
        switch subject {
        case .argument(let index):
            let arguments = Array(call.arguments)
            if index < arguments.count { return arguments[index].expression }
            return index == arguments.count ? call.trailingClosure.map(ExprSyntax.init) : nil
        case .labeled(let label):
            if let labelled = call.arguments.first(where: { $0.label?.text == label }) { return labelled.expression }
            return call.trailingClosure.map(ExprSyntax.init)
        default:
            return nil
        }
    }

    private func lockPath(_ subject: Subject, call: FunctionCallExprSyntax, receiver: String?) -> String? {
        switch subject {
        case .receiver: return receiver
        case .argument, .labeled: return argument(subject, of: call).flatMap { resolver.path(of: $0) }
        default: return nil
        }
    }

    private func domain(_ domain: Confinement.Domain, call: FunctionCallExprSyntax, receiver: String?) -> Domain? {
        switch domain {
        case .main: return .main
        case .queue(let subject):
            // `.onQueue(q)` and `.onQueueAsBarrier(q)` name the queue; `.notOnQueue(q)` confines to nothing.
            guard let condition = argument(subject, of: call)?.as(FunctionCallExprSyntax.self),
                let name = condition.calledExpression.as(MemberAccessExprSyntax.self)?.declName.baseName.text,
                ["onQueue", "onQueueAsBarrier"].contains(name), let queue = condition.arguments.first?.expression
            else { return nil }
            return resolver.path(of: queue).map(Domain.queue)
        case .actor: return receiver.map(Domain.actor)
        case .lockOwner(let subject): return lockPath(subject, call: call, receiver: receiver).map(Domain.lockOwner)
        }
    }

    private func isSerialQueue(_ path: String) -> Bool {
        guard path.hasPrefix("self."), let type = resolver.enclosingType else { return false }
        let name = String(path.dropFirst("self.".count))
        guard !name.contains(".") else { return false }
        return corpus.member(name, of: type)?.isSerialQueue == true
    }

    /// Whether `call` is made on a lock, a queue or a value's storage handle named by a path (`self.lock.lock()`,
    /// `self.state.withLock { … }`, `queue.sync { … }`): the receiver is a handle, not state the call reads.
    private func isHandleCall(_ call: FunctionCallExprSyntax, base: ExprSyntax) -> Bool {
        guard base.is(DeclReferenceExprSyntax.self) || base.is(MemberAccessExprSyntax.self),
            case .primitive(let symbol, _) = resolver.resolve(call)
        else { return false }
        return Catalog.exclusions.contains {
            $0.acquire.contains(symbol) || $0.release.contains(symbol) || $0.scoped.contains(symbol)
        }
            || Catalog.serialQueues.contains { $0.runs.contains(symbol) }
            || Catalog.projections.contains { $0.call == symbol }
            || Catalog.confinements.contains { $0.call == symbol }
    }

    /// Whether `call` resolves to a catalog confinement assertion.
    private func isConfinementCall(_ call: FunctionCallExprSyntax) -> Bool {
        guard case .primitive(let symbol, _) = resolver.resolve(call) else { return false }
        return Catalog.confinements.contains { $0.call == symbol }
    }

    /// Whether `call` is the standard library's `precondition` or `assert`, which the sources do not redeclare.
    private func isAssertionName(_ call: FunctionCallExprSyntax) -> Bool {
        guard let name = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text else { return false }
        return ["precondition", "assert"].contains(name) && corpus.byName[name] == nil
    }

    /// `precondition(…)` and `assert(…)`: a check, not an effect; and the condition they test, when it is a catalog
    /// confinement (`Thread.isMainThread`), confines like a call.
    private mutating func isAssertion(_ call: FunctionCallExprSyntax) -> Bool {
        guard let name = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text,
            ["precondition", "assert"].contains(name), corpus.byName[name] == nil
        else { return false }
        if !acted, let tested = call.arguments.first.flatMap({ condition(of: $0.expression) }) {
            summary.confinement.insert(tested)
        }
        return true
    }

    /// Whether a block always leaves its enclosing scope: it ends with `return`, `throw`, `break` or `continue`.
    static func exits(_ block: CodeBlockSyntax) -> Bool {
        guard let last = block.statements.last?.item else { return false }
        return last.is(ReturnStmtSyntax.self) || last.is(ThrowStmtSyntax.self) || last.is(BreakStmtSyntax.self)
            || last.is(ContinueStmtSyntax.self)
    }

    static let compoundOperators: Set<String> = ["+=", "-=", "*=", "/=", "%=", "&=", "|=", "^=", "<<=", ">>="]

    /// The syntax a release happens at, for the boundary's line: the call being applied.
    var currentAnchor: Syntax? { anchors.last }

    /// The calls being applied, innermost last.
    var anchors: [Syntax] = []

    /// The stored property of `self` an expression names: `x`, `self.x`, `self.x.y` → `x`.
    private func selfMember(_ expression: ExprSyntax) -> String? {
        guard expression.is(DeclReferenceExprSyntax.self) || expression.is(MemberAccessExprSyntax.self),
            let path = resolver.path(of: expression)
        else { return nil }
        return Self.member(ofPath: path)
    }

    /// The access path of a stored property of `self`, without `self.`: `x`, `x.y`; nil for a path not from `self`.
    static func member(ofPath path: String) -> String? {
        guard path.hasPrefix("self."), path.count > "self.".count else { return nil }
        return String(path.dropFirst("self.".count))
    }

    /// A branch's conditions: what is held after them, and the reads they depend on (directly, or through the locals
    /// they name).
    private mutating func evaluateConditions(
        _ conditions: ConditionElementListSyntax,
        held: [Region]
    ) -> (held: [Region], reads: Set<Int>) {
        let firstRead = recording?.accesses.count ?? 0
        var after = held
        for condition in conditions { after = evaluateCondition(condition, held: after) }
        return (after, readsSince(firstRead).union(localDerivations(in: conditions)))
    }

    /// A condition: `if let x = expr` binds `x` to what `expr` read.
    private mutating func evaluateCondition(_ condition: ConditionElementSyntax, held: [Region]) -> [Region] {
        if case .optionalBinding(let binding) = condition.condition, let value = binding.initializer?.value {
            let firstRead = recording?.accesses.count ?? 0
            let after = evaluate(value, held: held)
            if let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text {
                derive(name, readsFrom: firstRead, in: value)
            }
            return after
        }
        return evaluate(Syntax(condition.condition), held: held)
    }

    private func readsSince(_ first: Int) -> Set<Int> {
        guard let recording else { return [] }
        return Set((first..<recording.accesses.count).filter { recording.accesses[$0].kind == .read })
    }

    /// Records that local `name` derives from the reads made since `first`, and from the locals `value` names.
    private mutating func derive(_ name: String, readsFrom first: Int, in value: ExprSyntax) {
        guard recording != nil else { return }
        recording!.derived[name] = readsSince(first).union(localDerivations(in: value))
    }

    /// The reads the locals an expression names derive from.
    private func localDerivations(in node: some SyntaxProtocol) -> Set<Int> {
        guard let recording else { return [] }
        var reads: Set<Int> = []
        for token in Syntax(node).tokens(viewMode: .sourceAccurate) {
            guard case .identifier = token.tokenKind else { continue }
            reads.formUnion(recording.derived[token.text] ?? [])
        }
        return reads
    }

    private func argumentDerivations(_ call: FunctionCallExprSyntax) -> Set<Int> {
        var reads = recording?.controlDependencies ?? []
        for argument in call.arguments { reads.formUnion(localDerivations(in: argument.expression)) }
        return reads
    }

    /// `self.x = value`, `x += 1`: a write of a stored property, depending on the enclosing conditions and on the
    /// earlier reads the value's locals derive from.
    private mutating func recordWrite(
        target: ExprSyntax,
        valueReadsFrom first: Int,
        value: [ExprSyntax],
        held: [Region]
    ) {
        guard recording != nil, let path = resolver.path(of: target), let member = Self.member(ofPath: path) else {
            return
        }
        var deps = recording!.controlDependencies
        for element in value { deps.formUnion(localDerivations(in: element)) }
        _ = recording!.record(.write, member: member, at: target, held: held, dependsOn: deps)
    }

    /// The domain a Boolean expression tests: `Thread.isMainThread`; the calling thread's identity compared with a
    /// stored one (`Thread.current == self.thread`, `pthread_equal(pthread_self(), self.thread) != 0`); a getter or
    /// function of the sources whose summary tests one. Nil otherwise.
    func condition(of expression: ExprSyntax) -> Domain? {
        if let path = resolver.executorTest(expression) { return .executor(path) }
        if let access = expression.as(MemberAccessExprSyntax.self),
            access.base?.as(DeclReferenceExprSyntax.self)?.baseName.text == "Thread",
            access.declName.baseName.text == "isMainThread"
        {
            return .main
        }
        if let sequence = expression.as(SequenceExprSyntax.self) {
            let elements = Array(sequence.elements)
            guard elements.count == 3, let op = elements[1].as(BinaryOperatorExprSyntax.self)?.operator.text else {
                return nil
            }
            if op == "==" { return threadComparison(elements[0], elements[2]) }
            // `pthread_equal(a, b) != 0`
            if op == "!=", elements[2].as(IntegerLiteralExprSyntax.self)?.literal.text == "0",
                let call = elements[0].as(FunctionCallExprSyntax.self),
                case .primitive(let symbol, _) = resolver.resolve(call), symbol == Catalog.threadEquality,
                call.arguments.count == 2
            {
                let arguments = call.arguments.map(\.expression)
                return threadComparison(arguments[0], arguments[1])
            }
            return nil
        }
        let callee: Callee
        if let call = expression.as(FunctionCallExprSyntax.self) {
            callee = resolver.resolve(call)
        } else {
            callee = resolver.resolveGetter(expression)
        }
        guard case .function(let key, let receiver) = callee, let tested = summaries[key]?.condition else { return nil }
        return rebase(tested, receiver: receiver)
    }

    /// The thread two compared values test: the calling thread's identity on one side, a stored one on the other.
    private func threadComparison(_ lhs: ExprSyntax, _ rhs: ExprSyntax) -> Domain? {
        if isThreadIdentity(lhs), let path = resolver.path(of: rhs) { return .thread(path) }
        if isThreadIdentity(rhs), let path = resolver.path(of: lhs) { return .thread(path) }
        return nil
    }

    /// `Thread.current`, `pthread_self()`: the calling thread's identity.
    private func isThreadIdentity(_ expression: ExprSyntax) -> Bool {
        if let call = expression.as(FunctionCallExprSyntax.self),
            case .primitive(let symbol, _) = resolver.resolve(call)
        {
            return Catalog.threadIdentities.contains { $0.value == symbol }
        }
        if let access = expression.as(MemberAccessExprSyntax.self),
            let base = access.base?.as(DeclReferenceExprSyntax.self)?.baseName.text
        {
            return Catalog.threadIdentities.contains {
                $0.value.type == base && $0.value.name == access.declName.baseName.text && $0.value.isStatic
            }
        }
        return false
    }

    /// A callee's domain, whose paths start at its `self`, as seen from here.
    private func rebase(_ domain: Domain, receiver: String?) -> Domain? {
        switch domain {
        case .main: return .main
        case .queue(let path): return rebase(path, receiver: receiver).map(Domain.queue)
        case .actor(let path): return rebase(path, receiver: receiver).map(Domain.actor)
        case .lockOwner(let path): return rebase(path, receiver: receiver).map(Domain.lockOwner)
        case .thread(let path): return rebase(path, receiver: receiver).map(Domain.thread)
        case .executor(let path): return rebase(path, receiver: receiver).map(Domain.executor)
        }
    }

    /// `x = p`, `self.x.y = p`, `self.handlers[k] = p`: a parameter stored into a member.
    private mutating func recordStore(target: ExprSyntax, value: ExprSyntax) {
        var target = target
        if let subscriptCall = target.as(SubscriptCallExprSyntax.self) { target = subscriptCall.calledExpression }
        guard let path = resolver.path(of: target), path.hasPrefix("self.") else { return }
        var value = value
        while let wrapped = value.as(TryExprSyntax.self)?.expression ?? value.as(AwaitExprSyntax.self)?.expression {
            value = wrapped
        }
        if let captured = selfCaptureKind(value) {
            let storage: Storage =
                captured.retention.map { .retained(id: $0, owner: path) } ?? .member(path)
            storeSelf([storage], at: value, viaClosure: captured.viaClosure)
        } else if let parameter = parameterIndex(value) {
            summary.stores[parameter, default: []].insert(.member(path))
        } else if let call = value.as(FunctionCallExprSyntax.self), let key = resolver.initializer(call),
            callees.insert(key).inserted || true, let initializer = summaries[key]
        {
            // `self.child = Child(owner: self)`: what the initializer stores in its `self` is stored in `self.child`.
            for (position, expression) in parameterArguments(of: call, key: key) {
                guard let stored = initializer.stores[position] else { continue }
                let seen = rebase(stored, receiver: path)
                if let captured = selfCaptureKind(expression) {
                    storeSelf(seen, at: value, viaClosure: captured.viaClosure)
                } else if let parameter = parameterIndex(expression) {
                    summary.stores[parameter, default: []].formUnion(seen)
                }
            }
        }
    }

    /// Every argument of `call` matched to its parameter index in `key`, accounting for omitted defaulted parameters
    /// (`withFfi(priority: .userInitiated) { … }` passes the trailing closure to the last parameter, not parameter 1).
    private func parameterArguments(of call: FunctionCallExprSyntax, key: FunctionKey) -> [(Int, ExprSyntax)] {
        guard let declaration = corpus.functions[key] else { return Self.allArguments(of: call) }
        let trailingCount = (call.trailingClosure == nil ? 0 : 1) + call.additionalTrailingClosures.count
        let fixed = declaration.parameters.count - trailingCount
        guard fixed >= 0 else { return [] }
        var result: [(Int, ExprSyntax)] = []
        var index = 0
        for argument in call.arguments {
            let label = argument.label?.text ?? "_"
            while index < fixed, declaration.parameters[index].label != label { index += 1 }
            guard index < fixed else { break }
            result.append((index, argument.expression))
            index += 1
        }
        var trailingIndex = fixed
        if let trailing = call.trailingClosure, trailingIndex < declaration.parameters.count {
            result.append((trailingIndex, ExprSyntax(trailing)))
            trailingIndex += 1
        }
        for additional in call.additionalTrailingClosures where trailingIndex < declaration.parameters.count {
            result.append((trailingIndex, ExprSyntax(additional.closure)))
            trailingIndex += 1
        }
        return result
    }

    /// Every argument of `call` in parameter order, trailing closures included.
    static func allArguments(of call: FunctionCallExprSyntax) -> [(Int, ExprSyntax)] {
        var result = call.arguments.enumerated().map { ($0.offset, $0.element.expression) }
        var position = result.count
        if let trailing = call.trailingClosure {
            result.append((position, ExprSyntax(trailing)))
            position += 1
        }
        for additional in call.additionalTrailingClosures {
            result.append((position, ExprSyntax(additional.closure)))
            position += 1
        }
        return result
    }

    /// Whether `expression` evaluates to a value that keeps `self` strongly: `self` itself, a closure that captures
    /// `self` strongly, or a retaining primitive call whose result keeps such a value (`UIAction { _ in self.f() }`).
    /// Nil when `expression` does not keep `self` strongly; otherwise whether it keeps it through a closure (`true`)
    /// or as `self` directly (`false`).
    /// Nil when `expression` does not keep `self` strongly; otherwise whether it keeps it through a closure (`true`)
    /// or directly (`false`), and any catalog retention whose result holds it (e.g. `URLSession`, `CADisplayLink`).
    private func selfCaptureKind(_ expression: ExprSyntax) -> (viaClosure: Bool, retention: String?)? {
        var expression = expression
        while let wrapped = expression.as(TryExprSyntax.self)?.expression
            ?? expression.as(AwaitExprSyntax.self)?.expression
        {
            expression = wrapped
        }
        if expression.as(DeclReferenceExprSyntax.self)?.baseName.text == "self" { return (false, nil) }
        if let closure = expression.as(ClosureExprSyntax.self) {
            return Self.capturesSelfStrongly(closure) ? (true, nil) : nil
        }
        if let call = expression.as(FunctionCallExprSyntax.self),
            let name = call.calledExpression.as(DeclReferenceExprSyntax.self)?.baseName.text,
            name.first?.isUppercase == true
        {
            for retention in Catalog.retentions
            where retention.owner == .result && retention.call.name == "init" && retention.call.type == name {
                if let retained = argument(retention.retained, of: call), let inner = selfCaptureKind(retained) {
                    return (inner.viaClosure, retention.id)
                }
            }
        }
        return nil
    }

    /// Whether `closure` captures its enclosing `self` strongly: no `[weak self]` or `[unowned self]`, and either an
    /// explicit strong capture (`[self]`, `[me = self]`) or `self` referenced in its body (not shadowed by a nested
    /// weak capture).
    static func capturesSelfStrongly(_ closure: ClosureExprSyntax) -> Bool {
        if let items = closure.signature?.capture?.items {
            for item in items {
                let specifier = item.specifier?.specifier.text
                let isWeak = specifier == "weak" || specifier == "unowned"
                if let initializer = item.initializer {
                    if initializer.value.as(DeclReferenceExprSyntax.self)?.baseName.text == "self" {
                        return !isWeak
                    }
                } else if item.name.text == "self" {
                    return !isWeak
                }
            }
        }
        let finder = SelfReferenceFinder(viewMode: .sourceAccurate)
        finder.walk(closure.statements)
        return finder.found
    }

    /// `self` kept where `storages` say, from the statement `node` is in: the first offset of each is kept.
    private mutating func storeSelf(_ storages: Set<Storage>, at node: some SyntaxProtocol, viaClosure: Bool) {
        let offset = (anchors.first ?? Syntax(node)).positionAfterSkippingLeadingTrivia.utf8Offset + offsetAdjustment
        for storage in storages where Self.ownedBySelf(storage) {
            if let existing = summary.selfStores[storage], existing.offset <= offset { continue }
            summary.selfStores[storage] = FunctionSummary.SelfStore(offset: offset, viaClosure: viaClosure)
        }
    }

    /// Whether `storage` is rooted at `self` (not a parameter such as `view.component` or an unknown receiver): only
    /// what `self` itself owns closes a cycle back to `self`.
    static func ownedBySelf(_ storage: Storage) -> Bool {
        switch storage {
        case .member(let path): path.hasPrefix("self.")
        case .retained(_, let owner): owner == "self" || owner.hasPrefix("self.")
        }
    }

    /// The lifetime an expression acquires: a catalog acquisition whose result holds it.
    private func acquiredLifetime(_ expression: ExprSyntax) -> String? {
        var expression = expression
        if let tryExpression = expression.as(TryExprSyntax.self) { expression = tryExpression.expression }
        guard let call = expression.as(FunctionCallExprSyntax.self),
            case .primitive(let symbol, _) = resolver.resolve(call)
        else { return nil }
        return Catalog.lifetimes.first { $0.held == .result && !$0.endsOnDeinit && $0.acquire.contains(symbol) }?.id
    }

    /// Paths of a callee, which start at its `self` or at one of its parameters, as seen from here: through `receiver`,
    /// or the argument given for that parameter.
    private func rebase(_ regions: Set<Region>, receiver: String?, arguments: [String: String] = [:]) -> Set<Region> {
        Set(
            regions.compactMap { region in
                let path: String?
                if region.path.hasPrefix("param:") {
                    let rest = region.path.dropFirst("param:".count)
                    let name = rest.split(separator: ".", maxSplits: 1).first.map(String.init) ?? String(rest)
                    path = arguments[name].map { $0 + rest.dropFirst(name.count) }
                } else {
                    path = rebase(region.path, receiver: receiver)
                }
                return path.map { Region(path: $0, primitive: region.primitive) }
            }
        )
    }

    private func rebase(_ stored: Set<Storage>, receiver: String?) -> Set<Storage> {
        Set(
            stored.compactMap { storage in
                switch storage {
                case .member(let path): return rebase(path, receiver: receiver).map(Storage.member)
                case .retained(let id, let owner):
                    return .retained(
                        id: id,
                        owner: owner == "process" ? owner : rebase(owner, receiver: receiver) ?? "unknown"
                    )
                }
            }
        )
    }

    private func rebase(_ path: String, receiver: String?) -> String? {
        guard path == "self" || path.hasPrefix("self.") else { return nil }
        guard let receiver else { return nil }
        return receiver + path.dropFirst("self".count)
    }

    /// Regions held at a call, as the callee names them: those under its receiver (`self.lock` for a call on `self`,
    /// `self.lock` for `self.child.lock` on `self.child`).
    static func inCalleeFrame(_ held: [Region], receiver: String?) -> Set<Region> {
        guard let receiver else { return [] }
        return Set(
            held.compactMap { region in
                if region.path == receiver { return Region(path: "self", primitive: region.primitive) }
                guard region.path.hasPrefix(receiver + ".") else { return nil }
                return Region(path: "self" + region.path.dropFirst(receiver.count), primitive: region.primitive)
            }
        )
    }

    private func intersect(_ lhs: [Region], _ rhs: [Region]) -> [Region] {
        lhs.filter { rhs.contains($0) }
    }
}

/// Whether a closure body mentions `self`, outside any nested closure that binds `self` weakly in its capture list,
/// and outside a metatype (`Self.self`, `T.self`).
private final class SelfReferenceFinder: SyntaxVisitor {
    var found = false

    override func visit(_ node: DeclReferenceExprSyntax) -> SyntaxVisitorContinueKind {
        guard !found else { return .skipChildren }
        if node.baseName.tokenKind == .keyword(.self) {
            // `Decoder.OutboundIn.self` is a metatype (`MemberAccessExprSyntax` whose `declName` is `self`), not `self`.
            if node.parent?.is(MemberAccessExprSyntax.self) == true,
                node.parent?.as(MemberAccessExprSyntax.self)?.declName.baseName.text == "self"
            {
                return .skipChildren
            }
            found = true
        }
        return .skipChildren
    }

    override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        guard !found else { return .skipChildren }
        if node.declName.baseName.tokenKind == .keyword(.self) {
            // `T.self`: walk only the base (`T`), not the `.self` metatype suffix.
            if let base = node.base { walk(base) }
            return .skipChildren
        }
        return .visitChildren
    }

    override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind {
        guard !found else { return .skipChildren }
        // A nested closure's capture list is evaluated in this closure: `[weak self]` here still needs `self` alive
        // when the outer closure runs, so the outer closure captures `self` strongly.
        if let capture = node.signature?.capture { walk(capture) }
        return .skipChildren
    }
}
