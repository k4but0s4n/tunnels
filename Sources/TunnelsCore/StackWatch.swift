import Foundation

/// "Sees your stack": while a tunnel is up, its server's ports are listed
/// every 30 seconds over the tunnel's own connection (never a new login, see
/// `Supervisor`), so a dev server started there shows up by itself, and a
/// forward to a Docker container follows it when it comes back on another
/// port.

/// A port that started listening on the server since the tunnel came up.
public struct SeenPort: Codable, Equatable, Sendable {
    public var port: Int
    /// The program, when the server says ("node").
    public var process: String?
    /// The Docker container that publishes it.
    public var container: String?
    /// When Tunnels first saw it.
    public var since: Date
    /// Only reachable on the server itself: a tunnel is the only way in.
    public var localOnly: Bool

    public init(port: Int, process: String? = nil, container: String? = nil, since: Date, localOnly: Bool = true) {
        self.port = port
        self.process = process
        self.container = container
        self.since = since
        self.localOnly = localOnly
    }

    /// "node", "api (Docker)", or nil.
    public var label: String? {
        if let c = container { return "\(c) (Docker)" }
        return process
    }
}

/// What one tunnel's watch knows. Lives in the supervisor, per runner.
public struct PortWatch: Sendable {
    /// Ports listening at the first listing: not "new".
    public private(set) var baseline: Set<Int>?
    /// New ports, oldest first.
    public private(set) var fresh: [SeenPort] = []

    public init() {}

    /// Takes a listing. The first one only sets what was already there.
    /// Ports the tunnel already forwards to, ssh's own port, and ports the
    /// person ignored are never offered. A port that stops listening is
    /// forgotten, so it is offered again if it comes back.
    public mutating func update(_ listing: ServerPorts.Listing, tunnel t: Tunnel, now: Date) {
        guard listing.complete else { return }
        let listening = Set(listing.ports.map(\.port))
        guard let base = baseline else {
            baseline = listening
            fresh = []
            return
        }
        let skip = Self.notOffered(t)
        var next: [SeenPort] = []
        for p in listing.ports where !base.contains(p.port) && !skip.contains(p.port) {
            if var old = fresh.first(where: { $0.port == p.port }) {
                old.process = p.process ?? old.process
                old.container = p.container ?? old.container
                old.localOnly = p.localOnly
                next.append(old)
            } else {
                next.append(SeenPort(port: p.port, process: p.process, container: p.container, since: now, localOnly: p.localOnly))
            }
        }
        // A port that went away and came back is new again.
        baseline = base.intersection(listening)
        fresh = next.sorted { $0.since < $1.since || ($0.since == $1.since && $0.port < $1.port) }
    }

    /// The tunnel's settings changed (a forward added, a port ignored).
    public mutating func refilter(_ t: Tunnel) {
        let skip = Self.notOffered(t)
        fresh.removeAll { skip.contains($0.port) }
    }

    static func notOffered(_ t: Tunnel) -> Set<Int> {
        var s = Set(t.ignoredPorts ?? [])
        s.insert(t.port)
        for f in t.forwards where f.kind == .local && Self.isServerItself(f.targetHost) { s.insert(f.targetPort) }
        return s
    }

    /// A target that is the server's own address (where the listing looks).
    static func isServerItself(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "::1", "0.0.0.0"].contains(host.lowercased())
    }
}

/// A forward to a Docker container follows it to its new port.
public enum DockerFollow {
    /// Forward id → the port its container publishes now. Only forwards
    /// that name a container, when that container publishes exactly one
    /// port and it is not the one forwarded to.
    public static func moves(_ t: Tunnel, listing: ServerPorts.Listing) -> [UUID: Int] {
        guard listing.complete, listing.docker else { return [:] }
        var out: [UUID: Int] = [:]
        for f in t.forwards where f.kind == .local {
            guard let name = f.container else { continue }
            let ports = listing.ports.filter { $0.container == name }.map(\.port)
            guard !ports.isEmpty, !ports.contains(f.targetPort), ports.count == 1 else { continue }
            out[f.id] = ports[0]
        }
        return out
    }

    /// The tunnel with its forwards moved.
    public static func apply(_ moves: [UUID: Int], to t: Tunnel) -> Tunnel {
        var t = t
        for i in t.forwards.indices { if let p = moves[t.forwards[i].id] { t.forwards[i].targetPort = p } }
        return t
    }
}
