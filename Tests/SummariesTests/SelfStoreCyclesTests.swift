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

    @Test func `an overridden property is the superclass's storage, and demand summarizes only what it needs`() {
        let source = """
            final class TextView: UITextView {
                override var delegate: UITextViewDelegate? { didSet { print("set") } }
                init() { super.init(frame: .zero, textContainer: nil); delegate = self }
            }
            final class Child { var owner: AnyObject?; func attach(_ o: AnyObject) { owner = o } }
            final class Owner {
                let child = Child()
                func start() { child.attach(self) }
                func unrelated() { print(1) }
            }
            """
        let program = Program(sources: [("F.swift", source)])
        let summaries = Summaries(program, demand: program.functionsPassingSelf)
        let found = SelfStoreCycles.find(program, summaries)
        #expect(found.cycles.map(\.hops) == [["child", "owner"]])
        #expect(found.inconclusive == 1, "the override is not decided either way")
        #expect(summaries[FunctionKey(type: "Owner", name: "unrelated", labels: [])] == nil)
        #expect(summaries[FunctionKey(type: "Child", name: "attach", labels: ["_"])] != nil)
    }

    @Test func `closures stored through a setter, two levels down, and via a UIControl action`() {
        let found = cycles(
            """
            final class Player {
                private var onFinish: (() -> Void)?
                func setOnFinish(_ handler: @escaping () -> Void) { onFinish = handler }
                func start() { setOnFinish { self.cleanup() } }
                func cleanup() {}
            }
            final class Grandchild { var onTap: (() -> Void)? }
            final class Child { let grandchild = Grandchild() }
            final class Screen {
                let child = Child()
                func bind() { child.grandchild.onTap = { self.refresh() } }
                func bindWeak() { child.grandchild.onTap = { [weak self] in self?.refresh() } }
                func refresh() {}
            }
            final class Controller {
                let button = UIButton()
                func load() { button.addAction(UIAction { _ in self.tapped() }, for: .touchUpInside) }
                func loadWeak() { button.addAction(UIAction { [weak self] _ in self?.tapped() }, for: .touchUpInside) }
                func tapped() {}
            }
            """
        )
        #expect(found.cycles.map(\.function.name) == ["load", "start", "bind"])
        #expect(found.cycles.map(\.hops) == [["button"], ["onFinish"], ["child", "grandchild", "onTap"]])
        #expect(found.cycles.allSatisfy { $0.viaClosure })
        #expect(found.cycles.first?.retention == "control-action")
    }

    @Test func `protocol requirements, Core Data NSManaged, and metatypes are not cycles; teardown clears one`() {
        let found = cycles(
            """
            protocol CenterProtocol: AnyObject { var delegate: AnyObject? { get set } }
            final class Manager {
                let center: CenterProtocol
                init(center: CenterProtocol) { self.center = center; self.center.delegate = self }
            }
            final class Blog {
                @NSManaged var settings: BlogSettings?
                func attach() { settings?.blog = self }
            }
            final class BlogSettings { @NSManaged var blog: Blog? }
            final class Codec {
                var deliver: (() -> Void)?
                func write() { deliver = { _ = Int.self } }
            }
            final class Parser { var delegate: AnyObject? }
            final class Decoder {
                let parser = Parser()
                func add() { self.parser.delegate = self }
                func remove() { self.parser.delegate = nil }
            }
            """
        )
        #expect(found.cycles.map(\.function.name) == ["add"])
        #expect(found.cycles.first?.cleared == true)
    }

    @Test func `self stored into a parameter, and a trailing closure past a defaulted parameter, are no cycle`() {
        let found = cycles(
            """
            final class View { var component: Component?; func update(component: Component) { self.component = component } }
            final class Component {
                var component: Component?
                func update(view: View) { view.update(component: self) }
            }
            final class Runtime {
                var guardClosure: (() -> Void)?
                func withFfi(priority: Int = 0, beforeSigning: (() -> Void)? = nil, _ operation: () -> Void) {
                    guardClosure = beforeSigning
                    operation()
                }
                func run() { withFfi(priority: 1) { self.ping() } }
                func ping() {}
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
