import Foundation

// What a person fills in to change a SASE tenant, and the calls that it
// becomes. The page only draws these; every rule about them is here.

public struct SASEForm: Equatable, Sendable {
    public struct Option: Equatable, Identifiable, Sendable {
        public var id: String, name: String
        public init(_ id: String, _ name: String) { self.id = id; self.name = name }
    }
    public enum Kind: Sendable { case text, secret, choice, toggle, tokens, picks }
    public struct Field: Equatable, Identifiable, Sendable {
        public var id: String, name: String, kind: Kind
        public var value = ""
        public var values: [String] = []
        public var options: [Option] = []
        public var hint = "", say = ""
        /// A title above it.
        public var head = ""
        /// It shows while each of these other fields has one of these values.
        public var when: [String: [String]] = [:]

        static func text(_ id: String, _ name: String, _ value: String = "", hint: String = "", say: String = "") -> Field { Field(id: id, name: name, kind: .text, value: value, hint: hint, say: say) }
        static func secret(_ id: String, _ name: String, say: String = "") -> Field { Field(id: id, name: name, kind: .secret, say: say) }
        static func choice(_ id: String, _ name: String, _ options: [(String, String)], _ value: String? = nil, say: String = "") -> Field {
            Field(id: id, name: name, kind: .choice, value: value ?? options.first?.0 ?? "", options: options.map { Option($0.0, $0.1) }, say: say)
        }
        static func toggle(_ id: String, _ name: String, _ on: Bool, say: String = "") -> Field { Field(id: id, name: name, kind: .toggle, value: on ? "true" : "false", say: say) }
        static func tokens(_ id: String, _ name: String, _ values: [String] = [], hint: String = "", say: String = "") -> Field { Field(id: id, name: name, kind: .tokens, values: values, hint: hint, say: say) }
        static func picks(_ id: String, _ name: String, _ options: [Option], _ values: [String] = [], say: String = "") -> Field { Field(id: id, name: name, kind: .picks, values: values, options: options, say: say) }
        func when(_ id: String, _ values: String...) -> Field {
            var f = self
            f.when[id] = values
            return f
        }
        func under(_ head: String) -> Field {
            var f = self
            f.head = head
            return f
        }
    }
    /// What is wrong with it, and where.
    public struct Wrong: Error, Equatable, Sendable {
        public var field: String, say: String
        public init(_ field: String, _ say: String) { self.field = field; self.say = say }
    }

    public var title: String, button: String
    public var fields: [Field]
    public var note = ""
    /// Before one is there.
    public static let empty = SASEForm(title: "", button: "", fields: [])

    public subscript(_ id: String) -> String {
        get { fields.first { $0.id == id }?.value.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        set { if let i = fields.firstIndex(where: { $0.id == id }) { fields[i].value = newValue } }
    }
    public func list(_ id: String) -> [String] { fields.first { $0.id == id }?.values ?? [] }
    public func on(_ id: String) -> Bool { self[id] == "true" }
    public func shows(_ f: Field) -> Bool { f.when.allSatisfy { $0.value.contains(self[$0.key]) } }
    public mutating func set(_ id: String, _ values: [String]) { if let i = fields.firstIndex(where: { $0.id == id }) { fields[i].values = values } }

    // MARK: Checks

    func need(_ ok: Bool, _ field: String, _ say: String) throws { if !ok { throw Wrong(field, say) } }

    /// Letters and digits only, as Check Point names tunnels.
    func plain(_ id: String, _ range: ClosedRange<Int>) throws -> String {
        let s = self[id]
        try need(range.contains(s.count) && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }, id, "Use \(range.lowerBound) to \(range.upperBound) letters and digits, with no spaces.")
        return s
    }
    func named(_ id: String, _ range: ClosedRange<Int>) throws -> String {
        let s = self[id]
        try need(range.contains(s.count) && !s.contains("<") && !s.contains(">"), id, "Give it a name of \(range.lowerBound) to \(range.upperBound) characters.")
        return s
    }
    static func isIP(_ s: String) -> Bool {
        let p = s.split(separator: ".", omittingEmptySubsequences: false)
        return p.count == 4 && p.allSatisfy { !$0.isEmpty && $0.count <= 3 && $0.allSatisfy { $0.isASCII && $0.isNumber } && (Int($0) ?? 256) <= 255 }
    }
    static func isNetwork(_ s: String) -> Bool {
        let p = s.split(separator: "/", omittingEmptySubsequences: false)
        return p.count == 2 && isIP(String(p[0])) && (Int(p[1]).map { (0...32).contains($0) } ?? false) && p[1].allSatisfy(\.isNumber)
    }
    func networks(_ id: String, atLeast: Int = 1) throws -> JSON {
        let l = list(id)
        try need(l.count >= atLeast && l.allSatisfy(Self.isNetwork) && Set(l).count == l.count, id, "Type each network once, such as 10.40.20.0/24.")
        return JSON(l)
    }
    func ip(_ id: String) throws -> String {
        try need(Self.isIP(self[id]), id, "Type an address, such as 198.51.100.7.")
        return self[id]
    }
    func number(_ id: String, _ range: ClosedRange<Int>) throws -> Int {
        guard let n = Int(self[id]), range.contains(n) else { throw Wrong(id, "Type a number from \(range.lowerBound) to \(range.upperBound).") }
        return n
    }
    /// 8 to 64 letters, digits, dots and underscores, not starting with 0.
    func key(_ id: String, optional: Bool = false) throws -> String? {
        let s = self[id]
        if s.isEmpty, optional { return nil }
        try need(s.range(of: "^[a-zA-Z1-9._][a-zA-Z0-9._]{7,63}$", options: .regularExpression) != nil, id, "Use 8 to 64 letters, digits, dots and underscores. It can\u{2019}t start with 0.")
        return s
    }

    /// A key that nobody has to think of.
    public static func newKey() -> String {
        let all = Array("abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        var g = SystemRandomNumberGenerator()
        return String((0..<32).map { _ in all[Int(g.next() % UInt64(all.count))] })
    }
}

/// What a form is filled from: the tenant as it was read, and what was
/// asked for this form alone.
public struct SASEFacts: Sendable {
    public struct Net: Equatable, Sendable {
        public var id: String, name: String, subnet: String, enhanced: Bool
        public var regions: [SASEReading.Region]
    }
    public var reading: SASEReading, more: SASEMore
    public var lists: [String: [SASEForm.Option]] = [:]
    public var doc: JSON = .null
    public init(_ reading: SASEReading, _ more: SASEMore) {
        self.reading = reading
        self.more = more
    }

    public var networks: [Net] {
        var out: [Net] = []
        for r in reading.regions {
            guard let id = r.networkID, !id.isEmpty else { continue }
            if let i = out.firstIndex(where: { $0.id == id }) { out[i].regions.append(r) } else {
                out.append(Net(id: id, name: r.network, subnet: r.subnet, enhanced: more.networks[id]?.enhanced ?? false, regions: [r]))
            }
        }
        return out
    }
    public func net(_ id: String) -> Net? { networks.first { $0.id == id } }
    func kind(_ id: String) -> String { more.networks[id]?.enhanced == true ? "enhanced" : "standard" }
    public func tunnel(_ id: String) -> (region: SASEReading.Region, tunnel: SASEReading.Tunnel)? {
        for r in reading.regions { if let t = r.tunnels.first(where: { $0.id == id }) { return (r, t) } }
        return nil
    }
    /// The names of one kind of thing, for choosing.
    public func options(_ kind: String) -> [SASEForm.Option] {
        if let l = lists[kind] { return l }
        return (more.known[kind] ?? [:]).filter { !$0.value.isEmpty }.map { SASEForm.Option($0.key, $0.value) }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

public enum SASEWhat: Equatable, Sendable {
    /// With the addresses to start from.
    case newNetwork(String?), network(String), region(String), gateway(network: String, region: String), units(network: String, region: String)
    case tunnel(network: String, region: String, gateway: String?), editTunnel(network: String, tunnel: String)
    case split(String), dns(String), route(network: String, id: String?, subnets: [String])
    case application
    case rule(SASEDoc, String?)
    case member, group, groupMembers(String), role(String?)
    case address(String?), service(String?), urls(String?)
    case support, inspection, pages
}

public enum SASEPlan: Equatable, Sendable {
    /// Sent at once, one after the other. `undo` puts it back.
    case calls(title: String, say: String, [SASECall], undo: [SASECall])
    /// One more step in a list of rules, which is saved after a look.
    case op(SASEDoc, SASEEdits.Op)
}

private typealias F = SASEForm.Field

private let kinds: [String: String] = ["users": "Members", "groups": "Groups", "addresses": "Addresses", "applications": "Applications", "categories": "Web categories", "customUrls": "Web address lists",
                                       "applicationControlApplications": "Web applications", "updatableObjects": "Services that change", "domains": "Domains", "services": "Services"]
private let certificates: [(String, String)] = [("expired", "Expired"), ("untrusted", "Not trusted"), ("revoked", "Revoked"), ("revocationCheckFailed", "Can\u{2019}t be checked"), ("hostnameMismatch", "For another name"), ("other", "Anything else")]
private let pageParts: [(String, String)] = [("Url", "The address"), ("RuleName", "The rule\u{2019}s name"), ("InternalDeviceIp", "The device\u{2019}s address"), ("UserId", "The member"), ("DeviceId", "The device"), ("WebCategory", "The category"), ("RestrictedResource", "What is restricted")]

extension SASEWhat {
    public struct Need: Equatable, Sendable {
        public var key: String, path: String, id: String
        init(_ key: String, _ path: String, _ id: String = "id") { (self.key, self.path, self.id) = (key, path, id) }
    }

    /// What is asked before the form shows. "doc" is what it changes.
    public func needs(_ f: SASEFacts) -> [Need] {
        switch self {
        case .newNetwork: return [Need("standard", "/networks/standard/harmony-sase-regions"), Need("enhanced", "/networks/enhanced/harmony-sase-regions")]
        case .region(let n): return [Need("places", "/networks/\(f.kind(n))/harmony-sase-regions")]
        case .editTunnel(let n, let t):
            guard let x = f.tunnel(t), let p = Self.path(n, x.tunnel, f) else { return [] }
            return [Need("doc", p)]
        case .split(let n): return [Need("doc", "/networks/\(n)/split-tunneling")]
        case .dns(let n): return [Need("doc", "/networks/enhanced/\(n)/privateDNS")]
        case .rule(let d, _):
            guard !d.isFirewall else { return [] }
            return [Need("applicationControlApplications", "/objects/application-control/application"), Need("updatableObjects", "/objects/updatable-objects?limit=1000", "cpId")]
        case .role: return [Need("access", "/gum/custom-roles/categories")]
        default: return []
        }
    }

    /// Where one tunnel is, by what it is. Nil for one that can't be changed here.
    static func path(_ network: String, _ t: SASEReading.Tunnel, _ f: SASEFacts) -> String? {
        let base = "/networks/\(f.kind(network))/\(network)/tunnels/"
        if let ha = t.ha { return ha.isEmpty ? nil : base + (f.kind(network) == "enhanced" ? "ipsec/dynamic/" : "ipsec/redundant/") + ha }
        if f.kind(network) == "enhanced" { return base + "ipsec/static/" + t.id }
        switch t.kind {
        case "connector", "wireguard": return base + "wireguard/" + t.id
        case "openvpn": return base + "openvpn/" + t.id
        case "ipsec": return base + "ipsec/single/" + t.id
        default: return nil
        }
    }

    /// Only these can be changed from here: the others have more to them than the form.
    public static func canChange(_ t: SASEReading.Tunnel) -> Bool { t.ha == nil && ["connector", "wireguard", "ipsec"].contains(t.kind) }

    private static let proposals: [(String, String)] = [("usual", "Recommended (IKEv2, AES-256, SHA-256)"), ("strong", "Stronger (IKEv2, AES-256, SHA-384)"), ("old", "For older devices (IKEv1, AES-256, SHA-1)")]
    private static func proposal(_ id: String, enhanced: Bool) -> [String: JSON] {
        let (ike, auth, dh, curve) = id == "old" ? ("ikev1", "sha1", 2, "modp1024") : id == "strong" ? ("ikev2", "sha384", 20, "ecp384") : ("ikev2", "sha256", 14, "modp2048")
        let phase: JSON = ["auth": [.string(auth)], "encryption": ["aes256"], (enhanced ? "keyExchangeMethod" : "dh"): [enhanced ? .string(curve) : .number(Double(dh))]]
        return ["keyExchange": .string(ike), "ikeLifeTime": "8h", "lifetime": "1h", "dpdDelay": "10s", "dpdTimeout": "30s", "phase1": phase, "phase2": phase]
    }

    // MARK: The form

    public func form(_ f: SASEFacts) -> SASEForm {
        let connect = "People can connect", connectSay = "Off, it is set up and nobody is sent there yet."
        switch self {
        case .newNetwork(let range):
            return SASEForm(title: "New network", button: "Create network", fields: [
                .choice("kind", "Kind", [("standard", "Standard"), ("enhanced", "Enhanced")]),
                .text("name", "Name", hint: "Asia"), .text("subnet", "Subnet", range ?? "10.255.0.0/16", say: "For the people who connect. It can\u{2019}t be changed later, and must not overlap your other networks."),
                .tokens("tags", "Tags", hint: "production"),
                .picks("standard", "Regions", f.options("standard")).when("kind", "standard"), .picks("enhanced", "Regions", f.options("enhanced")).when("kind", "enhanced"),
                .toggle("connect", connect, true, say: connectSay),
            ], note: "Check Point takes a few minutes to set it up. Which groups may use it is chosen in the portal.")
        case .network(let id):
            return SASEForm(title: "Name and tags", button: "Save", fields: [.text("name", "Name", f.net(id)?.name ?? ""), .tokens("tags", "Tags", f.more.networks[id]?.tags ?? [])])
        case .region(let n):
            return SASEForm(title: "Add a region to \(f.net(n)?.name ?? "the network")", button: "Add region", fields: [
                .choice("place", "Region", f.options("places").map { ($0.id, $0.name) }), .toggle("connect", connect, true, say: connectSay),
            ], note: f.kind(n) == "enhanced" ? "" : "A gateway comes with it.")
        case .gateway(_, let r):
            return SASEForm(title: "Add a gateway in \(f.reading.regions.first { $0.id == r }?.name ?? "this region")", button: "Add gateway", fields: [.toggle("connect", connect, true, say: connectSay)], note: "A gateway is billed by Check Point.")
        case .units(_, let r):
            return SASEForm(title: "Scale units of \(f.reading.regions.first { $0.id == r }?.name ?? "this region")", button: "Change", fields: [
                .choice("way", "Change", [("increase", "Add"), ("reduce", "Take away")]), .text("count", "How many", "1"),
                .choice("unit", "Kind", [("standard", "Standard"), ("cloudSecurity", "Cloud security")]),
            ], note: "More scale units carry more traffic, and are billed by Check Point.")
        case .tunnel(let n, let r, let g):
            let region = f.reading.regions.first { $0.id == r }, subnet = f.net(n)?.subnet ?? ""
            let gates = (region?.gateways ?? []).map { ($0.id, $0.ip) }
            var l: [F] = []
            if f.kind(n) == "enhanced" { l.append(.choice("kind", "Kind", [("static", "IPsec")])) } else {
                l.append(.choice("kind", "Kind", [("ipsec", "IPsec"), ("redundant", "IPsec, two gateways"), ("wireguard", "WireGuard"), ("openvpn", "OpenVPN")]))
            }
            l.append(.text("name", "Name", hint: "Branch1", say: "3 to 15 letters and digits."))
            if f.kind(n) != "enhanced" { l.append(F.choice("gateway", "Gateway", gates, g).when("kind", "ipsec", "wireguard", "openvpn")) }
            l += [
                F.text("end", "Other end", hint: "198.51.100.77", say: "The public address of your router or firewall.").when("kind", "ipsec", "static"),
                F.text("endpoint", "Other end", hint: "198.51.100.77", say: "The public address of your WireGuard device.").when("kind", "wireguard"),
                F.tokens("there", "Behind it", hint: "10.20.0.0/16", say: "The networks at the other end.").when("kind", "ipsec", "static", "redundant", "wireguard"),
                F.tokens("here", "From here", subnet.isEmpty ? [] : [subnet], hint: subnet, say: "What the other end may reach at Check Point.").when("kind", "ipsec", "static", "redundant"),
                F.secret("key", "Shared key", say: "Goes to Check Point once. Tunnels doesn\u{2019}t keep it, so copy it to your router now.").when("kind", "ipsec", "static"),
                F.text("remote", "Its ID", say: "Optional. An address, or 3 to 25 letters and digits.").when("kind", "ipsec", "static"),
                F.choice("routing", "Routing", [("route", "By routes"), ("policy", "By policy")]).when("kind", "static"),
            ]
            for (n, title) in [("1", "First tunnel"), ("2", "Second tunnel")] {
                l += [
                    F.choice("gateway" + n, "Gateway", gates, gates.dropFirst(n == "2" ? 1 : 0).first?.0).when("kind", "redundant").under(title),
                    F.text("end" + n, "Other end", hint: "198.51.100.77").when("kind", "redundant"), F.secret("key" + n, "Shared key").when("kind", "redundant"),
                    F.text("inside" + n, "Inside, here", hint: "169.254.10.1", say: "The two addresses that the tunnel itself uses.").when("kind", "redundant"),
                    F.text("insideThere" + n, "Inside, there", hint: "169.254.10.2").when("kind", "redundant"),
                    F.text("asn" + n, "Its AS number", hint: "65010").when("kind", "redundant"), F.text("remote" + n, "Its ID", hint: "198.51.100.77").when("kind", "redundant"),
                ]
            }
            l.append(F.text("asn", "AS number here", "64512", say: "Check Point\u{2019}s side. It is the same for the whole network, and can\u{2019}t be changed once it is set.").when("kind", "redundant"))
            l.append(F.choice("proposal", "Encryption", Self.proposals).when("kind", "ipsec", "static", "redundant"))
            return SASEForm(title: "New tunnel in \(region?.name ?? "this region")", button: "Create tunnel", fields: l,
                            note: "Check Point takes a few minutes to set it up. For an OpenVPN tunnel, its user name and key are in the portal.")
        case .editTunnel(_, let id):
            let t = f.tunnel(id)?.tunnel, d = f.doc
            var l: [F] = []
            switch t?.kind {
            case "connector"?, "wireguard"?:
                l = [.text("endpoint", "Other end", d["remoteEndpoint"].text), .tokens("there", "Behind it", d["remoteSubnets"].texts)]
            default:
                l = [.text("end", "Other end", d["remotePublicIP"].text), .tokens("there", "Behind it", d["remoteGatewaySubnets"].texts), .tokens("here", "From here", d["p81GatewaySubnets"].texts),
                     .secret("key", "Shared key", say: "Leave it empty to keep the one it has.")]
            }
            return SASEForm(title: "Change the tunnel \(t?.name ?? "")", button: "Save", fields: l, note: "While Check Point changes it, the tunnel may be down for a moment.")
        case .split(let n):
            let d = f.doc
            return SASEForm(title: "Split tunneling of \(f.net(n)?.name ?? "the network")", button: "Save", fields: [
                .choice("mode", "Internet traffic", [("via_tunnel", "All of it goes through Check Point"), ("out_of_tunnel", "Only what is listed goes through Check Point")], d["defaultTunnelingMode"].text.isEmpty ? nil : d["defaultTunnelingMode"].text),
                F.tokens("nets", "Through Check Point", d["exceptData"]["cidr"].texts, hint: "203.0.113.0/24").when("mode", "out_of_tunnel"),
            ], note: "It applies to everyone who connects to this network.")
        case .dns(let n):
            let a = f.doc["attributes"], p = a["dnsPolicy"]["private"]
            return SASEForm(title: "Private DNS of \(f.net(n)?.name ?? "the network")", button: "Save", fields: [
                .toggle("on", "Use your own DNS servers", f.doc["enabled"].isOn ?? false, say: "For names that only exist inside your network."),
                .tokens("servers", "Servers", a["servers"].list.map { $0["address"].text }, hint: "10.60.0.53"), .tokens("search", "Search domains", a["searchDomains"].texts, hint: "corp.example.com"),
                .choice("mode", "Send them", [("matchPattern", "Only the names below"), ("resolveAllViaPrivate", "Every name")], p["mode"].text.isEmpty ? nil : p["mode"].text),
                F.tokens("names", "These names", p["domains"].texts, hint: "*.corp.example.com").when("mode", "matchPattern"),
                .toggle("fallback", "Ask public DNS when they don\u{2019}t answer", p["publicFallback"].isOn ?? true),
            ])
        case .route(let n, let id, let subnets):
            let tunnels = (f.net(n)?.regions ?? []).flatMap(\.tunnels).map { ($0.id, $0.name) }
            var l: [F] = [.tokens("nets", "Networks", subnets, hint: "10.30.0.0/16")]
            if id == nil { l.insert(.choice("tunnel", "Tunnel", tunnels), at: 0) }
            return SASEForm(title: id == nil ? "New route" : "Change the route", button: id == nil ? "Add route" : "Save", fields: l)
        case .application:
            return SASEForm(title: "New application", button: "Add application", fields: [
                .choice("kind", "Kind", [("https", "HTTPS"), ("http", "HTTP"), ("rdp", "Remote desktop")]),
                .text("name", "Name", hint: "Intranet"), .choice("network", "Network", f.networks.map { ($0.id, $0.subnet.isEmpty ? $0.name : "\($0.name), \($0.subnet)") }),
                .text("host", "Address", hint: "10.40.20.60"), .text("port", "Port", hint: "443, 80 or 3389", say: "Empty means the usual port of its kind."),
                F.text("start", "Start at", hint: "/home", say: "Optional. The page that opens first.").when("kind", "https", "http"),
                F.toggle("verify", "Check the server\u{2019}s certificate", true).when("kind", "https"),
                .picks("groups", "Who may open it", f.options("groups")),
            ], note: "SSH and VNC applications are made in the portal. An application can\u{2019}t be changed or deleted from here later.")
        case .rule(let doc, let key):
            let old = f.doc[doc.rules].list.first { SASEEdits.key($0) == key } ?? .null
            func chosen(_ side: String, _ kind: String) -> [String] { doc.ends(old, side).first { $0.kind == kind }?.ids ?? [] }
            func side(_ side: String, _ head: String) -> [F] {
                (side == "sources" ? doc.from : doc.to).enumerated().map { i, k in
                    let id = side + "." + k
                    let one = k == "domains" ? F.tokens(id, kinds[k] ?? k, chosen(side, k), hint: "*.example.com") : F.picks(id, kinds[k] ?? k, f.options(k), chosen(side, k))
                    return i == 0 ? one.under(head) : one
                }
            }
            var l: [F] = [.text("name", "Name", old["name"].text)]
            switch doc {
            case .firewall:
                l.append(.choice("action", "Action", [("allow", "Allow"), ("block", "Block")], old.isNull ? nil : old["allowed"].isOn == true ? "allow" : "block"))
            case .web: l.append(.choice("action", "Action", [("allow", "Allow"), ("block", "Block"), ("warning", "Warn first")], old["action"].text.isEmpty ? "block" : old["action"].text))
            case .inspection: l.append(.choice("action", "Action", [("bypass", "Don\u{2019}t inspect"), ("inspect", "Inspect"), ("inspectNoDecrypt", "Inspect, not decrypted")], old["action"].text.isEmpty ? nil : old["action"].text))
            case .files:
                l.append(.choice("action", "Action", [("block", "Block"), ("allow", "Allow")], old["action"].text.isEmpty ? nil : old["action"].text))
                let a = old["activity"].texts
                l.append(.choice("activity", "For", [("both", "Downloads and uploads"), ("download", "Downloads"), ("upload", "Uploads")], a.count == 1 ? a[0] : nil))
            }
            if doc == .web || doc == .inspection { l.append(.choice("on", "Applies to", [("both", "Agents and sites"), ("agents", "Agents"), ("sites", "Sites")], old["appliedOn"].text.isEmpty ? nil : old["appliedOn"].text)) }
            l += side("sources", "From, and nothing chosen means anyone") + side("destinations", "To, and nothing chosen means anything")
            if doc.isFirewall {
                l.append(F.picks("services", "Services", f.options("services"), old["services"].texts).under("With"))
                l.append(.toggle("log", "Log when this rule is used", old["logEnabled"].isOn ?? true))
            }
            if doc == .files {
                let c = old["fileConstraints"].list
                func of(_ t: String) -> [String] { c.filter { $0["type"].text == t }.flatMap { $0["value"].texts } }
                l.append(F.picks("families", "Kinds of file", ["executable", "archive", "document", "spreadsheet", "script", "image", "video", "audio", "pdf"].map { SASEForm.Option($0, $0.prefix(1).uppercased() + $0.dropFirst()) }, of("family")).under("Files, at least one kind or ending"))
                l.append(.tokens("extensions", "Endings", of("customExtension"), hint: "docx"))
            }
            return SASEForm(title: key == nil ? "New rule" : "Change the rule", button: "Done", fields: l, note: "It is saved with the other changes, after you looked at them.")
        case .member:
            return SASEForm(title: "Add a member", button: "Send invitation", fields: [
                .text("email", "Email", hint: "robin@example.com"), .text("first", "First name"), .text("last", "Last name"),
                .text("role", "Role", say: "Optional. The name of a role, as the portal shows it."),
                .choice("idp", "Signs in with", [("database", "Email and password"), ("gsuite", "Google"), ("azureAD", "Microsoft Entra ID"), ("okta", "Okta"), ("saml", "SAML"), ("adLdap", "Active Directory")]),
                .picks("groups", "Groups", f.options("groups")), .text("message", "Message", "Welcome. Use this to reach our network."),
            ], note: "Check Point sends the invitation by email at once. A member can\u{2019}t be changed from here later, only removed.")
        case .group:
            return SASEForm(title: "New group", button: "Create group", fields: [.text("name", "Name"), .text("say", "What for", say: "Optional.")],
                            note: "Which networks and applications a group gets is chosen in the portal. A group can\u{2019}t be renamed from here.")
        case .groupMembers(let id):
            let g = f.more.groups.first { $0.id == id }
            return SASEForm(title: "Members of \(g?.name ?? "the group")", button: "Save", fields: [.picks("members", "Members", f.options("users"), g?.users ?? [])])
        case .role(let id):
            let r = f.more.roles.first { $0.id == id }
            return SASEForm(title: id == nil ? "New role" : "Change the role", button: id == nil ? "Create role" : "Save", fields: [.text("name", "Name", r?.name ?? ""), .text("say", "What for", r?.say ?? "")]
                + f.options("access").enumerated().map { i, o in
                    let one = F.choice("access." + o.id, o.name, [("", "None"), ("read", "View"), ("manage", "Manage")], r?.access[o.id] ?? "")
                    return i == 0 ? one.under("What it may do") : one
                })
        case .address(let id):
            let a = f.more.addresses.first { $0.id == id }?.raw ?? .null
            return SASEForm(title: id == nil ? "New address" : "Change the address", button: id == nil ? "Create address" : "Save", fields: [
                .text("name", "Name", a["name"].text, hint: "Camera server"),
                .choice("kind", "Kind", [("ip", "One address"), ("list", "Several addresses"), ("cidr", "A network"), ("fqdn", "A name")], a["valueType"].text.isEmpty ? nil : a["valueType"].text),
                .tokens("values", "Address", a["value"].texts, hint: "10.40.40.0/24"), .text("say", "Note", a["description"].text),
            ])
        case .service(let id):
            let s = f.more.services.first { $0.id == id }?.raw ?? .null
            func ports(_ p: String) -> [String] {
                s["protocols"].list.filter { $0["protocol"].text.lowercased() == p }.flatMap { e -> [String] in
                    let v = e["value"].list.compactMap(\.int).map(String.init)
                    return e["valueType"].text == "range" && v.count == 2 ? [v[0] + "-" + v[1]] : v
                }
            }
            return SASEForm(title: id == nil ? "New service" : "Change the service", button: id == nil ? "Create service" : "Save", fields: [
                .text("name", "Name", s["name"].text, hint: "Proxmox", say: "Letters, digits, spaces and underscores."),
                .tokens("tcp", "TCP ports", ports("tcp"), hint: "8006 or 5900-5999"), .tokens("udp", "UDP ports", ports("udp"), hint: "51820"), .text("say", "Note", s["description"].text),
            ])
        case .urls(let id):
            let u = f.more.urls.first { $0.id == id }?.raw ?? .null
            return SASEForm(title: id == nil ? "New list of web addresses" : "Change the list", button: id == nil ? "Create list" : "Save", fields: [
                .text("name", "Name", u["name"].text, hint: "Partner sites"), .tokens("urls", "Addresses", u["urls"].texts, hint: "*.example.com", say: "Without https://, a port or a path."),
                .text("say", "Note", u["description"].text),
            ])
        case .support:
            let s = f.more.support ?? .null, n = s["supportPhoneNumbers"].list.first ?? .null, ways = [("harmonySaseDefault", "Check Point\u{2019}s"), ("custom", "Your own"), ("hidden", "Hidden")]
            return SASEForm(title: "Support for your members", button: "Save", fields: [
                .choice("phone", "Phone", ways, s["phoneSupportType"].text.isEmpty ? nil : s["phoneSupportType"].text),
                F.text("number", "Number", n["phoneNumber"].text, hint: "+1 555 0100").when("phone", "custom"), F.text("label", "Called", n["description"].text, hint: "Help desk").when("phone", "custom"),
                .choice("chat", "Chat", ways, s["liveChatType"].text.isEmpty ? nil : s["liveChatType"].text),
                F.text("url", "Chat address", s["liveChatCustomUrl"].text, hint: "https://help.example.com/chat").when("chat", "custom"),
                .toggle("guides", "Show the guides", s["userGuidesEnabled"].isOn ?? true),
            ], note: "This is what Check Point\u{2019}s app shows your members when they need help.")
        case .inspection:
            let s = f.more.settings ?? .null
            let now = Dictionary(s["invalidCertificatesSettings"].list.map { ($0["certificateError"].text, $0["action"].text) }, uniquingKeysWith: { a, _ in a })
            return SASEForm(title: "Inspection settings", button: "Save", fields: [.tokens("ports", "Inspected ports", s["ports"].list.compactMap { $0["port"].int }.map(String.init), hint: "8443")]
                + certificates.enumerated().map { i, c in
                    let one = F.choice("cert." + c.0, c.1, [("block", "Block"), ("inspect", "Inspect"), ("bypass", "Let through")], now[c.0] ?? "block")
                    return i == 0 ? one.under("When a site\u{2019}s certificate is") : one
                })
        case .pages:
            let p = f.more.pages ?? .null
            return SASEForm(title: "Blocked and warning pages", button: "Save", fields: [.text("message", "Message", p["blockPageMessage"].text)]
                + pageParts.enumerated().map { i, x in
                    let one = F.toggle("blockPageInclude" + x.0, x.1, p["blockPageInclude" + x.0].isOn ?? false)
                    return i == 0 ? one.under("Also show") : one
                })
        }
    }

    // MARK: What it becomes

    public func plan(_ form: SASEForm, _ f: SASEFacts) throws -> SASEPlan {
        func calls(_ title: String, _ say: String, _ c: SASECall, undo: SASECall? = nil) -> SASEPlan { .calls(title: title, say: say, [c], undo: undo.map { [$0] } ?? []) }
        let idle = JSON.bool(!form.on("connect"))
        switch self {
        case .newNetwork:
            let kind = form["kind"], name = try form.named("name", 5...32), places = form.list(kind)
            try form.need(SASEForm.isNetwork(form["subnet"]), "subnet", "Type a network, such as 10.251.0.0/16.")
            try form.need(!places.isEmpty, kind, "Choose at least one region.")
            return calls("Network \(name)", "Added", SASECall("POST", "/networks/" + kind, ["network": ["name": .string(name), "subnet": .string(form["subnet"]), "tags": JSON(form.list("tags"))],
                                                                                            "regions": .array(places.map { ["harmonySaseRegionId": .string($0), "idle": idle] })]))
        case .network(let id):
            let name = try form.named("name", 5...32), path = "/networks/\(f.kind(id))/\(id)", old = f.net(id)
            return calls("Network \(name)", "Name and tags changed", SASECall("PUT", path, ["network": ["name": .string(name), "tags": JSON(form.list("tags"))]]),
                         undo: old.map { SASECall("PUT", path, ["network": ["name": .string($0.name), "tags": JSON(f.more.networks[id]?.tags ?? [])]]) })
        case .region(let n):
            try form.need(!form["place"].isEmpty, "place", "Choose a region.")
            let name = form.fields.first { $0.id == "place" }?.options.first { $0.id == form["place"] }?.name ?? "Region"
            let body: JSON = ["harmonySaseRegionId": .string(form["place"]), "idle": idle]
            return calls("Region \(name) in \(f.net(n)?.name ?? "the network")", "Added", f.kind(n) == "enhanced" ? SASECall("POST", "/networks/enhanced/\(n)/regions", body) : SASECall("PUT", "/networks/standard/\(n)/regions", body))
        case .gateway(let n, let r):
            return calls("Gateway in \(f.reading.regions.first { $0.id == r }?.name ?? "a region")", "Added", SASECall("POST", "/networks/standard/\(n)/instances", ["regionId": .string(r), "idle": idle]))
        case .units(let n, let r):
            let count = try form.number("count", 1...10)
            return calls("Scale units of \(f.reading.regions.first { $0.id == r }?.name ?? "a region")", form["way"] == "increase" ? "\(count) added" : "\(count) taken away",
                         SASECall("PUT", "/networks/enhanced/\(n)/regions/\(r)/scale-unit/" + form["way"], ["unitType": .string(form["unit"]), "scaleUnitsCount": .number(Double(count))]))
        case .tunnel(let n, let r, _):
            let kind = form["kind"], name = try form.plain("name", 3...15), base = "/networks/\(f.kind(n))/\(n)/tunnels/"
            func remote(_ id: String) throws -> JSON {
                let s = form[id]
                try form.need(s.isEmpty || SASEForm.isIP(s) || s.range(of: "^[a-zA-Z0-9]{3,25}$", options: .regularExpression) != nil, id, "Type an address, or 3 to 25 letters and digits.")
                return s.isEmpty ? .null : .string(s)
            }
            var b: JSON = ["regionID": .string(r), "tunnelName": .string(name)]
            let title = "Tunnel \(name)"
            switch kind {
            case "openvpn", "wireguard":
                try form.need(!form["gateway"].isEmpty, "gateway", "This region has no gateway yet.")
                b["gatewayID"] = .string(form["gateway"])
                if kind == "wireguard" {
                    b["remoteEndpoint"] = .string(try form.ip("endpoint"))
                    b["remoteSubnets"] = try form.networks("there")
                }
            case "redundant":
                b = ["regionID": .string(r), "tunnelName": .string(name)]
                try form.need(form["gateway1"] != form["gateway2"] && !form["gateway2"].isEmpty, "gateway2", "The two tunnels need two gateways in this region.")
                let own = try form.number("asn", 1...4_294_967_294)
                for n in ["1", "2"] {
                    let end = try form.ip("end" + n), pass = try form.key("key" + n) ?? "", here = try form.ip("inside" + n), there = try form.ip("insideThere" + n)
                    let asn = try form.number("asn" + n, 1...4_294_967_294), id = try remote("remote" + n)
                    try form.need(asn != own, "asn" + n, "It has to differ from the number at Check Point, \(own).")
                    b["tunnel" + n] = ["gatewayID": .string(form["gateway" + n]), "passphrase": .string(pass), "p81GWInternalIP": .string(here), "remoteGWInternalIP": .string(there),
                                       "remotePublicIP": .string(end), "remoteASN": .number(Double(asn)), "remoteID": id == .null ? .string(end) : id]
                }
                b["sharedSettings"] = ["p81ASN": .number(Double(own)), "p81GatewaySubnets": try form.networks("here"), "remoteGatewaySubnets": try form.networks("there")]
                b["advancedSettings"] = .object(Self.proposal(form["proposal"], enhanced: false))
            default:
                let enhanced = kind == "static"
                if !enhanced {
                    try form.need(!form["gateway"].isEmpty, "gateway", "This region has no gateway yet.")
                    b["gatewayID"] = .string(form["gateway"])
                }
                for (k, v) in Self.proposal(form["proposal"], enhanced: enhanced) { b[k] = v }
                b["remotePublicIP"] = .string(try form.ip("end"))
                b["remoteGatewaySubnets"] = try form.networks("there")
                b["p81GatewaySubnets"] = try form.networks("here")
                b["passphrase"] = .string(try form.key("key") ?? "")
                b["remoteID"] = try remote("remote")
                if enhanced {
                    b["authType"] = "psk"
                    b["routingType"] = .string(form["routing"])
                    b["features"] = ["cloudSecurity": ["enabled": false], "symmetricInnerMesh": ["enabled": false], "DNSServices": ["redirectToResolver": ["enabled": true]]]
                }
            }
            let path = base + (kind == "ipsec" ? "ipsec/single" : kind == "redundant" ? "ipsec/redundant" : kind == "static" ? "ipsec/static" : kind)
            return calls(title, "Added", SASECall("POST", path, b))
        case .editTunnel(let n, let id):
            guard let x = f.tunnel(id), let path = Self.path(n, x.tunnel, f) else { throw SASEForm.Wrong("", "This tunnel is changed in the portal.") }
            var b: JSON = [:]
            if ["connector", "wireguard"].contains(x.tunnel.kind) {
                b = ["remoteEndpoint": .string(try form.ip("endpoint")), "remoteSubnets": try form.networks("there")]
            } else {
                // What it has and the form doesn't show goes back as it is, but never its key.
                for k in ["keyExchange", "ikeLifeTime", "lifetime", "dpdDelay", "dpdTimeout", "phase1", "phase2", "p81ASN", "features", "remoteID"] { b[k] = f.doc[k] }
                b["remotePublicIP"] = .string(try form.ip("end"))
                b["remoteGatewaySubnets"] = try form.networks("there")
                b["p81GatewaySubnets"] = try form.networks("here")
                if let k = try form.key("key", optional: true) { b["passphrase"] = .string(k) }
            }
            return calls("Tunnel \(x.tunnel.name)", "Changed", SASECall("PUT", path, b))
        case .split(let n):
            var except = f.doc["exceptData"]
            except["exceptions"] = .null
            let out = form["mode"] == "out_of_tunnel"
            except["cidr"] = []
            if out { except["cidr"] = try form.networks("nets", atLeast: 0) } else {
                except["addressObjectIds"] = []
                except["updatableObjectIds"] = []
            }
            let path = "/networks/\(n)/split-tunneling/async"
            var old: JSON = ["defaultTunnelingMode": f.doc["defaultTunnelingMode"], "exceptData": f.doc["exceptData"]]
            old["exceptData"]["exceptions"] = .null
            return calls("Split tunneling of \(f.net(n)?.name ?? "a network")", out ? "Only what is listed goes through Check Point" : "Everything goes through Check Point",
                         SASECall("PUT", path, ["defaultTunnelingMode": .string(form["mode"]), "exceptData": except]), undo: f.doc["defaultTunnelingMode"].isNull ? nil : SASECall("PUT", path, old))
        case .dns(let n):
            let servers = form.list("servers"), on = form.on("on"), path = "/networks/enhanced/\(n)/privateDNS"
            try form.need(!on || !servers.isEmpty, "servers", "Type the address of a DNS server.")
            try form.need(servers.allSatisfy { SASEForm.isIP($0) || SASEReading.isName($0) }, "servers", "Type addresses, such as 10.60.0.53.")
            let tls = Dictionary(f.doc["attributes"]["servers"].list.map { ($0["address"].text, $0["isTLS"]) }, uniquingKeysWith: { a, _ in a })
            var a: JSON = ["servers": .array(servers.map { ["address": .string($0), "isTLS": tls[$0] ?? false] }), "searchDomains": JSON(form.list("search"))]
            a["dnsPolicy"] = f.doc["attributes"]["dnsPolicy"]
            a["dnsPolicy"]["private"] = ["mode": .string(form["mode"]), "publicFallback": .bool(form.on("fallback")), "domains": JSON(form["mode"] == "matchPattern" ? form.list("names") : [])]
            let old: JSON = ["enabled": .bool(f.doc["enabled"].isOn ?? false), "attributes": f.doc["attributes"].isNull ? ["servers": [], "searchDomains": []] : f.doc["attributes"]]
            return calls("Private DNS of \(f.net(n)?.name ?? "a network")", on ? "Your own servers" : "Turned off", SASECall("PUT", path, ["enabled": .bool(on), "attributes": a]), undo: SASECall("PUT", path, old))
        case .route(let n, let id, let before):
            let nets = try form.networks("nets"), base = "/networks/enhanced/\(n)/route-table/"
            if let id {
                let back: SASECall? = before.isEmpty ? nil : SASECall("PUT", base + id, ["subnets": JSON(before)])
                return calls("Route to \(nets.texts.joined(separator: ", "))", "Changed", SASECall("PUT", base + id, ["subnets": nets]), undo: back)
            }
            try form.need(!form["tunnel"].isEmpty, "tunnel", "This network has no tunnel to route through.")
            return calls("Route to \(nets.texts.joined(separator: ", "))", "Added", SASECall("POST", base + "static", ["tunnelId": .string(form["tunnel"]), "subnets": nets]))
        case .application:
            let kind = form["kind"], name = try form.named("name", 5...32), host = form["host"]
            try form.need(!form["network"].isEmpty, "network", "Choose its network.")
            try form.need(SASEForm.isIP(host) && host != "0.0.0.0" && !host.hasPrefix("127.") || SASEReading.isName(host), "host", "Type the server\u{2019}s address or name.")
            let usual = ["https": 443, "http": 80, "rdp": 3389][kind] ?? 443
            var port = usual
            if !form["port"].isEmpty { port = try form.number("port", 1...65535) }
            let start = form["start"]
            try form.need(start.isEmpty || start.hasPrefix("/") && !start.contains(" "), "start", "Start it with a slash, such as /home.")
            try form.need(!form.list("groups").isEmpty, "groups", "Choose at least one group that may open it.")
            var b: JSON = ["name": .string(name), "type": .string(kind), "network": .string(form["network"]), "host": ["source": "fixed", "value": .string(host)],
                           "port": ["source": "fixed", "value": .number(Double(port))], "groups": JSON(form.list("groups"))]
            if kind == "rdp" {
                b["attributes"] = ["clientType": "web"]
                b["auth"] = ["authEnabled": false]
            } else {
                b["headers"] = [:]
                b["attributes"] = ["startRelativePath": .string(start)]
                if kind == "https" { b["attributes"]["sslCertificateVerification"] = .bool(form.on("verify")) }
            }
            return calls("Application \(name)", "Added", SASECall("POST", "/applications", b))
        case .rule(let doc, let key):
            var r = f.doc[doc.rules].list.first { SASEEdits.key($0) == key } ?? .null
            r["name"] = .string(try form.named("name", doc.isFirewall ? 5...50 : 1...100))
            func side(_ s: String) -> JSON { doc.ends(Dictionary((s == "sources" ? doc.from : doc.to).map { ($0, form.list(s + "." + $0)) }, uniquingKeysWith: { a, _ in a }), s) }
            r["sources"] = side("sources")
            r["destinations"] = side("destinations")
            switch doc {
            case .firewall:
                r["allowed"] = .bool(form["action"] == "allow")
                r["logEnabled"] = .bool(form.on("log"))
                r["services"] = form.list("services").isEmpty ? .null : JSON(form.list("services"))
                if r["enabled"].isNull { r["enabled"] = true }
            case .web, .inspection:
                r["action"] = .string(form["action"])
                r["appliedOn"] = .string(form["on"])
                if r["conditions"].isNull, doc == .web { r["conditions"] = [] }
                try form.need(doc != .web || !r["destinations"].list.isEmpty, "destinations." + doc.to[0], "Choose what this rule is about.")
            case .files:
                r["action"] = .string(form["action"])
                r["activity"] = form["activity"] == "both" ? ["download", "upload"] : [.string(form["activity"])]
                let ends = form.list("extensions").map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 }
                r["fileConstraints"] = .array((form.list("families").isEmpty ? [] : [["type": "family", "value": JSON(form.list("families"))]]) + (ends.isEmpty ? [] : [["type": "customExtension", "value": JSON(ends)]]))
                try form.need(!r["fileConstraints"].list.isEmpty, "families", "Choose at least one kind of file, or type an ending.")
            }
            if !doc.isFirewall, r["status"].isNull { r["status"] = "active" }
            if let key { return .op(doc, .change(key, r)) }
            r[SASEEdits.mark] = .string("new " + UUID().uuidString.prefix(8))
            return .op(doc, .add(r))
        case .member:
            let email = form["email"]
            try form.need(email.range(of: #"^[^@\s]+@[^@\s]+\.[^@\s]+$"#, options: .regularExpression) != nil, "email", "Type the member\u{2019}s email address.")
            for k in ["first", "last"] { try form.need(form[k].range(of: "^[a-zA-Z '-]{0,30}$", options: .regularExpression) != nil, k, "Check Point takes only letters, spaces, hyphens and apostrophes here.") }
            try form.need(!form["message"].isEmpty, "message", "Write a line for the invitation.")
            var profile: JSON = [:]
            for (k, v) in [("firstName", form["first"]), ("lastName", form["last"]), ("roleName", form["role"])] where !v.isEmpty { profile[k] = .string(v) }
            var b: JSON = ["email": .string(email), "inviteMessage": .string(form["message"]), "idpType": .string(form["idp"]), "profileData": profile]
            if !form.list("groups").isEmpty { b["accessGroups"] = JSON(form.list("groups")) }
            return calls("Member \(email)", "Invited", SASECall("POST", "/users", b))
        case .group:
            let name = try form.named("name", 1...64)
            var b: JSON = ["name": .string(name)]
            if !form["say"].isEmpty { b["description"] = .string(form["say"]) }
            return calls("Group \(name)", "Added", SASECall("POST", "/groups", b))
        case .groupMembers(let id):
            guard let g = f.more.groups.first(where: { $0.id == id }) else { throw SASEForm.Wrong("", "Check Point no longer has this group.") }
            let now = Set(form.list("members")), was = Set(g.users), add = now.subtracting(was).sorted(), drop = was.subtracting(now).sorted()
            try form.need(!add.isEmpty || !drop.isEmpty, "members", "Nothing was changed.")
            func path(_ u: String) -> String { "/groups/\(id)/member/\(u)" }
            let words = [add.isEmpty ? "" : "\(add.count) added", drop.isEmpty ? "" : "\(drop.count) removed"].filter { !$0.isEmpty }.joined(separator: ", ")
            return .calls(title: "Members of \(g.name)", say: words, add.map { SASECall("POST", path($0)) } + drop.map { SASECall("DELETE", path($0)) },
                          undo: add.map { SASECall("DELETE", path($0)) } + drop.map { SASECall("POST", path($0)) })
        case .role(let id):
            let name = try form.named("name", 1...100)
            let access = form.fields.filter { $0.id.hasPrefix("access.") && !$0.value.isEmpty }.map { JSON.object(["categoryId": .string(String($0.id.dropFirst(7))), "access": .string($0.value)]) }
            try form.need(!access.isEmpty, form.fields.first { $0.id.hasPrefix("access.") }?.id ?? "name", "Choose at least one thing that it may do.")
            let b: JSON = ["name": .string(name), "description": .string(form["say"]), "categories": .array(access)]
            return calls("Role \(name)", id == nil ? "Added" : "Changed", id.map { SASECall("PUT", "/gum/custom-roles/" + $0, b) } ?? SASECall("POST", "/gum/custom-roles", b))
        case .address(let id):
            let name = try form.named("name", 3...100), kind = form["kind"], v = form.list("values")
            switch kind {
            case "ip": try form.need(v.count == 1 && SASEForm.isIP(v[0]), "values", "Type one address, such as 10.40.40.5.")
            case "list": try form.need(v.count > 1 && v.allSatisfy(SASEForm.isIP), "values", "Type two or more addresses.")
            case "cidr": try form.need(v.count == 1 && SASEForm.isNetwork(v[0]), "values", "Type one network, such as 10.40.40.0/24.")
            default: try form.need(v.count == 1 && SASEReading.isName(v[0]), "values", "Type one name, such as printer.corp.example.com.")
            }
            var b: JSON = ["name": .string(name), "valueType": .string(kind), "value": JSON(v)]
            if !form["say"].isEmpty { b["description"] = .string(form["say"]) }
            guard let id else { return calls("Address \(name)", "Added", SASECall("POST", "/objects/addresses", b)) }
            var old = f.more.addresses.first { $0.id == id }?.raw ?? .null
            old["id"] = .null
            return calls("Address \(name)", "Changed", SASECall("PUT", "/objects/addresses/" + id, b), undo: old.isNull ? nil : SASECall("PUT", "/objects/addresses/" + id, old))
        case .service(let id):
            let name = form["name"]
            try form.need(name.range(of: "^[a-zA-Z0-9_ ]{3,100}$", options: .regularExpression) != nil, "name", "Use 3 to 100 letters, digits, spaces and underscores.")
            var protocols: [JSON] = []
            for p in ["tcp", "udp"] {
                var single: [Int] = []
                for t in form.list(p) {
                    let parts = t.split(separator: "-").map { Int($0) }
                    guard parts.count <= 2, !parts.isEmpty, parts.allSatisfy({ $0.map { (1...65535).contains($0) } ?? false }), parts.count == 1 || parts[0]! < parts[1]! else { throw SASEForm.Wrong(p, "Type ports such as 443, or a range such as 5900-5999.") }
                    if parts.count == 2 { protocols.append(["protocol": .string(p), "valueType": "range", "value": [.number(Double(parts[0]!)), .number(Double(parts[1]!))]]) } else { single.append(parts[0]!) }
                }
                if !single.isEmpty { protocols.append(["protocol": .string(p), "valueType": single.count == 1 ? "single" : "list", "value": .array(single.map { .number(Double($0)) })]) }
            }
            // One for ping and the like stays as it is.
            let old = f.more.services.first { $0.id == id }?.raw ?? .null
            protocols += old["protocols"].list.filter { !["tcp", "udp"].contains($0["protocol"].text.lowercased()) }.map { e in
                var e = e
                if let c = e["protocolOptions"]["code"].int { e["protocolOptions"] = .number(Double(c)) }
                return e
            }
            try form.need(!protocols.isEmpty, "tcp", "Type at least one port.")
            var b: JSON = ["name": .string(name), "protocols": .array(protocols)]
            if !form["say"].isEmpty { b["description"] = .string(form["say"]) }
            return calls("Service \(name)", id == nil ? "Added" : "Changed", id.map { SASECall("PUT", "/objects/services/" + $0, b) } ?? SASECall("POST", "/objects/services", b))
        case .urls(let id):
            let name = try form.named("name", 2...100), urls = form.list("urls")
            try form.need(!urls.isEmpty && urls.allSatisfy { $0.range(of: #"^(?:\*\.)?[^\s<>:?#*]+$"#, options: .regularExpression) != nil }, "urls", "Type addresses such as example.com or *.example.com, without https://.")
            var b: JSON = ["name": .string(name), "urls": JSON(urls)]
            if !form["say"].isEmpty { b["description"] = .string(form["say"]) }
            guard let id else { return calls("Web addresses \(name)", "Added", SASECall("POST", "/objects/custom-urls", b)) }
            let o = f.more.urls.first { $0.id == id }?.raw ?? .null
            var old: JSON = ["name": o["name"], "urls": o["urls"]]
            old["description"] = o["description"]
            return calls("Web addresses \(name)", "Changed", SASECall("PUT", "/objects/custom-urls/" + id, b), undo: o.isNull ? nil : SASECall("PUT", "/objects/custom-urls/" + id, old))
        case .support:
            let path = "/account/customize/support-options", old = f.more.support
            var b: JSON = ["phoneSupportType": .string(form["phone"]), "liveChatType": .string(form["chat"]), "userGuidesEnabled": .bool(form.on("guides"))]
            if form["phone"] == "custom" {
                try form.need(form["number"].count >= 5 && (1...18).contains(form["label"].count), form["number"].count >= 5 ? "label" : "number", "Type the number, and what it is called in up to 18 characters.")
                b["supportPhoneNumbers"] = .array([["description": .string(form["label"]), "phoneNumber": .string(form["number"])]] + (old?["supportPhoneNumbers"].list.dropFirst() ?? []))
            }
            if form["chat"] == "custom" {
                try form.need(SASETenant.web(form["url"]) != nil, "url", "Type an address that starts with https://.")
                b["liveChatCustomUrl"] = .string(form["url"])
            }
            return calls("Support for your members", "Changed", SASECall("PUT", path, b), undo: old.map { SASECall("PUT", path, $0) })
        case .inspection:
            let path = "/ia/inspection-settings", old = f.more.settings ?? .null
            let ports = try form.list("ports").map { p -> Int in
                guard let n = Int(p), (1...65535).contains(n) else { throw SASEForm.Wrong("ports", "Type port numbers, such as 8443.") }
                return n
            }
            let said = Dictionary(old["ports"].list.compactMap { p in p["port"].int.map { ($0, p["description"]) } }, uniquingKeysWith: { a, _ in a })
            let logs = Dictionary(old["invalidCertificatesSettings"].list.map { ($0["certificateError"].text, $0["log"]) }, uniquingKeysWith: { a, _ in a })
            let b: JSON = ["ports": .array(ports.map { p in
                var x: JSON = ["protocol": "tcp", "port": .number(Double(p))]
                x["description"] = said[p] ?? .null
                return x
            }), "invalidCertificatesSettings": .array(certificates.map { ["certificateError": .string($0.0), "action": .string(form["cert." + $0.0]), "log": logs[$0.0] ?? true] })]
            var back: JSON = [:]
            for k in ["ports", "invalidCertificatesSettings"] { back[k] = old[k] }
            return calls("Inspection settings", "Changed", SASECall("POST", path, b), undo: old.isNull ? nil : SASECall("POST", path, back))
        case .pages:
            let path = "/ia/notification-pages", old = f.more.pages ?? .null
            try form.need(form["message"].count <= 512, "message", "Keep it under 512 characters.")
            var b: JSON = ["blockPageMessage": .string(form["message"])], back: JSON = ["blockPageMessage": old["blockPageMessage"]]
            for p in pageParts {
                b["blockPageInclude" + p.0] = .bool(form.on("blockPageInclude" + p.0))
                back["blockPageInclude" + p.0] = old["blockPageInclude" + p.0]
            }
            return calls("Blocked and warning pages", "Changed", SASECall("POST", path, b), undo: old.isNull ? nil : SASECall("POST", path, back))
        }
    }
}

/// Something that is taken away for good.
public enum SASEDelete: Equatable, Sendable {
    case network(String), region(network: String, region: String), gateway(network: String, region: String, gateway: String), tunnel(network: String, tunnel: String)
    case route(network: String, id: String, say: String), member(String), group(String), role(String), address(String), service(String), urls(String)

    public struct Ask: Equatable, Sendable {
        public var title: String, say: String, button: String
        /// A name that has to be typed first.
        public var type: String?
    }

    public func ask(_ f: SASEFacts) -> Ask {
        func people(_ n: String) -> String {
            let g = f.more.access(n)
            return g.isEmpty ? "Everyone who uses it loses it at once." : "Everyone in \(Wording.and(g)) loses it at once."
        }
        switch self {
        case .network(let id):
            let n = f.net(id), g = n?.regions.flatMap(\.gateways) ?? []
            return Ask(title: "Delete the network \(n?.name ?? "")?", say: "\(n?.regions.count ?? 0) regions, \(g.count) gateways and \(n?.regions.flatMap(\.tunnels).count ?? 0) tunnels go with it. " + people(id) + " This can\u{2019}t be undone, and a new one gets other addresses.",
                       button: "Delete network", type: n?.name)
        case .region(let n, let r):
            let x = f.reading.regions.first { $0.id == r }
            return Ask(title: "Remove the region \(x?.name ?? "")?", say: "Its \(x?.gateways.count ?? 0) gateways and their \(x?.tunnels.count ?? 0) tunnels go with it. People who connect through it are cut off. " + people(n), button: "Remove region", type: x?.name)
        case .gateway(_, _, let g):
            let x = f.reading.gateways.first { $0.id == g }
            return Ask(title: "Remove the gateway \(x?.ip ?? "")?", say: "Its \(x?.tunnels.count ?? 0) tunnels go with it, and people who connect through it are cut off. Its address can\u{2019}t be got back.", button: "Remove gateway")
        case .tunnel(_, let t):
            let x = f.tunnel(t)?.tunnel
            return Ask(title: "Delete the tunnel \(x?.name ?? "")?", say: "What is behind it can\u{2019}t be reached through Check Point any more. If you are connected through it, you are cut off too." + (x?.ha != nil ? " Both of its tunnels go." : ""), button: "Delete tunnel")
        case .route(_, _, let say): return Ask(title: "Delete the route to \(say)?", say: "Those networks are no longer reached through its tunnel.", button: "Delete route")
        case .member(let id):
            let m = f.more.members.first { $0.id == id }
            return Ask(title: "Remove \(m?.name ?? "this member")?", say: "They can no longer connect, and lose their place in \(m?.groups.isEmpty == false ? Wording.and(m?.groups ?? []) : "every group"). To have them back, you invite them again.", button: "Remove member")
        case .group(let id):
            let g = f.more.groups.first { $0.id == id }
            return Ask(title: "Delete the group \(g?.name ?? "")?", say: "Its \(g?.users.count ?? 0) members lose what only this group gave them: \(g?.networks.count ?? 0) networks and \(g?.applications.count ?? 0) applications.", button: "Delete group")
        case .role(let id): return Ask(title: "Delete the role \(f.more.roles.first { $0.id == id }?.name ?? "")?", say: "Members who have it lose what it allowed.", button: "Delete role")
        case .address(let id), .service(let id), .urls(let id):
            let all = f.more.addresses + f.more.services + f.more.urls, used = f.more.uses[id] ?? ""
            return Ask(title: "Delete \(all.first { $0.id == id }?.name ?? "it")?", say: used.isEmpty ? "No rule that Tunnels read uses it." : "It is used in \(used). Check Point may refuse to delete it until it isn\u{2019}t.", button: "Delete")
        }
    }

    public func plan(_ f: SASEFacts) throws -> SASEPlan {
        func one(_ title: String, _ c: SASECall) -> SASEPlan { .calls(title: title, say: "Deleted", [c], undo: []) }
        switch self {
        case .network(let id): return one("Network \(f.net(id)?.name ?? "")", SASECall("DELETE", "/networks/\(f.kind(id))/\(id)"))
        case .region(let n, let r):
            let name = "Region \(f.reading.regions.first { $0.id == r }?.name ?? "")"
            return one(name, f.kind(n) == "enhanced" ? SASECall("DELETE", "/networks/enhanced/\(n)/regions/\(r)") : SASECall("DELETE", "/networks/standard/\(n)/regions", ["regionId": .string(r)]))
        case .gateway(let n, let r, let g):
            return one("Gateway \(f.reading.gateways.first { $0.id == g }?.ip ?? "")", SASECall("DELETE", "/networks/standard/\(n)/instances", ["regions": [["regionId": .string(r), "instances": [["id": .string(g)]]]]]))
        case .tunnel(let n, let t):
            guard let x = f.tunnel(t), let p = SASEWhat.path(n, x.tunnel, f) else { throw SASEForm.Wrong("", "This tunnel is deleted in the portal.") }
            return one("Tunnel \(x.tunnel.name)", SASECall("DELETE", p))
        case .route(let n, let id, let say): return one("Route to \(say)", SASECall("DELETE", "/networks/enhanced/\(n)/route-table/\(id)"))
        case .member(let id): return one("Member \(f.more.members.first { $0.id == id }?.name ?? "")", SASECall("DELETE", "/users/" + id))
        case .group(let id): return one("Group \(f.more.groups.first { $0.id == id }?.name ?? "")", SASECall("DELETE", "/groups/" + id))
        case .role(let id): return one("Role \(f.more.roles.first { $0.id == id }?.name ?? "")", SASECall("DELETE", "/gum/custom-roles/" + id))
        case .address(let id): return one("Address \(f.more.addresses.first { $0.id == id }?.name ?? "")", SASECall("DELETE", "/objects/addresses/" + id))
        case .service(let id): return one("Service \(f.more.services.first { $0.id == id }?.name ?? "")", SASECall("DELETE", "/objects/services/" + id))
        case .urls(let id): return one("Web addresses \(f.more.urls.first { $0.id == id }?.name ?? "")", SASECall("DELETE", "/objects/custom-urls/" + id))
        }
    }
}
