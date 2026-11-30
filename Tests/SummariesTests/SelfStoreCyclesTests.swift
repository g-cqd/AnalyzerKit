import Testing

@testable import Summaries

/// Stores of a method's own `self` into an object it holds, followed through calls and initializers.
@Suite struct SelfStoreCyclesTests {
    private func cycles(_ source: String) -> (cycles: [SelfStoreCycle], inconclusive: Int) {
        let program = Program(sources: [("F.swift", source)])
        return SelfStoreCycles.find(program, Summaries(program))
    }

    @Test func `self stored directly into a strong property of a child it holds`() throws {
        let found = cycles(
            """
            protocol Listener: AnyObject {}
            final class Child { var listener: Listener? }
            final class Owner: Listener {
                let child = Child()
                func start() { child.listener = self }
            }
            """
        )
        let only = try #require(found.cycles.first)
        #expect(found.cycles.count == 1)
        #expect(only.function.name == "start" && only.hops == ["child", "listener"])
        #expect(only.declaringTypes == ["Owner", "Child"] && only.keptAs == "Listener")
    }

    @Test func `self passed to a method that stores it, two calls deep`() throws {
        let found = cycles(
            """
            final class Child {
                private var observers: [AnyObject] = []
                func attach(_ observer: AnyObject) { add(observer) }
                private func add(_ observer: AnyObject) { observers.append(observer); keep(observer) }
                private var last: AnyObject?
                private func keep(_ observer: AnyObject) { last = observer }
            }
            final class Owner {
                private let child: Child
                init(child: Child) { self.child = child }
                func start() { child.attach(self) }
            }
            """
        )
        #expect(found.cycles.map(\.hops) == [["child", "last"]])
    }

    @Test func `self given to the initializer of a child it keeps`() {
        let found = cycles(
            """
            final class Child {
                let owner: AnyObject
                init(owner: AnyObject) { self.owner = owner }
            }
            final class Owner {
                var child: Child?
                func start() { self.child = Child(owner: self) }
            }
            """
        )
        #expect(found.cycles.map(\.hops) == [["child", "owner"]])
    }

    @Test func `a weak link, a struct's self, a static, and an undeclared link are no cycle`() {
        let found = cycles(
            """
            final class Child { weak var owner: AnyObject?; var other: AnyObject? }
            final class Owner {
                let child = Child()
                unowned let peer: Peer
                init(peer: Peer) { self.peer = peer }
                func weakly() { child.owner = self }
                func unownedly() { peer.back = self }
                func unknown() { external.owner = self }
                static func shared(_ c: Child) { c.other = c }
            }
            final class Peer { var back: AnyObject? }
            struct Value {
                let child = Child()
                func start() { child.other = nil }
            }
            """
        )
        #expect(found.cycles.isEmpty)
    }

    @Test func `a link whose type is outside the sources is inconclusive, not a finding`() {
        let found = cycles(
            """
            final class Owner {
                let view = UIView()
                func start() { view.layer.delegate = self }
            }
            """
        )
        #expect(found.cycles.isEmpty && found.inconclusive == 1)
    }
}
