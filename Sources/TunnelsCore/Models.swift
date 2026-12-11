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

    public init(id: UUID = UUID(), kind: ForwardKind, listenPort: Int, bindAddress: String? = nil,
                targetHost: String = "localhost", targetPort: Int = 0) {
        self.id = id
        self.kind = kind
        self.listenPort = listenPort
        self.bindAddress = bindAddress
        self.targetHost = targetHost
        self.targetPort = targetPort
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

    enum CodingKeys: String, CodingKey { case id, kind, listenPort, bindAddress, targetHost, targetPort }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try c.decode(ForwardKind.self, forKey: .kind)
        listenPort = try c.decode(Int.self, forKey: .listenPort)
        bindAddress = try c.decodeIfPresent(String.self, forKey: .bindAddress)
        targetHost = try c.decodeIfPresent(String.self, forKey: .targetHost) ?? "localhost"
        targetPort = try c.decodeIfPresent(Int.self, forKey: .targetPort) ?? 0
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

    public init(id: UUID = UUID(), name: String, host: String, port: Int = 22, user: String, keyPath: String,
                forwards: [Forward], jump: JumpHost? = nil, sshConfigHost: String? = nil, paused: Bool = false) {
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
    }

    enum CodingKeys: String, CodingKey { case id, name, host, port, user, keyPath, forwards, jump, sshConfigHost, paused }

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
    }

    /// The same tunnel with the run state ignored: used to tell whether an
    /// edit needs a restart.
    public var configurationOnly: Tunnel {
        var t = self
        t.paused = false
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
