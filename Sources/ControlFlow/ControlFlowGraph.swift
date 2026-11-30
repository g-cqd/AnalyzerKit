public import SwiftSyntax

/// The control flow of one function body: a node for each simple statement and each condition, with an edge for
/// every way control can go on, including the edge a `try` takes when it throws and the copy of each enclosing
/// `defer` that a `return`, `throw`, `break` or `continue` runs on its way out.
///
/// The graph is built from syntax alone. It is exact about the statement forms it knows (`if`, `guard`, `switch`,
/// `while`, `for`, `repeat`, `do`/`catch`, `defer`, `return`, `throw`, `break`, `continue`, labels) and treats any
/// other statement as one step. Closures and nested functions are not entered: a `return` inside one leaves the
/// closure, not the function, so each is a step of the function that contains it.
public struct ControlFlowGraph: Sendable {
    /// Why control moves from one node to another.
    public enum EdgeKind: Sendable, Hashable {
        /// The next statement, or the start of a `switch` case.
        case next
        /// The condition held.
        case whenTrue
        /// The condition did not hold.
        case whenFalse
        /// A `try`, or a `throw`, left the statement with an error.
        case thrown
        /// The end of a loop body returning to its head.
        case back
    }

    /// How control leaves the function.
    public enum ExitKind: Sendable, Hashable {
        case returned
        case threw
        /// The end of the body was reached.
        case fellOff
        /// `fatalError`, `preconditionFailure` and the like: control does not leave.
        case terminated
    }

    public enum NodeKind: Sendable, Hashable {
        case entry
        /// One simple statement or declaration.
        case statement
        /// The condition list of an `if`, `guard` or `while`, the subject of a `switch`, or the sequence of a `for`.
        case condition
        /// A point where branches meet and that stands for no source.
        case join
        case exit(ExitKind)
    }

    public struct Edge: Sendable, Hashable {
        public let kind: EdgeKind
        public let target: Int

        public init(kind: EdgeKind, target: Int) {
            self.kind = kind
            self.target = target
        }
    }

    public struct Node: Sendable {
        public let id: Int
        public let kind: NodeKind
        /// 1-based source line; 0 for a node that stands for no source.
        public let line: Int
        /// The statement, declaration or condition the node stands for.
        public let syntax: Syntax?
        /// Whether the node is a copy of a `defer` body made for one way out of its scope.
        public let isDeferred: Bool
        public internal(set) var successors: [Edge]
    }

    public let nodes: [Node]

    /// The node control starts at.
    public var entry: Int { 0 }

    /// The exit nodes, one per ``ExitKind`` that the body can reach.
    public var exits: [Int] { nodes.filter { if case .exit = $0.kind { true } else { false } }.map(\.id) }

    init(nodes: [Node]) {
        self.nodes = nodes
    }

    /// The graph of `body`.
    /// - Parameters:
    ///   - body: a function, initializer or accessor body.
    ///   - converter: gives each node its line.
    /// - Complexity: O(*n*) nodes in the number of statements, plus the copies of `defer` bodies: one per exit path
    ///   from each scope that has one.
    public static func build(_ body: CodeBlockSyntax, converter: SourceLocationConverter) -> ControlFlowGraph {
        build(statements: body.statements, converter: converter)
    }

    /// The graph of a list of statements, for a body that has no braces of its own: the implicit getter of a
    /// computed property.
    ///
    /// `activeClause` resolves a statement-level `#if` to the clause a compile reads (nil for none of them, as with no
    /// `#else`): only that clause is lowered. Without it every clause is a path of its own.
    public static func build(
        statements: CodeBlockItemListSyntax,
        converter: SourceLocationConverter,
        activeClause: ((IfConfigDeclSyntax) -> IfConfigClauseSyntax?)? = nil
    ) -> ControlFlowGraph {
        var builder = ControlFlowBuilder(converter: converter)
        builder.activeClause = activeClause
        return builder.build(statements)
    }

    // MARK: - Queries

    /// The nodes control can reach from `start` along edges `follow` accepts, `start` included.
    public func reachable(from start: Int, following follow: (Node, Edge) -> Bool = { _, _ in true }) -> Set<Int> {
        var seen: Set<Int> = [start]
        var work = [start]
        while let current = work.popLast() {
            for edge in nodes[current].successors
            where follow(nodes[current], edge) && seen.insert(edge.target).inserted {
                work.append(edge.target)
            }
        }
        return seen
    }

    /// A shortest path of node ids from `start` to `goal` through nodes `allowing` accepts, or nil.
    /// - Complexity: O(*n* + *e*).
    public func path(from start: Int, to goal: Int, allowing: (Int) -> Bool = { _ in true }) -> [Int]? {
        var parent: [Int: Int] = [start: start]
        var queue = [start]
        var head = 0
        while head < queue.count {
            let current = queue[head]
            head += 1
            if current == goal {
                var path = [goal]
                while let previous = parent[path[path.count - 1]], previous != path[path.count - 1] {
                    path.append(previous)
                }
                return path.reversed()
            }
            for edge in nodes[current].successors
            where parent[edge.target] == nil && (edge.target == goal || allowing(edge.target)) {
                parent[edge.target] = current
                queue.append(edge.target)
            }
        }
        return nil
    }

    /// A forward dataflow: the state at the entry of each node, as the least fixed point of `transfer` and `join`.
    ///
    /// `transfer` runs once per edge, with the state at the node's entry, so a condition can say something different
    /// on its true and false edges. Nodes control cannot reach have no state. `State` must have finite height for
    /// the iteration to end; a sanity bound stops it at 64 visits per node and reports what it has.
    /// - Complexity: O(*e* · *h*) for a lattice of height *h*.
    /// Reverse-postorder of nodes reachable from `entry` (iterative DFS, deterministic over stored successor order).
    public func reversePostorder() -> [Int] {
        guard !nodes.isEmpty else { return [] }
        var visited = [Bool](repeating: false, count: nodes.count)
        var postorder: [Int] = []
        postorder.reserveCapacity(nodes.count)
        var stack: [(node: Int, edgeIndex: Int)] = [(entry, 0)]
        visited[entry] = true
        while !stack.isEmpty {
            let top = stack.count - 1
            let node = stack[top].node
            let edges = nodes[node].successors
            if stack[top].edgeIndex < edges.count {
                let target = edges[stack[top].edgeIndex].target
                stack[top].edgeIndex += 1
                if !visited[target] {
                    visited[target] = true
                    stack.append((target, 0))
                }
            } else {
                stack.removeLast()
                postorder.append(node)
            }
        }
        return Array(postorder.reversed())
    }

    /// Forward dataflow over the graph in reverse-postorder (Kam & Ullman 1976), returning both the entry states
    /// and whether the fixpoint converged within `maxVisitsPerNode` visits per node (`converged == false` flags
    /// truncation so callers can record a degraded-analysis note instead of silently trusting a partial fixpoint).
    public func solveWithConvergence<State: Equatable>(
        initial: State,
        maxVisitsPerNode: Int = 64,
        join: (State, State) -> State,
        transfer: (Node, Edge, State) -> State
    ) -> (states: [State?], converged: Bool) {
        let count = nodes.count
        guard count > 0 else { return ([], true) }
        let rpo = reversePostorder()
        var rpoIndex = [Int](repeating: -1, count: count)
        for (position, id) in rpo.enumerated() { rpoIndex[id] = position }

        var entryStates = [State?](repeating: nil, count: count)
        var visits = [Int](repeating: 0, count: count)
        var pending = [Bool](repeating: false, count: rpo.count)
        entryStates[entry] = initial
        pending[0] = true

        var converged = true
        var remaining = 1
        while remaining > 0 {
            var nextRemaining = 0
            for pos in 0..<rpo.count where pending[pos] {
                pending[pos] = false
                let current = rpo[pos]
                visits[current] += 1
                if visits[current] > maxVisitsPerNode {
                    converged = false
                    continue
                }
                guard let state = entryStates[current] else { continue }
                for edge in nodes[current].successors {
                    let out = transfer(nodes[current], edge, state)
                    let merged = entryStates[edge.target].map { join($0, out) } ?? out
                    if entryStates[edge.target] != merged {
                        entryStates[edge.target] = merged
                        let targetPos = rpoIndex[edge.target]
                        if targetPos >= 0, !pending[targetPos] {
                            pending[targetPos] = true
                            if targetPos <= pos { nextRemaining += 1 }
                        }
                    }
                }
            }
            remaining = nextRemaining
        }
        return (entryStates, converged)
    }

    /// Forward dataflow over the graph in reverse-postorder (Kam & Ullman 1976): acyclic regions converge in a single
    /// pass and loops converge in at most `d + 2` passes (where `d` is loop-connectedness), bounded per node at 64
    /// visits. Deterministic: nodes are processed strictly in RPO index order.
    public func solve<State: Equatable>(
        initial: State,
        join: (State, State) -> State,
        transfer: (Node, Edge, State) -> State
    ) -> [State?] {
        solveWithConvergence(initial: initial, join: join, transfer: transfer).states
    }
}
