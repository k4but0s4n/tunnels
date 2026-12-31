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
        public var title: String { ["Server over SSH", "Proxmox or ESXi host", "Virtual machine", "LXC container", "Storage"][rawValue] }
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
        guard (states.isEmpty || !states.isDisjoint(with: e.states)) && (kinds.isEmpty || kinds.contains(e.kind)) && (groups.isEmpty || has(group: e.group)) else { return false }
        return !isAboutContainers(e) || !found(in: e).isEmpty
    }

    private var hasText: Bool { !text.trimmingCharacters(in: .whitespaces).isEmpty }
    /// The text isn't about the server itself.
    private func textIsAboutContainers(_ e: Entry) -> Bool { hasText && !FindText.matches(text, e.own) }
    /// Its row is there only for a container that needs a look.
    private func looksForTrouble(_ e: Entry) -> Bool { states.contains(.box) && states.subtracting([.box]).isDisjoint(with: e.states) }
    private func isAboutContainers(_ e: Entry) -> Bool { textIsAboutContainers(e) || looksForTrouble(e) }

    /// The containers that this is about: those that fit the text, when it
    /// isn't about the server itself, and those that need a look, when that
    /// is ticked. Both have to fit. Empty: it isn't about containers.
    /// "web-1 postgres" finds that one on web-1.
    public func found(in e: Entry) -> [ServerHealth.Container] {
        guard isAboutContainers(e) else { return [] }
        let typed = textIsAboutContainers(e), bad = looksForTrouble(e)
        return e.boxes.filter { (!bad || $0.needsLook) && (!typed || FindText.matches(text, e.own + [$0.name, $0.image ?? "", $0.project ?? ""])) }
    }
}

/// How the found containers of each server show, until the search changes. It
/// leaves alone which rows are open.
public struct FoundRows: Equatable, Sendable {
    private var folded: Set<ServerKey> = [], whole: Set<ServerKey> = []
    public init() {}

    public func isFolded(_ s: ServerKey) -> Bool { folded.contains(s) }
    /// All its containers show, not only those that fit.
    public func isWhole(_ s: ServerKey) -> Bool { whole.contains(s) }
    public mutating func fold(_ s: ServerKey, _ on: Bool) { if on { folded.insert(s) } else { folded.remove(s) } }
    public mutating func whole(_ s: ServerKey, _ on: Bool) { if on { whole.insert(s) } else { whole.remove(s) } }

    /// The servers whose containers' use is read, the ones to read often
    /// first. `opened`: the rows that are open, also those that the search
    /// hides; `found`: rows with containers that fit. A search adds no more
    /// than are read often at once.
    public static func uses(opened: [ServerKey], shown: Set<ServerKey>?, found: [ServerKey]) -> [ServerKey] {
        guard let shown else { return opened }
        let on = opened.filter(shown.contains), new = found.filter { !on.contains($0) }.prefix(max(0, HealthPace.mostFast - on.count))
        return on + new + opened.filter { !shown.contains($0) }
    }
}

extension Wording {
    /// In place of "1 of 32 shown", when only containers were found.
    public static func containersFound(_ n: Int, on servers: Int) -> String { count(n, "container") + " on " + count(servers, "server") }
}
