import SwiftSyntax

/// Lowers a function body to a ``ControlFlowGraph``.
///
/// Statements are lowered in order, each taking the edges still waiting for a target (`Open`) and returning the
/// ones it leaves open. A statement that never completes (`return`, `throw`, `fatalError`) returns none, so what
/// follows it in the block is dead and gets no node. Leaving a scope by any route but its end runs the `defer`
/// bodies registered so far in each scope left, last first, as copies of those bodies on that route.
struct ControlFlowBuilder {
    private typealias Kind = ControlFlowGraph.EdgeKind

    /// An edge whose target is not yet known.
    private struct Open {
        var node: Int
        var kind: Kind
    }

    private struct Scope {
        var defers: [CodeBlockSyntax] = []
    }

    /// A statement `break` can leave: a loop (which `continue` also repeats), a `switch` (which `fallthrough` moves
    /// through), or a labelled `do` or `if`, which only a `break` naming its label leaves.
    private struct Frame {
        enum Kind { case loop, switchStatement, labelledBlock }

        var label: String?
        var kind: Kind
        var continueTarget: Int?
        var scopeDepth: Int
        var breaks: [Open] = []
        /// The `fallthrough`s of the case being lowered, waiting for the next case's first statement.
        var fallthroughs: [Open] = []
    }

    private struct CatchFrame {
        var entry: Int
        var scopeDepth: Int
    }

    /// Statement nesting beyond this is one step: hostile input must not overflow the stack.
    private static let maximumDepth = 200
    /// `defer` bodies lowered inside one another beyond this are one step each.
    private static let maximumDeferNesting = 16

    private let converter: SourceLocationConverter
    /// Which clause of an `#if` a compile reads, when the run states its conditions (see ``ControlFlowGraph/build``).
    var activeClause: ((IfConfigDeclSyntax) -> IfConfigClauseSyntax?)?
    private var nodes: [ControlFlowGraph.Node] = []
    private var exitIDs: [ControlFlowGraph.ExitKind: Int] = [:]
    private var scopes: [Scope] = []
    private var frames: [Frame] = []
    private var catches: [CatchFrame] = []
    /// The catch frames open when the innermost `defer` body began: a throw that none opened inside it catches has
    /// nowhere to go, since no error leaves a `defer` body.
    private var deferCatchFloor: Int?
    private var deferring = 0
    private var depth = 0
    private var pendingLabel: String?

    init(converter: SourceLocationConverter) {
        self.converter = converter
    }

    mutating func build(_ statements: CodeBlockItemListSyntax) -> ControlFlowGraph {
        let entry = makeNode(.entry, syntax: nil, line: 0)
        let remaining = block(statements, after: [Open(node: entry, kind: .next)])
        connect(remaining, to: exit(.fellOff))
        return ControlFlowGraph(nodes: nodes)
    }

    // MARK: - Nodes and edges

    private mutating func makeNode(_ kind: ControlFlowGraph.NodeKind, syntax: Syntax?, line: Int) -> Int {
        nodes.append(
            ControlFlowGraph.Node(
                id: nodes.count,
                kind: kind,
                line: line,
                syntax: syntax,
                isDeferred: deferring > 0,
                successors: []
            )
        )
        return nodes.count - 1
    }

    private func line(of syntax: some SyntaxProtocol) -> Int {
        converter.location(for: syntax.positionAfterSkippingLeadingTrivia).line
    }

    private mutating func exit(_ kind: ControlFlowGraph.ExitKind) -> Int {
        if let existing = exitIDs[kind] { return existing }
        let id = makeNode(.exit(kind), syntax: nil, line: 0)
        exitIDs[kind] = id
        return id
    }

    /// Edges from `opens` to `target`, of their own kind or of `kind`. An outcome of a condition is not replaced: it
    /// reaches a join of its own, which takes the `kind` edge (a loop body ending in `if c { … }` returns to the head
    /// on `c`'s false edge, and a rule that learns from `c` must see it).
    private mutating func connect(_ opens: [Open], to target: Int, as kind: Kind? = nil) {
        for open in opens {
            if let kind, kind != open.kind, open.kind == .whenTrue || open.kind == .whenFalse {
                let join = makeNode(.join, syntax: nil, line: 0)
                nodes[open.node].successors.append(ControlFlowGraph.Edge(kind: open.kind, target: join))
                nodes[join].successors.append(ControlFlowGraph.Edge(kind: kind, target: target))
                continue
            }
            let edge = ControlFlowGraph.Edge(kind: kind ?? open.kind, target: target)
            if !nodes[open.node].successors.contains(edge) { nodes[open.node].successors.append(edge) }
        }
    }

    private mutating func step(_ kind: ControlFlowGraph.NodeKind, _ syntax: some SyntaxProtocol, after opens: [Open])
        -> Int
    {
        let id = makeNode(kind, syntax: Syntax(syntax), line: line(of: syntax))
        connect(opens, to: id)
        return id
    }

    // MARK: - Leaving scopes

    /// Runs the `defer`s of every scope from the innermost down to index `scopeDepth`, then reaches `target`.
    private mutating func escape(_ opens: [Open], toScopeDepth scopeDepth: Int, then target: Int) {
        var current = opens
        var index = scopes.count - 1
        while index >= scopeDepth, !current.isEmpty {
            for body in scopes[index].defers.reversed() { current = lowerDefer(body, after: current) }
            index -= 1
        }
        connect(current, to: target)
    }

    private mutating func lowerDefer(_ body: CodeBlockSyntax, after opens: [Open]) -> [Open] {
        // `defer` bodies nest only as deep as the source does; beyond that the body is one step, as hostile input must
        // not grow the graph without bound.
        guard deferring < Self.maximumDeferNesting else { return simple(body, after: opens) }
        deferring += 1
        let savedFloor = deferCatchFloor
        deferCatchFloor = catches.count
        defer {
            deferring -= 1
            deferCatchFloor = savedFloor
        }
        // A `defer` body cannot leave its scope, so its own scope stack is the one it runs in.
        let saved = scopes
        scopes.append(Scope())
        let remaining = lowerItems(body.statements, after: opens)
        scopes = saved
        return remaining
    }

    /// Where a throw goes: the innermost `do`'s catch, else the function's `threw` exit. Nil inside a `defer` body when
    /// no `do` opened in it catches: the compiler lets no error leave a `defer`, so what looks like one is handled
    /// where it is raised (an autoclosure argument, `XCTAssertNoThrow(try x)`). Escaping through the enclosing scopes
    /// would run their `defer`s, this one among them, again and again.
    private mutating func throwTarget() -> (node: Int, scopeDepth: Int)? {
        if let floor = deferCatchFloor, catches.count <= floor { return nil }
        if let frame = catches.last { return (frame.entry, frame.scopeDepth) }
        return (exit(.threw), 0)
    }

    private mutating func addThrowEdge(from node: Int) {
        guard let target = throwTarget() else { return }
        escape([Open(node: node, kind: .thrown)], toScopeDepth: target.scopeDepth, then: target.node)
    }

    // MARK: - Statements

    private mutating func block(_ statements: CodeBlockItemListSyntax, after opens: [Open]) -> [Open] {
        scopes.append(Scope())
        var remaining = lowerItems(statements, after: opens)
        if !remaining.isEmpty, let scope = scopes.last {
            for body in scope.defers.reversed() { remaining = lowerDefer(body, after: remaining) }
        }
        scopes.removeLast()
        return remaining
    }

    private mutating func lowerItems(_ statements: CodeBlockItemListSyntax, after opens: [Open]) -> [Open] {
        var current = opens
        for item in statements {
            if current.isEmpty { break }
            current = lower(item, after: current)
        }
        return current
    }

    private mutating func lower(_ item: CodeBlockItemSyntax, after opens: [Open]) -> [Open] {
        depth += 1
        defer { depth -= 1 }
        if depth > Self.maximumDepth { return simple(item.item, after: opens) }
        switch item.item {
        case .decl(let declaration):
            if let configuration = declaration.as(IfConfigDeclSyntax.self) {
                return lowerIfConfig(configuration, after: opens)
            }
            return simple(declaration, after: opens)
        case .expr(let expression):
            return lowerExpression(expression, after: opens)
        case .stmt(let statement):
            return lowerStatement(statement, after: opens)
        }
    }

    private mutating func lowerExpression(_ expression: ExprSyntax, after opens: [Open]) -> [Open] {
        if let conditional = expression.as(IfExprSyntax.self) { return lowerIf(conditional, after: opens) }
        if let switched = expression.as(SwitchExprSyntax.self) { return lowerSwitch(switched, after: opens) }
        if Self.isTerminal(expression) {
            let id = step(.statement, expression, after: opens)
            connect([Open(node: id, kind: .next)], to: exit(.terminated))
            return []
        }
        return simple(expression, after: opens)
    }

    private mutating func lowerStatement(_ statement: StmtSyntax, after opens: [Open]) -> [Open] {
        // `if` and `switch` at statement level are expressions wrapped as statements.
        if let wrapper = statement.as(ExpressionStmtSyntax.self) {
            return lowerExpression(wrapper.expression, after: opens)
        }
        if let node = statement.as(GuardStmtSyntax.self) { return lowerGuard(node, after: opens) }
        if let node = statement.as(WhileStmtSyntax.self) {
            return lowerLoop(head: node.conditions, body: node.body, after: opens, headThrows: false)
        }
        if let node = statement.as(ForStmtSyntax.self) {
            // `for try await x in s` throws from the head: the `try` is the statement's, not the sequence's.
            return lowerLoop(head: node.sequence, body: node.body, after: opens, headThrows: node.tryKeyword != nil)
        }
        if let node = statement.as(RepeatStmtSyntax.self) { return lowerRepeat(node, after: opens) }
        if let node = statement.as(DoStmtSyntax.self) { return lowerDo(node, after: opens) }
        if let node = statement.as(DeferStmtSyntax.self) {
            scopes[scopes.count - 1].defers.append(node.body)
            return opens
        }
        if let node = statement.as(LabeledStmtSyntax.self) {
            if Self.isLabelledBlock(node.statement) {
                return lowerLabelledBlock(node.statement, label: node.label.text, after: opens)
            }
            pendingLabel = node.label.text
            defer { pendingLabel = nil }
            return lowerStatement(node.statement, after: opens)
        }
        if let node = statement.as(ReturnStmtSyntax.self) {
            let id = step(.statement, node, after: opens)
            if node.expression.map(Self.canThrow) == true { addThrowEdge(from: id) }
            escape([Open(node: id, kind: .next)], toScopeDepth: 0, then: exit(.returned))
            return []
        }
        if let node = statement.as(ThrowStmtSyntax.self) {
            let id = step(.statement, node, after: opens)
            addThrowEdge(from: id)
            return []
        }
        if let node = statement.as(BreakStmtSyntax.self) { return lowerBreak(node, after: opens) }
        if let node = statement.as(FallThroughStmtSyntax.self) { return lowerFallthrough(node, after: opens) }
        if let node = statement.as(ContinueStmtSyntax.self) { return lowerContinue(node, after: opens) }
        return simple(statement, after: opens)
    }

    /// A statement-level `#if`: each clause is a path of its own, as no single build compiles more than one, and a
    /// missing `#else` is an empty one. A clause opens no scope: its `defer`s run when the enclosing scope ends. One that
    /// a clause registers and then falls through from is kept for every path after the `#if`, which runs it on paths
    /// that never registered it rather than dropping it from the one that did. (It was one opaque step: an acquisition,
    /// its `defer` and a `return` inside a clause were a single node that released before it acquired.)
    private mutating func lowerIfConfig(_ node: IfConfigDeclSyntax, after opens: [Open]) -> [Open] {
        var bodies: [CodeBlockItemListSyntax] = []
        if let activeClause {
            // The conditions are known: one clause is read, and the others are not code.
            switch activeClause(node)?.elements {
            case .statements(let statements)?: return lowerItems(statements, after: opens)
            case nil: return opens
            default: return simple(node, after: opens)
            }
        }
        for clause in node.clauses {
            switch clause.elements {
            case .statements(let statements)?: bodies.append(statements)
            case nil: bodies.append(CodeBlockItemListSyntax([]))
            default: return simple(node, after: opens)
            }
        }
        if node.clauses.last?.poundKeyword.tokenKind != .poundElse { bodies.append(CodeBlockItemListSyntax([])) }
        let fork = makeNode(.join, syntax: nil, line: 0)
        connect(opens, to: fork)
        let registered = scopes[scopes.count - 1].defers
        var kept: [CodeBlockSyntax] = []
        var ends: [Open] = []
        for body in bodies {
            scopes[scopes.count - 1].defers = registered
            let end = lowerItems(body, after: [Open(node: fork, kind: .next)])
            if !end.isEmpty { kept += scopes[scopes.count - 1].defers.dropFirst(registered.count) }
            ends += end
        }
        scopes[scopes.count - 1].defers = registered + kept
        return ends
    }

    private mutating func simple(_ syntax: some SyntaxProtocol, after opens: [Open]) -> [Open] {
        let id = step(.statement, syntax, after: opens)
        if Self.canThrow(syntax) { addThrowEdge(from: id) }
        return [Open(node: id, kind: .next)]
    }

    private mutating func lowerIf(_ node: IfExprSyntax, after opens: [Open]) -> [Open] {
        let condition = step(.condition, node.conditions, after: opens)
        if Self.canThrow(node.conditions) { addThrowEdge(from: condition) }
        let taken = block(node.body.statements, after: [Open(node: condition, kind: .whenTrue)])
        let notTaken = [Open(node: condition, kind: .whenFalse)]
        switch node.elseBody {
        case .codeBlock(let other): return taken + block(other.statements, after: notTaken)
        case .ifExpr(let chained): return taken + lowerIf(chained, after: notTaken)
        case nil: return taken + notTaken
        }
    }

    private mutating func lowerGuard(_ node: GuardStmtSyntax, after opens: [Open]) -> [Open] {
        let condition = step(.condition, node.conditions, after: opens)
        if Self.canThrow(node.conditions) { addThrowEdge(from: condition) }
        // The body of a guard leaves the scope; if it somehow does not, its end falls through.
        let leftover = block(node.body.statements, after: [Open(node: condition, kind: .whenFalse)])
        return [Open(node: condition, kind: .whenTrue)] + leftover
    }

    private mutating func lowerLoop(
        head: some SyntaxProtocol,
        body: CodeBlockSyntax,
        after opens: [Open],
        headThrows: Bool
    ) -> [Open] {
        let label = pendingLabel
        pendingLabel = nil
        let header = step(.condition, head, after: opens)
        if headThrows || Self.canThrow(head) { addThrowEdge(from: header) }
        frames.append(Frame(label: label, kind: .loop, continueTarget: header, scopeDepth: scopes.count))
        let end = block(body.statements, after: [Open(node: header, kind: .whenTrue)])
        connect(end, to: header, as: .back)
        let frame = frames.removeLast()
        return (Self.isLiteralTrue(head) ? [] : [Open(node: header, kind: .whenFalse)]) + frame.breaks
    }

    /// `while true` and `repeat { } while true` leave only by `break`, `return` or `throw`: their condition has no
    /// false edge, or a path out of the loop by it would be one no run takes.
    static func isLiteralTrue(_ syntax: some SyntaxProtocol) -> Bool {
        var expression: ExprSyntax?
        if let conditions = syntax.as(ConditionElementListSyntax.self) {
            guard conditions.count == 1, case .expression(let only) = conditions.first?.condition else { return false }
            expression = only
        } else {
            expression = syntax.as(ExprSyntax.self)
        }
        while let tuple = expression?.as(TupleExprSyntax.self), tuple.elements.count == 1,
            tuple.elements.first?.label == nil
        {
            expression = tuple.elements.first?.expression
        }
        return expression?.as(BooleanLiteralExprSyntax.self)?.literal.tokenKind == .keyword(.true)
    }

    private mutating func lowerRepeat(_ node: RepeatStmtSyntax, after opens: [Open]) -> [Open] {
        let label = pendingLabel
        pendingLabel = nil
        let top = makeNode(.join, syntax: nil, line: 0)
        connect(opens, to: top)
        let condition = makeNode(.condition, syntax: Syntax(node.condition), line: line(of: node.condition))
        frames.append(Frame(label: label, kind: .loop, continueTarget: condition, scopeDepth: scopes.count))
        let end = block(node.body.statements, after: [Open(node: top, kind: .next)])
        connect(end, to: condition)
        if Self.canThrow(node.condition) { addThrowEdge(from: condition) }
        connect([Open(node: condition, kind: .whenTrue)], to: top, as: .back)
        let frame = frames.removeLast()
        return (Self.isLiteralTrue(node.condition) ? [] : [Open(node: condition, kind: .whenFalse)]) + frame.breaks
    }

    private mutating func lowerSwitch(_ node: SwitchExprSyntax, after opens: [Open]) -> [Open] {
        let label = pendingLabel
        pendingLabel = nil
        let subject = step(.condition, node.subject, after: opens)
        if Self.canThrow(node.subject) { addThrowEdge(from: subject) }
        frames.append(Frame(label: label, kind: .switchStatement, continueTarget: nil, scopeDepth: scopes.count))
        var results: [Open] = []
        var hasCase = false
        // A case's `fallthrough`s enter the next case's body, beside the subject's own edge to it.
        var carried: [Open] = []
        for element in node.cases {
            guard case .switchCase(let switchCase) = element else { continue }
            hasCase = true
            results += block(switchCase.statements, after: [Open(node: subject, kind: .next)] + carried)
            carried = frames[frames.count - 1].fallthroughs
            frames[frames.count - 1].fallthroughs = []
        }
        let frame = frames.removeLast()
        return (hasCase ? results : [Open(node: subject, kind: .next)]) + frame.breaks
    }

    private mutating func lowerDo(_ node: DoStmtSyntax, after opens: [Open]) -> [Open] {
        guard !node.catchClauses.isEmpty else { return block(node.body.statements, after: opens) }
        let entry = makeNode(.join, syntax: nil, line: 0)
        catches.append(CatchFrame(entry: entry, scopeDepth: scopes.count))
        var results = block(node.body.statements, after: opens)
        catches.removeLast()
        var catchesAll = false
        for clause in node.catchClauses {
            if Self.catchesEverything(clause) { catchesAll = true }
            results += block(clause.body.statements, after: [Open(node: entry, kind: .next)])
        }
        if !catchesAll, let outer = throwTarget() {
            escape([Open(node: entry, kind: .thrown)], toScopeDepth: outer.scopeDepth, then: outer.node)
        }
        return results
    }

    private mutating func lowerBreak(_ node: BreakStmtSyntax, after opens: [Open]) -> [Open] {
        let id = step(.statement, node, after: opens)
        let wanted = node.label?.text
        // An unlabelled `break` leaves the innermost loop or `switch`; a labelled `do` or `if` needs its label.
        guard
            let index = frames.lastIndex(where: { frame in
                wanted.map { frame.label == $0 } ?? (frame.kind != .labelledBlock)
            })
        else { return [] }
        frames[index].breaks += leaving(toScopeDepth: frames[index].scopeDepth, from: id)
        return []
    }

    /// `fallthrough` leaves its case, running the case's defers, and enters the next case's body.
    private mutating func lowerFallthrough(_ node: FallThroughStmtSyntax, after opens: [Open]) -> [Open] {
        let id = step(.statement, node, after: opens)
        guard let index = frames.lastIndex(where: { $0.kind == .switchStatement }) else { return [] }
        frames[index].fallthroughs += leaving(toScopeDepth: frames[index].scopeDepth, from: id)
        return []
    }

    /// The open edges after `node` once the defers of every scope down to `scopeDepth` have run, innermost first.
    private mutating func leaving(toScopeDepth scopeDepth: Int, from node: Int) -> [Open] {
        var current = [Open(node: node, kind: .next)]
        var scopeIndex = scopes.count - 1
        while scopeIndex >= scopeDepth {
            for body in scopes[scopeIndex].defers.reversed() { current = lowerDefer(body, after: current) }
            scopeIndex -= 1
        }
        return current
    }

    /// A labelled `do` or `if`: lowered as itself, and a `break` naming its label reaches what follows it.
    private mutating func lowerLabelledBlock(_ statement: StmtSyntax, label: String, after opens: [Open]) -> [Open] {
        frames.append(Frame(label: label, kind: .labelledBlock, continueTarget: nil, scopeDepth: scopes.count))
        let results = lowerStatement(statement, after: opens)
        let frame = frames.removeLast()
        return results + frame.breaks
    }

    private mutating func lowerContinue(_ node: ContinueStmtSyntax, after opens: [Open]) -> [Open] {
        let id = step(.statement, node, after: opens)
        let wanted = node.label?.text
        guard let frame = frames.last(where: { $0.kind == .loop && (wanted == nil || $0.label == wanted) }),
            let target = frame.continueTarget
        else { return [] }
        escape([Open(node: id, kind: .next)], toScopeDepth: frame.scopeDepth, then: target)
        return []
    }

    // MARK: - Syntax questions

    /// Whether a labelled statement is a `do` or an `if`, which only a labelled `break` leaves.
    private static func isLabelledBlock(_ statement: StmtSyntax) -> Bool {
        statement.is(DoStmtSyntax.self)
            || statement.as(ExpressionStmtSyntax.self)?.expression.is(IfExprSyntax.self) == true
    }

    /// Whether a `catch` clause catches every error: no pattern, or an item that only binds or discards the error
    /// (`let error`, `var e`, `_`, `let _`) with no `where`. A type, a case or a condition matches only some errors.
    static func catchesEverything(_ clause: CatchClauseSyntax) -> Bool {
        clause.catchItems.isEmpty
            || clause.catchItems.contains { item in
                item.whereClause == nil && (bindsOnly(item.pattern) || castsToAnyError(item.pattern))
            }
    }

    /// The types every thrown error is: `Error` itself, and `NSError`, which any error bridges to.
    private static let errorTypes: Set<String> = [
        "Error", "any Error", "Swift.Error", "any Swift.Error", "NSError", "Foundation.NSError",
    ]

    /// `let error as NSError`, `is Error`: a cast no thrown error fails, so the clause catches everything.
    private static func castsToAnyError(_ pattern: PatternSyntax?) -> Bool {
        guard let pattern else { return false }
        if let binding = pattern.as(ValueBindingPatternSyntax.self) { return castsToAnyError(binding.pattern) }
        if let check = pattern.as(IsTypePatternSyntax.self) {
            return errorTypes.contains(check.type.trimmedDescription)
        }
        guard let expression = pattern.as(ExpressionPatternSyntax.self)?.expression else { return false }
        func binds(_ bound: ExprSyntax) -> Bool {
            bound.is(PatternExprSyntax.self) || bound.is(DiscardAssignmentExprSyntax.self)
                || bound.is(DeclReferenceExprSyntax.self)
        }
        if let cast = expression.as(AsExprSyntax.self) {
            return cast.questionOrExclamationMark == nil && errorTypes.contains(cast.type.trimmedDescription)
                && binds(cast.expression)
        }
        // As parsed, before operators are folded: `e`, `as`, `NSError`.
        guard let elements = expression.as(SequenceExprSyntax.self)?.elements, elements.count == 3 else { return false }
        let parts = Array(elements)
        guard let cast = parts[1].as(UnresolvedAsExprSyntax.self), cast.questionOrExclamationMark == nil,
            let type = parts[2].as(TypeExprSyntax.self)?.type
        else { return false }
        return errorTypes.contains(type.trimmedDescription) && binds(parts[0])
    }

    private static func bindsOnly(_ pattern: PatternSyntax?) -> Bool {
        guard let pattern else { return true }
        if pattern.is(IdentifierPatternSyntax.self) || pattern.is(WildcardPatternSyntax.self) { return true }
        if let binding = pattern.as(ValueBindingPatternSyntax.self) { return bindsOnly(binding.pattern) }
        return pattern.as(ExpressionPatternSyntax.self)?.expression.is(DiscardAssignmentExprSyntax.self) == true
    }

    private static let terminalCalls: Set<String> = ["fatalError", "preconditionFailure", "exit", "abort"]

    private static func isTerminal(_ expression: ExprSyntax) -> Bool {
        guard let call = expression.as(FunctionCallExprSyntax.self),
            let callee = call.calledExpression.as(DeclReferenceExprSyntax.self)
        else { return false }
        return terminalCalls.contains(callee.baseName.text)
    }

    /// Whether running `syntax` can throw: a `try` that is neither `try?` nor `try!`, outside any closure.
    static func canThrow(_ syntax: some SyntaxProtocol) -> Bool {
        let finder = ThrowingTryFinder()
        finder.walk(syntax)
        return finder.found
    }
}

private final class ThrowingTryFinder: SyntaxVisitor {
    private(set) var found = false

    init() { super.init(viewMode: .sourceAccurate) }

    override func visit(_ node: TryExprSyntax) -> SyntaxVisitorContinueKind {
        if node.questionOrExclamationMark == nil { found = true }
        return found ? .skipChildren : .visitChildren
    }

    override func visit(_ node: ClosureExprSyntax) -> SyntaxVisitorContinueKind { .skipChildren }
    override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind { .skipChildren }

    /// The arguments of `XCTAssert…` are autoclosures whose errors become test failures, never thrown out.
    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        if let callee = node.calledExpression.as(DeclReferenceExprSyntax.self),
            callee.baseName.text.hasPrefix("XCTAssert")
        {
            return .skipChildren
        }
        return .visitChildren
    }

    /// `#expect(try …)` records an error as an issue; `#require` throws, and is reached through its own `try`.
    override func visit(_ node: MacroExpansionExprSyntax) -> SyntaxVisitorContinueKind {
        node.macroName.text == "expect" ? .skipChildren : .visitChildren
    }
}
