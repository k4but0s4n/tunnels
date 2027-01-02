import Foundation

/// What Check Point's API says beyond its MCP: whether tunnels are up, the
/// policies, the members and the groups. It is kept in memory only, as it has
/// people's names and addresses in it.
public struct SASEMore: Equatable, Sendable {
    /// A part that an API key may be allowed to read or not.
    public enum Area: String, CaseIterable, Sendable { case networks = "Networks", firewall = "Firewall", members = "Members", groups = "Groups", roles = "Roles", internet = "Internet Access", objects = "Objects", settings = "General Settings" }
    public enum Gap: Equatable, Sendable {
        /// The key isn't allowed to.
        case permission
        /// The tenant doesn't have it, or not in this form.
        case absent
        case failed
    }
    public struct Member: Equatable, Identifiable, Sendable {
        public var id: String, name: String, email: String, role: String
        /// The names of its groups.
        public var groups: [String] = []
    }
    public struct Group: Equatable, Identifiable, Sendable {
        public var id: String, name: String, isDefault: Bool
        public var users: [String], networks: [String], applications: [String]
    }
    public struct Role: Equatable, Identifiable, Sendable {
        public var id: String, name: String, say: String
        /// What it may do: "read" or "manage", by the category.
        public var access: [String: String] = [:]
    }
    public struct Rule: Equatable, Identifiable, Sendable {
        public var id: String, name: String, on: Bool
        /// allow, block, warning, bypass, inspect or inspectNoDecrypt.
        public var action: String
        public var from: String, to: String
        /// Services, or when it applies.
        public var also: String
        /// What names it in its list.
        public var key = ""
    }
    public struct Firewall: Equatable, Sendable { public var on: Bool, allows: Bool, rules: [Rule] }
    public struct Check: Equatable, Sendable {
        public var isTunnel: Bool, id: String, name: String
        public var status: SASEReading.Gateway.Status
    }
    public struct Network: Equatable, Sendable {
        /// Nil when it doesn't say.
        public var enhanced: Bool?
        public var tags: [String] = []
        public var firewall: Firewall?
        public var checks: [Check] = []
        /// The tunnels of an enhanced network, by their region.
        public var tunnels: [String: [SASEReading.Tunnel]] = [:]
        public init() {}
    }
    /// An address, a service or a list of web addresses that rules name.
    public struct Thing: Equatable, Identifiable, Sendable {
        public var id: String, name: String, say: String, value: String
        public var raw: JSON
        /// Check Point's own, or managed elsewhere.
        public var locked = false
    }

    /// By the network's id.
    public var networks: [String: Network] = [:]
    public var members: [Member] = []
    public var groups: [Group] = []
    public var roles: [Role] = []
    public var web: [Rule] = []
    public var inspection: [Rule] = []
    public var files: [Rule] = []
    public var addresses: [Thing] = []
    public var services: [Thing] = []
    public var urls: [Thing] = []
    /// The lists of rules as Check Point wrote them, to send them back whole.
    public var docs: [SASEDoc: JSON] = [:]
    /// Those that are managed elsewhere and only read here.
    public var locked: Set<SASEDoc> = []
    /// What the ids in rules stand for, by their kind.
    public var known: [String: [String: String]] = [:]
    /// Whether internet protection is on.
    public var protection: Bool?
    public var support: JSON?
    public var settings: JSON?
    public var pages: JSON?
    public var gaps: [Area: Gap] = [:]
    /// It could not be asked at all. What it said before stays.
    public var problem: SASETenant.Problem?
    public init() {}

    /// Who may use a network.
    public func access(_ network: String) -> [String] { groups.filter { $0.networks.contains(network) }.map(\.name) }
}

/// Asks that API. `run` is the only way to change something with it, and it
/// takes only the calls that `SASECall` allows.
public final class SASEAPI: @unchecked Sendable {
    public typealias Send = (_ method: String, _ url: URL, _ headers: [String: String], _ body: Data?) throws -> (status: Int, body: Data)
    private struct Stop: Error { let problem: SASETenant.Problem }
    private struct Refused: Error {
        let status: Int
        var body = Data()
    }
    private let lock = NSLock()

    /// Where it answers: its own gateway, and the older address that the MCP uses.
    struct Door: Equatable { var signIn: String, root: String }

    private let doors: [Door]
    private let send: Send
    // One reading of a tenant at a time.
    private var door: Door?
    private var token = "", until = Date.distantPast
    /// When a reading has to be over. Only for what runs inside it, and not for a change that is made meanwhile.
    @TaskLocal private static var end: Date?
    /// How long a reading may take, however many answers it needs.
    var longest: TimeInterval = 240

    public init(_ t: SASETenant, send: @escaping Send) {
        doors = Self.doors(t)
        self.send = send
    }

    static func doors(_ t: SASETenant) -> [Door] {
        let old = Door(signIn: t.apiAddress + "/v1/auth/authorize", root: t.apiAddress + "/rest/v3")
        var region = t.region == .other ? nil : t.region.rawValue
        if t.region == .other, let h = SASETenant.web(t.apiAddress)?.host, h.hasPrefix("api."), h.hasSuffix(".sase.checkpoint.com") { region = h.split(separator: ".").dropFirst().first.map(String.init) }
        guard let region else { return [old] }
        let new = "https://public-apigw.\(region).sase.checkpoint.com/v3"
        return [Door(signIn: new + "/auth/authorize", root: new), old]
    }

    // MARK: Asking

    private func signIn(_ key: String) throws {
        var why = SASETenant.Problem.unreachable
        for d in door.map({ [$0] }) ?? doors {
            guard let u = URL(string: d.signIn), let body = try? JSONSerialization.data(withJSONObject: ["grantType": "api_key", "apiKey": key]) else { continue }
            guard let r = try? send("POST", u, ["Content-Type": "application/json", "Accept": "application/json"], body) else { continue }
            guard (200..<300).contains(r.status) else {
                why = r.status == 401 || r.status == 403 ? .keyRefused : r.status == 429 ? .busy : .status(r.status)
                continue
            }
            guard let m = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any], let t = ((m["data"] as? [String: Any]) ?? m)["accessToken"] as? String, !t.isEmpty, !t.contains(where: \.isNewline) else { why = .strange; continue }
            // In seconds since 1970. One that isn't said is good for a short while.
            let ends = (((m["data"] as? [String: Any]) ?? m)["accessTokenExpire"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue > 1e11 ? $0.doubleValue / 1000 : $0.doubleValue) }
            (token, until) = (t, max(ends ?? .distantPast, Date().addingTimeInterval(120)))
            door = d
            return
        }
        door = nil
        throw Stop(problem: why)
    }

    /// One question or one change, signed in. One at a time for a tenant.
    private func exchange(_ method: String, _ path: String, _ body: Data?, _ key: String) throws -> (status: Int, body: Data) {
        lock.lock()
        defer { lock.unlock() }
        if let e = Self.end, e.timeIntervalSinceNow < 0 { throw Stop(problem: .late) }
        for again in [false, true] {
            if again || until.timeIntervalSinceNow < 30 { try signIn(key) }
            guard let d = door, let u = URL(string: d.root + path) else { throw Stop(problem: .strange) }
            var h = ["Authorization": "Bearer " + token, "Accept": "application/json"]
            if body != nil { h["Content-Type"] = "application/json" }
            let r: (status: Int, body: Data)
            do { r = try send(method, u, h, body) } catch { throw Stop(problem: .unreachable) }
            if r.status == 401, !again { continue }
            if r.status == 429 { throw Stop(problem: .busy) }
            return r
        }
        throw Refused(status: 401)
    }

    private func answer(_ path: String, _ key: String) throws -> Data {
        let r = try exchange("GET", path, nil, key)
        // What its gateway says of a path that it doesn't have.
        if r.status == 403, r.body.count < 200, String(decoding: r.body, as: UTF8.self).contains("Missing Authentication Token") { throw Refused(status: 404) }
        guard (200..<300).contains(r.status) else { throw Refused(status: r.status, body: r.body) }
        guard r.body.count <= MCPClient.mostBytes else { throw Refused(status: 0) }
        return r.body
    }

    private func get(_ path: String, _ key: String) throws -> Any {
        let d = try answer(path, key)
        guard let o = try? JSONSerialization.jsonObject(with: d) else { throw Refused(status: 0) }
        return o
    }

    private func json(_ path: String, _ key: String) throws -> JSON {
        guard let j = JSON(try answer(path, key)) else { throw Refused(status: 0) }
        return j
    }

    private static func rows(_ o: Any) -> [[String: Any]] { o as? [[String: Any]] ?? (o as? [String: Any])?["data"] as? [[String: Any]] ?? [] }

    private func pages(_ path: String, _ key: String) throws -> [[String: Any]] {
        var out: [[String: Any]] = []
        for page in 1...20 {
            let o = try get("\(path)?page=\(page)&limit=500", key)
            out += Self.rows(o)
            guard let all = ((o as? [String: Any])?["totalPage"] as? NSNumber)?.intValue, page < all else { break }
        }
        return out
    }

    // MARK: Reading

    /// What it says now about the networks in `r`. Without `all`, only how
    /// they are; the rest is as `before`. Blocks.
    public func read(_ key: String, _ r: SASEReading, before: SASEMore?, all: Bool) -> SASEMore {
        Self.$end.withValue(Date().addingTimeInterval(longest)) { reading(key, r, before: before, all: all) }
    }

    private func reading(_ key: String, _ r: SASEReading, before: SASEMore?, all: Bool) -> SASEMore {
        var m = before ?? SASEMore()
        m.problem = nil
        let ids = Array(Set(r.regions.compactMap(\.networkID))).sorted().prefix(60)
        do {
            if all || before == nil {
                // One that stops halfway leaves what was there.
                var new = m
                try rest(key, r, ids, &new)
                m = new
            }
            m.gaps[.networks] = nil
            for id in ids where Self.isID(id) {
                let kinds = m.networks[id]?.enhanced.map { [$0] } ?? [false, true]
                for enhanced in kinds {
                    guard let o = try part(.networks, &m, { try get("/networks/\(enhanced ? "enhanced" : "standard")/\(id)/health", key) }) else { continue }
                    m.networks[id, default: .init()].checks = Self.checks(o)
                    if kinds.count > 1 { m.networks[id]?.enhanced = enhanced; m.gaps[.networks] = nil }
                    break
                }
            }
        } catch { m.problem = (error as? Stop)?.problem ?? .strange }
        return m
    }

    /// Nil, and why, when this part can't be read; the others go on.
    private func part<T>(_ a: SASEMore.Area, _ m: inout SASEMore, _ body: () throws -> T) throws -> T? {
        do { return try body() } catch let e as Refused {
            m.gaps[a] = e.status == 403 || e.status == 401 ? .permission : [400, 404, 405, 409, 501].contains(e.status) ? .absent : .failed
            return nil
        }
    }

    private func rest(_ key: String, _ r: SASEReading, _ ids: ArraySlice<String>, _ m: inout SASEMore) throws {
        m.gaps = [:]
        let line = SASEReading.line
        for (kind, enhanced) in [("standard", false), ("enhanced", true)] {
            for n in try part(.networks, &m, { Self.rows(try get("/networks/" + kind, key)) }) ?? [] {
                let id = line(n["id"])
                guard ids.contains(id) else { continue }
                m.networks[id, default: .init()].enhanced = enhanced
                m.networks[id]?.tags = (n["tags"] as? [Any] ?? []).map(line).filter { !$0.isEmpty }
            }
        }
        m.networks = m.networks.filter { ids.contains($0.key) }

        m.groups = (try part(.groups, &m) { try pages("/groups", key) } ?? []).compactMap { g in
            func list(_ k: String) -> [String] { (g[k] as? [Any] ?? []).map { line(($0 as? [String: Any])?["id"] ?? $0) }.filter { !$0.isEmpty } }
            let id = line(g["id"] ?? g["_id"]), name = line(g["name"])
            return name.isEmpty ? nil : .init(id: id.isEmpty ? name : id, name: name, isDefault: (g["isDefault"] as? NSNumber)?.boolValue ?? false, users: list("users"), networks: list("networks"), applications: list("applications"))
        }
        let inGroups = Dictionary(m.groups.flatMap { g in g.users.map { ($0, [g.name]) } }, uniquingKeysWith: +)
        m.members = (try part(.members, &m) { try pages("/users", key) } ?? []).compactMap { u in
            guard (u["terminated"] as? NSNumber)?.boolValue != true else { return nil }
            let email = line(u["email"]), full = [line(u["firstName"]), line(u["lastName"])].filter { !$0.isEmpty }.joined(separator: " ")
            let id = line(u["id"] ?? u["_id"]), name = full.isEmpty ? [line(u["username"]), email].first { !$0.isEmpty } ?? "" : full
            guard !name.isEmpty else { return nil }
            let roles = (u["roles"] as? [Any] ?? []).map(line).filter { !$0.isEmpty }
            return .init(id: id.isEmpty ? email : id, name: name, email: email, role: roles.isEmpty ? line(u["roleName"]) : roles.joined(separator: ", "), groups: inGroups[id] ?? [])
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        m.roles = (try part(.roles, &m) { try json("/gum/custom-roles", key) }.map { $0["roles"].isNull ? $0["data"].list : $0["roles"].list } ?? []).map { r in
            .init(id: r["id"].text, name: r["name"].text, say: r["description"].text,
                  access: Dictionary(r["categories"].list.map { ($0["categoryId"].text.isEmpty ? $0["id"].text : $0["categoryId"].text, $0["access"].text) }, uniquingKeysWith: { a, _ in a }))
        }

        // The rules name everything by its id.
        var known: [String: [String: String]] = [:]
        func names(_ l: [SASEMore.Thing]) -> [String: String] { Dictionary(l.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a }) }
        func things(_ path: String, _ value: (JSON) -> String) throws -> [SASEMore.Thing] {
            var out: [SASEMore.Thing] = []
            for page in 1...20 {
                guard let o = try part(.objects, &m, { try json("\(path)?page=\(page)&limit=500", key) }) else { break }
                out += (o.list.isEmpty ? o["data"].list : o.list).map { .init(id: $0["id"].text, name: $0["name"].text, say: $0["description"].text, value: value($0), raw: $0, locked: $0["controlledBy"].text == "quantum") }
                guard let all = o["totalPage"].int, page < all else { break }
            }
            return out.filter { !$0.id.isEmpty }
        }
        m.addresses = try things("/objects/addresses") { $0["value"].texts.joined(separator: ", ") }
        m.services = try things("/objects/services") { s in
            s["protocols"].list.map { p in
                let v = p["value"].list.compactMap(\.int).map(String.init)
                return ([p["protocol"].text.uppercased()] + [p["valueType"].text == "range" && v.count == 2 ? v[0] + "-" + v[1] : v.joined(separator: ", ")]).filter { !$0.isEmpty }.joined(separator: " ")
            }.joined(separator: "; ")
        }
        // An older tenant has no such lists, which says nothing about the other objects.
        let objects = m.gaps[.objects]
        m.urls = try things("/objects/custom-urls") { $0["urls"].texts.joined(separator: ", ") }
        m.gaps[.objects] = objects
        known["users"] = Dictionary(m.members.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        known["groups"] = Dictionary(m.groups.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        known["applications"] = Dictionary(r.applications.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        (known["addresses"], known["services"], known["customUrls"]) = (names(m.addresses), names(m.services), names(m.urls))

        m.docs = [:]
        for id in ids where Self.isID(id) {
            let doc = SASEDoc.firewall(id)
            guard let f = try part(.firewall, &m, { try json(doc.path, key) }).map(doc.document) else { m.networks[id]?.firewall = nil; continue }
            m.docs[doc] = f
            m.networks[id, default: .init()].firewall = .init(on: f["enabled"].isOn ?? false, allows: f["allowed"].isOn ?? true, rules: SASEMore.rules(doc, f, known))
            if m.networks[id]?.enhanced == true {
                var by: [String: [SASEReading.Tunnel]] = [:]
                for t in (try part(.networks, &m) { try json("/networks/enhanced/\(id)/tunnels?page=1&limit=500", key) })?["data"].list ?? [] {
                    func first(_ keys: String...) -> String { keys.map { t[$0].text }.first { !$0.isEmpty } ?? "" }
                    let ha = first("haTunnelID", "haTunnelId", "dynamicTunnelId")
                    by[first("regionID", "regionId"), default: []].append(.init(id: first("tunnelID", "tunnelId", "id"), name: first("tunnelName", "interfaceName", "name"), kind: "ipsec",
                                                                              leads: t["remoteGatewaySubnets"].texts + t["subnets"].texts, facts: Self.facts(t), status: nil, ha: ha.isEmpty ? nil : ha))
                }
                m.networks[id]?.tunnels = by
            }
        }
        // One network that can't say it doesn't speak for the others.
        if m.gaps[.firewall] == .absent, m.networks.contains(where: { $0.value.firewall != nil }) { m.gaps[.firewall] = nil }

        m.locked = []
        var used: Set<String> = []
        for doc in [SASEDoc.web, .inspection, .files] {
            guard let o = try part(.internet, &m, { try json(doc.path, key) }) else { continue }
            var d = doc.document(o)
            d[doc.rules] = .array(d[doc.rules].list.sorted { $0["priority"].int ?? 0 < $1["priority"].int ?? 0 })
            m.docs[doc] = d
            if d["controlledBy"].text == "quantum" { m.locked = [.web, .inspection, .files] }
            for rule in d[doc.rules].list { used.formUnion(doc.ends(rule, "destinations").map(\.kind)) }
        }
        known["categories"] = Dictionary((try part(.objects, &m) { try json("/objects/web-category", key) }.map { $0.list.isEmpty ? $0["data"].list : $0.list } ?? []).map { ($0["id"].text, $0["name"].text) }, uniquingKeysWith: { a, _ in a })
        for (kind, path, idName) in [("applicationControlApplications", "/objects/application-control/application", "id"), ("updatableObjects", "/objects/updatable-objects?limit=1000", "cpId")] where used.contains(kind) {
            known[kind] = Dictionary((try part(.objects, &m) { try json(path, key) }.map { $0.list.isEmpty ? $0["data"].list : $0.list } ?? []).map { ($0[idName].text, $0["name"].text) }, uniquingKeysWith: { a, _ in a })
        }
        m.known = known
        m.web = m.docs[.web].map { SASEMore.rules(.web, $0, known) } ?? []
        m.inspection = m.docs[.inspection].map { SASEMore.rules(.inspection, $0, known) } ?? []
        m.files = m.docs[.files].map { SASEMore.rules(.files, $0, known) } ?? []

        func data(_ a: SASEMore.Area, _ path: String) throws -> JSON? { try part(a, &m) { try json(path, key) }.map { $0["data"].dict.isEmpty ? $0 : $0["data"] } }
        let internet = m.gaps[.internet]
        m.protection = try data(.internet, "/ia/status").flatMap { $0["iaStatus"].text.isEmpty ? nil : $0["iaStatus"].text == "active" }
        m.settings = try data(.internet, "/ia/inspection-settings")
        m.pages = try data(.internet, "/ia/notification-pages")
        // These are asked beside the rules, and don't decide whether the rules show.
        m.gaps[.internet] = internet
        m.support = try data(.settings, "/account/customize/support-options")
        if m.gaps[.settings] != .permission { m.gaps[.settings] = nil }
    }

    // MARK: Changing

    private static let secrets: Set<String> = ["passphrase", "secretAccessKey", "accessKeyId", "accessToken", "refreshToken", "invitationToken", "vault", "requestConfigToken", "customerRootCA", "sessionId", "password", "privateKey"]
    /// Without what nobody here has to see.
    static func scrub(_ j: JSON) -> JSON {
        switch j {
        case .array(let a): return .array(a.map(scrub))
        case .object(let o): return .object(o.filter { !secrets.contains($0.key) }.mapValues(scrub))
        default: return j
        }
    }

    private func words<T>(_ body: () throws -> T) throws -> T {
        do { return try body() } catch let e as Stop { throw SASEFailure.problem(e.problem) } catch let e as Refused {
            throw SASEFailure.refused(e.status, Wording.saseWords(JSON(e.body)))
        }
    }

    /// Makes one change. What comes back has no secret in it; `wait` says
    /// that Check Point is still at it. Blocks.
    public func run(_ key: String, _ call: SASECall) throws -> (answer: JSON?, wait: SASEWait?) {
        guard call.isAllowed else { throw SASEFailure.notAllowed }
        return try words {
            let r = try exchange(call.method, call.path, call.body?.data, key)
            let j = JSON(r.body)
            if r.status == 403, r.body.count < 200, String(decoding: r.body, as: UTF8.self).contains("Missing Authentication Token") { throw Refused(status: 404) }
            guard (200..<300).contains(r.status) else { throw Refused(status: r.status, body: r.body) }
            return (j.map(Self.scrub), r.status == 202 ? SASEWait(j) : nil)
        }
    }

    /// How far a change is: nil while Check Point is at it, and it throws
    /// when Check Point gave up.
    public func check(_ key: String, _ wait: SASEWait) throws -> Bool? {
        let j = try words { try json(wait.path, key) }
        guard j["completed"].isOn == true else { return nil }
        let r = j["result"]
        if let s = r["statusCode"].int, !(200..<300).contains(s) { throw SASEFailure.later(String(r["reason"].texts.joined(separator: "; ").prefix(300))) }
        return true
    }

    /// A list of rules as it is now.
    public func fresh(_ key: String, _ doc: SASEDoc) throws -> JSON {
        if case .firewall(let n) = doc, !Self.isID(n) { throw SASEFailure.notAllowed }
        var d = doc.document(try words { try json(doc.path, key) })
        if !doc.isFirewall { d[doc.rules] = .array(d[doc.rules].list.sorted { $0["priority"].int ?? 0 < $1["priority"].int ?? 0 }) }
        return d
    }

    /// Sends a whole list of rules and looks at what became of it. The order
    /// decides which rule wins: one that comes back turned round is sent once
    /// more, the other way. `made` is the list as it is now, or what was
    /// sent while Check Point is at it. `inOrder` is nil when that couldn't be
    /// seen. Blocks.
    public func save(_ key: String, _ doc: SASEDoc, _ new: JSON) throws -> (wait: SASEWait?, made: JSON?, inOrder: Bool?) {
        var list = new, turned = doc == .files
        for again in [false, true] {
            guard let call = try? doc.body(list, turned: turned) else { throw SASEFailure.notAllowed }
            do {
                if let w = try run(key, call).wait { return (w, new, true) }
            } catch {
                // The first one was made.
                if again { return (nil, nil, false) }
                throw error
            }
            guard let now = try? fresh(key, doc) else { return (nil, nil, again ? false : nil) }
            let order = doc.order(new, now)
            if order == .same { return (nil, now, true) }
            guard order == .turned, !again, !doc.isFirewall else { return (nil, nil, order == .unknown ? nil : false) }
            // With the ids that new rules got.
            list = now
            list[doc.rules] = .array(now[doc.rules].list.reversed())
            turned.toggle()
        }
        return (nil, nil, false)
    }

    /// How a tunnel of an enhanced network is set up, under the names that the
    /// MCP has for the same. Its passphrase is in the answer, and not taken.
    static func facts(_ t: JSON) -> [SASEReading.Fact] {
        var d = (try? JSONSerialization.jsonObject(with: t.data)) as? [String: Any] ?? [:]
        for (to, from) in [("rightSubnets", "remoteGatewaySubnets"), ("leftSubnets", "p81GatewaySubnets"), ("right", "remotePublicIP"), ("rightID", "remoteID")] where d[to] == nil { d[to] = d[from] }
        return SASEReading.facts(d)
    }

    /// What a form is filled from. Blocks.
    public func facts(_ key: String, _ what: SASEWhat, _ reading: SASEReading, _ more: SASEMore) throws -> SASEFacts {
        var f = SASEFacts(reading, more)
        if case .rule(let doc, _) = what { f.doc = more.docs[doc] ?? .null }
        for n in what.needs(f) {
            // An id comes from an answer: one that isn't an id never goes into a path.
            guard !n.path.contains(".."), n.path.range(of: "^/[A-Za-z0-9_/-]+(\\?limit=1000)?\\z", options: .regularExpression) != nil else { throw SASEFailure.notAllowed }
            // A list that can't be had leaves its choice empty.
            let j: JSON
            do { j = try words { try json(n.path, key) } } catch let e as SASEFailure {
                if n.key == "doc" || e == .problem(.busy) { throw e }
                continue
            }
            if n.key == "doc" { f.doc = Self.scrub(j["data"].dict.isEmpty ? j : j["data"]); continue }
            f.lists[n.key] = (j.list.isEmpty ? j["data"].list : j.list).compactMap { o in
                let id = o[n.id].text, name = o["displayName"].text.isEmpty ? o["name"].text : o["displayName"].text
                return id.isEmpty || name.isEmpty ? nil : SASEForm.Option(id, name)
            }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        return f
    }

    public struct Route: Equatable, Identifiable, Sendable {
        public var id: String
        public var tunnels: [String], subnets: [String]
        /// Learned from the other end, and not typed.
        public var learned: Bool
    }
    public func routes(_ key: String, _ network: String) throws -> [Route] {
        guard Self.isID(network) else { throw SASEFailure.notAllowed }
        let j = try words { try json("/networks/enhanced/\(network)/route-table?page=1&limit=500", key) }
        return j["data"].list.map { Route(id: $0["id"].text, tunnels: $0["tunnelIds"].texts, subnets: $0["subnets"].texts, learned: $0["propagated"].isOn ?? false) }.filter { !$0.id.isEmpty }
    }

    /// Goes into a path.
    static func isID(_ s: String) -> Bool { !s.isEmpty && s.count <= 64 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") } }

    static func checks(_ o: Any) -> [SASEMore.Check] {
        rows(o).map { c in
            let meta = c["meta"] as? [String: Any] ?? [:], line = SASEReading.line
            let id = line(meta["tunnelId"])
            return .init(isTunnel: line(c["type"]) == "tunnel", id: id.isEmpty ? line(meta["instanceId"]) : id, name: line(meta["tunnelName"]), status: ["passing": .ok, "critical": .failed][line(c["status"])] ?? .unknown)
        }
    }

    /// Ids in words.
    struct Names {
        var known: [String: [String: String]] = [:]
        func list(_ all: [(kind: String, ids: [String])]) -> String {
            let one = ["users": "member", "groups": "group", "addresses": "address", "services": "service", "applications": "application", "categories": "category", "updatableObjects": "object", "applicationControlApplications": "app", "customUrls": "web address list"]
            let many = ["addresses": "addresses", "categories": "categories"]
            var out: [String] = []
            for (kind, ids) in all {
                var ids = ids.filter { !$0.isEmpty }
                // These stand for themselves.
                guard let w = one[kind] else { out += ids; continue }
                let names = ids.compactMap { known[kind]?[$0] }.filter { !$0.isEmpty }
                out += names
                // A web address may stand there itself, and not the id of a list.
                if kind == "customUrls" {
                    out += ids.filter { $0.contains(".") && known[kind]?[$0] == nil }
                    ids.removeAll { $0.contains(".") && known[kind]?[$0] == nil }
                }
                // What an id stands for may not be readable.
                let rest = ids.count - names.count
                if rest > 0 { out.append("\(rest) \(names.isEmpty ? "" : "more ")\(rest == 1 ? w : many[kind] ?? w + "s")") }
            }
            return out.isEmpty ? "Any" : out.joined(separator: ", ")
        }
    }
}

extension SASEReading {
    /// With what the API checked: it knows more gateways than the MCP, and
    /// the tunnels.
    public func with(_ m: SASEMore) -> SASEReading {
        var r = self
        for i in r.regions.indices {
            // The MCP doesn't list the tunnels of an enhanced network.
            if let more = r.regions[i].networkID.flatMap({ m.networks[$0]?.tunnels[r.regions[i].id] }) {
                let have = Set(r.regions[i].gateways.flatMap(\.tunnels).map(\.id))
                let new = more.filter { !have.contains($0.id) }
                if r.regions[i].gateways.isEmpty { r.regions[i].loose = new } else { r.regions[i].gateways[0].tunnels += new }
            }
            guard let all = r.regions[i].networkID.flatMap({ m.networks[$0]?.checks }), !all.isEmpty else { continue }
            for k in (r.regions[i].loose ?? []).indices {
                let t = r.regions[i].loose![k]
                r.regions[i].loose![k].status = all.first { $0.isTunnel && ($0.id == t.id || $0.name == t.name) }?.status
            }
            for j in r.regions[i].gateways.indices {
                let g = r.regions[i].gateways[j]
                if let c = all.first(where: { !$0.isTunnel && $0.id == g.id }), c.status != .unknown { r.regions[i].gateways[j].status = c.status }
                for k in g.tunnels.indices {
                    let t = g.tunnels[k]
                    r.regions[i].gateways[j].tunnels[k].status = all.first { $0.isTunnel && ($0.id == t.id || $0.id == g.id && $0.name == t.name) }?.status
                }
            }
        }
        return r
    }
}

extension Wording {
    /// Why a part isn't there, and what to do about it.
    public static func sase(_ g: SASEMore.Gap, _ a: SASEMore.Area) -> String {
        switch g {
        case .permission: return "Your API key isn\u{2019}t allowed to read this. In the SASE portal, give it read access to \(a == .firewall ? "Networks and Firewall" : a.rawValue)."
        case .absent: return "Check Point has nothing to read here for this tenant."
        case .failed: return "Check Point could not answer this now."
        }
    }

    /// After "It works": what the key may read beside it.
    public static func saseAlso(_ m: SASEMore) -> String {
        if let p = m.problem { return (m.members.isEmpty && m.networks.isEmpty ? "Policies, members and tunnel status can\u{2019}t be read: " : "Not everything could be read yet: ") + sase(p) }
        let no = SASEMore.Area.allCases.filter { m.gaps[$0] == .permission }.map(\.rawValue)
        let later = SASEMore.Area.allCases.filter { m.gaps[$0] == .failed }.map(\.rawValue)
        if no.isEmpty, !later.isEmpty { return "Check Point could not give \(and(later)) now. Tunnels asks again later." }
        return no.isEmpty ? "Policies, members, groups and tunnel status can be read too." : "The key has no read access to \(and(no)), so that part stays empty."
    }

    /// "On, 3 rules"
    public static func saseFirewall(_ f: SASEMore.Firewall?) -> String {
        guard let f else { return "Not read" }
        return (f.on ? "On" : "Off") + (f.rules.isEmpty ? "" : f.rules.count == 1 ? ", 1 rule" : ", \(f.rules.count) rules")
    }

    public static func saseAction(_ a: String) -> String {
        ["allow": "Allow", "block": "Block", "warning": "Warn", "bypass": "Don\u{2019}t inspect", "inspect": "Inspect", "inspectNoDecrypt": "Inspect, not decrypted"][a] ?? a
    }
}
