import Foundation

// The Servers half of the Keys page: each account that Tunnels logs in to,
// how it does, and what the last check of that server found.

/// An account on a server, and how Tunnels logs in there.
public struct KeyServer: Equatable, Sendable, Identifiable {
    public enum Login: Equatable, Sendable {
        /// Typed each time, or kept in the Keychain.
        case password
        case key(String)
        case agent(String)
        case securityKey
    }

    public var name: String
    public var login: Login
    /// How to log in there as it is now.
    public var server: Tunnel
    public var saved: SavedHost?

    public var user: String { server.user }
    public var host: String { server.host }
    public var port: Int { server.port }
    public var id: String { ServerCheckBook.id(user: user, host: host, port: port) }
    /// The servers in between. A check can't log in to those, so it doesn't
    /// look behind them.
    public var behind: [String] { server.jumpChain.map(\.host) }

    /// Each account once: saved hosts first, which have the better name, then
    /// the servers of tunnels.
    public static func all(tunnels: [Tunnel], hosts: [SavedHost], identities: [SavedIdentity]) -> [KeyServer] {
        var out: [KeyServer] = [], seen = Set<String>()
        for h in hosts.map({ $0.resolved(identities) }) where !h.host.isEmpty {
            let login: Login
            switch h.auth {
            case .password: login = .password
            case .key: login = .key(h.identity)
            case .securityKey: login = .securityKey
            case .agent: login = .agent(h.agent?.comment ?? "")
            }
            let s = KeyServer(name: h.name, login: login, server: h.server, saved: h)
            if seen.insert(s.id).inserted { out.append(s) }
        }
        for t in tunnels where t.shareRelay == nil && t.receiver == nil && !t.host.isEmpty {
            var t = t
            t.forwards = []
            let s = KeyServer(name: Wording.shortHost(t.host), login: t.agent.map { .agent($0.comment) } ?? .key(t.keyPath), server: t)
            if seen.insert(s.id).inserted { out.append(s) }
        }
        return out
    }

    /// What needs something comes first: a password, then a weak key, then old
    /// encryption.
    public static func sorted(_ all: [KeyServer], _ book: ServerCheckBook, weak: (String) -> Bool, now: Date = Date()) -> [KeyServer] {
        func rank(_ s: KeyServer) -> Int {
            if s.login == .password { return 0 }
            if case .key(let p) = s.login, weak(p) { return 1 }
            return book.needsLook(s.id, now: now) ? 2 : 3
        }
        return all.enumerated().map { ($0.offset, rank($0.element), $0.element) }.sorted { ($0.1, $0.0) < ($1.1, $1.0) }.map(\.2)
    }
}

/// What the checks found, kept in server-checks.json. It holds no secret: what
/// is in it, a server tells everyone who connects.
public struct ServerCheckBook: Codable, Equatable, Sendable {
    public var checks: [String: ServerCheck] = [:]
    /// Old encryption that the person leaves alone until then.
    public var later: [String: Date] = [:]
    public init() {}

    public static func id(user: String, host: String, port: Int) -> String { "\(user)@\(host.lowercased()):\(port)" }

    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        checks = try c.decodeIfPresent([String: ServerCheck].self, forKey: .checks) ?? [:]
        later = try c.decodeIfPresent([String: Date].self, forKey: .later) ?? [:]
    }

    public func needsLook(_ id: String, now: Date = Date()) -> Bool {
        guard let c = checks[id] else { return false }
        return c.identity == .changed || c.encryption != .standard && (later[id] ?? .distantPast) <= now
    }

    public mutating func add(_ c: ServerCheck, _ id: String) {
        checks[id] = c
        if c.encryption == .standard { later[id] = nil }
    }
    /// Only of servers that are still there.
    public mutating func keep(_ ids: Set<String>) {
        checks = checks.filter { ids.contains($0.key) }
        later = later.filter { ids.contains($0.key) }
    }

    public static var url: URL { AppPaths.directory.appendingPathComponent("server-checks.json") }
    public static func load(_ url: URL = url) -> ServerCheckBook {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ServerCheckBook.self, from: $0) } ?? ServerCheckBook()
    }
    public func save(_ url: URL = url) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AppPaths.writePrivate(try e.encode(self), to: url)
    }
}

// MARK: - From a password to a key

/// Gives an account a key, over one login as it is now, and proves it with a
/// fresh login that has only the key. Nothing changes here before that worked.
public enum KeyMove {
    public enum End: Equatable, Sendable {
        case moved
        /// It still logs in as before. In words: why.
        case stays(String)
    }
    public enum Step: Sendable { case adding, checking }

    /// `first` and `second` give ssh's arguments for the two logins, `save`
    /// changes what Tunnels uses. Not on the main thread.
    public static func run(publicKey: String, password: Bool, ssh: String = SSHCommandBuilder.systemSSH, limit: TimeInterval = 40,
                           first: (_ command: String) -> KeyWork.Way, second: (_ command: String) -> KeyWork.Way,
                           step: (Step) -> Void = { _ in }, save: () -> Bool) -> End {
        guard let install = SSHKeys.installCommand(publicKey: publicKey) else { return .stays("The key\u{2019}s .pub file isn\u{2019}t a public key") }
        func go(_ way: KeyWork.Way) -> (ok: Bool, why: ExitReason?, text: String?) {
            switch way {
            case .no(let why): return (false, nil, why)
            case .go(let args, let env):
                guard let p = Spawn.start(ssh, args, environment: env.mapValues { Optional($0) }) else { return (false, nil, "ssh didn\u{2019}t start") }
                if !p.wait(limit) {
                    p.stop()
                    _ = p.result()
                    return (false, nil, "The server took too long")
                }
                let r = p.result()
                if r.status == 0 { return (true, nil, nil) }
                // ssh itself ends with 255, and the command with its own number.
                if r.status != 255 { return (false, nil, nil) }
                return (false, FailureClassifier.classify(lines: r.stderr.split(separator: "\n").suffix(50).map { SafeText.line(String($0), limit: 300) }, authenticated: false, exitCode: 255), nil)
            }
        }
        step(.adding)
        let a = go(first(install))
        guard a.ok else {
            if let t = a.text { return .stays(t) }
            switch a.why {
            case nil: return .stays("Its list of keys couldn\u{2019}t be changed")
            case .loginRefused?: return .stays(password ? "It didn\u{2019}t accept the password" : "It refused the login")
            case let r?: return .stays(Wording.keyLogin(r, new: false))
            }
        }
        step(.checking)
        let b = go(second("true"))
        guard b.ok else {
            if let t = b.text { return .stays(t) }
            return .stays(b.why == .loginRefused ? "It didn\u{2019}t accept the key. \(password ? "Your password" : "Your old login") still works" : b.why.map { Wording.keyLogin($0, new: true) } ?? "The key couldn\u{2019}t be checked")
        }
        return save() ? .moved : .stays("The change couldn\u{2019}t be saved on this computer")
    }
}

// MARK: - In words

extension Wording {
    public static func serverLogin(_ s: KeyServer, kept: Bool, facts: KeyFacts?) -> (title: String, text: String, wrong: Bool) {
        switch s.login {
        case .password: return ("Password", kept ? passwordKept.prefix(1).uppercased() + passwordKept.dropFirst() : "You type it", true)
        case .securityKey: return ("Security key", "You touch it at each login", false)
        case .agent(let name): return ("Key", name.isEmpty ? "From your agent" : SafeText.line(name, limit: 40), false)
        case .key(let p):
            let n = (p as NSString).lastPathComponent
            return (facts?.isWeak == true ? "Old key" : "Key", [n, facts?.name].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "), facts?.isWeak == true)
        }
    }

    public static func serverEncryption(_ c: ServerCheck) -> (title: String, text: String, wrong: Bool) {
        switch c.encryption {
        case .standard: return ("Post-quantum", c.software.name, false)
        case .other: return ("Post-quantum, not NIST", c.software.name, true)
        case .classical: return ("Classical", c.software.name, true)
        }
    }

    public static func serverCheck(_ p: ServerCheck.Problem) -> String {
        switch p {
        case .unreachable: return "It didn\u{2019}t answer"
        case .closed: return "It closed the connection"
        case .tooOld: return "Its encryption is too old for this computer\u{2019}s ssh"
        case .notSSH: return "No ssh server answers there"
        }
    }

    /// "Key or password"
    public static func serverLogins(_ c: ServerCheck) -> String {
        switch (c.takesKeys, c.takesPasswords) {
        case (true, true): return "Key or password"
        case (true, false): return "Only a key"
        case (false, true): return "Only a password"
        default: return c.logins.isEmpty ? "It didn\u{2019}t say" : SafeText.line(c.logins.joined(separator: ", "), limit: 60)
        }
    }

    /// One way to better encryption: what, more, and a word for it.
    public static func remedy(_ r: ServerRemedy) -> (title: String, text: String, tag: String?) {
        switch r {
        case .updateHere: return ("Update this computer", "The server can do it already. The ssh of this computer\u{2019}s system is too old.", "Lasting fix")
        case .upgradeSystem(_, let to, let through, let ssh): return ("Upgrade the system to \(to)", (through.map { "Through \($0). " } ?? "") + "Brings \(ssh).", "Lasting fix")
        case .updateSSH: return ("Update its OpenSSH", "It needs version 9.9 or later, usually with a newer version of its system.", "Lasting fix")
        case .setting: return ("Allow it in the server\u{2019}s settings", "Its OpenSSH can do it, and a KexAlgorithms line in sshd_config leaves it out.", "Lasting fix")
        case .through(let n): return ("Go through \(SafeText.line(n, limit: 60))", "Nothing to install. What leaves this computer is then post-quantum.", "Works today")
        case .vpn: return ("Use your firewall\u{2019}s VPN", "Protects the way to your network. Add it under Connect.", nil)
        }
    }
}
