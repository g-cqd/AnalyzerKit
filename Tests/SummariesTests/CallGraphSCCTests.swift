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
}
