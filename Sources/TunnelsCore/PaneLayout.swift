import Foundation

/// One view of the terminal: a session on its own, or up to four side by
/// side and above each other. It says which session is where; the views and
/// the ssh processes are in TunnelsApp.
public struct PaneLayout: Equatable, Sendable, Identifiable {
    /// The most sessions one view shows.
    public static let most = 4

    /// The half of a pane a session is dropped on.
    public enum Edge: String, CaseIterable, Sendable { case left, right, top, bottom }

    /// Side by side, or one above the other.
    public enum Axis: Equatable, Sendable { case across, down }

    public struct Rect: Equatable, Sendable {
        public var x: Double, y: Double, width: Double, height: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    /// An edge between panes that can be dragged. Its id stays the same while
    /// it moves.
    public struct Divider: Equatable, Sendable, Identifiable {
        public var id: UUID
        public var axis: Axis
        public var rect: Rect
        /// How much of the space is before it, from 0 to 1.
        public var fraction: Double
    }

    private indirect enum Node: Equatable, Sendable {
        case pane(UUID)
        case split(id: UUID, axis: Axis, fraction: Double, Node, Node)
    }

    public let id: UUID
    private var root: Node
    /// The session that has the keyboard.
    public private(set) var focus: UUID

    public init(_ session: UUID, id: UUID = UUID()) {
        self.id = id
        root = .pane(session)
        focus = session
    }

    /// A view as a workspace has it: `sessions` in the order of `shape`'s
    /// numbers. Nil when the shape isn't about just these.
    public init?(_ shape: PaneShape, sessions: [UUID], id: UUID = UUID()) {
        guard !sessions.isEmpty, sessions.count <= Self.most, shape.panes.sorted() == Array(sessions.indices) else { return nil }
        func node(_ s: PaneShape) -> Node {
            switch s {
            case .pane(let i): return .pane(sessions[i])
            case .split(let across, let f, let a, let b):
                return .split(id: UUID(), axis: across ? .across : .down, fraction: f.isFinite ? min(max(f, 0.1), 0.9) : 0.5, node(a), node(b))
            }
        }
        self.id = id
        root = node(shape)
        focus = sessions[0]
    }

    /// The view without its sessions: their numbers are places in `sessions`.
    public var shape: PaneShape {
        var n = -1
        func shape(_ x: Node) -> PaneShape {
            switch x {
            case .pane: n += 1; return .pane(n)
            case .split(_, let axis, let f, let a, let b):
                let first = shape(a)
                return .split(across: axis == .across, fraction: f, first, shape(b))
            }
        }
        return shape(root)
    }

    // MARK: What is in it

    /// The sessions, from the top left on.
    public var sessions: [UUID] {
        func list(_ n: Node) -> [UUID] {
            switch n {
            case .pane(let s): return [s]
            case .split(_, _, _, let a, let b): return list(a) + list(b)
            }
        }
        return list(root)
    }

    /// The sessions as they are read: row by row, from left to right.
    public var inReadingOrder: [UUID] {
        let at = frames(width: 1000, height: 1000, gap: 0)
        return sessions.sorted { a, b in
            guard let p = at[a], let q = at[b] else { return false }
            return abs(p.y - q.y) > 1 ? p.y < q.y : p.x < q.x
        }
    }

    public var isSplit: Bool { sessions.count > 1 }
    public var isFull: Bool { sessions.count >= Self.most }
    public func contains(_ session: UUID) -> Bool { sessions.contains(session) }

    // MARK: Changing it

    /// Gives a session the keyboard, if it is here.
    public mutating func focus(on session: UUID) { if contains(session) { focus = session } }

    /// Puts `session` in the half of `target` it was dropped on, and focuses
    /// it. A session that is already here moves. False, and no change, when
    /// four are here already or `target` isn't.
    @discardableResult
    public mutating func insert(_ session: UUID, beside target: UUID, edge: Edge) -> Bool {
        guard session != target, contains(target) else { return false }
        var next = self
        if next.contains(session) { next.remove(session) }
        guard !next.isFull else { return false }
        next.root = Self.map(next.root) { s in
            guard s == target else { return nil }
            let new = Node.pane(session), old = Node.pane(target)
            let axis: Axis = edge == .left || edge == .right ? .across : .down
            let first = edge == .left || edge == .top
            return .split(id: UUID(), axis: axis, fraction: 0.5, first ? new : old, first ? old : new)
        }
        next.focus = session
        self = next
        return true
    }

    /// Takes `session` out; its neighbour gets the room. False when it isn't
    /// here or is the only one left.
    @discardableResult
    public mutating func remove(_ session: UUID) -> Bool {
        guard isSplit, contains(session) else { return false }
        /// The side that takes over, for the focus.
        var heir: UUID?
        func without(_ n: Node) -> Node? {
            switch n {
            case .pane(let s): return s == session ? nil : n
            case .split(let id, let axis, let f, let a, let b):
                switch (without(a), without(b)) {
                case (let x?, let y?): return .split(id: id, axis: axis, fraction: f, x, y)
                case (let x?, nil): heir = heir ?? Self.first(x); return x
                case (nil, let y?): heir = heir ?? Self.first(y); return y
                case (nil, nil): return nil
                }
            }
        }
        guard let left = without(root) else { return false }
        root = left
        if focus == session { focus = heir ?? Self.first(left) }
        return true
    }

    /// The same place for a session that was opened again.
    public mutating func replace(_ old: UUID, with new: UUID) {
        root = Self.map(root) { $0 == old ? .pane(new) : nil }
        if focus == old { focus = new }
    }

    // MARK: Where everything is

    /// Each session's place in a view of this size, with `gap` between panes.
    public func frames(width: Double, height: Double, gap: Double) -> [UUID: Rect] {
        var out: [UUID: Rect] = [:]
        walk(root, Rect(x: 0, y: 0, width: width, height: height), gap, pane: { out[$0] = $1 }, divider: { _, _ in })
        return out
    }

    /// The edges that can be dragged, each as wide as `gap`.
    public func dividers(width: Double, height: Double, gap: Double) -> [Divider] {
        var out: [Divider] = []
        walk(root, Rect(x: 0, y: 0, width: width, height: height), gap, pane: { _, _ in }, divider: { d, _ in out.append(d) })
        return out
    }

    /// Puts a divider where `fraction` of its space is before it, as far as
    /// every pane on both sides keeps `minWidth` and `minHeight`.
    public mutating func move(_ divider: UUID, to fraction: Double, width: Double, height: Double, gap: Double,
                              minWidth: Double, minHeight: Double) {
        var room: Rect?
        walk(root, Rect(x: 0, y: 0, width: width, height: height), gap, pane: { _, _ in }, divider: { d, r in if d.id == divider { room = r } })
        guard let room else { return }
        func change(_ n: Node) -> Node {
            guard case .split(let id, let axis, let f, let a, let b) = n else { return n }
            guard id == divider else { return .split(id: id, axis: axis, fraction: f, change(a), change(b)) }
            let usable = max((axis == .across ? room.width : room.height) - gap, 1)
            let least = axis == .across ? minWidth : minHeight
            let before = Self.least(a, axis, least, gap) / usable, after = Self.least(b, axis, least, gap) / usable
            // Too small a window for both: share it by what each side needs.
            let to = before + after >= 1 ? before / (before + after) : min(max(fraction, before), 1 - after)
            return .split(id: id, axis: axis, fraction: to, a, b)
        }
        root = change(root)
    }

    /// Drags a divider by `points` from where it was at `start` (its fraction
    /// when the drag began).
    public mutating func drag(_ divider: UUID, from start: Double, by points: Double, width: Double, height: Double, gap: Double,
                              minWidth: Double, minHeight: Double) {
        var room: (Axis, Rect)?
        walk(root, Rect(x: 0, y: 0, width: width, height: height), gap, pane: { _, _ in }, divider: { d, r in if d.id == divider { room = (d.axis, r) } })
        guard let (axis, r) = room else { return }
        let usable = max((axis == .across ? r.width : r.height) - gap, 1)
        move(divider, to: start + points / usable, width: width, height: height, gap: gap, minWidth: minWidth, minHeight: minHeight)
    }

    /// Double-click on a divider: both sides the same size.
    public mutating func evenOut(_ divider: UUID) {
        func change(_ n: Node) -> Node {
            guard case .split(let id, let axis, let f, let a, let b) = n else { return n }
            return .split(id: id, axis: axis, fraction: id == divider ? 0.5 : f, change(a), change(b))
        }
        root = change(root)
    }

    /// The half of a pane under the pointer: the edge it is closest to,
    /// measured against the pane's shape.
    public static func edge(atX x: Double, y: Double, width: Double, height: Double) -> Edge {
        guard width > 0, height > 0 else { return .right }
        let across = x / width - 0.5, down = y / height - 0.5
        if abs(across) >= abs(down) { return across < 0 ? .left : .right }
        return down < 0 ? .top : .bottom
    }

    /// The half of a `width` by `height` pane that `edge` stands for.
    public static func half(_ edge: Edge, width: Double, height: Double) -> Rect {
        switch edge {
        case .left: return Rect(x: 0, y: 0, width: width / 2, height: height)
        case .right: return Rect(x: width / 2, y: 0, width: width / 2, height: height)
        case .top: return Rect(x: 0, y: 0, width: width, height: height / 2)
        case .bottom: return Rect(x: 0, y: height / 2, width: width, height: height / 2)
        }
    }

    /// The little picture in the sidebar: where each session is, in a 16 by
    /// 12 box, every split shown even so each part can be seen.
    public func miniature(width: Double = 16, height: Double = 12, gap: Double = 2) -> [UUID: Rect] {
        var even = self
        func level(_ n: Node) -> Node {
            guard case .split(let id, let axis, _, let a, let b) = n else { return n }
            return .split(id: id, axis: axis, fraction: 0.5, level(a), level(b))
        }
        even.root = level(root)
        return even.frames(width: width, height: height, gap: gap)
    }

    // MARK: -

    private static func first(_ n: Node) -> UUID {
        switch n {
        case .pane(let s): return s
        case .split(_, _, _, let a, _): return first(a)
        }
    }

    /// `n` with each pane for which `change` gives something else replaced.
    private static func map(_ n: Node, _ change: (UUID) -> Node?) -> Node {
        switch n {
        case .pane(let s): return change(s) ?? n
        case .split(let id, let axis, let f, let a, let b): return .split(id: id, axis: axis, fraction: f, map(a, change), map(b, change))
        }
    }

    /// The least room `n` needs along `axis` so each pane keeps `least`.
    private static func least(_ n: Node, _ axis: Axis, _ least: Double, _ gap: Double) -> Double {
        guard case .split(_, let own, _, let a, let b) = n else { return least }
        let x = Self.least(a, axis, least, gap), y = Self.least(b, axis, least, gap)
        return own == axis ? x + gap + y : max(x, y)
    }

    private func walk(_ n: Node, _ r: Rect, _ gap: Double, pane: (UUID, Rect) -> Void, divider: (Divider, Rect) -> Void) {
        switch n {
        case .pane(let s): pane(s, r)
        case .split(let id, let axis, let f, let a, let b):
            if axis == .across {
                let first = max(r.width - gap, 0) * f
                divider(Divider(id: id, axis: axis, rect: Rect(x: r.x + first, y: r.y, width: gap, height: r.height), fraction: f), r)
                walk(a, Rect(x: r.x, y: r.y, width: first, height: r.height), gap, pane: pane, divider: divider)
                walk(b, Rect(x: r.x + first + gap, y: r.y, width: max(r.width - gap - first, 0), height: r.height), gap, pane: pane, divider: divider)
            } else {
                let first = max(r.height - gap, 0) * f
                divider(Divider(id: id, axis: axis, rect: Rect(x: r.x, y: r.y + first, width: r.width, height: gap), fraction: f), r)
                walk(a, Rect(x: r.x, y: r.y, width: r.width, height: first), gap, pane: pane, divider: divider)
                walk(b, Rect(x: r.x, y: r.y + first + gap, width: r.width, height: max(r.height - gap - first, 0)), gap, pane: pane, divider: divider)
            }
        }
    }
}
