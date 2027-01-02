import Foundation

// Rules for several SASE tenants at once. Check Point can't share a rule, so
// a template is kept here and written into each tenant that has it. It names
// groups, addresses and the like by their names, since each tenant has ids of
// its own. Nothing is sent before a person looked at what it does.

/// Some rules, and the tenants that have them.
public struct SASETemplate: Codable, Equatable, Identifiable, Sendable {
    /// The list of a tenant that a rule goes into.
    public enum List: String, Codable, CaseIterable, Sendable {
        /// The firewall of every network.
        case firewall = "Firewall"
        case web = "Internet Access"

        public var from: [String] { self == .firewall ? ["groups", "addresses"] : ["groups"] }
        public var to: [String] { self == .firewall ? ["groups", "addresses"] : ["categories", "customUrls"] }
        func has(_ d: SASEDoc) -> Bool { self == .firewall ? d.isFirewall : d == .web }
    }
    public struct Rule: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var list: List
        public var name: String
        /// allow, block or warning.
        public var action: String
        /// Names, by their kind. Nobody is anyone, and nothing is anything.
        public var sources: [String: [String]] = [:]
        public var destinations: [String: [String]] = [:]
        /// The firewall's.
        public var services: [String] = []
        /// What it was called when it was sent before.
        public var was: [String] = []
        public init(_ list: List, _ name: String, _ action: String) { (self.list, self.name, self.action) = (list, name, action) }

        var names: [(kind: String, name: String)] {
            (sources.sorted { $0.key < $1.key } + destinations.sorted { $0.key < $1.key }).flatMap { k, l in l.map { (k, $0) } } + services.map { ("services", $0) }
        }
        /// It is for anyone, or about anything, in words.
        public func words(_ side: [String: [String]]) -> String {
            let l = side.sorted { $0.key < $1.key }.flatMap(\.value)
            return l.isEmpty ? "Any" : l.joined(separator: ", ")
        }
    }

    public var id = UUID()
    public var name: String
    public var rules: [Rule] = []
    public var tenants: [UUID] = []
    /// What was taken out of it and still is in a tenant.
    public private(set) var gone: [Rule] = []
    /// The rules that were sent, by the tenant. Only these are ever changed or taken away there.
    public private(set) var sent: [String: Set<UUID>] = [:]
    /// What stands for a name in a tenant that has no such thing: its id there, by the tenant and by kind and name.
    public private(set) var others: [String: [String: String]] = [:]
    public init(_ name: String, tenants: [UUID] = []) { (self.name, self.tenants) = (name, tenants) }

    // MARK: Changing it

    /// A new rule, or one in place of the one with its id.
    public mutating func put(_ r: Rule) {
        guard let i = rules.firstIndex(where: { $0.id == r.id }) else { return rules.append(r) }
        var r = r
        let old = rules[i]
        r.was = old.was
        if old.name != r.name, isSent(old.id) { r.was.append(old.name) }
        r.was.removeAll { $0 == r.name }
        rules[i] = r
    }
    public mutating func drop(_ rule: UUID) {
        guard let i = rules.firstIndex(where: { $0.id == rule }) else { return }
        let r = rules.remove(at: i)
        if isSent(r.id) { gone.append(r) }
    }
    public mutating func stand(_ id: String?, for need: Need, in tenant: UUID) { others[tenant.uuidString, default: [:]][need.id] = id }
    /// What was said to stand for a name in this tenant, for the names that its rules still have.
    public func stands(_ tenant: UUID, _ m: SASEMore) -> [(need: Need, name: String)] {
        guard tenants.contains(tenant) else { return [] }
        var seen: Set<String> = []
        return rules.flatMap(\.names).map { Need(kind: $0.kind, name: $0.name) }.compactMap { n in
            guard seen.insert(n.id).inserted, let o = others[tenant.uuidString]?[n.id], let name = m.known[n.kind]?[o] else { return nil }
            return (n, name)
        }
    }
    public mutating func mark(_ all: Set<UUID>, in tenant: UUID) { sent[tenant.uuidString, default: []].formUnion(all) }
    public mutating func unmark(_ all: Set<UUID>, in tenant: UUID) { sent[tenant.uuidString]?.subtract(all) }
    public func marks(_ tenant: UUID) -> Set<UUID> { sent[tenant.uuidString] ?? [] }
    private func isSent(_ rule: UUID) -> Bool { sent.values.contains { $0.contains(rule) } }

    /// The tenant has nothing to do with it any more. Its rules stay there, as its own.
    public mutating func forget(_ tenant: UUID) {
        tenants.removeAll { $0 == tenant }
        (sent[tenant.uuidString], others[tenant.uuidString]) = (nil, nil)
        tidy()
    }
    private mutating func tidy() {
        sent = sent.filter { !$0.value.isEmpty }
        let left = Set(sent.values.flatMap { $0 })
        gone.removeAll { !left.contains($0.id) }
    }
    /// What had to go from a tenant, and isn't there any more.
    public mutating func settle(_ tenant: UUID, _ m: SASEMore) {
        for r in leaving(tenant) {
            let docs = m.docs.filter { r.list.has($0.key) }
            guard !docs.isEmpty, m.gaps[r.list == .firewall ? .firewall : .internet] == nil, !docs.contains(where: { Self.place(r, $0.value[$0.key.rules].list, sent: true) != nil }) else { continue }
            unmark([r.id], in: tenant)
        }
        tidy()
    }
    private func leaving(_ tenant: UUID) -> [Rule] {
        let mine = marks(tenant)
        return (tenants.contains(tenant) ? gone : gone + rules).filter { mine.contains($0.id) }
    }
    /// The tenants that have it, and those that still have something of it.
    public var everywhere: [UUID] { tenants + sent.keys.compactMap(UUID.init).filter { !tenants.contains($0) && !marks($0).isEmpty }.sorted { $0.uuidString < $1.uuidString } }

    // MARK: How a tenant stands to it

    /// A name that the tenant doesn't have, or has more than once.
    public struct Need: Equatable, Identifiable, Sendable {
        public var kind: String, name: String
        public var id: String { kind + "\n" + name }
    }
    /// What sending it does to one list of rules.
    public struct Step: Equatable, Identifiable, Sendable {
        public var doc: SASEDoc, edits: SASEEdits, lines: [SASEEdits.Line]
        /// The rules of the template that are written there.
        public var rules: Set<UUID> = []
        public var id: SASEDoc { doc }
    }
    public struct Look: Equatable, Sendable {
        public var steps: [Step] = []
        /// Until these are said, nothing can be sent.
        public var needs: [Need] = []
        /// The tenant has other rules of its own with these names.
        public var clashes: [Rule] = []
        /// Lists that can't be read or changed.
        public var closed: [List] = []
        /// Networks whose firewall is off, where a rule doesn't apply.
        public var off = 0
        /// Of what is different: what isn't there yet, what was changed there or here, and what has to go.
        public var missing = 0, changed = 0, extra = 0
        public var isDone: Bool { steps.isEmpty && needs.isEmpty && clashes.isEmpty && closed.isEmpty }
        public var canSend: Bool { !steps.isEmpty && needs.isEmpty && clashes.isEmpty }
    }

    /// Where a rule is in a list: by its name, and by an earlier one if it was sent.
    private static func place(_ r: Rule, _ l: [JSON], sent: Bool) -> Int? {
        for n in [r.name] + (sent ? r.was.reversed() : []) { if let i = l.firstIndex(where: { $0["name"].text == n }) { return i } }
        return nil
    }

    private func id(_ n: Need, _ tenant: UUID, _ m: SASEMore) -> String? {
        if let o = others[tenant.uuidString]?[n.id], m.known[n.kind]?[o] != nil { return o }
        let l = (m.known[n.kind] ?? [:]).filter { $0.value == n.name }
        return l.count == 1 ? l.first?.key : nil
    }

    public func look(_ tenant: UUID, _ m: SASEMore) -> Look {
        var out = Look()
        let wanted = tenants.contains(tenant) ? rules : [], mine = marks(tenant), leaving = leaving(tenant)
        for n in wanted.flatMap(\.names).map({ Need(kind: $0.kind, name: $0.name) }) where id(n, tenant, m) == nil && !out.needs.contains(n) { out.needs.append(n) }

        var missing: Set<UUID> = [], changed: Set<UUID> = [], extra: Set<UUID> = []
        for list in List.allCases {
            let here = wanted.filter { $0.list == list }, away = leaving.filter { $0.list == list }
            guard !here.isEmpty || !away.isEmpty else { continue }
            let docs = m.docs.filter { list.has($0.key) }.sorted { $0.key.path < $1.key.path }
            guard !docs.isEmpty, m.gaps[list == .firewall ? .firewall : .internet] == nil, !docs.contains(where: { m.locked.contains($0.key) }) else { out.closed.append(list); continue }
            for (doc, base) in docs {
                if list == .firewall, !here.isEmpty, base["enabled"].isOn != true { out.off += 1 }
                var e = SASEEdits(doc, base), written: Set<UUID> = []
                for r in away {
                    let l = e.now().doc[doc.rules].list
                    guard let i = Self.place(r, l, sent: true) else { continue }
                    e.ops.append(.remove(SASEEdits.key(l[i])))
                    extra.insert(r.id)
                }
                var above: String?
                for r in here where r.names.allSatisfy({ id(Need(kind: $0.kind, name: $0.name), tenant, m) != nil }) {
                    let l = e.now().doc[doc.rules].list
                    guard let i = Self.place(r, l, sent: mine.contains(r.id)) else {
                        var new = made(r, .null, doc, tenant, m)
                        new[SASEEdits.mark] = .string("template " + r.id.uuidString)
                        e.ops.append(.insert(new, after: above))
                        above = SASEEdits.key(new)
                        missing.insert(r.id)
                        written.insert(r.id)
                        continue
                    }
                    above = SASEEdits.key(l[i])
                    if same(l[i], r, doc, tenant, m) { continue }
                    guard mine.contains(r.id) else { if !out.clashes.contains(r) { out.clashes.append(r) }; continue }
                    e.ops.append(.change(SASEEdits.key(l[i]), made(r, l[i], doc, tenant, m)))
                    changed.insert(r.id)
                    written.insert(r.id)
                }
                if !e.ops.isEmpty { out.steps.append(Step(doc: doc, edits: e, lines: SASEEdits.differences(doc, from: base, to: e.now().doc), rules: written)) }
            }
        }
        (out.missing, out.changed, out.extra) = (missing.count, changed.subtracting(missing).count, extra.count)
        return out
    }

    private func ids(_ side: [String: [String]], _ tenant: UUID, _ m: SASEMore) -> [String: [String]] {
        Dictionary(side.map { k, l in (k, l.compactMap { id(Need(kind: k, name: $0), tenant, m) }) }, uniquingKeysWith: { a, _ in a }).filter { !$0.value.isEmpty }
    }

    /// The rule as Check Point takes it. What the template doesn't say stays as it was there.
    private func made(_ r: Rule, _ old: JSON, _ doc: SASEDoc, _ tenant: UUID, _ m: SASEMore) -> JSON {
        var x = old
        x["name"] = .string(r.name)
        x["sources"] = doc.ends(ids(r.sources, tenant, m), "sources")
        x["destinations"] = doc.ends(ids(r.destinations, tenant, m), "destinations")
        if doc.isFirewall {
            let s = r.services.compactMap { id(Need(kind: "services", name: $0), tenant, m) }
            x["services"] = s.isEmpty ? .null : JSON(s)
            (x["allowed"], x["enabled"]) = (.bool(r.action == "allow"), true)
            if x["logEnabled"].isNull { x["logEnabled"] = true }
        } else {
            (x["action"], x["status"], x["appliedOn"], x["conditions"]) = (.string(r.action), "active", "both", [])
        }
        return x
    }

    private func same(_ have: JSON, _ r: Rule, _ doc: SASEDoc, _ tenant: UUID, _ m: SASEMore) -> Bool {
        func said(_ side: String) -> [String: Set<String>] { Dictionary(doc.ends(have, side).map { ($0.kind, Set($0.ids)) }, uniquingKeysWith: { $0.union($1) }).filter { !$0.value.isEmpty } }
        guard have["name"].text == r.name, SASEEdits.isOn(have), said("sources") == ids(r.sources, tenant, m).mapValues(Set.init), said("destinations") == ids(r.destinations, tenant, m).mapValues(Set.init) else { return false }
        if doc.isFirewall { return have["allowed"].isOn == (r.action == "allow") && Set(have["services"].texts) == Set(r.services.compactMap { id(Need(kind: "services", name: $0), tenant, m) }) }
        return have["action"].text == r.action && ["", "both"].contains(have["appliedOn"].text) && !have["conditions"].list.contains(where: SASEMore.says)
    }

    /// Whether this rule of a tenant is one that came from here.
    public func owns(_ name: String, _ doc: SASEDoc, _ tenant: UUID) -> Bool {
        let mine = marks(tenant)
        return (rules + gone).contains { mine.contains($0.id) && $0.list.has(doc) && ($0.name == name || $0.was.contains(name)) }
    }

    // MARK: A rule's form

    private static let heads = ["groups": "Groups", "addresses": "Addresses", "categories": "Web categories", "customUrls": "Web address lists"]

    /// `known` are the names in each of its tenants, by kind.
    public static func form(_ list: List, _ old: Rule?, _ known: [[String: [String]]]) -> SASEForm {
        func options(_ kind: String) -> [SASEForm.Option] {
            var n: [String: Int] = [:]
            for t in known { for x in Set(t[kind] ?? []) where !x.isEmpty { n[x, default: 0] += 1 } }
            return n.map { SASEForm.Option($0.key, known.count > 1 && $0.value < known.count ? "\($0.key) (in \($0.value) of \(known.count))" : $0.key) }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        func side(_ side: String, _ kinds: [String], _ have: [String: [String]], _ head: String) -> [SASEForm.Field] {
            kinds.enumerated().map { i, k in
                let f = SASEForm.Field.picks(side + "." + k, heads[k] ?? k, options(k), have[k] ?? [])
                return i == 0 ? f.under(head) : f
            }
        }
        var l: [SASEForm.Field] = [.text("name", "Name", old?.name ?? ""),
                                   .choice("action", "Action", list == .web ? [("block", "Block"), ("warning", "Warn first"), ("allow", "Allow")] : [("block", "Block"), ("allow", "Allow")], old?.action)]
        l += side("sources", list.from, old?.sources ?? [:], "From, and nothing chosen means anyone")
        l += side("destinations", list.to, old?.destinations ?? [:], list == .web ? "To" : "To, and nothing chosen means anything")
        if list == .firewall { l.append(SASEForm.Field.picks("services", "Services", options("services"), old?.services ?? []).under("With, and nothing chosen means any service")) }
        return SASEForm(title: old == nil ? "New \(list.rawValue) rule" : "Change the rule", button: old == nil ? "Add to the template" : "Save", fields: l,
                        note: (list == .firewall ? "It goes into the firewall of every network, above the rules that are there. " : "It goes above the rules that are there. ") + "The upper rule wins, so an Allow here can let through what a tenant blocks. Nothing is sent until you look at it and press Send.")
    }

    /// The rule that was filled in.
    public func rule(_ form: SASEForm, _ list: List, _ old: Rule?) throws -> Rule {
        var r = old ?? Rule(list, "", "")
        r.name = try form.named("name", list == .firewall ? 5...50 : 1...100)
        try form.need(!rules.contains { $0.id != r.id && $0.list == list && $0.name == r.name }, "name", "This template has a rule with that name already.")
        r.action = form["action"]
        func side(_ s: String, _ kinds: [String]) -> [String: [String]] { Dictionary(kinds.map { ($0, form.list(s + "." + $0)) }, uniquingKeysWith: { a, _ in a }).filter { !$0.value.isEmpty } }
        (r.sources, r.destinations) = (side("sources", list.from), side("destinations", list.to))
        r.services = list == .firewall ? form.list("services") : []
        try form.need(list != .web || !r.destinations.isEmpty, "destinations.categories", "Choose what this rule is about.")
        return r
    }
}

/// Every template. It has names of groups and networks in it, and no key.
public struct SASETemplates: Codable, Equatable, Sendable {
    public var all: [SASETemplate] = []
    public init() {}
    public static var url: URL { AppPaths.directory.appendingPathComponent("sase-templates.json") }

    /// Nil when there is a file that can't be read: it is not written over.
    public static func load(_ url: URL = SASETemplates.url) -> SASETemplates? {
        guard FileManager.default.fileExists(atPath: url.path) else { return SASETemplates() }
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SASETemplates.self, from: $0) }
    }
    public func save(_ url: URL = SASETemplates.url) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        try AppPaths.writePrivate(try e.encode(self), to: url)
    }
    public subscript(_ id: UUID) -> SASETemplate? {
        get { all.first { $0.id == id } }
        set { if let i = all.firstIndex(where: { $0.id == id }) { if let newValue { all[i] = newValue } else { all.remove(at: i) } } else if let newValue { all.append(newValue) } }
    }
    public mutating func forget(_ tenant: UUID) { for i in all.indices { all[i].forget(tenant) } }
    public mutating func settle(_ tenant: UUID, _ m: SASEMore) { for i in all.indices { all[i].settle(tenant, m) } }
}

extension Wording {
    /// How a tenant stands to a template, and whether something is left to do.
    public static func saseTemplate(_ l: SASETemplate.Look) -> (text: String, done: Bool) {
        if !l.needs.isEmpty { return (l.needs.count == 1 ? "1 name to match" : "\(l.needs.count) names to match", false) }
        if !l.clashes.isEmpty { return ("Has a rule with that name", false) }
        let parts = [l.missing > 0 ? "\(l.missing) missing" : "", l.changed > 0 ? "\(l.changed) different" : "", l.extra > 0 ? "\(l.extra) to take away" : ""].filter { !$0.isEmpty }
        if !parts.isEmpty { return (parts.joined(separator: ", "), false) }
        if !l.closed.isEmpty { return (and(l.closed.map(\.rawValue)) + " can\u{2019}t be changed", false) }
        return ("Up to date", true)
    }
    /// One of a kind, as in a sentence.
    public static func saseKind(_ kind: String) -> String {
        ["groups": "group", "addresses": "address", "services": "service", "categories": "web category", "customUrls": "web address list"][kind] ?? "name"
    }
}
