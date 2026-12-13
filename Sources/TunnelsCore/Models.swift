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

    public init(id: UUID = UUID(), kind: ForwardKind, listenPort: Int, bindAddress: String? = nil,
                targetHost: String = "localhost", targetPort: Int = 0, web: WebScheme? = nil) {
        self.id = id
        self.kind = kind
        self.listenPort = listenPort
        self.bindAddress = bindAddress
        self.targetHost = targetHost
        self.targetPort = targetPort
        self.web = web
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
        return URL(string: "\(s.rawValue)://localhost:\(listenPort)")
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

    enum CodingKeys: String, CodingKey { case id, kind, listenPort, bindAddress, targetHost, targetPort, web }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(ForwardKind.self, forKey: .kind)
        listenPort = try c.decode(Int.self, forKey: .listenPort)
        bindAddress = try c.decodeIfPresent(String.self, forKey: .bindAddress)
        targetHost = try c.decodeIfPresent(String.self, forKey: .targetHost) ?? "localhost"
        targetPort = try c.decodeIfPresent(Int.self, forKey: .targetPort) ?? 0
        web = try c.decodeIfPresent(WebScheme.self, forKey: .web)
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

    public init(id: UUID = UUID(), name: String, host: String, port: Int = 22, user: String, keyPath: String,
                forwards: [Forward], jump: JumpHost? = nil, sshConfigHost: String? = nil, paused: Bool = false,
                healthCheck: HealthCheck? = nil, agent: AgentKey? = nil, group: String? = nil) {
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
    }

    enum CodingKeys: String, CodingKey { case id, name, host, port, user, keyPath, forwards, jump, sshConfigHost, paused, healthCheck, agent, group }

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
    }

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
        for i in t.forwards.indices { t.forwards[i].web = nil }
        return t
    }

    /// Every server this tunnel logs in to. Each start is one login attempt
    /// on each of them.
    public var servers: [ServerKey] {
        var s = [ServerKey(host: host, port: port)]
        if let j = jump { s.append(ServerKey(host: j.host, port: j.port)) }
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
}
