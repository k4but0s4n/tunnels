import Foundation

// Changes to a SASE tenant through Check Point's API: what is sent, the
// lists of rules that are sent whole, and the record of what was changed
// from here. What a person fills in is in SASEForms.

/// A value as Check Point's API writes it. What Tunnels doesn't know of a
/// document stays in it, so that it goes back as it came.
public indirect enum JSON: Codable, Hashable, Sendable, ExpressibleByStringLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral, ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    case null, bool(Bool), number(Double), string(String), array([JSON]), object([String: JSON])

    public init(stringLiteral v: String) { self = .string(v) }
    public init(booleanLiteral v: Bool) { self = .bool(v) }
    public init(integerLiteral v: Int) { self = .number(Double(v)) }
    public init(arrayLiteral v: JSON...) { self = .array(v) }
    public init(dictionaryLiteral v: (String, JSON)...) { self = .object(Dictionary(v, uniquingKeysWith: { _, b in b })) }
    public init(_ l: [String]) { self = .array(l.map { .string($0) }) }

    public init?(_ data: Data) {
        guard let v = try? JSONDecoder().decode(JSON.self, from: data) else { return nil }
        self = v
    }

    public init(from d: Decoder) throws {
        let c = try d.singleValueContainer()
        if c.decodeNil() { self = .null } else if let b = try? c.decode(Bool.self) { self = .bool(b) } else if let n = try? c.decode(Double.self) { self = .number(n) } else if let s = try? c.decode(String.self) { self = .string(s) } else if let a = try? c.decode([JSON].self) { self = .array(a) } else { self = .object(try c.decode([String: JSON].self)) }
    }

    public func encode(to e: Encoder) throws {
        var c = e.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n): if n == n.rounded(), abs(n) < 9e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public var data: Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(self)) ?? Data("null".utf8)
    }

    public subscript(_ k: String) -> JSON {
        get { if case .object(let o) = self { return o[k] ?? .null }; return .null }
        set {
            var o: [String: JSON] = [:]
            if case .object(let old) = self { o = old }
            o[k] = newValue == .null ? nil : newValue
            self = .object(o)
        }
    }
    public var list: [JSON] { if case .array(let a) = self { return a }; return [] }
    public var dict: [String: JSON] { if case .object(let o) = self { return o }; return [:] }
    /// One short line, as everything that is shown.
    public var text: String {
        switch self {
        case .string(let s): return SASEReading.line(s)
        case .number(let n): return n == n.rounded() && abs(n) < 9e15 ? String(Int64(n)) : String(n)
        default: return ""
        }
    }
    public var texts: [String] { list.map(\.text).filter { !$0.isEmpty } }
    public var isOn: Bool? { if case .bool(let b) = self { return b }; return nil }
    public var int: Int? { if case .number(let n) = self, n == n.rounded(), abs(n) < 9e15 { return Int(n) }; return nil }
    public var isNull: Bool { self == .null }
}

/// One call that changes something. Only these paths can be written to.
public struct SASECall: Codable, Equatable, Sendable {
    public var method: String, path: String
    public var body: JSON?
    public init(_ method: String, _ path: String, _ body: JSON? = nil) {
        self.method = method
        self.path = path
        self.body = body
    }

    static let id = "[A-Za-z0-9_-]{1,64}"
    /// What may be done to which path.
    static let writable: [(methods: String, path: String)] = [
        ("POST", "/networks/(standard|enhanced)"), ("PUT DELETE", "/networks/(standard|enhanced)/ID"),
        ("PUT DELETE", "/networks/standard/ID/regions"), ("POST DELETE", "/networks/standard/ID/instances"),
        ("POST", "/networks/enhanced/ID/regions"), ("DELETE", "/networks/enhanced/ID/regions/ID"),
        ("PUT", "/networks/enhanced/ID/regions/ID/scale-unit/(increase|reduce)"), ("PUT", "/networks/enhanced/ID/privateDNS"),
        ("POST", "/networks/standard/ID/tunnels/(wireguard|openvpn|ipsec/single|ipsec/redundant)"), ("PUT DELETE", "/networks/standard/ID/tunnels/(wireguard|openvpn|ipsec/single|ipsec/redundant)/ID"),
        ("POST", "/networks/enhanced/ID/tunnels/ipsec/(static|dynamic)"), ("PUT DELETE", "/networks/enhanced/ID/tunnels/ipsec/(static|dynamic)/ID"),
        ("POST", "/networks/enhanced/ID/route-table/static"), ("PUT DELETE", "/networks/enhanced/ID/route-table/ID"),
        ("PUT", "/networks/ID/split-tunneling/async"), ("PUT", "/networks/ID/firewall-policy"),
        ("POST", "/ia/(access|https-inspection)/policy"), ("POST DELETE", "/ia/file-access/policy"), ("POST", "/ia/status"), ("POST DELETE", "/ia/(inspection-settings|notification-pages)"),
        ("POST", "/applications"), ("POST", "/users"), ("DELETE", "/users/ID"), ("POST", "/groups"), ("DELETE", "/groups/ID"), ("POST DELETE", "/groups/ID/member/ID"),
        ("POST", "/objects/(addresses|services|custom-urls)"), ("PUT DELETE", "/objects/(addresses|services|custom-urls)/ID"),
        ("PUT", "/account/customize/support-options"), ("POST", "/gum/custom-roles"), ("PUT DELETE", "/gum/custom-roles/ID"),
    ]

    /// Nothing else is ever sent with a method that changes.
    public var isAllowed: Bool {
        guard ["POST", "PUT", "DELETE"].contains(method), !path.contains("config-token"), !path.contains("..") else { return false }
        return Self.writable.contains { $0.methods.split(separator: " ").contains(Substring(method)) && path.range(of: "^" + $0.path.replacingOccurrences(of: "ID", with: Self.id) + #"\z"#, options: .regularExpression) != nil }
    }
}

/// Why a change wasn't made.
public enum SASEFailure: Error, Equatable, Sendable {
    case problem(SASETenant.Problem)
    /// What Check Point said to it, and in which words.
    case refused(Int, String)
    /// It took it, and then could not do it.
    case later(String)
    case notAllowed
}

/// A change that Check Point makes after it answered.
public struct SASEWait: Codable, Equatable, Sendable {
    /// Where it says how far it is: "/networks/status/abc".
    public var path: String
    public var every: Int

    /// Only what stands after its version counts: the key never goes to
    /// another place than the tenant's own.
    public init?(_ answer: JSON?) {
        guard let url = answer?["statusUrl"].text, !url.isEmpty, let r = url.range(of: #"/(networks(/standard)?|applications)/status/[A-Za-z0-9_-]{1,80}$"#, options: .regularExpression) else { return nil }
        path = String(url[r])
        every = min(300, max(10, answer?["samplingTime"].int ?? 30))
    }

    /// How long to wait before it is asked again. Most changes are done in a
    /// few minutes, so it is asked often at first, and then as it says.
    public func pause(after age: TimeInterval) -> TimeInterval { age < 300 ? min(15, TimeInterval(every)) : TimeInterval(every) }
}

// MARK: Lists of rules

/// A list of rules that Check Point takes only whole.
public enum SASEDoc: Codable, Hashable, Sendable {
    case firewall(String), web, inspection, files

    public var path: String {
        switch self {
        case .firewall(let n): return "/networks/\(n)/firewall-policy"
        case .web: return "/ia/access/policy"
        case .inspection: return "/ia/https-inspection/policy"
        case .files: return "/ia/file-access/policy"
        }
    }
    public var rules: String {
        switch self {
        case .firewall: return "policyRules"
        case .web: return "webRules"
        case .inspection: return "bypassRules"
        case .files: return "fileAccessRules"
        }
    }
    var isFirewall: Bool { if case .firewall = self { return true }; return false }
    /// Who a rule can be for, and what it can be about.
    public var from: [String] {
        switch self {
        case .firewall, .web: return ["users", "groups", "addresses"]
        case .inspection: return ["users", "groups", "applications", "addresses"]
        case .files: return ["users", "groups"]
        }
    }
    public var to: [String] {
        switch self {
        case .firewall: return ["users", "groups", "addresses"]
        case .web: return ["categories", "customUrls", "applicationControlApplications", "updatableObjects"]
        case .inspection: return ["categories", "domains", "addresses", "updatableObjects", "applicationControlApplications"]
        case .files: return ["customUrls", "categories", "applicationControlApplications", "updatableObjects"]
        }
    }
    /// The document in an answer.
    public func document(_ answer: JSON) -> JSON {
        let d = answer["data"]
        return d[rules].isNull ? answer : d
    }

    /// Who or what a rule names, by its kind.
    public func ends(_ rule: JSON, _ side: String) -> [(kind: String, ids: [String])] {
        let kinds = side == "sources" ? from : to
        if case .object(let o) = rule[side] { return kinds.compactMap { k in o[k].map { (k, $0.texts) } } }
        return rule[side].list.map { ($0["type"].text, $0["value"].texts) }
    }

    func ends(_ all: [String: [String]], _ side: String) -> JSON {
        let kinds = (side == "sources" ? from : to).filter { !(all[$0] ?? []).isEmpty }
        // The firewall takes {users: […]}, without the empty ones, and the others [{type, value}].
        if isFirewall { return .object(Dictionary(kinds.map { ($0, JSON(all[$0] ?? [])) }, uniquingKeysWith: { a, _ in a })) }
        return .array(kinds.map { ["type": .string($0), "value": JSON(all[$0] ?? [])] })
    }

    /// The rules of an answer with the one that counts first on top, as in
    /// the portal. An answer gives that one the highest number, although it
    /// is sent with 1. The firewall's rules have no numbers.
    public func sorted(_ d: JSON) -> JSON {
        let l = d[rules].list, numbers = l.compactMap { $0["priority"].int }
        guard !isFirewall, numbers.count == l.count else { return d }
        var d = d
        d[rules] = .array(zip(numbers, l).sorted { $0.0 > $1.0 }.map(\.1))
        return d
    }

    /// How two lists with the same rules stand to each other.
    enum Order { case same, other, unknown }

    /// Whether the rules that were read stand as they were sent. New rules
    /// get an id only at Check Point, so they are told by what they say.
    func order(_ sent: JSON, _ read: JSON) -> Order {
        func words(_ r: JSON) -> String {
            let sides = ["sources", "destinations"].map { s in ends(r, s).filter { !$0.ids.isEmpty }.map { $0.kind + "=" + $0.ids.sorted().joined(separator: ",") }.sorted().joined(separator: ";") }
            return ([r["name"].text, r["action"].text, "\(SASEEdits.isOn(r))"] + sides).joined(separator: "|")
        }
        // Check Point may write a rule in other words, and then its name has to do.
        for by in [words, { $0["name"].text }] {
            let a = sent[rules].list.map(by), b = read[rules].list.map(by)
            guard a.sorted() == b.sorted() else { continue }
            return a == b ? .same : .other
        }
        return .unknown
    }

    /// What goes back: the rules in their order, and nothing of ours.
    /// The first one gets the number 1.
    public func body(_ doc: JSON) throws -> SASECall {
        var rules = doc[self.rules].list
        for i in rules.indices {
            rules[i][SASEEdits.mark] = .null
            if !isFirewall {
                rules[i]["priority"] = .number(Double(i + 1))
                // However they were read, they go back in the form that is taken.
                for side in ["sources", "destinations"] {
                    if case .object = rules[i][side] { rules[i][side] = ends(Dictionary(ends(rules[i], side).map { ($0.kind, $0.ids) }, uniquingKeysWith: { a, _ in a }), side) }
                }
                continue
            }
            // The firewall takes no empty list: what isn't named is left out.
            if rules[i]["services"].list.isEmpty { rules[i]["services"] = .null }
            for side in ["sources", "destinations"] { rules[i][side] = .object(rules[i][side].dict.filter { !$0.value.list.isEmpty }) }
        }
        switch self {
        case .firewall:
            return SASECall("PUT", path, ["enabled": doc["enabled"], "allowed": doc["allowed"], "id": doc["id"], "policyLoggingEnabled": .bool(doc["policyLoggingEnabled"].isOn ?? false), "policyRules": .array(rules)])
        case .files where rules.isEmpty:
            return SASECall("DELETE", path)
        default:
            guard !rules.isEmpty else { throw SASEForm.Wrong("", "Check Point wants at least one rule here. Turn the last one off instead.") }
            var b: JSON = [:]
            b[self.rules] = .array(rules)
            if self == .inspection { b["cleanupBypassRuleDefaultAction"] = doc["cleanupBypassRuleDefaultAction"] }
            return SASECall("POST", path, b)
        }
    }
}

/// What a person changed in a list of rules and has not saved yet. It is
/// kept as steps, so that they can be made again on a newer list.
public struct SASEEdits: Equatable, Sendable {
    public enum Op: Equatable, Sendable {
        case add(JSON), change(String, JSON), remove(String), move(String, Int), turn(String, Bool)
        /// On or off, or what happens to everything else.
        case set(String, JSON)
        /// As it was at another time.
        case whole(JSON)
    }
    public struct Line: Equatable, Identifiable, Sendable {
        public enum Kind: String, Sendable { case added = "Added", changed = "Changed", removed = "Removed", moved = "Moved" }
        public var kind: Kind, name: String, say: String
        public var id: String { kind.rawValue + name + say }
    }

    /// New rules have no id yet; this names them meanwhile.
    static let mark = "_tunnels"

    public let doc: SASEDoc
    public var base: JSON
    public var ops: [Op] = []
    public init(_ doc: SASEDoc, _ base: JSON) {
        self.doc = doc
        self.base = base
    }

    public static func key(_ rule: JSON) -> String {
        let new = rule[mark].text, id = rule["id"].text
        return !new.isEmpty ? new : !id.isEmpty ? id : "name " + rule["name"].text
    }

    static func isOn(_ rule: JSON) -> Bool { rule["enabled"].isOn ?? (rule["status"].text != "inactive") }

    /// The list with these steps made, on `other` when it is newer. `lost`
    /// names the rules that are no longer there.
    public func now(on other: JSON? = nil) -> (doc: JSON, lost: [String]) {
        var d = other ?? base, rules = d[doc.rules].list, lost: [String] = []
        func at(_ k: String) -> Int? { rules.firstIndex { Self.key($0) == k } }
        for op in ops {
            switch op {
            case .add(let r): rules.append(r)
            case .change(let k, let r):
                if let i = at(k) { rules[i] = r } else { lost.append(r["name"].text) }
            case .remove(let k): if let i = at(k) { rules.remove(at: i) }
            case .move(let k, let by):
                if let i = at(k) { rules.insert(rules.remove(at: i), at: min(max(0, i + by), rules.count - 1)) }
            case .turn(let k, let on):
                guard let i = at(k) else {
                    if let gone = base[doc.rules].list.first(where: { Self.key($0) == k })?["name"].text, !lost.contains(gone) { lost.append(gone) }
                    continue
                }
                if doc.isFirewall { rules[i]["enabled"] = .bool(on) } else { rules[i]["status"] = on ? "active" : "inactive" }
            case .set(let k, let v): d[k] = v
            case .whole(let w): (d, rules) = (w, w[doc.rules].list)
            }
        }
        d[doc.rules] = .array(rules)
        return (d, lost)
    }

    /// What differs between two lists, rule by rule.
    public static func differences(_ doc: SASEDoc, from a: JSON, to b: JSON) -> [Line] {
        var out: [Line] = []
        for (k, say) in [("enabled", ("Turned on", "Turned off")), ("allowed", ("Everything else is allowed", "Everything else is blocked"))] where doc.isFirewall && a[k] != b[k] {
            out.append(Line(kind: .changed, name: "The firewall", say: b[k].isOn == true ? say.0 : say.1))
        }
        if a["cleanupBypassRuleDefaultAction"] != b["cleanupBypassRuleDefaultAction"] { out.append(Line(kind: .changed, name: "Everything else", say: Wording.saseAction(b["cleanupBypassRuleDefaultAction"].text))) }
        func plain(_ r: JSON) -> JSON {
            var r = r
            for k in [mark, "priority", "updatedAt", "createdAt"] { r[k] = .null }
            return r
        }
        let old = a[doc.rules].list, new = b[doc.rules].list
        let before = Dictionary(old.map { (key($0), $0) }, uniquingKeysWith: { x, _ in x }), after = Set(new.map(key))
        for r in new {
            guard let o = before[key(r)] else { out.append(Line(kind: .added, name: r["name"].text, say: "")); continue }
            guard plain(o) != plain(r) else { continue }
            var o2 = o, r2 = r
            for k in ["enabled", "status"] { o2[k] = .null; r2[k] = .null }
            out.append(Line(kind: .changed, name: r["name"].text, say: plain(o2) == plain(r2) ? (isOn(r) ? "Was off, now on" : "Was on, now off") : ""))
        }
        for r in old where !after.contains(key(r)) { out.append(Line(kind: .removed, name: r["name"].text, say: "")) }
        let kept = old.map(key).filter { after.contains($0) }, same = new.map(key).filter { before[$0] != nil }
        if kept != same, let k = zip(kept, same).first(where: { $0 != $1 })?.1, let r = before[k] { out.append(Line(kind: .moved, name: r["name"].text, say: "The order changed")) }
        return out
    }
}

/// What it means to put a list of rules back to how it was.
public struct SASEPutBack: Equatable, Sendable {
    /// As it is at Check Point now.
    public var now: JSON
    /// What was changed since, by anybody. Nil when it isn't known.
    public var since: [SASEEdits.Line]?
    /// What putting it back does.
    public var does: [SASEEdits.Line]

    public init(_ doc: SASEDoc, old: JSON, made: JSON?, now: JSON) {
        self.now = now
        since = made.map { SASEEdits.differences(doc, from: $0, to: now) }
        does = SASEEdits.differences(doc, from: now, to: old)
    }

    /// The list that was read after a change, if it is the one that was sent.
    public static func made(_ doc: SASEDoc, sent: JSON, read: JSON?) -> JSON? {
        read.flatMap { doc.order(sent, $0) == .same ? $0 : nil }
    }
}

extension SASEMore {
    /// Whether a condition of a rule has anything in it. Check Point also
    /// gives rules without one a condition that says nothing.
    static func says(_ c: JSON) -> Bool {
        switch c {
        case .null: return false
        case .bool(let b): return b
        case .number: return true
        case .string(let s): return !["", "none", "any", "always"].contains(s.lowercased())
        case .array(let a): return a.contains(where: says)
        case .object(let o): return o.contains { !["type", "id"].contains($0.key) && says($0.value) }
        }
    }

    /// The rules of a list in words.
    public static func rules(_ doc: SASEDoc, _ data: JSON, _ known: [String: [String: String]]) -> [Rule] {
        let names = SASEAPI.Names(known: known)
        return data[doc.rules].list.enumerated().map { i, x in
            func ends(_ side: String) -> [End] { names.ends(doc.ends(x, side).map { ($0.kind, $0.ids) }) }
            var action = x["action"].text, also = ""
            switch doc {
            case .firewall:
                action = x["allowed"].isOn == true ? "allow" : "block"
                also = names.list([("services", x["services"].texts)])
            case .web, .inspection:
                let on = x["appliedOn"].text
                also = (["sites": "Sites", "agents": "Agents", "both": "Agents and sites"][on] ?? on) + (x["conditions"].list.contains(where: says) ? ", at set times" : "")
                if action.isEmpty { action = doc == .web ? "allow" : "bypass" }
            case .files:
                let what = x["activity"].texts.map { $0 == "download" ? "Downloads" : $0 == "upload" ? "Uploads" : $0 }
                let kinds = x["fileConstraints"].list.flatMap { $0["value"].texts }
                also = Wording.and(what) + (kinds.isEmpty ? "" : ": " + kinds.joined(separator: ", "))
            }
            return Rule(id: "\(i) " + SASEEdits.key(x), name: x["name"].text, on: SASEEdits.isOn(x), action: action, sources: ends("sources"), destinations: ends("destinations"), also: also, key: SASEEdits.key(x))
        }
    }

    /// In which rules something is named: "2 firewall rules, 1 internet rule".
    public func uses(_ id: String) -> String {
        var n: [String: Int] = [:]
        func has(_ j: JSON) -> Bool {
            switch j {
            case .string(let s): return s == id
            case .array(let a): return a.contains(where: has)
            case .object(let o): return o.contains { $0.key != "id" && has($0.value) }
            default: return false
            }
        }
        for (doc, d) in docs {
            let c = d[doc.rules].list.filter(has).count
            if c > 0 { n[doc.isFirewall ? "firewall" : doc == .web ? "internet" : doc == .inspection ? "inspection" : "file", default: 0] += c }
        }
        return n.isEmpty ? "" : n.sorted { $0.key < $1.key }.map { "\($0.value) \($0.key) rule\($0.value == 1 ? "" : "s")" }.joined(separator: ", ")
    }
}

// MARK: What was changed

/// The changes made from this computer, so that some can be put back. It
/// has names in it, as the person typed or chose them, and never a secret.
public struct SASEJournal: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case done, waiting, failed }
    public enum Undo: Codable, Equatable, Sendable {
        case calls([SASECall])
        case doc(SASEDoc, JSON)
    }
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        public var id = UUID()
        public var tenant: UUID
        public var at: Date
        public var title: String, say: String
        public var state: State
        public var why: String?
        public var wait: SASEWait?
        public var undo: Undo?
        /// The list of rules as it was after this change, to see what was changed since.
        public var made: JSON?
        public init(tenant: UUID, at: Date, title: String, say: String, state: State, why: String? = nil, wait: SASEWait? = nil, undo: Undo? = nil, made: JSON? = nil) {
            (self.tenant, self.at, self.title, self.say, self.state, self.why, self.wait, self.undo, self.made) = (tenant, at, title, say, state, why, wait, undo, made)
        }
    }
    public var entries: [Entry] = []
    public init() {}

    public static var url: URL { AppPaths.directory.appendingPathComponent("sase-changes.json") }
    public static func load(_ url: URL = SASEJournal.url) -> SASEJournal {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SASEJournal.self, from: $0) } ?? SASEJournal()
    }
    public func save(_ url: URL = SASEJournal.url) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        try AppPaths.writePrivate(try e.encode(self), to: url)
    }

    /// The newest first; old ones go.
    public mutating func add(_ e: Entry, now: Date = Date()) {
        entries.insert(e, at: 0)
        entries = Array(entries.filter { now.timeIntervalSince($0.at) < 30 * 86400 }.prefix(60))
    }
    public mutating func remove(tenant: UUID) { entries.removeAll { $0.tenant == tenant } }
}

extension Wording {
    /// Why a change wasn't made. Without an answer, nobody knows whether it was.
    public static func saseChange(_ f: SASEFailure) -> String {
        if f == .problem(.busy) { return "Check Point asks to wait. Nothing was changed: try again in a minute." }
        return f == .problem(.unreachable) ? "Check Point didn\u{2019}t answer, so the change may have been made or not. Look at the tenant before you send it again." : sase(f)
    }
    public static func sase(_ f: SASEFailure) -> String {
        switch f {
        case .problem(let p): return sase(p)
        case .notAllowed: return "Tunnels doesn\u{2019}t make this change."
        case .later(let words): return "Check Point could not do it" + (words.isEmpty ? "." : ": " + words)
        case .refused(let s, let words):
            switch s {
            case 401, 403: return "Your API key isn\u{2019}t allowed to do this. Give it that access in the SASE portal: Settings, API Support."
            case 402: return "Your Check Point plan has no licence left for this."
            case 404: return "Check Point no longer has it. Read the tenant again."
            case 409: return "Check Point refused it" + (words.isEmpty ? ": it is in use, or there is one with that name already." : ": " + words)
            default: return "Check Point didn\u{2019}t accept it" + (words.isEmpty ? " (\(s))." : ": " + words)
            }
        }
    }

    /// What Check Point wrote about a refusal, in one line.
    static func saseWords(_ answer: JSON?) -> String {
        guard let a = answer else { return "" }
        let errors = a["data"]["errors"].list.prefix(3).map { e in [e["ruleName"].text, e["message"].text].filter { !$0.isEmpty }.joined(separator: ": ") }.filter { !$0.isEmpty }
        if !errors.isEmpty { return String(errors.joined(separator: "; ").prefix(300)) }
        for k in ["message", "Message", "error", "reason"] {
            let s = a[k].text.isEmpty ? a[k].texts.joined(separator: "; ") : a[k].text
            if !s.isEmpty { return String(s.prefix(300)) }
        }
        return ""
    }
}
