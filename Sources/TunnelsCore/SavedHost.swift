import Foundation

/// A host saved in the terminal's host editor (the "Hosts with every
/// option" mockup): an address, how to log in, and how the session should
/// look and behave. Kept in hosts.json. Holds no password or passphrase: a
/// password lives in the Mac's Keychain under `keychainAccount`.
///
/// Passwords are for terminal hosts only, and for monitoring one after a yes
/// (see `PasswordLogin`). Tunnels never use them, and a password login still counts toward the 3 logins in 10 minutes and gets
/// one try (NumberOfPasswordPrompts=1), so a wrong password is never
/// retried against the server.
public struct SavedHost: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Auth: String, Codable, CaseIterable, Sendable {
        /// One key file (`identity`).
        case key
        /// A password from the Mac's Keychain, sent by ssh's askpass helper.
        case password
        /// A key held by an ssh agent (1Password, Secretive…): `agent`.
        case agent
        /// A FIDO2 key (`…_sk` identity): ssh asks for a touch.
        case securityKey

        public var title: String {
            switch self {
            case .key: return "Key"
            case .password: return "Password"
            case .agent: return "Agent"
            case .securityKey: return "Security key"
            }
        }
    }

    /// How to reach the server when it isn't direct (and there's no jump host).
    public enum Proxy: Codable, Equatable, Hashable, Sendable {
        case socks5(host: String, port: Int)
        case http(host: String, port: Int)
        /// A ProxyCommand of the person's own, with %h and %p.
        case command(String)

        /// The ProxyCommand ssh runs. macOS nc speaks SOCKS5 and HTTP CONNECT.
        public var proxyCommand: String {
            switch self {
            case .socks5(let h, let p): return "nc -X 5 -x \(SSHCommandBuilder.bracket(h)):\(p) %h %p"
            case .http(let h, let p): return "nc -X connect -x \(SSHCommandBuilder.bracket(h)):\(p) %h %p"
            case .command(let c): return c
            }
        }

        public var summary: String {
            switch self {
            case .socks5(let h, let p): return "SOCKS5 \(h):\(p)"
            case .http(let h, let p): return "HTTP \(h):\(p)"
            case .command(let c): return c
            }
        }
    }

    /// What the Delete key sends.
    public enum Backspace: String, Codable, CaseIterable, Sendable {
        case delete, controlH
        public var title: String { self == .delete ? "^? (Delete)" : "^H" }
    }

    public struct EnvVar: Codable, Equatable, Hashable, Sendable {
        public var name: String
        public var value: String
        public init(name: String, value: String) { self.name = name; self.value = value }
    }

    public var id: UUID
    public var label: String
    public var host: String
    public var port: Int
    public var user: String
    public var group: String?
    public var tags: [String]
    public var auth: Auth
    /// The key file, for `.key` and `.securityKey`.
    public var identity: String
    public var agent: AgentKey?
    /// A shared identity (`SavedIdentity`) whose user and login this host
    /// uses instead of its own; see `resolved(_:)`.
    public var identityID: UUID?
    /// From this Mac on: each jump host in order, the last next to the server.
    public var jumps: [JumpHost]
    public var proxy: Proxy?
    /// Off by default: anyone with root on the server could use your keys
    /// while you are connected.
    public var agentForwarding: Bool
    /// No AI gets anything from a session on this host.
    public var neverAI = false
    /// A snippet typed once the shell is up.
    public var startupSnippet: UUID?
    public var reattach: String
    public var environment: [EnvVar]
    public var theme: String?
    public var font: String?
    public var fontSize: Double?
    /// Seconds between keep-alives (ServerAliveInterval).
    public var keepAlive: Int
    public var backspace: Backspace
    public var charset: String
    /// The ~/.ssh/config `Host` it was made from by editing that entry: this
    /// one is listed in its place, whatever its name and address are now.
    public var configAlias: String?

    public static let defaultKeepAlive = 30

    public init(id: UUID = UUID(), label: String = "", host: String, port: Int = 22, user: String,
                group: String? = nil, tags: [String] = [], auth: Auth = .key, identity: String = "",
                agent: AgentKey? = nil, jumps: [JumpHost] = [], proxy: Proxy? = nil, agentForwarding: Bool = false,
                startupSnippet: UUID? = nil, reattach: Reattach = .off, environment: [EnvVar] = [],
                theme: String? = nil, font: String? = nil, fontSize: Double? = nil,
                keepAlive: Int = SavedHost.defaultKeepAlive, backspace: Backspace = .delete, charset: String = "UTF-8") {
        self.id = id
        self.label = label
        self.host = host
        self.port = port
        self.user = user
        self.group = Tunnel.cleanGroup(group)
        self.tags = tags
        self.auth = auth
        self.identity = identity
        self.agent = agent
        self.jumps = jumps
        self.proxy = proxy
        self.agentForwarding = agentForwarding
        self.startupSnippet = startupSnippet
        self.reattach = reattach.rawValue
        self.environment = environment
        self.theme = theme
        self.font = font
        self.fontSize = fontSize
        self.keepAlive = keepAlive
        self.backspace = backspace
        self.charset = charset
    }

    enum CodingKeys: String, CodingKey {
        case id, label, host, port, user, group, tags, auth, identity, agent, identityID, jumps, proxy, agentForwarding
        case neverAI, startupSnippet, reattach, environment, theme, font, fontSize, keepAlive, backspace, charset, configAlias
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        host = try c.decode(String.self, forKey: .host)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        user = try c.decodeIfPresent(String.self, forKey: .user) ?? ""
        group = Tunnel.cleanGroup(try c.decodeIfPresent(String.self, forKey: .group))
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        auth = try c.decodeIfPresent(Auth.self, forKey: .auth) ?? .key
        identity = try c.decodeIfPresent(String.self, forKey: .identity) ?? ""
        agent = try c.decodeIfPresent(AgentKey.self, forKey: .agent)
        identityID = try c.decodeIfPresent(UUID.self, forKey: .identityID)
        jumps = try c.decodeIfPresent([JumpHost].self, forKey: .jumps) ?? []
        proxy = try c.decodeIfPresent(Proxy.self, forKey: .proxy)
        agentForwarding = try c.decodeIfPresent(Bool.self, forKey: .agentForwarding) ?? false
        neverAI = try c.decodeIfPresent(Bool.self, forKey: .neverAI) ?? false
        startupSnippet = try c.decodeIfPresent(UUID.self, forKey: .startupSnippet)
        reattach = try c.decodeIfPresent(String.self, forKey: .reattach) ?? Reattach.off.rawValue
        environment = try c.decodeIfPresent([EnvVar].self, forKey: .environment) ?? []
        theme = try c.decodeIfPresent(String.self, forKey: .theme)
        font = try c.decodeIfPresent(String.self, forKey: .font)
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize)
        keepAlive = try c.decodeIfPresent(Int.self, forKey: .keepAlive) ?? Self.defaultKeepAlive
        backspace = try c.decodeIfPresent(Backspace.self, forKey: .backspace) ?? .delete
        charset = try c.decodeIfPresent(String.self, forKey: .charset) ?? "UTF-8"
        configAlias = try c.decodeIfPresent(String.self, forKey: .configAlias)
    }

    public var reattachMode: Reattach { Reattach(rawValue: reattach) ?? .off }

    /// The label, or the address when there is none.
    public var name: String {
        let l = label.trimmingCharacters(in: .whitespaces)
        return l.isEmpty ? host : l
    }

    /// "deploy@pi.local:2222"
    public var address: String {
        (user.isEmpty ? "" : user + "@") + host + (port == 22 ? "" : ":\(port)")
    }

    /// Where its password is kept in the Keychain (service `keychainService`):
    /// under its identity when it uses one, else under the host itself.
    public var keychainAccount: String { (identityID ?? id).uuidString }
    public static let keychainService = "Tunnels terminal password"

    /// The server as a `Tunnel` with no forwards, for the login limiter, the
    /// shared connection and the host list. A password host has no key path.
    public var server: Tunnel {
        var t = Tunnel(id: id, name: name, host: host, port: port, user: user,
                       keyPath: auth == .key || auth == .securityKey ? identity : "",
                       forwards: [], jump: jumps.last, group: group)
        if auth == .agent { t.agent = agent }
        if jumps.count > 1 { t.viaJumps = Array(jumps.dropLast()) }
        return t
    }

    /// A server Tunnels knows from a tunnel or ~/.ssh/config, as a saved host
    /// that logs in the same way: the reverse of `server`.
    public init(from t: Tunnel, name: String) {
        self.init(label: name, host: t.host, port: t.port, user: t.user, group: t.group,
                  auth: t.agent != nil ? .agent : t.keyPath.hasSuffix("_sk") ? .securityKey : .key,
                  identity: t.keyPath, agent: t.agent, jumps: t.jumpChain)
    }

    /// A tunnel's server, to log into with its password once and add the
    /// tunnel's key. Nil where that password could be asked for by, and so
    /// handed to, anything but the server itself (a jump host), and for a
    /// public relay. It is never saved, and the tunnel keeps its key.
    public static func passwordLogin(for t: Tunnel) -> SavedHost? {
        guard t.jumpChain.isEmpty, t.shareRelay == nil, !t.user.isEmpty else { return nil }
        return SavedHost(label: t.name, host: t.host, port: t.port, user: t.user, auth: .password)
    }

    /// What's wrong with it, in words, or nil when it can be saved.
    public var problem: String? {
        let h = host.trimmingCharacters(in: .whitespaces)
        if h.isEmpty { return "Type the server's address." }
        if h.contains(" ") || h.hasPrefix("-") { return "The address can't contain spaces or start with \u{201C}-\u{201D}." }
        if !(1...65535).contains(port) { return "The port must be between 1 and 65535." }
        if user.trimmingCharacters(in: .whitespaces).isEmpty { return "Type the user to log in as." }
        switch auth {
        case .key, .securityKey:
            if identity.trimmingCharacters(in: .whitespaces).isEmpty { return "Pick the key to log in with." }
        case .agent:
            if agent == nil { return "Pick a key from your ssh agent." }
        case .password: break
        }
        if proxy != nil && !jumps.isEmpty { return "Use a jump host or a proxy, not both." }
        if case .command(let c)? = proxy, c.trimmingCharacters(in: .whitespaces).isEmpty {
            return "Type the proxy command, or turn the proxy off."
        }
        for e in environment where !Self.validEnvName(e.name) {
            return "\u{201C}\(e.name)\u{201D} isn't a valid variable name."
        }
        if !(5...600).contains(keepAlive) { return "Keep alive must be between 5 and 600 seconds." }
        return nil
    }

    static func validEnvName(_ n: String) -> Bool {
        guard let f = n.unicodeScalars.first, f == "_" || CharacterSet.letters.contains(f) else { return false }
        return n.unicodeScalars.allSatisfy { $0 == "_" || ($0.isASCII && CharacterSet.alphanumerics.contains($0)) }
    }

    /// A saved host from a pasted ssh command ("ssh -p 2222 -i ~/.ssh/pi deploy@pi.local").
    public static func from(command: String) -> SavedHost? {
        guard case .success(let r) = SSHCommandParser.parse(command) else {
            return QuickHost.parse(command).map { SavedHost(host: $0.host, port: $0.port, user: $0.user) }
        }
        let t = r.tunnel
        var h = SavedHost(host: t.host, port: t.port, user: t.user, identity: t.keyPath, jumps: t.jumpChain)
        if let a = t.agent { h.auth = .agent; h.agent = a }
        else if t.keyPath.hasSuffix("_sk") { h.auth = .securityKey }
        else if t.keyPath.isEmpty { h.auth = .password }
        return h
    }
}

/// hosts.json: the person's saved terminal hosts.
public struct SavedHostStore: Sendable {
    public let url: URL
    public init(url: URL = AppPaths.directory.appendingPathComponent("hosts.json")) { self.url = url }

    public func load() -> [SavedHost] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([SavedHost].self, from: d)) ?? []
    }

    public func save(_ list: [SavedHost]) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AppPaths.writePrivate(try e.encode(list), to: url)
    }

    /// Where the passwords of all hosts are kept, each once.
    public func passwordAccounts() -> [String] {
        Array(Set(load().filter { $0.auth == .password }.map(\.keychainAccount) + SavedIdentityStore().load().filter { $0.auth == .password }.map(\.id.uuidString))).sorted()
    }

    /// Adds or replaces (by id).
    public func upsert(_ h: SavedHost) throws {
        var list = load()
        if let i = list.firstIndex(where: { $0.id == h.id }) { list[i] = h } else { list.append(h) }
        try save(list)
    }

    public func remove(_ id: UUID) throws { try save(load().filter { $0.id != id }) }
}

extension SSHCommandBuilder {
    /// Environment for a password host's ssh: ssh asks the askpass helper
    /// (`helper`, Tunnels itself) instead of the terminal, and the helper
    /// reads only this host's Keychain item.
    public static func askpassEnvironment(for h: SavedHost, helper: String) -> [String: String] {
        h.auth == .password ? askpassEnvironment(account: h.keychainAccount, helper: helper) : [:]
    }

    static func askpassEnvironment(account: String, helper: String) -> [String: String] {
        ["SSH_ASKPASS": helper, "SSH_ASKPASS_REQUIRE": "force", "DISPLAY": ":0", askpassAccountVariable: account]
    }

    public static let askpassAccountVariable = "TUNNELS_ASKPASS_ACCOUNT"

    /// Whether a prompt ssh hands the askpass helper is a password prompt it
    /// may answer. A passphrase, a host-key question or anything else gets
    /// nothing.
    public static func isPasswordPrompt(_ prompt: String) -> Bool {
        let p = prompt.lowercased()
        return p.hasSuffix("password:") || p.hasSuffix("password: ") || p.contains("'s password")
    }

    /// The options a saved host changes on an interactive session, after
    /// the usual ones. Later `-o` values don't override earlier ones in ssh,
    /// so the callers put these first where they replace a default.
    func savedHostOptions(_ h: SavedHost, reuse: String?) -> (replacing: [String: String], extra: [String]) {
        var replace: [String: String] = ["ServerAliveInterval": "ServerAliveInterval=\(h.keepAlive)"]
        if h.auth == .password {
            // One password try, no key or keyboard-interactive tries before it.
            replace["BatchMode"] = "BatchMode=no"
            replace["PreferredAuthentications"] = "PreferredAuthentications=password,keyboard-interactive"
            replace["PasswordAuthentication"] = "PasswordAuthentication=yes"
            replace["KbdInteractiveAuthentication"] = "KbdInteractiveAuthentication=yes"
            replace["IdentitiesOnly"] = "IdentitiesOnly=yes"
        }
        if h.auth == .securityKey { replace["BatchMode"] = "BatchMode=no" }
        var extra: [String] = []
        if h.auth == .password {
            extra += ["-o", "NumberOfPasswordPrompts=1", "-o", "PubkeyAuthentication=no"]
        }
        if h.agentForwarding { extra += ["-o", "ForwardAgent=yes"] }
        if let p = h.proxy, reuse == nil, h.jumps.isEmpty { extra += ["-o", "ProxyCommand=" + p.proxyCommand] }
        for e in h.environment where SavedHost.validEnvName(e.name) {
            extra += ["-o", "SetEnv=" + e.name + "=" + Self.quoteOption(e.value)]
        }
        return (replace, extra)
    }
}
