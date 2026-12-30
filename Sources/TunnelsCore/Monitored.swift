import Foundation

/// The servers that the person wants under Servers all the time. For each of
/// them Tunnels keeps one connection that forwards nothing and runs no shell,
/// so that the script of `ServerHealth` can read it all the time.
///
/// It is off until the person turns it on for a server. The connection goes
/// through the `Supervisor` like a tunnel's: one key, the server's identity
/// checked, the login limits, two refusals and it stops. On the own network,
/// after a yes for that server, also a saved password (see `PasswordLogin`).
/// It never shows as a tunnel, and nothing outside the window can start one.
public struct Monitored: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Identifiable, Sendable {
        /// Its connection's.
        public var id: UUID
        /// Its id in the host list, and where that was: a host that is saved
        /// later gets another id.
        public var host: String
        public var address: String
        /// The person let Tunnels use the saved password for it.
        public private(set) var password: PasswordYes?
        /// It was tried and isn't again, also after a restart.
        public private(set) var stopped: PasswordLogin.Stop?
        public var usesPassword: Bool { password != nil }
        public init(id: UUID = UUID(), host: String, address: String) { (self.id, self.host, self.address) = (id, host, address) }

        public func find(in list: [HostList.Host]) -> HostList.Host? { list.first { $0.id == host } ?? list.first { $0.address == address } }
    }

    /// A yes counts for the login it was given for, and no other: when any of
    /// this changes, by hand, by an import or from another computer, it is gone.
    public struct PasswordYes: Codable, Equatable, Sendable {
        let host: String, port: Int, user: String, account: String, jumps: [String]
        init?(_ h: HostList.Host) {
            guard let s = h.saved, s.auth == .password else { return nil }
            (host, port, user, account) = (h.server.host.lowercased(), h.server.port, h.server.user, s.keychainAccount)
            jumps = h.server.jumpChain.map { "\($0.user)@\($0.host.lowercased()):\($0.port)" }
        }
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

    /// These hosts were deleted: they go at once, unless another one in the
    /// list stands for the same login.
    public mutating func deleted(_ hosts: [HostList.Host], left: [HostList.Host]) {
        for h in hosts { if let e = entry(h), e.find(in: left) == nil { remove(e.id) } }
    }

    /// Follows a host whose id or address changed.
    public mutating func follow(_ hosts: [HostList.Host]) {
        for i in list.indices { if let h = list[i].find(in: hosts) {
            (list[i].host, list[i].address) = (h.id, h.address)
            if let y = list[i].password, y != PasswordYes(h) { list[i].drop() }
        } }
    }

    // MARK: Its saved password

    public mutating func usePassword(_ h: HostList.Host) {
        guard let i = list.firstIndex(where: { $0.id == entry(h)?.id }), let y = PasswordYes(h) else { return }
        list[i].allow(y)
    }
    public mutating func forgetPassword(_ h: HostList.Host) {
        if let i = list.firstIndex(where: { $0.id == entry(h)?.id }) { list[i].drop() }
    }
    public mutating func passwordStopped(_ id: UUID, _ why: PasswordLogin.Stop) {
        if let i = list.firstIndex(where: { $0.id == id }) { list[i].stop(why) }
    }
    /// The person typed another password for this account.
    public mutating func passwordSaved(_ account: String) {
        for i in list.indices where list[i].password?.account == account { list[i].stop(nil) }
    }

    /// The person pressed the button that says this server is monitored, and
    /// with which login. A login that stopped isn't tried again by it.
    public mutating func start(_ h: HostList.Host) {
        add(h)
        if let y = PasswordYes(h), entry(h)?.password != y { usePassword(h) }
    }

    /// Whether starting it now is a new yes to use its password: there was
    /// none, or it was for another address, port, user or way there.
    public func isNewYes(_ h: HostList.Host) -> Bool { PasswordYes(h).map { entry(h)?.password != $0 } ?? false }

    /// Why one that is being added or changed can't be monitored. Its
    /// identity, its password and the person's yes come with it.
    public static func whyNot(_ h: HostList.Host) -> Reason? {
        var m = Monitored()
        m.start(h)
        return problem(h, m.entry(h), isKnown: { _ in true })
    }

    /// The server whose identity the person can check now: the first on the
    /// way. One behind a jump host is only seen from a session.
    public static func toCheck(_ h: HostList.Host, isKnown: (ServerKey) -> Bool) -> ServerKey? {
        let s = h.server, first = s.jumpChain.first.map { ServerKey(host: $0.host, port: $0.port) } ?? s.servers[0]
        return isKnown(first) ? nil : first
    }

    // MARK: Its connection

    /// Why Tunnels can't log in there by itself: it is then read only while
    /// something else is open to it.
    public enum Reason: Equatable, Sendable {
        /// It logs in with a password: the person hasn't let Tunnels use it,
        /// it isn't saved, the server isn't on the own network, or it was
        /// tried and isn't again.
        case password, noPassword, publicPassword, stopped(PasswordLogin.Stop)
        case noKey, unknown
        /// A security key, the agent that has the key, a proxy, or not a server.
        case touch, agent(String), proxy, notAServer

        public var text: String {
            switch self {
            case .password, .noPassword: return "It logs in with a password."
            case .publicPassword: return "It logs in with a password. " + Wording.passwordOnlyPrivate
            case .stopped(let s): return s.title + "."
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
            case .password: return "Needs your OK"
            case .noPassword: return "Needs its password"
            case .publicPassword, .noKey: return "Needs a key"
            case .stopped(.refused): return "Password refused"
            case .stopped: return "Monitoring stopped"
            case .unknown: return "Check its identity"
            default: return "Nothing open to it"
            }
        }

        /// What the person can do about it. Nil when there is nothing.
        public var advice: (title: String, text: String)? {
            let key = "It needs a key to be read all the time", until = "Until it has a key, it is read only while a session or tunnel to it is open."
            switch self {
            case .password: return ("It logs in with a password", "Tunnels can use the saved password to read it all the time. It is tried once, and if the server refuses it, Tunnels stops until you say so.")
            case .noPassword: return ("Save its password first", "It logs in with a password, and none is saved for it. Until then it is read only while a session or tunnel to it is open.")
            case .publicPassword: return (key, Wording.passwordOnlyPrivate + " " + until)
            case .stopped(let s): return (s.title, s.text)
            case .noKey: return (key, "No key is picked for it yet. " + until)
            case .unknown: return ("Check its identity once", "Tunnels doesn\u{2019}t know this server yet, and logs in only where it does. After that it reads it all the time.")
            default: return nil
            }
        }
    }

    /// Nil when Tunnels can log in there by itself. `isKnown`: the identity
    /// of a server was accepted. `hasPassword`: the Keychain has that account.
    public static func problem(_ h: HostList.Host, _ e: Entry? = nil, hasPassword: (String) -> Bool = { _ in true }, isKnown: (ServerKey) -> Bool) -> Reason? {
        let s = h.server
        if let p = h.saved, p.auth == .password {
            if s.jumpChain.contains(where: { $0.keyPath.hasSuffix("_sk") }) { return .touch }
            if p.proxy != nil { return .proxy }
            if !s.servers.allSatisfy(\.isPrivate) { return .publicPassword }
            if !s.servers.allSatisfy(isKnown) { return .unknown }
            if !hasPassword(p.keychainAccount) { return .noPassword }
            guard let y = e?.password, y == PasswordYes(h) else { return .password }
            return e?.stopped.map(Reason.stopped)
        }
        if h.saved?.auth == .securityKey || s.keyPath.hasSuffix("_sk") || s.jumpChain.contains(where: { $0.keyPath.hasSuffix("_sk") }) { return .touch }
        if let a = s.agent { return .agent(a.agentName) }
        if h.needsKey { return .noKey }
        if h.saved?.proxy != nil { return .proxy }
        if s.shareRelay != nil || s.receiver != nil { return .notAServer }
        if !s.servers.allSatisfy(isKnown) { return .unknown }
        return nil
    }

    /// `helper`: Tunnels itself, which hands ssh a saved password.
    public static func connection(_ e: Entry, to h: HostList.Host, helper: String = "") -> Tunnel {
        let s = h.server
        var t = Tunnel(id: e.id, name: h.name, host: s.host, port: s.port, user: s.user, keyPath: s.keyPath, forwards: [], jump: s.jump, networkRule: s.networkRule)
        t.viaJumps = s.viaJumps
        t.isMonitor = true
        if let p = h.saved, p.auth == .password, !helper.isEmpty, let y = e.password, y == PasswordYes(h), e.stopped == nil {
            t.passwordLogin = PasswordLogin(account: p.keychainAccount, helper: helper)
        }
        return t
    }

    /// What to hand to the supervisor for one that has a connection. While a
    /// session goes over it, it stays as it was made, whatever was turned off
    /// or changed since, and it isn't made again when it breaks.
    /// `wanted`: as it should be now; nil when it should not be there.
    public static func kept(_ running: Tunnel?, wanted: Tunnel?, isUsed: Bool) -> Tunnel? {
        guard var t = running, isUsed else { return wanted }
        var was = t
        was.isLeaving = false
        // A new name or Wi-Fi rule doesn't touch the connection.
        if let wanted, was.configurationOnly == wanted.configurationOnly { return wanted }
        t.isLeaving = true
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

extension Monitored.Entry {
    fileprivate mutating func allow(_ y: Monitored.PasswordYes) { (password, stopped) = (y, nil) }
    fileprivate mutating func drop() { (password, stopped) = (nil, nil) }
    fileprivate mutating func stop(_ why: PasswordLogin.Stop?) { if password != nil { stopped = why } }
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
    /// `passwords`: those it can with their saved password, which the person
    /// ticks one by one. For a single one the button itself is the yes.
    /// `check`: the identity of a single one isn't known yet.
    public static func monitorQuestion(able: [String], not: [(name: String, why: String)], passwords: [String] = [], check: Bool = false) -> (title: String, body: String) {
        let n = able.count, all = n + not.count + passwords.count
        let title = all == 1 ? "Monitor \(able.first ?? passwords.first ?? not[0].name)?" : "Monitor \(all) servers?"
        var b: [String] = []
        if n > 0 {
            let who = n == 1 ? (all == 1 ? "it" : able[0]) + " once" : "each of \(n) servers" + " once, one after the other,"
            b.append("Tunnels logs in to \(who) and keeps \(n == 1 ? "that connection" : "those connections") open to read disk, memory and load every minute, and more often while you look at them. It logs in again by itself after a break or a restart, within the usual limits.")
        }
        if passwords.count == 1, all == 1 {
            b.append(monitorNote(password: true))
        } else if let p = passwords.first {
            let one = passwords.count == 1
            b.append("\(one ? "\(p) logs" : "\(passwords.count) servers log") in with a password. Tick \(one ? "it" : "those") where Tunnels may use the saved password by itself: it goes to that server only, after its identity was checked, and one refusal stops it. Without a tick \(one ? "it is" : "they are") read only while a session or tunnel is open.")
        }
        if !not.isEmpty {
            let why = not.prefix(4).map { all == 1 ? $0.why : "\($0.name): \($0.why)" }.joined(separator: "\n") + (not.count > 4 ? "\nand \(not.count - 4) more" : "")
            b.append((n + passwords.count == 0 ? "Tunnels can\u{2019}t log in by itself, so it is read only while a session or tunnel is open." : "These are read only while a session or tunnel is open:") + "\n" + why)
        }
        if check { b.append("Tunnels doesn\u{2019}t know its identity yet: you check that first, once.") }
        return (title, b.joined(separator: "\n\n"))
    }

    /// What monitoring one server means, where a single button says yes to it.
    public static func monitorNote(password: Bool) -> String {
        "Tunnels logs in by itself\(password ? " with the saved password" : "") and keeps one connection open to read its disk, memory, load and containers."
            + (password ? " The password goes to this server only, after its identity was checked, and one refusal stops it." : "")
    }
}
