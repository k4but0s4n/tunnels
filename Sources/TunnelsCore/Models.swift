import Foundation

/// The three kinds of forward one SSH connection can carry.
public enum ForwardKind: String, Codable, CaseIterable, Sendable {
    /// `-L local_port:target_host:target_port`
    case local
    /// `-R [bind:]server_port:target_host:target_port`
    case remote
    /// `-D local_port` (SOCKS proxy)
    case dynamic
}

/// How a local forward opens in the browser.
public enum WebScheme: String, Codable, CaseIterable, Sendable {
    case https, http
    /// Not a website (a database, ssh, …): no Open button.
    case none
}

public struct Forward: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var kind: ForwardKind
    /// Local and SOCKS: the port on this Mac. Reverse: the port on the server.
    public var listenPort: Int
    /// Reverse only: the address the server listens on. `nil` or `localhost`
    /// means the server's loopback only (the safe default).
    public var bindAddress: String?
    /// Where the traffic goes. Seen from the server for a local forward, from
    /// this Mac for a reverse forward. Unused for SOCKS.
    public var targetHost: String
    public var targetPort: Int
    /// Local forwards: how it opens in the browser. `nil` means guessed from
    /// the port (see `webScheme`).
    public var web: WebScheme?
    /// Reverse only: the public address this forward is shared at, through
    /// the person's own server (see `Share`). Shown and copied; ssh never
    /// sees it.
    public var publicURL: String?
    /// Local forwards: what listens at the target, as the server named it
    /// ("postgres", "node"). Picks the app it opens in (`OpenWith`).
    public var service: String?
    /// Local forwards to a Docker container's published port: the
    /// container's name. When it comes back on another port, the forward
    /// follows it (`DockerFollow`).
    public var container: String?
    /// Web forwards: the path opened in the browser, such as "/d/home".
    public var openPath: String?
    /// A name for the forward on its card ("Grafana").
    public var label: String?
    /// Local forwards: opened at `NAME.localhost` instead of
    /// localhost:PORT (see `LocalNames`).
    public var localName: String?
    /// Local forwards: a Unix socket on the server instead of a host and
    /// port, such as /var/run/docker.sock.
    public var targetSocket: String?

    public init(id: UUID = UUID(), kind: ForwardKind, listenPort: Int, bindAddress: String? = nil,
                targetHost: String = "localhost", targetPort: Int = 0, web: WebScheme? = nil, publicURL: String? = nil,
                service: String? = nil, container: String? = nil, openPath: String? = nil,
                label: String? = nil, localName: String? = nil, targetSocket: String? = nil) {
        self.id = id
        self.kind = kind
        self.listenPort = listenPort
        self.bindAddress = bindAddress
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.web = web
        self.publicURL = publicURL
        self.service = service
        self.container = container
        self.openPath = openPath
        self.label = label
        self.localName = localName
        self.targetSocket = targetSocket
    }

    /// Ports that are almost never a web page.
    static let notWebPorts: Set<Int> = [21, 22, 25, 53, 110, 143, 389, 445, 465, 587, 993, 995, 1433, 1521, 5433,
                                        2049, 3306, 3389, 5432, 5672, 5900, 6379, 9042, 9092, 11211, 27017]

    /// A guess from the port numbers: 443, 8443, 9443… are https; database
    /// and mail ports are not web pages; anything else is http.
    public static func guessWeb(port: Int, targetPort: Int) -> WebScheme {
        let ports = [targetPort, port].filter { $0 > 0 }
        if ports.contains(where: { $0 % 1000 == 443 || $0 == 443 }) { return .https }
        if ports.contains(where: { notWebPorts.contains($0) }) { return .none }
        return .http
    }

    /// How this forward opens in the browser; `.none` for reverse and SOCKS.
    public var webScheme: WebScheme {
        guard kind == .local, listenPort > 0 else { return .none }
        return web ?? Self.guessWeb(port: listenPort, targetPort: targetPort)
    }

    /// The address to open on this Mac, such as https://localhost:9443.
    public var localURL: URL? {
        let s = webScheme
        guard s != .none else { return nil }
        return URL(string: "\(s.rawValue)://localhost:\(listenPort)" + Self.cleanPath(openPath))
    }

    /// "" for no path, else one starting with "/".
    public static func cleanPath(_ p: String?) -> String {
        guard let t = p?.trimmingCharacters(in: .whitespaces), !t.isEmpty, t != "/" else { return "" }
        let path = t.hasPrefix("/") ? t : "/" + t
        // Only a path: nothing that could change the host.
        guard !path.hasPrefix("//"), !path.contains(where: { $0.isWhitespace || $0 == "@" || $0 == "\\" }) else { return "" }
        return path
    }

    public static func local(_ port: Int, to host: String = "localhost", _ targetPort: Int) -> Forward {
        Forward(kind: .local, listenPort: port, targetHost: host, targetPort: targetPort)
    }
    public static func remote(_ serverPort: Int, to host: String = "localhost", _ targetPort: Int, bind: String? = nil) -> Forward {
        Forward(kind: .remote, listenPort: serverPort, bindAddress: bind, targetHost: host, targetPort: targetPort)
    }
    public static func socks(_ port: Int) -> Forward {
        Forward(kind: .dynamic, listenPort: port, targetHost: "", targetPort: 0)
    }

    /// True when a reverse forward asks the server for an address other than
    /// its loopback (needs `GatewayPorts` on the server).
    public var needsGatewayPorts: Bool {
        guard kind == .remote, let b = bindAddress?.trimmingCharacters(in: .whitespaces), !b.isEmpty else { return false }
        return !["localhost", "127.0.0.1", "::1"].contains(b.lowercased())
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, listenPort, bindAddress, targetHost, targetPort, web, publicURL, service, container, openPath
        case label, localName, targetSocket
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(ForwardKind.self, forKey: .kind)
        listenPort = try c.decode(Int.self, forKey: .listenPort)
        bindAddress = try c.decodeIfPresent(String.self, forKey: .bindAddress)
        targetHost = try c.decodeIfPresent(String.self, forKey: .targetHost) ?? "localhost"
        targetPort = try c.decodeIfPresent(Int.self, forKey: .targetPort) ?? 0
        web = try c.decodeIfPresent(WebScheme.self, forKey: .web)
        publicURL = try c.decodeIfPresent(String.self, forKey: .publicURL)
        service = try c.decodeIfPresent(String.self, forKey: .service)
        container = try c.decodeIfPresent(String.self, forKey: .container)
        openPath = try c.decodeIfPresent(String.self, forKey: .openPath)
        label = try c.decodeIfPresent(String.self, forKey: .label)
        localName = try c.decodeIfPresent(String.self, forKey: .localName)
        targetSocket = try c.decodeIfPresent(String.self, forKey: .targetSocket)
    }

    /// A `localName` as it may be used: lowercase letters, digits and
    /// hyphens, 1 to 63 of them, not starting or ending with a hyphen.
    public static func isValidLocalName(_ n: String) -> Bool {
        let ok = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        return (1...63).contains(n.count) && n.allSatisfy(ok.contains) && !n.hasPrefix("-") && !n.hasSuffix("-")
    }

    /// A socket path ssh can take after `-L PORT:`: absolute, no ":" and no
    /// spaces, short enough for a socket.
    public static func isValidSocketPath(_ p: String) -> Bool {
        p.hasPrefix("/") && p.count < 104 && !p.contains(":") && !p.contains(where: { $0.isWhitespace || $0 == "\0" })
    }
}

/// An optional check that the service behind a local forward answers,
/// through the tunnel, while the tunnel is up.
public struct HealthCheck: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// The port on this Mac accepts a connection and the server end
        /// does not close it at once.
        case port
        /// An HTTP(S) request gets an answer that is not a server error (5xx).
        case web
    }
    public var kind: Kind
    /// The port on this Mac (a local forward's port).
    public var port: Int
    /// For `.web`: the path to ask for, such as "/" or "/health".
    public var path: String
    /// For `.web`: https or http.
    public var https: Bool

    public init(kind: Kind, port: Int, path: String = "/", https: Bool = false) {
        self.kind = kind
        self.port = port
        self.path = path
        self.https = https
    }

    /// The address a `.web` check asks for.
    public var url: URL? {
        var p = path.trimmingCharacters(in: .whitespaces)
        if p.isEmpty { p = "/" }
        if !p.hasPrefix("/") { p = "/" + p }
        return URL(string: "\(https ? "https" : "http")://localhost:\(port)\(p)")
    }

    /// "https://localhost:9443/health answers" or "port 5433 answers".
    public var summary: String {
        switch kind {
        case .port: return "port \(port) answers"
        case .web: return "\(url?.absoluteString ?? "localhost:\(port)") answers"
        }
    }

    enum CodingKeys: String, CodingKey { case kind, port, path, https }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .port
        port = try c.decode(Int.self, forKey: .port)
        path = try c.decodeIfPresent(String.self, forKey: .path) ?? "/"
        https = try c.decodeIfPresent(Bool.self, forKey: .https) ?? false
    }
}

/// Run a tunnel only on some networks, or never on some: "only at home",
/// "not at the office". Networks are Wi-Fi names (SSIDs), compared exactly.
/// A wired or unknown network has no name: it matches no entry, so "only on"
/// holds the tunnel there and "not on" runs it.
public struct NetworkRule: Codable, Hashable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        /// Run only while on one of `networks`.
        case onlyOn
        /// Run everywhere except on `networks`.
        case notOn
    }
    public var mode: Mode
    public var networks: [String]

    public init(mode: Mode, networks: [String]) {
        self.mode = mode
        self.networks = networks.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// True when the tunnel may run on `current` (nil: no Wi-Fi name known).
    public func allows(_ current: String?) -> Bool {
        let onListed = current.map { c in networks.contains(c) } ?? false
        return mode == .onlyOn ? onListed : !onListed
    }

    /// The rule as one line a person can type: "only Home, Studio" or "not Cafe".
    public var text: String { (mode == .onlyOn ? "only " : "not ") + networks.joined(separator: ", ") }

    /// Reads `text`. A bare list means "only". Empty, "any" or "off" mean no rule.
    public static func parse(_ text: String) -> NetworkRule? {
        var s = text.trimmingCharacters(in: .whitespaces)
        let lower = s.lowercased()
        if s.isEmpty || lower == "any" || lower == "off" { return nil }
        var mode = Mode.onlyOn
        for (word, m) in [("only ", Mode.onlyOn), ("not ", Mode.notOn)] where lower.hasPrefix(word) {
            mode = m
            s = String(s.dropFirst(word.count))
        }
        let rule = NetworkRule(mode: mode, networks: s.split(separator: ",").map(String.init))
        return rule.networks.isEmpty ? nil : rule
    }

    enum CodingKeys: String, CodingKey { case mode, networks }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(mode: try c.decodeIfPresent(Mode.self, forKey: .mode) ?? .onlyOn,
                  networks: try c.decodeIfPresent([String].self, forKey: .networks) ?? [])
    }
}

/// Connect only while something uses the tunnel: Tunnels listens on the
/// tunnel's ports itself, starts ssh on the first connection, and stops it
/// after `idleMinutes` with no connection open. Fewer idle connections means
/// fewer logins and nothing held open for nothing.
public struct OnDemand: Codable, Hashable, Sendable {
    public static let defaultIdleMinutes = 10
    public var idleMinutes: Int

    public init(idleMinutes: Int = OnDemand.defaultIdleMinutes) {
        self.idleMinutes = max(1, idleMinutes)
    }

    enum CodingKeys: String, CodingKey { case idleMinutes }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(idleMinutes: try c.decodeIfPresent(Int.self, forKey: .idleMinutes) ?? Self.defaultIdleMinutes)
    }
}

/// An optional intermediate server (`ProxyJump`), with its own single key.
public struct JumpHost: Codable, Hashable, Sendable {
    public var host: String
    public var port: Int
    public var user: String
    public var keyPath: String

    public init(host: String, port: Int = 22, user: String, keyPath: String) {
        self.host = host
        self.port = port
        self.user = user
        self.keyPath = keyPath
    }

    enum CodingKeys: String, CodingKey { case host, port, user, keyPath }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? ""
        keyPath = try c.decodeIfPresent(String.self, forKey: .keyPath) ?? ""
    }
}

/// One SSH connection and the forwards it carries. Holds the *path* of the
/// key, never the key itself, and no password or passphrase.
public struct Tunnel: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var user: String
    public var keyPath: String
    public var forwards: [Forward]
    public var jump: JumpHost?
    /// The `Host` alias from ~/.ssh/config this tunnel was made from, if any.
    public var sshConfigHost: String?
    /// Remembered across restarts.
    public var paused: Bool
    /// Optional: check the service behind the tunnel answers.
    public var healthCheck: HealthCheck?
    /// A key held by an ssh agent (1Password, Secretive…). When set, it is
    /// used instead of `keyPath`.
    public var agent: AgentKey?
    /// Optional group, such as "Work" or "Home lab": the panel shows tunnels
    /// under it, and the whole group pauses and resumes together.
    public var group: String?
    /// Optional: run only on some networks, or not on some.
    public var networkRule: NetworkRule?
    /// Optional: connect only while something uses the tunnel.
    public var onDemand: OnDemand?
    /// Optional: pause the tunnel at this time (a share that should end).
    public var stopsAt: Date?
    /// Set when this tunnel is a share through a public relay
    /// (`ShareRelay.id`). The relay prints the share's address in the ssh
    /// session, so such a tunnel keeps a session open instead of `-N`.
    public var shareRelay: String?
    /// Optional: people opening a share must type this password first
    /// (`ShareGate`). Readable on purpose: it is made to be passed on.
    public var sharePassword: String?
    /// "Inspect requests": false keeps the webhook inspector from recording
    /// this share's requests. nil (the default) records them.
    public var shareInspect: Bool?
    /// The folder of the project whose `.tunnels.toml` this tunnel comes
    /// from. Shown under "This project" in the panel.
    public var project: String?
    /// Jump hosts before `jump`, from this computer on: This Mac → each of
    /// these → `jump` → the server. Each has its own key and login limit.
    public var viaJumps: [JumpHost]?
    /// Server ports the person chose to ignore when they appeared
    /// ("New on Cloud: 3000 · Ignore").
    public var ignoredPorts: [Int]?

    public init(id: UUID = UUID(), name: String, host: String, port: Int = 22, user: String, keyPath: String,
                forwards: [Forward], jump: JumpHost? = nil, sshConfigHost: String? = nil, paused: Bool = false,
                healthCheck: HealthCheck? = nil, agent: AgentKey? = nil, group: String? = nil,
                networkRule: NetworkRule? = nil, onDemand: OnDemand? = nil, stopsAt: Date? = nil,
                shareRelay: String? = nil, sharePassword: String? = nil, project: String? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.user = user
        self.keyPath = keyPath
        self.forwards = forwards
        self.jump = jump
        self.sshConfigHost = sshConfigHost
        self.paused = paused
        self.healthCheck = healthCheck
        self.agent = agent
        self.group = Self.cleanGroup(group)
        self.networkRule = networkRule
        self.onDemand = onDemand
        self.stopsAt = stopsAt
        self.shareRelay = shareRelay
        self.sharePassword = sharePassword
        self.project = project
    }

    /// Set when this tunnel is a connector to a Tunnels Connect receiver.
    /// Not in tunnels.json: Connect keeps its own file. Without the pin, ssh
    /// would find no identity for the receiver and refuse to connect.
    public var receiver: ReceiverPin?
    /// What a connector offers to its receiver: the command for the session
    /// that carries the news about services. See `ConnectorMessage`.
    public var receiverCommand: String?
    /// The server this really is, when it goes another way there (see
    /// `ServerWay`). Never saved.
    var wayOf: ServerKey?
    /// Only there to read how a server is (see `Monitored`): no forwards, in
    /// no list, and never saved.
    public var isMonitor = false
    /// How such a one logs in without a key. Never saved.
    public var passwordLogin: PasswordLogin?
    /// It is kept only until what goes over it has ended: when it breaks, no
    /// new login is made. Never saved.
    public var isLeaving = false

    enum CodingKeys: String, CodingKey {
        case id, name, host, port, user, keyPath, forwards, jump, sshConfigHost, paused, healthCheck, agent, group
        case networkRule, onDemand, stopsAt, shareRelay, sharePassword, project, ignoredPorts, viaJumps
        case shareInspect
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        host = try c.decode(String.self, forKey: .host)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? host
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? ""
        keyPath = try c.decodeIfPresent(String.self, forKey: .keyPath) ?? ""
        forwards = try c.decodeIfPresent([Forward].self, forKey: .forwards) ?? []
        jump = try c.decodeIfPresent(JumpHost.self, forKey: .jump)
        sshConfigHost = try c.decodeIfPresent(String.self, forKey: .sshConfigHost)
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        healthCheck = try c.decodeIfPresent(HealthCheck.self, forKey: .healthCheck)
        agent = try c.decodeIfPresent(AgentKey.self, forKey: .agent)
        group = Self.cleanGroup(try c.decodeIfPresent(String.self, forKey: .group))
        networkRule = try c.decodeIfPresent(NetworkRule.self, forKey: .networkRule)
        onDemand = try c.decodeIfPresent(OnDemand.self, forKey: .onDemand)
        stopsAt = try c.decodeIfPresent(Date.self, forKey: .stopsAt)
        shareRelay = try c.decodeIfPresent(String.self, forKey: .shareRelay)
        sharePassword = try c.decodeIfPresent(String.self, forKey: .sharePassword)
        shareInspect = try c.decodeIfPresent(Bool.self, forKey: .shareInspect)
        project = try c.decodeIfPresent(String.self, forKey: .project)
        ignoredPorts = try c.decodeIfPresent([Int].self, forKey: .ignoredPorts)
        viaJumps = try c.decodeIfPresent([JumpHost].self, forKey: .viaJumps)
        if jump == nil { viaJumps = nil }
    }

    /// Every jump host in order from this computer, the last one next to
    /// the server.
    public var jumpChain: [JumpHost] {
        guard let j = jump else { return [] }
        return (viaJumps ?? []) + [j]
    }

    /// The public address of a share, if this tunnel is one.
    public var publicURL: String? { forwards.first { $0.kind == .remote && $0.publicURL != nil }?.publicURL }

    /// A share (through a server or a relay) of a port on this computer:
    /// it runs behind a `ShareGate`, for the password and the inspector.
    public var isShare: Bool {
        guard shareRelay != nil || publicURL != nil,
              let f = forwards.first(where: { $0.kind == .remote }) else { return false }
        return ["localhost", "127.0.0.1", "::1"].contains(f.targetHost.lowercased())
    }

    /// The forwards an on-demand tunnel listens for itself: from this
    /// computer (local and SOCKS).
    public var demandForwards: [Forward] { forwards.filter { $0.kind != .remote } }

    /// A group name trimmed, with an empty one meaning no group.
    public static func cleanGroup(_ g: String?) -> String? {
        guard let t = g?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// True when this tunnel is in `group` (any case).
    public func isIn(group g: String) -> Bool {
        group?.lowercased() == g.trimmingCharacters(in: .whitespaces).lowercased()
    }

    /// The same tunnel with the run state ignored: used to tell whether an
    /// edit needs a restart.
    /// The health check and how a forward opens in the browser do not
    /// change the ssh connection, so editing them does not restart it.
    public var configurationOnly: Tunnel {
        var t = self
        t.paused = false
        t.healthCheck = nil
        t.name = ""
        t.group = nil
        // Where it may run is the supervisor's call, not ssh's: no restart.
        t.networkRule = nil
        t.isLeaving = false
        t.stopsAt = nil
        t.project = nil
        // The share's gate takes a new password (or none) at once.
        t.sharePassword = nil
        t.shareInspect = nil
        t.ignoredPorts = nil
        for i in t.forwards.indices {
            t.forwards[i].web = nil
            t.forwards[i].publicURL = nil
            // What it opens in, and what is behind it, are not ssh's business.
            t.forwards[i].service = nil
            t.forwards[i].container = nil
            t.forwards[i].openPath = nil
            t.forwards[i].label = nil
            t.forwards[i].localName = nil
        }
        return t
    }

    /// `self` as an editor made it, with what that editor doesn't show taken
    /// from `old`: a share's settings, the project, ignored ports, the hops
    /// before the jump host, and each forward's public address.
    public func keepingHiddenFields(of old: Tunnel) -> Tunnel {
        var t = self
        t.stopsAt = old.stopsAt
        t.shareRelay = old.shareRelay
        t.sharePassword = old.sharePassword
        t.shareInspect = old.shareInspect
        t.project = old.project
        t.ignoredPorts = old.ignoredPorts
        if t.jump != nil && t.viaJumps == nil { t.viaJumps = old.viaJumps }
        for i in t.forwards.indices {
            guard let o = old.forwards.first(where: { $0.id == t.forwards[i].id }) else { continue }
            if t.forwards[i].publicURL == nil { t.forwards[i].publicURL = o.publicURL }
        }
        return t
    }

    /// Every server this tunnel logs in to. Each start is one login attempt
    /// on each of them.
    public var servers: [ServerKey] {
        var s = [wayOf ?? ServerKey(host: host, port: port)]
        for j in jumpChain { s.append(ServerKey(host: j.host, port: j.port)) }
        return s
    }
}

/// Identifies a server for the login limiter: all tunnels to the same host
/// and port share one budget of login attempts.
public struct ServerKey: Hashable, Codable, Sendable, CustomStringConvertible {
    public let host: String
    public let port: Int
    public init(host: String, port: Int) {
        self.host = host.lowercased().trimmingCharacters(in: .whitespaces)
        self.port = port
    }
    public var description: String { port == 22 ? host : "\(host):\(port)" }

    /// Names that only exist inside a home, lab or office network.
    static let privateSuffixes = ["local", "lan", "internal", "intranet", "corp", "home", "lab",
                                  "localdomain", "home.arpa"]

    /// A server on this Mac's own network (a private or loopback address,
    /// or a name like `nas.lan` or `build.example.lab`), which gets the
    /// looser login limit. Decided from the name alone, never a lookup.
    public var isPrivate: Bool {
        var h = host
        if h.hasPrefix("[") && h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        if h.hasSuffix(".") { h = String(h.dropLast()) }
        if h == "localhost" { return true }
        if let v4 = Self.ipv4(h) {
            let (a, b) = (v4[0], v4[1])
            return a == 10 || a == 127 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
                || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b))
        }
        if h.contains(":") {
            // IPv6: loopback, unique local (fc00::/7) and link-local (fe80::/10).
            if h == "::1" { return true }
            let first = h.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            guard let v = UInt16(first, radix: 16), !first.isEmpty else { return false }
            return (v & 0xfe00) == 0xfc00 || (v & 0xffc0) == 0xfe80
        }
        // A bare name such as "nas" is only known on this network.
        if !h.contains(".") { return true }
        return Self.privateSuffixes.contains { h == $0 || h.hasSuffix("." + $0) }
    }

    static func ipv4(_ s: String) -> [Int]? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out: [Int] = []
        for p in parts {
            guard !p.isEmpty, p.count <= 3, p.allSatisfy(\.isNumber), let n = Int(p), n <= 255 else { return nil }
            out.append(n)
        }
        return out
    }
}
