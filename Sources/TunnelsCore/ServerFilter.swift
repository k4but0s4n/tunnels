import Foundation

/// What is typed over the Servers page, and what its Filter button is set to.
/// Of each part any of the picked ones will do; all parts have to fit.
public struct ServerFilter: Equatable, Sendable {
    public enum State: Int, CaseIterable, Sendable {
        case warns, on, off, unread, box
        public var title: String { ["Needs a look", "Running", "Stopped or offline", "Not read", "A container needs a look"][rawValue] }
    }
    public enum Kind: Int, CaseIterable, Sendable {
        case server, node, machine, container, storage
        public var title: String { ["Server over SSH", "Proxmox node", "Virtual machine", "LXC container", "Storage"][rawValue] }
    }

    /// One row, as the filter sees it.
    public struct Entry: Equatable, Sendable {
        public var name: String
        /// Its address, tags, node, number and system: found by typing them.
        public var also: [String]
        /// Its containers.
        public var boxes: [ServerHealth.Container]
        /// The title of the table it is in.
        public var group: String
        public var kind: Kind
        public var states: Set<State>
        public init(name: String, also: [String] = [], boxes: [ServerHealth.Container] = [], group: String, kind: Kind, states: Set<State>) {
            (self.name, self.also, self.boxes, self.group, self.kind, self.states) = (name, also, boxes, group, kind, states)
        }
        var own: [String] { [name] + also + [group] }
    }

    public var text = ""
    public var states: Set<State> = []
    public var kinds: Set<Kind> = []
    /// Lowercased, as groups are the same whatever their case.
    public private(set) var groups: Set<String> = []

    public init(text: String = "", states: Set<State> = [], kinds: Set<Kind> = [], groups: [String] = []) {
        (self.text, self.states, self.kinds, self.groups) = (text, states, kinds, Set(groups.map { $0.lowercased() }))
    }

    /// How many boxes are ticked, without the text.
    public var count: Int { states.count + kinds.count + groups.count }
    public var isOn: Bool { count > 0 || !text.trimmingCharacters(in: .whitespaces).isEmpty }

    public func has(group: String) -> Bool { groups.contains(group.lowercased()) }
    public mutating func toggle(_ s: State) { if states.remove(s) == nil { states.insert(s) } }
    public mutating func toggle(_ k: Kind) { if kinds.remove(k) == nil { kinds.insert(k) } }
    public mutating func toggle(group: String) { if groups.remove(group.lowercased()) == nil { groups.insert(group.lowercased()) } }

    /// Without the groups that no row is in any more: they couldn't be
    /// switched off, and would empty the page.
    public func kept(in all: [String]) -> ServerFilter {
        var f = self
        f.groups.formIntersection(all.map { $0.lowercased() })
        return f
    }

    public func matches(_ e: Entry) -> Bool {
        (states.isEmpty || !states.isDisjoint(with: e.states)) && (kinds.isEmpty || kinds.contains(e.kind)) && (groups.isEmpty || has(group: e.group))
            && (FindText.matches(text, e.own) || !found(in: e).isEmpty)
    }

    /// The containers that the text is about, when it isn't about the server
    /// itself: "web-1 postgres" finds that one on web-1.
    public func found(in e: Entry) -> [ServerHealth.Container] {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty, !FindText.matches(text, e.own) else { return [] }
        return e.boxes.filter { FindText.matches(text, e.own + [$0.name, $0.image ?? "", $0.project ?? ""]) }
    }
}
