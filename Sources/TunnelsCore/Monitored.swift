import Foundation

/// The servers that the person wants under Servers all the time. For each of
/// them Tunnels keeps one connection that forwards nothing and runs no shell,
/// so that the script of `ServerHealth` can read it all the time.
///
/// It is off until the person turns it on for a server. The connection goes
/// through the `Supervisor` like a tunnel's: one key, the server's identity
/// checked, the login limits, two refusals and it stops. It never shows as a
/// tunnel, and nothing outside the window can start one.
public struct Monitored: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        /// Its connection's.
        public var id: UUID
        /// Its id in the host list, and where that was: a host that is saved
        /// later gets another id.
        public var host: String
        public var address: String
        public init(id: UUID = UUID(), host: String, address: String) { (self.id, self.host, self.address) = (id, host, address) }

        public func find(in list: [HostList.Host]) -> HostList.Host? { list.first { $0.id == host } ?? list.first { $0.address == address } }
    }

    public static let most = 200
    public private(set) var list: [Entry] = []
    public init() {}

    public func entry(_ h: HostList.Host) -> Entry? { list.first { $0.host == h.id } ?? list.first { $0.address == h.address } }

    /// False when it was there, or there are too many.
    @discardableResult public mutating func add(_ h: HostList.Host) -> Bool {
        guard entry(h) == nil, list.count < Self.most else { return false }
        list.append(Entry(host: h.id, address: h.address))
        return true
    }
    public mutating func remove(_ h: HostList.Host) { if let e = entry(h) { remove(e.id) } }
    public mutating func remove(_ id: UUID) { list.removeAll { $0.id == id } }

    /// Follows a host whose id or address changed.
    public mutating func follow(_ hosts: [HostList.Host]) {
        for i in list.indices { if let h = list[i].find(in: hosts) { (list[i].host, list[i].address) = (h.id, h.address) } }
    }

    // MARK: Its connection

    /// Why Tunnels can't log in there by itself: it is then read only while
    /// something else is open to it.
    public enum Reason: Equatable, Sendable {
        case password, noKey, unknown
        /// A security key, the agent that has the key, a proxy, or not a server.
        case touch, agent(String), proxy, notAServer

        public var text: String {
            switch self {
            case .password: return "It logs in with a password."
            case .noKey: return "No key is picked for it yet."
            case .unknown: return "Tunnels doesn\u{2019}t know its identity yet. Connect once in Terminal first."
            case .touch: return "Its key needs a touch."
            case .agent(let a): return "Its key is in \(a), which may ask you each time."
            case .proxy: return "It goes through a proxy."
            case .notAServer: return "It isn\u{2019}t a server to log in to."
            }
        }

        /// In the table, while nothing is open to it.
        public var short: String {
            switch self {
            case .password, .noKey: return "Needs a key"
            case .unknown: return "Connect once first"
            default: return "Nothing open to it"
            }
        }

        /// What the person can do about it. Nil when there is nothing.
        public var advice: (title: String, text: String)? {
            let key = "It needs a key to be read all the time", until = "Until it has a key, it is read only while a session or tunnel to it is open."
            switch self {
            case .password: return (key, "It logs in with a password, which Tunnels never uses by itself. " + until)
            case .noKey: return (key, "No key is picked for it yet. " + until)
            case .unknown: return ("Connect to it once first", "Tunnels doesn\u{2019}t know its identity yet. Open a session and check it once. Then Tunnels reads it all the time.")
            default: return nil
            }
        }
    }

    /// Nil when Tunnels can log in there by itself. `isKnown`: the identity
    /// of a server was accepted.
    public static func problem(_ h: HostList.Host, isKnown: (ServerKey) -> Bool) -> Reason? {
        let s = h.server
        if h.saved?.auth == .password { return .password }
        if h.saved?.auth == .securityKey || s.keyPath.hasSuffix("_sk") || s.jumpChain.contains(where: { $0.keyPath.hasSuffix("_sk") }) { return .touch }
        if let a = s.agent { return .agent(a.agentName) }
        if h.needsKey { return .noKey }
        if h.saved?.proxy != nil { return .proxy }
        if s.shareRelay != nil || s.receiver != nil { return .notAServer }
        if !s.servers.allSatisfy(isKnown) { return .unknown }
        return nil
    }

    public static func connection(_ e: Entry, to h: HostList.Host) -> Tunnel {
        let s = h.server
        var t = Tunnel(id: e.id, name: h.name, host: s.host, port: s.port, user: s.user, keyPath: s.keyPath, forwards: [], jump: s.jump, networkRule: s.networkRule)
        t.viaJumps = s.viaJumps
        t.isMonitor = true
        return t
    }

    /// One that may have a connection now.
    public struct Candidate: Sendable {
        public var id: UUID, server: ServerKey
        /// The person wants it and it can log in by itself.
        public var isWanted = true
        /// It was handed to the supervisor, and how that goes.
        public var isRunning = false, isUp = false, hasFailed = false
        /// A tunnel or session has a connection there, or had a moment ago.
        public var isOpenElsewhere = false
        /// A session goes over it: it would end with it.
        public var isUsed = false
        public init(id: UUID, server: ServerKey) { (self.id, self.server) = (id, server) }
    }

    /// Those that should have one: one for each server, and none where
    /// another connection is there to read over.
    public static func running(_ l: [Candidate]) -> Set<UUID> {
        var out = Set<UUID>(), servers = Set<ServerKey>()
        for c in l where c.isRunning && c.isUsed { out.insert(c.id); servers.insert(c.server) }
        // What is up stays up, and what stopped isn't tried again by itself.
        for c in l where c.isWanted && c.isRunning && (c.isUp || c.hasFailed) && servers.insert(c.server).inserted { out.insert(c.id) }
        for c in l where c.isWanted && !c.isOpenElsewhere && servers.insert(c.server).inserted { out.insert(c.id) }
        return out
    }
}

public struct MonitoredStore: Sendable {
    private let file: URL
    public init(directory: URL = AppPaths.directory) { file = directory.appendingPathComponent("monitored.json") }

    /// Nil when there is a file that can't be read: it is left as it is.
    public func load() -> Monitored? {
        guard FileManager.default.fileExists(atPath: file.path) else { return Monitored() }
        guard let d = try? Data(contentsOf: file), d.count < 1_000_000, let m = try? JSONDecoder().decode(Monitored.self, from: d), m.list.count <= Monitored.most else { return nil }
        return m
    }

    public func save(_ m: Monitored) throws {
        let j = JSONEncoder()
        j.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AppPaths.writePrivate(try j.encode(m), to: file)
    }
}

extension Wording {
    /// Before Tunnels logs in by itself. `able`: those it can; `not`: the
    /// others, with why.
    public static func monitorQuestion(able: [String], not: [(name: String, why: String)]) -> (title: String, body: String) {
        let n = able.count
        let title = n + not.count == 1 ? "Monitor \(able.first ?? not[0].name)?" : "Monitor \(n + not.count) servers?"
        var b: [String] = []
        if n > 0 {
            let who = n == 1 ? (not.isEmpty ? "it" : able[0]) + " once" : "each of \(n) servers" + " once, one after the other,"
            b.append("Tunnels logs in to \(who) and keeps \(n == 1 ? "that connection" : "those connections") open to read disk, memory and load every minute, and more often while you look at them. It logs in again by itself after a break or a restart, within the usual limits.")
        }
        if !not.isEmpty {
            let why = not.prefix(4).map { not.count == 1 && n == 0 ? $0.why : "\($0.name): \($0.why)" }.joined(separator: "\n") + (not.count > 4 ? "\nand \(not.count - 4) more" : "")
            b.append((n == 0 ? "Tunnels can\u{2019}t log in by itself, so it is read only while a session or tunnel is open." : "These are read only while a session or tunnel is open:") + "\n" + why)
        }
        return (title, b.joined(separator: "\n\n"))
    }
}
