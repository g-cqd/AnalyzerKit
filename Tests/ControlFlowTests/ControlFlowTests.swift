import SwiftParser
import SwiftSyntax
import Testing

@testable import ControlFlow

/// The graph of the first function in `source`, with the lines of its body counted from 1 at the `func` line.
private func graph(
    _ source: String,
    activeClause: ((IfConfigDeclSyntax) -> IfConfigClauseSyntax?)? = nil
) -> ControlFlowGraph {
    let tree = Parser.parse(source: source)
    let converter = SourceLocationConverter(fileName: "T.swift", tree: tree)
    final class First: SyntaxVisitor {
        var body: CodeBlockSyntax?
        init() { super.init(viewMode: .sourceAccurate) }
        override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
            if body == nil { body = node.body }
            return .skipChildren
        }
    }
    let finder = First()
    finder.walk(tree)
    let statements = finder.body?.statements ?? CodeBlockItemListSyntax([])
    return ControlFlowGraph.build(statements: statements, converter: converter, activeClause: activeClause)
}

extension ControlFlowGraph {
    func exit(_ kind: ExitKind) -> Int? {
        nodes.first { if case .exit(let found) = $0.kind { found == kind } else { false } }?.id
    }

    /// The lines of the statement nodes control can reach from the entry before it reaches `kind`.
    func reaches(_ kind: ExitKind) -> Bool { exit(kind).map { reachable(from: entry).contains($0) } ?? false }

    /// The lines on a shortest path from the entry to `kind`.
    func lines(to kind: ExitKind) -> [Int] {
        guard let goal = exit(kind), let route = path(from: entry, to: goal) else { return [] }
        return route.map { nodes[$0].line }.filter { $0 > 0 }
    }
}

@Suite struct ControlFlowTests {
    @Test func `a straight body runs its statements in order and falls off the end`() {
        let g = graph("func f() {\n let a = 1\n let b = 2\n}")
        #expect(g.lines(to: .fellOff) == [2, 3])
        #expect(g.reaches(.fellOff) && !g.reaches(.returned) && !g.reaches(.threw))
    }

    @Test func `an if with no else can be skipped and an if with an else cannot`() {
        let skip = graph("func f(_ c: Bool) {\n if c {\n  a()\n }\n b()\n}")
        #expect(skip.lines(to: .fellOff) == [2, 5])
        let both = graph("func f(_ c: Bool) {\n if c {\n  a()\n } else {\n  b()\n }\n}")
        #expect(both.lines(to: .fellOff).count == 2)
    }

    @Test func `a guard whose body returns leaves a true edge to the rest`() {
        let g = graph("func f(_ c: Bool) {\n guard c else {\n  return\n }\n work()\n}")
        #expect(g.lines(to: .returned) == [2, 3])
        #expect(g.lines(to: .fellOff) == [2, 5])
    }

    @Test func `a try can throw to the exit and a try question mark cannot`() {
        #expect(graph("func f() throws {\n try a()\n}").reaches(.threw))
        #expect(!graph("func f() {\n _ = try? a()\n}").reaches(.threw))
        #expect(!graph("func f() {\n _ = try! a()\n}").reaches(.threw))
        #expect(!graph("func f() throws {\n let g = { try a() }\n}").reaches(.threw), "a closure is not entered")
    }

    @Test func `a throw statement leaves by the throw exit only`() {
        let g = graph("func f() throws {\n throw E()\n}")
        #expect(g.reaches(.threw) && !g.reaches(.fellOff))
    }

    @Test func `a defer runs on the normal end, on a return and on a throw`() {
        let g = graph("func f(_ c: Bool) throws {\n defer { cleanup() }\n if c { return }\n try a()\n}")
        for kind in [ControlFlowGraph.ExitKind.returned, .threw, .fellOff] {
            let route = g.path(from: g.entry, to: g.exit(kind)!)!
            #expect(route.contains { g.nodes[$0].isDeferred }, "no cleanup before \(kind)")
        }
    }

    @Test func `a defer registered after a return does not run for it`() {
        let g = graph("func f(_ c: Bool) {\n if c { return }\n defer { cleanup() }\n work()\n}")
        let route = g.path(from: g.entry, to: g.exit(.returned)!)!
        #expect(!route.contains { g.nodes[$0].isDeferred })
    }

    @Test func `defers run last first`() {
        let g = graph("func f() {\n defer { one() }\n defer { two() }\n}")
        let route = g.path(from: g.entry, to: g.exit(.fellOff)!)!
        #expect(route.filter { g.nodes[$0].isDeferred }.map { g.nodes[$0].line } == [3, 2])
    }

    @Test func `each clause of a statement-level #if is a path, and its defer runs when it returns`() {
        let g = graph(
            "func f() -> Int {\n #if os(Windows)\n let p = make()\n defer { free(p) }\n return 1\n #else\n return 2\n #endif\n}"
        )
        #expect(!g.reaches(.fellOff), "both clauses return")
        let routes = g.nodes.filter { $0.syntax?.is(ReturnStmtSyntax.self) == true }.map(\.line).sorted()
        #expect(routes == [5, 7])
        let windows = g.path(from: g.entry, to: g.nodes.first { $0.line == 5 }!.id)!
        #expect(windows.map { g.nodes[$0].line }.filter { $0 > 0 }.contains(3))
        // The defer runs on the way out of the first clause, and not on the second's.
        let deferred = g.nodes.filter(\.isDeferred).map(\.line)
        #expect(deferred == [4])
    }

    @Test func `with the conditions known, only the active clause of an #if is lowered`() {
        let source = "func f() -> Int {\n #if A\n return 1\n #else\n work()\n #endif\n return 2\n}"
        let elseOnly = graph(source) { $0.clauses.last }
        #expect(elseOnly.lines(to: .returned) == [5, 7])
        let none = graph(source) { _ in nil }
        #expect(none.lines(to: .returned) == [7])
    }

    @Test func `an #if without #else can be skipped, and a defer a clause falls through from is kept`() {
        let skip = graph("func f() {\n #if DEBUG\n log()\n #endif\n work()\n}")
        #expect(skip.lines(to: .fellOff) == [5])
        let kept = graph("func f() {\n #if DEBUG\n let p = make()\n defer { free(p) }\n #endif\n work()\n}")
        let route = kept.path(from: kept.entry, to: kept.exit(.fellOff)!)!
        #expect(route.contains { kept.nodes[$0].isDeferred })
    }

    @Test func `a condition that ends a loop body keeps its outcome on the way back to the head`() {
        let g = graph("func f() {\n while go() {\n  if done() {\n   stop()\n  }\n }\n}")
        let condition = g.nodes.first { $0.line == 3 && $0.kind == .condition }!
        #expect(condition.successors.map(\.kind).sorted { "\($0)" < "\($1)" } == [.whenFalse, .whenTrue])
        let back = g.nodes.flatMap(\.successors).filter { $0.kind == .back }
        #expect(!back.isEmpty && back.allSatisfy { g.nodes[$0.target].line == 2 })
    }

    @Test func `a do with a catch-all stops a throw and one without passes it on`() {
        let caught = graph("func f() throws {\n do {\n  try a()\n } catch {\n  recover()\n }\n}")
        #expect(!caught.reaches(.threw) && caught.reaches(.fellOff))
        let partial = graph("func f() throws {\n do {\n  try a()\n } catch let e as E {\n  recover()\n }\n}")
        #expect(partial.reaches(.threw))
        // Every error bridges to NSError and is an Error: those casts cannot fail.
        for pattern in ["let e as NSError", "let error as Error", "is NSError", "_ as any Error"] {
            let all = graph("func f() throws {\n do {\n  try a()\n } catch \(pattern) {\n  recover()\n }\n}")
            #expect(!all.reaches(.threw), "\(pattern)")
        }
    }

    @Test(arguments: ["catch let error", "catch var error", "catch _", "catch let _"])
    func `a catch that only binds the error, or discards it, catches everything`(clause: String) throws {
        let g = graph("func f() throws {\n do {\n  try a()\n } \(clause) {\n  recover()\n }\n}")
        #expect(!g.reaches(.threw), "\(clause) lets the error through")
        #expect(g.reaches(.fellOff))
    }

    @Test(arguments: ["catch let e as E", "catch is E", "catch E.a", "catch let e where e.isFatal", "catch let .a(x)"])
    func `a catch that matches a type, a case or a condition does not catch everything`(clause: String) throws {
        let g = graph("func f() throws {\n do {\n  try a()\n } \(clause) {\n  recover()\n }\n}")
        #expect(g.reaches(.threw), "\(clause) stops every error")
    }

    @Test func `a throw inside a catch body leaves the function`() throws {
        let g = graph("func f() throws {\n do {\n  try a()\n } catch {\n  throw E()\n }\n}")
        #expect(g.reaches(.threw))
    }

    @Test func `a loop returns to its head, break leaves it and continue repeats it`() throws {
        let g = graph("func f() {\n while c() {\n  if d() { break }\n  if e() { continue }\n  work()\n }\n done()\n}")
        let head = try #require(g.nodes.first { $0.kind == .condition && $0.line == 2 })
        #expect(g.nodes.contains { $0.successors.contains { $0.kind == .back && $0.target == head.id } })
        #expect(g.lines(to: .fellOff) == [2, 7])
        #expect(
            g.path(
                from: g.entry,
                to: g.nodes.first { $0.line == 7 }!.id,
                allowing: { g.nodes[$0].line != 2 || $0 == head.id }
            ) != nil
        )
    }

    @Test func `a while true loop or a repeat while true leaves only by break, return or throw`() throws {
        for loop in ["while true {", "while (true) {", "repeat {"] {
            let close = loop == "repeat {" ? "} while true" : "}"
            let g = graph("func f() throws {\n \(loop)\n  if d() { return }\n  if e() { throw E() }\n \(close)\n}")
            #expect(g.reaches(.returned) && g.reaches(.threw))
            #expect(!g.reaches(.fellOff), "\(loop)")
            let broken = graph("func f() {\n \(loop)\n  if d() { break }\n \(close)\n done()\n}")
            #expect(broken.lines(to: .fellOff).contains(5), "\(loop)")
        }
        // Anything but the literal keeps its false edge.
        for condition in ["true && c", "!false", "let x = y", "c, true"] {
            #expect(graph("func f() {\n while \(condition) { work() }\n}").reaches(.fellOff), "\(condition)")
        }
    }

    @Test func `break in a switch leaves the switch and not the loop around it`() throws {
        let g = graph(
            "func f() {\n for x in xs {\n  switch x {\n  case 1:\n   break\n  default:\n   other()\n  }\n  after()\n }\n}"
        )
        let after = try #require(g.nodes.first { $0.line == 9 })
        let breakNode = try #require(g.nodes.first { $0.line == 5 })
        #expect(g.reachable(from: breakNode.id).contains(after.id))
    }

    @Test func `fatalError ends control without leaving by any exit`() throws {
        let g = graph("func f() {\n fatalError(\"no\")\n}")
        #expect(g.reaches(.terminated) && !g.reaches(.fellOff) && !g.reaches(.returned))
    }

    @Test func `code after a return is not in the graph`() throws {
        let g = graph("func f() {\n return\n unreachable()\n}")
        #expect(!g.nodes.contains { $0.line == 3 })
    }

    @Test func `a labelled break leaves the outer loop`() throws {
        let g = graph(
            "func f() {\n outer: for a in xs {\n  for b in ys {\n   break outer\n  }\n  inner()\n }\n done()\n}"
        )
        let breakNode = try #require(g.nodes.first { $0.line == 4 })
        let inner = try #require(g.nodes.first { $0.line == 6 })
        let done = try #require(g.nodes.first { $0.line == 8 })
        let after = g.reachable(from: breakNode.id)
        #expect(after.contains(done.id) && !after.contains(inner.id))
    }

    @Test func `a for try await loop can throw from its head, and a for await loop cannot`() throws {
        let throwing = graph("func f() async throws {\n for try await x in s {\n  use(x)\n }\n}")
        #expect(throwing.reaches(.threw))
        let head = try #require(throwing.nodes.first { $0.kind == .condition && $0.line == 2 })
        #expect(head.successors.contains { $0.kind == .thrown })
        #expect(!graph("func f() async {\n for await x in s {\n  use(x)\n }\n}").reaches(.threw))
    }

    @Test func `fallthrough runs the next case's body, not the statement after the switch`() throws {
        let g = graph(
            "func f() {\n switch x {\n case 1:\n  fallthrough\n case 2:\n  two()\n default:\n  other()\n }\n after()\n}"
        )
        let fall = try #require(g.nodes.first { $0.line == 4 })
        let two = try #require(g.nodes.first { $0.line == 6 })
        let after = try #require(g.nodes.first { $0.line == 10 })
        #expect(fall.successors.map(\.target) == [two.id])
        #expect(g.reachable(from: fall.id).contains(after.id), "the next case still ends the switch")
    }

    @Test func `fallthrough runs the defers of the case it leaves`() throws {
        let g = graph(
            "func f() {\n switch x {\n case 1:\n  defer { cleanup() }\n  fallthrough\n case 2:\n  two()\n default:\n  break\n }\n}"
        )
        let fall = try #require(g.nodes.first { $0.line == 5 })
        let two = try #require(g.nodes.first { $0.line == 7 })
        let route = try #require(g.path(from: fall.id, to: two.id))
        #expect(route.contains { g.nodes[$0].isDeferred })
    }

    @Test(arguments: ["do", "if c"])
    func `a labelled break leaves a labelled do or if`(statement: String) throws {
        let g = graph(
            "func f(_ c: Bool, _ d: Bool) {\n outer: \(statement) {\n  if d { break outer }\n  inside()\n }\n after()\n}"
        )
        let breakNode = try #require(g.nodes.first { $0.kind == .statement && $0.line == 3 })
        let inside = try #require(g.nodes.first { $0.line == 4 })
        let after = try #require(g.nodes.first { $0.line == 6 })
        let reached = g.reachable(from: breakNode.id)
        #expect(reached.contains(after.id), "break outer goes nowhere")
        #expect(!reached.contains(inside.id))
    }

    @Test func `a labelled break out of a do runs its defers`() throws {
        let g = graph(
            "func f(_ d: Bool) {\n outer: do {\n  defer { cleanup() }\n  if d { break outer }\n  inside()\n }\n after()\n}"
        )
        let breakNode = try #require(g.nodes.first { $0.kind == .statement && $0.line == 4 })
        let after = try #require(g.nodes.first { $0.line == 7 })
        #expect(try #require(g.path(from: breakNode.id, to: after.id)).contains { g.nodes[$0].isDeferred })
    }

    @Test func `the label of an if does not name a loop inside it`() throws {
        let g = graph(
            "func f(_ c: Bool) {\n outer: if c {\n  for x in xs {\n   if x { break outer }\n   body()\n  }\n  tail()\n }\n after()\n}"
        )
        let breakNode = try #require(g.nodes.first { $0.kind == .statement && $0.line == 4 })
        let tail = try #require(g.nodes.first { $0.line == 7 })
        let after = try #require(g.nodes.first { $0.line == 9 })
        let reached = g.reachable(from: breakNode.id)
        #expect(reached.contains(after.id) && !reached.contains(tail.id), "break outer stopped at the inner loop")
    }

    @Test func `a repeat loop runs its body before testing`() {
        let g = graph("func f() {\n repeat {\n  work()\n } while c()\n}")
        #expect(g.lines(to: .fellOff) == [3, 4])
    }

    @Test func `the dataflow solver finds what holds at each node and refines on the edges`() {
        let g = graph("func f(_ c: Bool) {\n let x = open()\n if c {\n  close(x)\n }\n}")
        // State: whether `x` is still open. Opened at line 2, closed at line 4.
        let states: [Bool?] = g.solve(
            initial: false,
            join: { $0 || $1 },
            transfer: { node, _, state in
                switch node.line {
                case 2: true
                case 4: false
                default: state
                }
            }
        )
        let exit = g.exit(.fellOff)!
        #expect(states[exit] == true, "the path that skips the close leaves it open")
    }

    @Test func `a body nested past the limit does not overflow the stack`() {
        let depth = 1_000
        let source =
            "func f() {\n" + String(repeating: "if c {\n", count: depth) + "work()\n"
            + String(repeating: "}\n", count: depth) + "}"
        #expect(graph(source).nodes.count > 1, "deeply nested source is bounded, not a stack overflow")
    }
}

@Suite struct ImplicitGetterTests {
    @Test func `the statements of a computed property's getter have a graph with the right lines`() {
        let source = "struct S {\n var x: Int {\n  let a = 1\n  return a\n }\n}"
        let tree = Parser.parse(source: source)
        let converter = SourceLocationConverter(fileName: "T.swift", tree: tree)
        final class Finder: SyntaxVisitor {
            var statements: CodeBlockItemListSyntax?
            init() { super.init(viewMode: .sourceAccurate) }
            override func visit(_ node: AccessorBlockSyntax) -> SyntaxVisitorContinueKind {
                if case .getter(let list) = node.accessors { statements = list }
                return .skipChildren
            }
        }
        let finder = Finder()
        finder.walk(tree)
        let graph = ControlFlowGraph.build(statements: finder.statements!, converter: converter)
        #expect(graph.lines(to: .returned) == [3, 4])
    }

    @Test(.timeLimit(.minutes(1))) func `a try inside a defer body does not re-run the defer it is in`() {
        // swift-nio's tests: the graph of this function grew without bound, taking every tool with it.
        let built = graph(
            """
            func f() throws {
                let handle = open()
                defer {
                    XCTAssertNoThrow(_ = try handle.take())
                }
                defer {
                    do { try handle.close() } catch {}
                }
                try work(handle)
                try more(handle)
                return
            }
            """
        )
        #expect(built.nodes.count < 60)
        #expect(built.exits.count == 3)  // returned, threw, and the fall-off exit every graph has
    }

    @Test(.timeLimit(.minutes(1))) func `a throw a defer body does not catch adds no edge out of it`() {
        // Not valid Swift, but parsed: the builder must still terminate, adding no throw edge from inside the defer.
        let built = graph(
            """
            func f() throws {
                defer { try cleanup() }
                defer { try cleanup2() }
                try work()
            }
            """
        )
        #expect(built.nodes.count < 30)
    }

    @Test func `XCTAssert and #expect arguments do not throw out`() {
        #expect(!ControlFlowBuilder.canThrow(Parser.parse(source: "XCTAssertNoThrow(try f())")))
        #expect(!ControlFlowBuilder.canThrow(Parser.parse(source: "#expect(try f() == 1)")))
        #expect(ControlFlowBuilder.canThrow(Parser.parse(source: "let x = try #require(f())")))
        #expect(ControlFlowBuilder.canThrow(Parser.parse(source: "XCTUnwrap(try f())")))
    }
}
