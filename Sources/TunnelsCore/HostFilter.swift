import Foundation

/// The groups and tags the Terminal page's host list is filtered by. Any of
/// the groups will do; of the tags a host needs them all.
public struct HostFilter: Equatable, Sendable {
    /// Lowercased, as groups and tags are the same whatever their case.
    public private(set) var groups: Set<String> = []
    public private(set) var tags: Set<String> = []

    public init(groups: [String] = [], tags: [String] = []) {
        self.groups = Set(groups.map { $0.lowercased() })
        self.tags = Set(tags.map { $0.lowercased() })
    }

    public var isOn: Bool { count > 0 }
    public var count: Int { groups.count + tags.count }

    public func has(group: String) -> Bool { groups.contains(group.lowercased()) }
    public func has(tag: String) -> Bool { tags.contains(tag.lowercased()) }

    public mutating func toggle(group: String) {
        if groups.remove(group.lowercased()) == nil { groups.insert(group.lowercased()) }
    }
    public mutating func toggle(tag: String) {
        if tags.remove(tag.lowercased()) == nil { tags.insert(tag.lowercased()) }
    }

    /// Without what no host has any more, so that it can't empty the list
    /// from a group or tag that is nowhere to be seen.
    public func kept(in list: HostList) -> HostFilter {
        HostFilter(groups: list.groups.map(\.name).filter(has(group:)), tags: list.tags.map(\.name).filter(has(tag:)))
    }

    func matches(_ h: HostList.Host, in group: String) -> Bool {
        (groups.isEmpty || has(group: group)) && tags.isSubset(of: h.tags.map { $0.lowercased() })
    }
}

extension HostList.Host {
    public var tags: [String] { saved?.tags ?? [] }
    public func has(tag: String) -> Bool { tags.contains { $0.lowercased() == tag.lowercased() } }
}

extension HostList {
    /// A group or a tag, and how many hosts have it.
    public struct Label: Equatable, Sendable, Identifiable {
        public var name: String
        public var count: Int
        public var id: String { name.lowercased() }
    }

    /// In the list's order, "No group" last.
    public var groups: [Label] { sections.map { Label(name: $0.title, count: $0.hosts.count) } }

    /// The tags in use, the ones on most hosts first.
    public var tags: [Label] {
        var found: [String: Label] = [:]
        for h in all {
            for t in Set(h.tags.map { $0.lowercased() }) where !t.isEmpty {
                found[t, default: Label(name: h.tags.first { $0.lowercased() == t } ?? t, count: 0)].count += 1
            }
        }
        return found.values.sorted { ($1.count, $0.id) < ($0.count, $1.id) }
    }

    public func filtered(by f: HostFilter) -> HostList {
        guard f.isOn else { return self }
        return HostList(sections: sections.map { s in Section(title: s.title, hosts: s.hosts.filter { f.matches($0, in: s.title) }) }
            .filter { !$0.hosts.isEmpty })
    }

    /// The hosts for a typed text, best first: a group's or a tag's own
    /// hosts when it is the name of one, then as in `FindText`.
    public func find(_ text: String) -> [Host] {
        let q = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        let inGroup = sections.flatMap { s in s.hosts.map { (host: $0, group: s.title == Self.noGroup ? "" : s.title) } }
        let found = FindText.ranked(inGroup, q, name: { $0.host.name }, also: { [$0.host.detail, $0.group] + $0.host.also + $0.host.tags })
        let isNamed = { (x: (host: Host, group: String)) in x.host.name.lowercased() == q }
        let isLabelled = { (x: (host: Host, group: String)) in x.group.lowercased() == q || x.host.has(tag: q) }
        return (found.filter(isNamed) + found.filter { !isNamed($0) && isLabelled($0) } + found.filter { !isNamed($0) && !isLabelled($0) }).map(\.host)
    }
}

/// How many of a host's tags fit after its address, in a list's column.
public enum TagFit {
    /// What a tag takes with the space before it, about.
    static func width(_ tag: String) -> Double { Double(tag.count) * 6.4 + 21 }

    /// The address gives way to the tags, but keeps half of the column.
    public static func count(_ tags: [String], address: String, width: Double) -> Int {
        let room = max(width - Double(address.count) * 6.8, width / 2)
        for n in stride(from: tags.count, to: 0, by: -1) {
            // "+3" is plain text, without a tag's border.
            let more = n < tags.count ? Double("+\(tags.count - n)".count) * 7 + 5 : 0
            if tags.prefix(n).map(Self.width).reduce(more, +) <= room { return n }
        }
        return 0
    }
}
