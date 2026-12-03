import ProjectModel
import Testing

@testable import Summaries

@Suite struct CallGraphSCCTests {
    private func key(_ name: String) -> FunctionKey {
        FunctionKey(type: nil, name: name, labels: [])
    }

    @Test func `acyclic call chain orders callees before callers in separate levels`() {
        let a = key("a"), b = key("b"), c = key("c")
        // a calls b, b calls c
        let callees: [FunctionKey: Set<FunctionKey>] = [a: [b], b: [c], c: []]
        let sccs = CallGraphSCC.bottomUp(nodes: [a, b, c], callees: callees)
        #expect(sccs == [[c], [b], [a]])
        let levels = CallGraphSCC.levels(components: sccs, callees: callees)
        #expect(levels == [[[c]], [[b]], [[a]]])
    }

    @Test func `mutual recursion collapses into one SCC below its caller`() {
        let main = key("main"), even = key("even"), odd = key("odd"), leaf = key("leaf")
        let callees: [FunctionKey: Set<FunctionKey>] = [
            main: [even],
            even: [odd, leaf],
            odd: [even],
            leaf: [],
        ]
        let sccs = CallGraphSCC.bottomUp(nodes: [main, even, odd, leaf], callees: callees)
        #expect(sccs == [[leaf], [even, odd], [main]])
        let levels = CallGraphSCC.levels(components: sccs, callees: callees)
        #expect(levels == [[[leaf]], [[even, odd]], [[main]]])
    }

    @Test func `independent callees share level 0 for parallel evaluation`() {
        let top = key("top"), left = key("left"), right = key("right")
        let callees: [FunctionKey: Set<FunctionKey>] = [top: [left, right], left: [], right: []]
        let sccs = CallGraphSCC.bottomUp(nodes: [top, left, right], callees: callees)
        let levels = CallGraphSCC.levels(components: sccs, callees: callees)
        #expect(levels.count == 2)
        #expect(Set(levels[0].flatMap { $0 }) == [left, right])
        #expect(levels[1] == [[top]])
    }

    @Test func `deep acyclic chain settles in two rounds via SCC level propagation`() {
        let source = """
            final class Box {
                var cb: (() -> Void)?
                func f0(_ x: @escaping () -> Void) { cb = x }
                func f1(_ x: @escaping () -> Void) { f0(x) }
                func f2(_ x: @escaping () -> Void) { f1(x) }
                func f3(_ x: @escaping () -> Void) { f2(x) }
                func f4(_ x: @escaping () -> Void) { f3(x) }
                func f5(_ x: @escaping () -> Void) { f4(x) }
            }
            """
        let program = Program(sources: [(path: "Chain.swift", source: source)], conditions: .init())
        let summaries = Summaries(program)
        let f5 = FunctionKey(type: "Box", name: "f5", labels: ["_"])
        #expect(summaries[f5]?.stores[0] == [.member("self.cb")])
        // Round 1 discovers edges & f0; round 2 propagates f1 -> f2 -> f3 -> f4 -> f5 bottom-up in one round.
        #expect(summaries.rounds <= 2)
        #expect(summaries.inconclusive.isEmpty)
    }

    /// The SCC-ordered fixpoint (Bourdoncle 1993) must reach the least fixpoint, whatever the call graph's shape: on
    /// random programs of 30 methods calling each other (mutual recursion, self-recursion, long chains), a method
    /// stores its parameter in `self.cb` exactly when a chain of calls passing the parameter reaches a method that
    /// stores it, which a BFS over the call graph decides. The fixpoint must agree on every method, within the round
    /// bound, without an inconclusive one.
    @Test func `random call graphs with recursion reach the fixpoint a BFS over the calls predicts`() {
        var state: UInt64 = 0xB0D_C0DE
        func rand(_ bound: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(bound))
        }
        var storing = 0
        var cyclic = 0
        for round in 0..<40 {
            let n = 30
            var calls = [[Int]](repeating: [], count: n)
            var sinks = Set<Int>()
            for f in 0..<n {
                if rand(8) == 0 { sinks.insert(f) }
                for _ in 0..<rand(3) {
                    // Mostly calls to later methods (chains), some to earlier ones (recursion).
                    let g = rand(4) == 0 ? rand(n) : min(n - 1, f + 1 + rand(5))
                    calls[f].append(g)
                }
            }
            var body = "final class Box {\n    var cb: (() -> Void)?\n"
            for f in 0..<n {
                var statements = calls[f].map { "f\($0)(x)" }
                if sinks.contains(f) { statements.append("cb = x") }
                body += "    func f\(f)(_ x: @escaping () -> Void) { \(statements.joined(separator: "; ")) }\n"
            }
            body += "}\n"
            let summaries = Summaries(Program(sources: [(path: "R\(round).swift", source: body)], conditions: .init()))
            #expect(summaries.inconclusive.isEmpty, "round \(round): inconclusive \(summaries.inconclusive.count)")
            for f in 0..<n {
                var seen: Set<Int> = [f]
                var stack = [f]
                var reaches = false
                while let u = stack.popLast() {
                    if sinks.contains(u) { reaches = true }
                    for v in calls[u] where seen.insert(v).inserted { stack.append(v) }
                }
                if seen.count > 1,
                    calls[f].contains(where: { g in
                        var back: Set<Int> = [g]
                        var work = [g]
                        while let u = work.popLast() {
                            if u == f { return true }
                            for v in calls[u] where back.insert(v).inserted { work.append(v) }
                        }
                        return false
                    })
                {
                    cyclic += 1
                }
                if reaches { storing += 1 }
                let key = FunctionKey(type: "Box", name: "f\(f)", labels: ["_"])
                let stored = summaries[key]?.stores[0]?.contains(.member("self.cb")) ?? false
                #expect(stored == reaches, "round \(round): f\(f) stores \(stored), the call graph says \(reaches)")
            }
        }
        #expect(storing > 100 && cyclic > 50, "the programs exercise both answers and recursion: \(storing), \(cyclic)")
    }
}
