import Foundation

/// What is looked for on a page of SASE: a typed part, and filters. It is the
/// same for every tenant that shows, so it goes by names and not by ids.
public struct SASEFind: Equatable, Sendable {
    public var typed = ""
    /// Members of this group, or `nobody` for those who are only in a default group.
    public var group: String?
    /// Who may use this network, and the applications on it.
    public var network: String?
    public var role: String?
    /// Rules that do this.
    public var action: String?
    /// Objects that rules name, or that none does.
    public var used: Bool?
    /// Applications and rules that are on, or off.
    public var on: Bool?
    public init() {}

    public static let nobody = "\u{0}"

    public var isFiltered: Bool {
        var f = self
        f.typed = ""
        return f != SASEFind()
    }
    public var isOn: Bool { isFiltered || !text.isEmpty }
    private var text: String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Each word that was typed is somewhere in it.
    private func has(_ all: [String]) -> Bool {
        text.split(separator: " ").allSatisfy { w in all.contains { $0.localizedCaseInsensitiveContains(w) } }
    }

    /// `networks` are the names of a tenant's networks, by their ids.
    public func members(_ m: SASEMore, _ networks: [String: String]) -> [SASEMore.Member] {
        let usual = Set(m.groups.filter(\.isDefault).map(\.name))
        let may = network.map { n in Set(m.groups.filter { $0.networks.contains { networks[$0] == n } }.map(\.name)) }
        return m.members.filter { p in
            if let g = group, g == Self.nobody ? !p.groups.allSatisfy(usual.contains) : !p.groups.contains(g) { return false }
            if let may, !p.groups.contains(where: may.contains) { return false }
            if let role, p.role != role { return false }
            return has([p.name, p.email, p.role] + p.groups)
        }
    }

    /// The groups themselves, by their own names. Those that everyone is in come last.
    public func groups(_ m: SASEMore, _ networks: [String: String]) -> [SASEMore.Group] {
        m.groups.filter { g in
            (group == nil || group == g.name) && (network == nil || g.networks.contains { networks[$0] == network }) && has([g.name])
        }.sorted { a, b in
            a.isDefault == b.isDefault ? a.name.localizedStandardCompare(b.name) == .orderedAscending : b.isDefault
        }
    }

    public func rules(_ l: [SASEMore.Rule]) -> [SASEMore.Rule] {
        l.filter { r in
            (action == nil || r.action == action) && (on == nil || r.on == on) && has([r.name, r.also] + (r.sources + r.destinations).map(\.name))
        }
    }

    /// `uses` says in which rules each is, by its id.
    public func things(_ l: [SASEMore.Thing], _ uses: [String: String]) -> [SASEMore.Thing] {
        l.filter { t in (used == nil || (uses[t.id] != nil) == used) && has([t.name, t.say, t.value]) }
    }

    public func applications(_ l: [SASEReading.Application]) -> [SASEReading.Application] {
        l.filter { a in (network == nil || a.network == network) && (on == nil || a.on == on) && has([a.name, a.address, a.kind, a.network, a.policy ?? ""] + (a.groups ?? [])) }
    }
}

extension SASEMore {
    /// In which rules each thing is named, by its id: "2 firewall rules, 1 internet rule".
    public var uses: [String: String] {
        var n: [String: [String: Int]] = [:]
        func ids(_ j: JSON, _ out: inout Set<String>) {
            switch j {
            case .string(let s): out.insert(s)
            case .array(let a): for x in a { ids(x, &out) }
            case .object(let o): for (k, v) in o where k != "id" { ids(v, &out) }
            default: break
            }
        }
        for (doc, d) in docs {
            let kind = doc.isFirewall ? "firewall" : doc == .web ? "internet" : doc == .inspection ? "inspection" : "file"
            for r in d[doc.rules].list {
                var all: Set<String> = []
                ids(r, &all)
                for i in all { n[i, default: [:]][kind, default: 0] += 1 }
            }
        }
        return n.mapValues { k in k.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key) rule\($0.value == 1 ? "" : "s")" }.joined(separator: ", ") }
    }
}

/// Which sections of the page are folded. It is kept as the person left it.
public struct SASEFolds: Codable, Equatable, Sendable {
    /// Said of one section: true is folded.
    private var one: [String: Bool] = [:]
    /// Said of all sections of a page.
    private var all: [String: Bool] = [:]
    public init() {}

    public func isShut(_ key: String, page: String, otherwise: Bool) -> Bool { one[page + "\n" + key] ?? all[page] ?? otherwise }
    public mutating func set(_ key: String, page: String, shut: Bool) { one[page + "\n" + key] = shut }
    public mutating func setAll(page: String, shut: Bool) {
        one = one.filter { !$0.key.hasPrefix(page + "\n") }
        all[page] = shut
    }
    /// A tenant that is gone: the names of its networks are in the names of its sections.
    public mutating func forget(_ tenant: UUID) { one = one.filter { !$0.key.contains(tenant.uuidString) } }
}
