import Foundation

/// A SASE tenant that Tunnels reads through its maker's MCP server: its
/// regions with their gateways and tunnels, and its ZTNA applications. Tunnels
/// only reads, and has no way to call a tool that isn't in `Tool`.
public struct SASETenant: Codable, Equatable, Identifiable, Sendable {
    /// What its server is.
    public enum Source: Codable, Equatable, Sendable {
        /// A package that was unpacked here.
        case package(MCPPackage)
        /// A command that starts it: "npx -y @chkp/harmony-sase-mcp".
        case command(String)
        /// One that runs somewhere: "https://mcp.example.com/mcp".
        case web(String)
    }

    /// Where Check Point keeps the tenant.
    public enum Region: String, Codable, CaseIterable, Sendable {
        case us, eu, au, `in`
        /// Its addresses are typed.
        case other
        public var name: String {
            switch self {
            case .us: return "United States"
            case .eu: return "Europe"
            case .au: return "Australia"
            case .in: return "India"
            case .other: return "Other addresses"
            }
        }
        /// What stands after the workspace's name.
        public var ending: String { self == .us ? "perimeter81.com" : "\(rawValue).sase.checkpoint.com" }
    }

    /// The tools it may call. Each of them only reads.
    enum Tool: String, CaseIterable { case networks = "list_networks", applications = "list_applications", application = "get_application" }

    public enum Problem: Error, Equatable, Sendable {
        case badName, badWorkspace, badAddress, badWeb, badCommand, noKey
        /// The list was written by a newer version, or can't be read.
        case unreadable
        case package(MCPPackage.Problem)
        /// The unpacked package isn't there any more.
        case packageGone
        case noStart, slow, strange
        /// It runs, and isn't Check Point's SASE server.
        case otherServer
        case keyRefused
        case unreachable
        /// It answers, and takes too long for all of it.
        case late
        case busy
        /// What its API answered.
        case status(Int)
    }

    public var id: UUID
    public var name: String
    public var source: Source
    public var region: Region
    public var workspace: String
    /// Typed, for `.other`.
    public var host: String?
    public var origin: String?
    /// Whether this computer may change it. Off until its owner says so.
    public var changes: Bool?
    /// Whether deleting asks for Touch ID or the password first. On when not said.
    public var guarded: Bool?
    /// The organization it is managed in, together with others. Nil when it is on its own.
    public var organization: String?
    public var canChange: Bool { changes == true }

    public init(id: UUID = UUID(), name: String, source: Source, region: Region = .us, workspace: String = "", host: String? = nil, origin: String? = nil) {
        self.id = id
        self.name = name
        self.source = source
        self.region = region
        self.workspace = workspace
        self.host = host
        self.origin = origin
    }

    /// Where the MCP server asks: "https://api.perimeter81.com/api".
    public var apiAddress: String { region == .other ? host ?? "" : "https://api.\(region.ending)/api" }
    /// The tenant's own address, which is also its portal.
    public var portal: String { region == .other ? origin ?? "" : "https://\(workspace).\(region.ending)" }

    /// The command with a version of Check Point's package, so that the same
    /// one starts each time. Nil when it names one, or runs something else.
    public static func pinned(_ command: String) -> String? {
        command.range(of: #"(?<![^\s"'])\#(package)(?=["'\s]|$)"#, options: .regularExpression).map { command.replacingCharacters(in: $0, with: package + "@" + packageVersion) }
    }
    static let package = "@chkp/harmony-sase-mcp"
    /// The one that this version of Tunnels was tried with.
    public static let packageVersion = "1.3.15"
    public static var command: String { "npx -y \(package)@\(packageVersion)" }

    private static func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// An address over TLS. Plain HTTP only to this computer.
    static func web(_ s: String) -> URL? {
        guard s.count < 500, let c = URLComponents(string: s), let host = c.host, !host.isEmpty, c.user == nil, c.password == nil, let u = c.url else { return nil }
        return c.scheme == "https" || c.scheme == "http" && ["127.0.0.1", "localhost", "[::1]", "::1"].contains(host) ? u : nil
    }

    /// As it is kept, or what is wrong with it.
    public func checked() throws -> SASETenant {
        var t = self
        t.name = Self.clean(name)
        guard !t.name.isEmpty, t.name.count <= 60, !t.name.contains(where: \.isNewline) else { throw Problem.badName }
        if region == .other {
            func address(_ s: String?) throws -> String {
                var a = Self.clean(s ?? "")
                if !a.contains("://") { a = "https://" + a }
                while a.hasSuffix("/") { a.removeLast() }
                guard Self.web(a) != nil else { throw Problem.badAddress }
                return a
            }
            t.host = try address(host)
            t.origin = try address(origin)
            t.workspace = ""
        } else {
            // The whole address may have been pasted.
            var w = Self.clean(workspace).lowercased()
            if let r = w.range(of: "://") { w = String(w[r.upperBound...]) }
            w = String(w.split(separator: "/").first?.split(separator: ".").first ?? "")
            guard !w.isEmpty, w.count <= 63, w.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }), !w.hasPrefix("-") else { throw Problem.badWorkspace }
            (t.workspace, t.host, t.origin) = (w, nil, nil)
        }
        switch source {
        case .package: break
        case .command(let c):
            let c = Self.clean(c)
            guard !SSHConfig.tokenize(c).isEmpty, !c.contains(where: \.isNewline) else { throw Problem.badCommand }
            t.source = .command(c)
        case .web(let a):
            let a = Self.clean(a)
            guard Self.web(a) != nil else { throw Problem.badWeb }
            t.source = .web(a)
        }
        return t
    }

    /// Whether it is another tenant than `old`, going by where it is.
    public func isElsewhere(than old: SASETenant) -> Bool { apiAddress != old.apiAddress || portal != old.portal }

    /// Whether the key has to be typed again: it would go to a place, or to a
    /// command, that `old` didn't give it to. A newer package is chosen as a file.
    public func needsKeyAgain(after old: SASETenant) -> Bool {
        if isElsewhere(than: old) { return true }
        switch (source, old.source) {
        case (.package, _): return false
        case (.command(let a), .command(let b)), (.web(let a), .web(let b)): return a != b
        default: return true
        }
    }

    /// As it is kept in place of `old`: what was allowed for that one stays
    /// only if this is the same tenant. A new key may open another one, and
    /// then none of its networks is known.
    public func inPlace(of old: SASETenant, newKey: Bool, _ now: SASEReading, before: SASEReading?) -> (tenant: SASETenant, same: Bool) {
        let known = before?.networkIDs ?? []
        var t = self
        let same = !isElsewhere(than: old) && (!newKey || !known.isDisjoint(with: now.networkIDs))
        (t.changes, t.guarded, t.organization) = same ? (old.changes, old.guarded, old.organization) : (nil, nil, nil)
        return (t, same)
    }

    // MARK: Its server

    /// What its program is told. It reports its use to Check Point unless it
    /// is told not to, and Tunnels never does such a thing.
    func environment(key: String, node: String?, home: String = NSHomeDirectory()) -> [String: String] {
        let folder = node.map { ($0 as NSString).deletingLastPathComponent + ":" } ?? ""
        return ["API_KEY": key, "MANAGEMENT_HOST": apiAddress, "ORIGIN": portal, "TELEMETRY_DISABLED": "true", "NO_TELEMETRY": "true", "MCP_TRANSPORT_TYPE": "stdio",
                "HOME": home, "PATH": folder + "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                "TMPDIR": FileManager.default.temporaryDirectory.path, "LANG": "en_US.UTF-8"]
    }

    /// The same for one at a web address.
    public func headers(key: String) -> [String: String] { ["API-KEY": key, "MANAGEMENT-HOST": apiAddress, "ORIGIN": portal] }

    /// `web` reaches one that runs somewhere. Blocks.
    func wire(key: String, packages: URL = MCPPackage.folder, web: (URL, [String: String]) -> MCPWire) throws -> MCPWire {
        switch source {
        case .package(let p):
            guard p.isHere(packages) else { throw Problem.packageGone }
            let node: String
            do { node = try MCPPackage.node() } catch let e as MCPPackage.Problem { throw Problem.package(e) }
            let first = p.place(packages).appendingPathComponent(p.arguments[0]).path
            return try MCPProgram(node, [first] + p.arguments.dropFirst(), environment: environment(key: key, node: node))
        case .command(let c):
            let words = SSHConfig.tokenize(c), node = try? MCPPackage.node()
            guard let w = words.first else { throw Problem.badCommand }
            let e = environment(key: key, node: node), name = SSHConfig.expandTilde(w, home: NSHomeDirectory())
            let places = name.contains("/") ? [name] : (e["PATH"] ?? "").split(separator: ":").map { "\($0)/\(name)" }
            guard let path = places.first(where: { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) }) else { throw Problem.badCommand }
            return try MCPProgram(path, Array(words.dropFirst()), environment: e)
        case .web(let a):
            guard let u = Self.web(a) else { throw Problem.badWeb }
            return web(u, headers(key: key))
        }
    }

    /// Everything that is shown of it. `known` has the applications' details
    /// from before, which are asked again only when they are old. Those that
    /// can't be had within `details` seconds are left for the next time. Blocks.
    public func read(key: String, version: String, known: SASEReading? = nil, packages: URL = MCPPackage.folder, details: TimeInterval = 120, web: (URL, [String: String]) -> MCPWire) throws -> SASEReading {
        guard !key.isEmpty else { throw Problem.noKey }
        do {
            // The first start of a command may have to fetch it.
            var start: TimeInterval = 30
            if case .command = source { start = 120 }
            let c = try MCPClient(wire(key: key, packages: packages, web: web), version: version, timeout: start)
            guard c.tools.contains(Tool.networks.rawValue), c.tools.contains(Tool.applications.rawValue) else { throw Problem.otherServer }
            var r = try SASEReading(networks: c.call(Tool.networks.rawValue), applications: c.call(Tool.applications.rawValue))
            let before = Dictionary((known?.applications ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let end = Date().addingTimeInterval(details)
            for i in r.applications.indices {
                if let b = before[r.applications[i].id], b.isDetailed { r.applications[i].takeDetails(of: b); continue }
                // A slow tenant shows its list without the rest of them.
                guard c.tools.contains(Tool.application.rawValue), i < 200, end.timeIntervalSinceNow > 0, let d = try? c.call(Tool.application.rawValue, ["application_id": r.applications[i].id], timeout: 15) else { continue }
                r.applications[i].details(d)
            }
            return r
        } catch { throw Self.problem(error) }
    }

    static func problem(_ e: Error) -> Problem {
        if let p = e as? Problem { return p }
        switch e as? MCPClient.Problem {
        case .noStart?, .gone?: return .noStart
        case .slow?: return .slow
        case .status(let s)?: return s == 401 || s == 403 ? .keyRefused : .status(s)
        case .tool(let words)?: return said(words)
        default: return .strange
        }
    }

    /// Check Point's server says "API request failed: 401 - …", or what its
    /// network library says. Only what kind of failure it is goes on from here.
    private static func said(_ words: String) -> Problem {
        if let r = words.range(of: #"failed: \d{3}"#, options: .regularExpression), let s = Int(words[r].suffix(3)) {
            return s == 401 || s == 403 ? .keyRefused : s == 429 ? .busy : .status(s)
        }
        let network = ["ENOTFOUND", "ECONNREFUSED", "ETIMEDOUT", "ECONNRESET", "EHOSTUNREACH", "ENETUNREACH", "EAI_AGAIN", "socket hang up", "certificate", "timeout"]
        return network.contains { words.contains($0) } ? .unreachable : .strange
    }
}

/// What a tenant said. Only the fields that are shown are taken over: its
/// answers also hold tokens and user names that set up its tunnels.
public struct SASEReading: Codable, Equatable, Sendable {
    /// "Phase 1", "AES-256, SHA-256, DH group 14, renewed after 8 h".
    public struct Fact: Codable, Equatable, Identifiable, Sendable {
        public var name: String, value: String
        public var id: String { name }
    }
    public struct Tunnel: Codable, Equatable, Identifiable, Sendable {
        public var id: String, name: String
        /// As it says: ipsec, openvpn, connector, wireguard.
        public var kind: String
        /// The networks behind it.
        public var leads: [String]
        /// How it is set up. Not in a reading that an earlier version kept.
        public var facts: [Fact]?
        /// Nil when nothing says it: the MCP doesn't.
        public var status: Gateway.Status?
        /// What names the pair, for one of two tunnels that stand in for each other.
        public var ha: String?
    }
    public struct Gateway: Codable, Equatable, Identifiable, Sendable {
        public enum Status: String, Codable, Sendable { case ok, failed, unknown }
        public var id: String, ip: String, name: String
        /// It doesn't say it of every gateway.
        public var status: Status
        public var tunnels: [Tunnel]
        /// Since Tunnels saw it fail.
        public var failedSince: Date?
    }
    public struct Region: Codable, Equatable, Identifiable, Sendable {
        public var id: String, name: String
        /// The network it is on, and that one's addresses.
        public var network: String, subnet: String
        /// Not in a reading that an earlier version kept.
        public var networkID: String?
        public var gateways: [Gateway]
        /// Those of an enhanced network, which has no gateways of its own to show.
        public var loose: [Tunnel]?
        public var tunnels: [Tunnel] { gateways.flatMap(\.tunnels) + (loose ?? []) }
        public var failed: Int { gateways.filter { $0.status == .failed }.count }
        /// The worst of its gateways. Nil without one.
        public var status: Gateway.Status? {
            gateways.isEmpty ? nil : failed > 0 ? .failed : gateways.contains { $0.status == .unknown } ? .unknown : .ok
        }
    }
    public struct Application: Codable, Equatable, Identifiable, Sendable {
        public var id: String, name: String
        /// https, http, ssh, rdp or vnc.
        public var kind: String
        /// Its address inside.
        public var address: String
        public var on: Bool
        public var network: String, subnet: String
        public var policy: String?
        /// Who may open it. Nil until its details were read.
        public var groups: [String]?
        /// Its name at Check Point, where the browser reaches it without a VPN.
        public var outside: String?
        public var isDetailed: Bool { groups != nil }
        public var link: URL? { outside.flatMap { URL(string: "https://\($0)/") } }

        mutating func takeDetails(of b: Application) { (groups, outside, policy, subnet) = (b.groups, b.outside, policy ?? b.policy, subnet.isEmpty ? b.subnet : subnet) }

        mutating func details(_ d: Data) {
            guard let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any], SASEReading.line(m["id"]) == id else { return }
            groups = (m["groups"] as? [[String: Any]] ?? []).map { SASEReading.line($0["name"]) }.filter { !$0.isEmpty }
            policy = (m["policy"] as? [String: Any]).map { SASEReading.line($0["name"]) }.flatMap { $0.isEmpty ? nil : $0 }
            let n = SASEReading.line(m["fqdn"]).lowercased()
            outside = SASEReading.isName(n) ? n : nil
            if let s = (m["network"] as? [String: Any])?["subnet"] { subnet = SASEReading.line(s) }
        }
    }

    public var regions: [Region]
    public var applications: [Application]
    /// More than it listed.
    public var unlisted: Int

    public init(regions: [Region], applications: [Application], unlisted: Int = 0) {
        self.regions = regions
        self.applications = applications
        self.unlisted = unlisted
    }

    /// One short line of it.
    static func line(_ v: Any?) -> String {
        guard let s = v as? String ?? (v as? NSNumber)?.stringValue else { return "" }
        return String(String.UnicodeScalarView(s.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) && !CharacterSet.newlines.contains($0) }).prefix(200))
    }

    static func isName(_ s: String) -> Bool {
        s.contains(".") && s.count <= 253 && !s.hasPrefix(".") && !s.hasPrefix("-") && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == ".") }
    }

    init(networks: Data, applications: Data) throws {
        func list(_ d: Data) throws -> (rows: [[String: Any]], all: Int?) {
            let o = try? JSONSerialization.jsonObject(with: d)
            if let l = o as? [[String: Any]] { return (l, nil) }
            guard let m = o as? [String: Any], let l = m["data"] as? [[String: Any]] else { throw SASETenant.Problem.strange }
            return (l, (m["itemsTotal"] as? NSNumber).map { min(max($0.intValue, 0), 1_000_000) })
        }
        let line = Self.line
        var subnets: [String: String] = [:]
        regions = try list(networks).rows.flatMap { n -> [Region] in
            let id = line(n["id"]), name = line(n["name"]), subnet = line(n["subnet"])
            subnets[id] = subnet
            return (n["regions"] as? [[String: Any]] ?? []).map { r in
                Region(id: line(r["id"]), name: line(r["name"]), network: name, subnet: subnet, networkID: id, gateways: (r["instances"] as? [[String: Any]] ?? []).map { g in
                    Gateway(id: line(g["id"]), ip: line(g["ip"]), name: line(g["dns"]), status: (g["statusFailed"] as? NSNumber).map { $0.boolValue ? .failed : .ok } ?? .unknown,
                            tunnels: (g["tunnels"] as? [[String: Any]] ?? []).map { t in
                                let leads = (t["rightSubnets"] ?? t["leftAllowedIP"]) as? [Any] ?? []
                                return Tunnel(id: line(t["id"]), name: line(t["interfaceName"]), kind: line(t["type"]).lowercased(), leads: leads.map(line).filter { !$0.isEmpty }, facts: Self.facts(t),
                                              ha: (t["isHA"] as? NSNumber)?.boolValue == true || t["haTunnelID"] != nil || t["haTunnelId"] != nil ? line(t["haTunnelID"] ?? t["haTunnelId"]) : nil)
                            })
                })
            }
        }
        let a = try list(applications)
        self.applications = a.rows.map { m in
            // The list has the plain value; the details wrap it.
            func value(_ v: Any?) -> String { line((v as? [String: Any])?["value"] ?? v) }
            let host = value(m["host"]), port = value(m["port"]), n = m["network"] as? [String: Any], policy = line((m["policy"] as? [String: Any])?["name"])
            return Application(id: line(m["id"]), name: line(m["name"]), kind: line(m["type"]).lowercased(), address: port.isEmpty ? host : "\(host):\(port)", on: (m["enabled"] as? NSNumber)?.boolValue ?? true,
                               network: line(n?["name"]), subnet: subnets[line(n?["id"])] ?? "", policy: policy.isEmpty ? nil : policy)
        }
        unlisted = max(0, (a.all ?? 0) - self.applications.count)
        regions = Self.apart(regions, \.id)
        self.applications = Self.apart(self.applications, \.id)
    }

    /// How a tunnel is set up: only what is named here. Beside it stand its
    /// passphrase, its user name, where its keys are and a token.
    static func facts(_ t: [String: Any]) -> [Fact] {
        var out: [Fact] = []
        func add(_ name: String, _ value: String) { if !value.isEmpty { out.append(Fact(name: name, value: value)) } }
        func list(_ v: Any?) -> String {
            let l = (v as? [Any] ?? []).map(line).filter { !$0.isEmpty }
            return l == ["0.0.0.0/0"] ? "Everything (0.0.0.0/0)" : l.joined(separator: ", ")
        }
        /// "8h" is "8 h".
        func time(_ v: Any?) -> String {
            let s = line(v), n = s.prefix { $0.isNumber }
            return n.isEmpty || n.count == s.count ? s : n + " " + s.dropFirst(n.count)
        }
        func phase(_ v: Any?, _ renewed: Any?) -> String {
            guard let p = v as? [String: Any] else { return "" }
            func names(_ k: String) -> [String] {
                (p[k] as? [Any] ?? []).map { a in
                    let s = line(a)
                    for x in ["aes", "sha"] where s.lowercased().hasPrefix(x) && s.dropFirst(3).first?.isNumber == true { return x.uppercased() + "-" + s.dropFirst(3) }
                    return k == "dh" ? "DH group " + s : k == "keyExchangeMethod" ? "DH " + s : s
                }
            }
            let after = time(renewed)
            return (names("encryption") + names("auth") + names("dh") + names("keyExchangeMethod") + (after.isEmpty ? [] : ["renewed after " + after])).joined(separator: ", ")
        }
        func day(_ v: Any?) -> String {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let d = f.date(from: line(v)) else { return "" }
            let o = DateFormatter()
            (o.dateStyle, o.timeStyle) = (.medium, .none)
            return o.string(from: d)
        }
        add("Networks there", list(t["rightSubnets"] ?? t["leftAllowedIP"]))
        add("Networks at Check Point", list(t["leftSubnets"]))
        let end = line(t["right"] ?? t["leftEndpoint"])
        add("Other end", end == "0.0.0.0" ? "Any address" : end)
        add("ID of the other end", line(t["rightID"]))
        let sign = line(t["authType"])
        add("Signs in with", sign == "psk" ? "Pre-shared key" : sign)
        let ike = line(t["keyExchange"])
        add("Key exchange", ike.lowercased().hasPrefix("ikev") ? "IKEv" + ike.dropFirst(4) : ike)
        add("Phase 1", phase(t["phase1"], t["ikeLifeTime"]))
        add("Phase 2", phase(t["phase2"], t["lifetime"]))
        let every = time(t["dpdDelay"]), out2 = time(t["dpdTimeout"]), then = line(t["dpdAction"])
        if !every.isEmpty { add("Looks for the other end", "Every \(every)" + (out2.isEmpty ? "" : ", for \(out2)") + (then.isEmpty ? "" : ", then: \(then)")) }
        if let ha = t["isHA"] as? NSNumber { add("High availability", ha.boolValue ? "On" : "Off") }
        add("Created", day(t["createdAt"]))
        add("Last changed", day(t["updatedAt"]))
        return out
    }

    /// Each id once, as the page needs it.
    private static func apart<T>(_ l: [T], _ id: (T) -> String) -> [T] {
        var seen: Set<String> = []
        return l.filter { !id($0).isEmpty && seen.insert(id($0)).inserted }
    }

    public var gateways: [Gateway] { regions.flatMap(\.gateways) }
    public var failed: Int { regions.reduce(0) { $0 + $1.failed } }

    /// Gateways that it says nothing about.
    public var unreported: Int { gateways.filter { $0.status == .unknown }.count }

    /// Those with a failed gateway first.
    public var byNeed: [Region] { regions.filter { $0.failed > 0 } + regions.filter { $0.failed == 0 } }

    /// A network with its regions.
    public struct Network: Equatable, Identifiable, Sendable {
        public var id: String, name: String, subnet: String, regions: [Region]
        public var failed: Int { regions.reduce(0) { $0 + $1.failed } }
        public var unreported: Int { regions.reduce(0) { $0 + $1.gateways.filter { $0.status == .unknown }.count } }
        public var gateways: [Gateway] { regions.flatMap(\.gateways) }
        public var tunnels: [Tunnel] { regions.flatMap(\.tunnels) }
        public var down: Int { tunnels.filter { $0.status == .failed }.count }
    }

    /// The networks, those with a failed gateway first, and so are the
    /// regions in each. Otherwise as the tenant has them.
    public var byNetwork: [Network] {
        var all: [Network] = []
        for r in byNeed {
            let id = r.networkID ?? r.network + "\n" + r.subnet
            if let i = all.firstIndex(where: { $0.id == id }) { all[i].regions.append(r) }
            else { all.append(Network(id: id, name: r.network, subnet: r.subnet, regions: [r])) }
        }
        return all
    }

    /// Keeps since when a gateway has failed, and the details of an
    /// application that could not be read this time.
    public func after(_ before: SASEReading?, now: Date) -> SASEReading {
        let since = Dictionary((before?.gateways ?? []).compactMap { g in g.failedSince.map { (g.id, $0) } }, uniquingKeysWith: { a, _ in a })
        var r = self
        for i in r.regions.indices {
            for j in r.regions[i].gateways.indices where r.regions[i].gateways[j].status == .failed {
                r.regions[i].gateways[j].failedSince = since[r.regions[i].gateways[j].id] ?? now
            }
        }
        let known = Dictionary((before?.applications ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in r.applications.indices where !r.applications[i].isDetailed {
            if let b = known[r.applications[i].id], b.isDetailed { r.applications[i].takeDetails(of: b) }
        }
        return r
    }

    /// Of its networks, by which a tenant is known again.
    var networkIDs: Set<String> { Set(regions.map { $0.networkID ?? $0.network }.filter { !$0.isEmpty }) }

    /// The OpenVPN tunnels that a network of Tunnels can be.
    public var openVPN: [(region: Region, gateway: Gateway, tunnel: Tunnel)] {
        regions.flatMap { r in r.gateways.flatMap { g in g.tunnels.filter { $0.kind == "openvpn" }.map { (r, g, $0) } } }
    }

    /// The one that a network connects to, going by its server: "203.0.113.20:1194, UDP".
    public func tunnel(of server: String) -> String? {
        let host = (server.split(separator: ",").first.map(String.init) ?? server).lowercased()
        let at = openVPN.filter { t in [t.gateway.ip, t.gateway.name.lowercased()].contains { !$0.isEmpty && (host == $0 || host.hasPrefix($0 + ":")) } }
        return at.count == 1 ? at[0].tunnel.id : nil
    }
}

/// The tenants and what each said last. The keys are not in it.
public struct SASEBook: Codable, Equatable, Sendable {
    public struct Last: Codable, Equatable, Sendable {
        public var reading: SASEReading
        public var at: Date
        public init(reading: SASEReading, at: Date) { self.reading = reading; self.at = at }
    }
    public var tenants: [SASETenant] = []
    /// By the tenant's id.
    public var last: [String: Last] = [:]
    public init() {}

    public static var url: URL { AppPaths.directory.appendingPathComponent("sase.json") }

    /// Nil when there is a file that can't be read: it is not written over.
    public static func load(_ url: URL = SASEBook.url) -> SASEBook? {
        guard FileManager.default.fileExists(atPath: url.path) else { return SASEBook() }
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(SASEBook.self, from: $0) }
    }

    public func save(_ url: URL = SASEBook.url) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        try AppPaths.writePrivate(try e.encode(self), to: url)
    }

    public mutating func remove(_ id: UUID) {
        tenants.removeAll { $0.id == id }
        last[id.uuidString] = nil
        settle()
    }

    /// The packages that are in use.
    public var packages: Set<String> { Set(tenants.compactMap { if case .package(let p) = $0.source { return p.id }; return nil }) }
}

/// How often a tenant is read.
public enum SASEPace {
    /// While its page shows, and while it doesn't.
    public static func every(shown: Bool) -> TimeInterval { shown ? 60 : 300 }
    /// After so many failures. A refused key waits for a new one.
    public static func wait(failures: Int) -> TimeInterval { min(900, 60 * pow(2, Double(max(0, failures - 1)))) }
    /// The applications' details are asked again after so long.
    public static let details: TimeInterval = 900
}

extension Wording {
    /// Beside Connect in the sidebar: "2 connected", networks and computers alike.
    public static func connected(networks: Int, computers: Int) -> String { networks + computers == 0 ? "" : "\(networks + computers) connected" }

    public static func sase(_ e: Error) -> String {
        switch e as? SASETenant.Problem {
        case .badName?: return "Give the tenant a name."
        case .badWorkspace?: return "Type the workspace's name, such as example. You see it in the SASE portal, under Dashboard."
        case .badAddress?: return "Type both addresses, such as https://api.example.com/api and https://example.example.com."
        case .badWeb?: return "Type an address that starts with https://. Only one on \(here) may use http://."
        case .badCommand?: return "That command isn\u{2019}t on \(here)."
        case .noKey?: return "Type the API key. You make one in the SASE portal: Settings, API Support."
        case .unreadable?: return "The list of SASE tenants can\u{2019}t be read. A newer Tunnels may have written it. Nothing was changed."
        case .package(let p)?: return sase(p)
        case .packageGone?: return "The package is no longer on \(here). Choose the file again."
        case .noStart?: return "The MCP server ended before it answered."
        case .slow?: return "The MCP server didn\u{2019}t answer in time."
        case .otherServer?: return "This MCP server isn\u{2019}t the one for Check Point SASE, so Tunnels can\u{2019}t read it."
        case .keyRefused?: return "The API key was refused. It may have expired."
        case .unreachable?: return "Check Point can\u{2019}t be reached from here."
        case .late?: return "Check Point answers too slowly to read all of it now."
        case .busy?: return "Check Point asks to wait before the next reading."
        case .status(let s)?: return "Check Point answered with an error (\(s)). Check where it is hosted, and the workspace."
        case .strange?: return "Its answer can\u{2019}t be read."
        case nil: return (e as? MCPPackage.Problem).map { sase($0) } ?? "That didn\u{2019}t work."
        }
    }

    private static func sase(_ p: MCPPackage.Problem) -> String {
        switch p {
        case .unreadable: return "That file isn\u{2019}t an MCP package (.mcpb)."
        case .tooBig: return "That package is too big."
        case .notNode: return "That package doesn\u{2019}t run with Node.js, so Tunnels can\u{2019}t use it."
        case .notSASE(let n): return "\(n) isn\u{2019}t the package for Check Point SASE. That is the one Tunnels can read."
        case .noNode: return "The package needs Node.js \(MCPPackage.oldestNode) or later, and \(here) has none. Install it from nodejs.org, then try again."
        case .oldNode(let v): return "The package needs Node.js \(MCPPackage.oldestNode) or later. \(here.prefix(1).uppercased() + here.dropFirst()) has \(v)."
        case .notSaved: return "The package could not be saved on \(here)."
        }
    }

    /// "IPsec to 10.40.1.0/24 and 10.40.20.0/24"
    public static func saseTunnel(_ t: SASEReading.Tunnel) -> String {
        let kinds = ["ipsec": "IPsec", "openvpn": "OpenVPN", "wireguard": "WireGuard", "connector": "SASE connector"]
        let kind = kinds[t.kind] ?? (t.kind.isEmpty ? "Tunnel" : t.kind)
        guard !t.leads.isEmpty else { return kind }
        return "\(kind) to " + (t.leads.count > 4 ? "\(t.leads.count) networks" : and(t.leads))
    }

    /// "HTTPS, 10.40.20.42:3000"
    public static func saseApplication(_ a: SASEReading.Application) -> String { [a.kind.uppercased(), a.address].filter { !$0.isEmpty }.joined(separator: ", ") }

    public static func saseUsers(_ a: SASEReading.Application) -> String {
        guard let g = a.groups else { return "Not read yet" }
        return g.isEmpty ? "Nobody yet" : g.joined(separator: ", ")
    }

    /// Beside a network's name: "3 regions, 1 not reported".
    public static func saseNetwork(_ n: SASEReading.Network) -> String {
        let c = n.regions.count == 1 ? "1 region" : "\(n.regions.count) regions"
        return n.failed > 0 ? "\(c), \(n.failed) failed" : n.unreported > 0 ? "\(c), \(n.unreported) not reported" : n.regions.contains { $0.status == .ok } ? "\(c), all OK" : c
    }

    /// Beside the page's title.
    public static func saseRegions(_ readings: [SASEReading], tenants: Int, needKey: Int) -> String {
        let failed = readings.reduce(0) { $0 + $1.failed }
        func n(_ c: Int, _ w: String) -> String { c == 1 ? "1 \(w)" : "\(c) \(w)s" }
        var bad: [String] = []
        if failed > 0 { bad.append("\(n(failed, "gateway")) failed") }
        if needKey > 0 { bad.append(needKey == 1 ? "1 tenant needs a key" : "\(needKey) tenants need a key") }
        if !bad.isEmpty { return bad.joined(separator: ", ") }
        let networks = readings.reduce(0) { $0 + $1.byNetwork.count }
        // Six tabs stand beside it, so it is short: the rest is in the rows.
        return few(tenants, readings.isEmpty ? nil : n(networks, "network"))
    }

    public static func saseApplications(_ readings: [SASEReading], tenants: Int) -> String {
        let a = readings.reduce(0) { $0 + $1.applications.count + $1.unlisted }
        return few(tenants, readings.isEmpty ? nil : a == 1 ? "1 application" : "\(a) applications")
    }
    /// One tenant needs no count once there is something to say about it.
    private static func few(_ tenants: Int, _ what: String?) -> String {
        let t = tenants == 1 ? "1 tenant" : "\(tenants) tenants"
        return what.map { tenants == 1 ? $0 : t + ", " + $0 } ?? t
    }

    /// "It works: 3 regions, 3 gateways, 4 applications"
    public static func saseWorks(_ r: SASEReading) -> String {
        func n(_ c: Int, _ w: String) -> String { c == 1 ? "1 \(w)" : "\(c) \(w)s" }
        return "It works: \(n(r.regions.count, "region")), \(n(r.gateways.count, "gateway")), \(n(r.applications.count + r.unlisted, "application"))"
    }
}
