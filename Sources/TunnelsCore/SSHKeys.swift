import Foundation

/// A user name and how it logs in, shared by several saved hosts (the
/// Keychain mockup's "Identities"). Changing it changes every host using it.
/// A password identity keeps its password in the Keychain under its own id.
public struct SavedIdentity: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var user: String
    public var auth: SavedHost.Auth
    public var identity: String
    public var agent: AgentKey?

    public init(id: UUID = UUID(), name: String, user: String, auth: SavedHost.Auth = .key,
                identity: String = "", agent: AgentKey? = nil) {
        self.id = id
        self.name = name
        self.user = user
        self.auth = auth
        self.identity = identity
        self.agent = agent
    }

    /// "deploy · work_ed25519", "root · password in Keychain"
    public var summary: String {
        let how: String
        switch auth {
        case .key, .securityKey: how = (identity as NSString).lastPathComponent
        case .password: how = "password in Keychain"
        case .agent: how = agent.map { $0.comment.isEmpty ? "agent key" : $0.comment } ?? "agent key"
        }
        return user + " · " + how
    }
}

public struct SavedIdentityStore: Sendable {
    public let url: URL
    public init(url: URL = AppPaths.directory.appendingPathComponent("identities.json")) { self.url = url }

    public func load() -> [SavedIdentity] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([SavedIdentity].self, from: d)) ?? []
    }

    public func save(_ list: [SavedIdentity]) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try e.encode(list).write(to: url, options: .atomic)
    }
}

extension SavedHost {
    /// The host with its identity's login filled in, when it uses one that
    /// still exists. Its password then comes from the identity.
    public func resolved(_ identities: [SavedIdentity]) -> SavedHost {
        guard let iid = identityID, let i = identities.first(where: { $0.id == iid }) else {
            var h = self
            h.identityID = nil
            return h
        }
        var h = self
        h.user = i.user
        h.auth = i.auth
        h.identity = i.identity
        h.agent = i.agent
        return h
    }
}

/// A key pair in ~/.ssh (the Keychain mockup's "Keys").
public struct SSHKeyFile: Equatable, Sendable, Identifiable {
    /// The private key's path.
    public var path: String
    /// "ssh-ed25519 AAAA… comment"
    public var publicKey: String
    public var encrypted: Bool

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
    public var agentKey: AgentKey { AgentKey(socket: "", publicKey: publicKey) }
    public var type: String { agentKey.type }
    public var isSecurityKey: Bool { type.hasPrefix("sk-") }

    /// "ed25519", "RSA", "ed25519-sk"…
    public var shortType: String {
        switch type {
        case "ssh-ed25519": return "ed25519"
        case "ssh-rsa": return "RSA"
        case "sk-ssh-ed25519@openssh.com": return "ed25519-sk"
        case "sk-ecdsa-sha2-nistp256@openssh.com": return "ecdsa-sk"
        default: return type.hasPrefix("ecdsa-") ? "ecdsa" : type
        }
    }

    /// "ed25519 · passphrase", "ed25519-sk · security key, touch to use"
    public var summary: String {
        if isSecurityKey { return shortType + " · security key, touch to use" }
        return shortType + (encrypted ? " · passphrase" : " · ~/.ssh")
    }

    public init(path: String, publicKey: String, encrypted: Bool) {
        self.path = path
        self.publicKey = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.encrypted = encrypted
    }
}

public enum SSHKeys {
    public static var directory: String { NSHomeDirectory() + "/.ssh" }

    /// Every private key with its .pub next to it, by name.
    public static func list(in dir: String = directory) -> [SSHKeyFile] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir) else { return [] }
        return names.filter { $0.hasSuffix(".pub") }.sorted().compactMap { pub in
            let priv = dir + "/" + String(pub.dropLast(4))
            guard FileManager.default.fileExists(atPath: priv),
                  let text = try? String(contentsOfFile: dir + "/" + pub, encoding: .utf8) else { return nil }
            let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let k = SSHKeyFile(path: priv, publicKey: line, encrypted: KeyInspector.isEncrypted(path: priv))
            return k.agentKey.isWellFormed ? k : nil
        }
    }

    /// Where a key is used, in words: "staging · tunnel and terminal".
    public struct Use: Equatable, Sendable {
        public var name: String
        public var kind: String
    }

    public static func uses(of path: String, tunnels: [Tunnel], hosts: [SavedHost], identities: [SavedIdentity]) -> [Use] {
        func same(_ p: String) -> Bool { !p.isEmpty && expand(p) == expand(path) }
        var out: [Use] = []
        let hosts = hosts.map { $0.resolved(identities) }
        var both = Set<String>()
        for t in tunnels where same(t.keyPath) && t.agent == nil && t.shareRelay == nil {
            let key = "\(t.host.lowercased()):\(t.port)"
            let alsoTerminal = hosts.contains { "\($0.host.lowercased()):\($0.port)" == key && same($0.identity) }
            if alsoTerminal { both.insert(key) }
            out.append(Use(name: t.name, kind: alsoTerminal ? "tunnel and terminal" : "tunnel"))
        }
        for h in hosts where (h.auth == .key || h.auth == .securityKey) && same(h.identity) {
            if both.contains("\(h.host.lowercased()):\(h.port)") { continue }
            out.append(Use(name: h.name, kind: h.jumps.isEmpty ? "terminal" : "terminal, via " + h.jumps.map(\.host).joined(separator: ", ")))
        }
        var jumpsSeen = Set<String>()
        for j in tunnels.flatMap(\.jumpChain) + hosts.flatMap(\.jumps) where same(j.keyPath) {
            if jumpsSeen.insert(j.host).inserted { out.append(Use(name: j.host, kind: "jump host")) }
        }
        for i in identities where (i.auth == .key || i.auth == .securityKey) && same(i.identity) {
            out.append(Use(name: i.name, kind: "identity"))
        }
        return out
    }

    static func expand(_ p: String) -> String { (p as NSString).expandingTildeInPath }

    /// A new key's file name: letters, digits, "_", "-" and ".", not taken.
    public static func nameProblem(_ name: String, in dir: String = directory) -> String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return "Name the key, such as work_ed25519." }
        if n.hasPrefix(".") || !n.allSatisfy({ $0.isLetter || $0.isNumber || "_-.".contains($0) }) {
            return "Use letters, digits, \u{201C}_\u{201D}, \u{201C}-\u{201D} and \u{201C}.\u{201D} only."
        }
        if FileManager.default.fileExists(atPath: dir + "/" + n) || FileManager.default.fileExists(atPath: dir + "/" + n + ".pub") {
            return "There is already a key called \(n)."
        }
        return nil
    }

    /// `ssh-keygen` arguments for a new ed25519 key without a passphrase
    /// (one can be added afterwards, typed in a terminal, never here).
    /// `securityKey` makes an ed25519-sk key on a plugged-in FIDO2 key.
    public static func generateArguments(name: String, comment: String, securityKey: Bool = false,
                                         in dir: String = directory) -> [String] {
        ["-q", "-t", securityKey ? "ed25519-sk" : "ed25519", "-f", dir + "/" + name, "-N", "", "-C", comment]
    }

    /// The command run on a server, over one login, to add `publicKey` to
    /// ~/.ssh/authorized_keys. Keeps the keys already there, adds this one
    /// once, and fixes the permissions sshd insists on. Nil when it isn't
    /// one public key line.
    public static func installCommand(publicKey: String) -> String? {
        let k = AgentKey(socket: "", publicKey: publicKey)
        guard k.isWellFormed, !publicKey.contains("\n"), !publicKey.contains("\r") else { return nil }
        let q = shellQuote(k.publicKey)
        return "umask 077 && mkdir -p ~/.ssh && touch ~/.ssh/authorized_keys && "
            + "(grep -qxF \(q) ~/.ssh/authorized_keys || printf '%s\\n' \(q) >> ~/.ssh/authorized_keys) && "
            + "chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys"
    }
}

/// ~/.ssh/known_hosts, as the Known hosts mockup lists it.
public struct KnownHostEntry: Equatable, Sendable, Identifiable {
    /// The names on the line ("db.example.net", "[pi.local]:2222"), or
    /// "hashed" when ssh hashed them.
    public var host: String
    public var type: String
    public var fingerprint: String
    /// The line's number in the file, from 1.
    public var line: Int

    public var id: String { "\(line)" }

    /// "SHA256:7mQ2…kP0c"
    public var shortFingerprint: String {
        guard fingerprint.count > 20, let colon = fingerprint.firstIndex(of: ":") else { return fingerprint }
        let body = fingerprint[fingerprint.index(after: colon)...]
        return fingerprint[...colon] + body.prefix(4) + "…" + body.suffix(4)
    }

    /// `ssh-keygen -l -f known_hosts` output: "256 SHA256:… host (ED25519)".
    public static func parse(fingerprints output: String) -> [KnownHostEntry] {
        var out: [KnownHostEntry] = []
        for (i, raw) in output.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let parts = raw.split(separator: " ")
            guard parts.count >= 4, Int(parts[0]) != nil, parts[1].contains(":"),
                  let last = parts.last, last.hasPrefix("("), last.hasSuffix(")") else { continue }
            let host = parts[2..<(parts.count - 1)].joined(separator: " ")
            out.append(KnownHostEntry(host: host.hasPrefix("|1|") ? "hashed" : host,
                                      type: last.dropFirst().dropLast().lowercased(),
                                      fingerprint: String(parts[1]), line: i + 1))
        }
        return out
    }

    /// Whether this line is for `host` on `port`.
    public func matches(host h: String, port: Int) -> Bool {
        let name = HostKeys.knownHostsName(host: h, port: port).lowercased()
        return host.lowercased().split(separator: ",").contains { $0 == name }
    }
}

extension HostKeys {
    /// Every line of known_hosts with its fingerprint (by `ssh-keygen -l`).
    public static func entries(file: String = knownHostsPath) -> [KnownHostEntry] {
        guard FileManager.default.fileExists(atPath: file),
              let out = Spawn.run("/usr/bin/ssh-keygen", ["-l", "-f", file]) else { return [] }
        return KnownHostEntry.parse(fingerprints: out.stdout)
    }

    /// Forgets a server's keys (`ssh-keygen -R`), so the next connection
    /// asks to check its identity again. ssh-keygen keeps a .old copy.
    @discardableResult
    public static func forget(host: String, port: Int, file: String = knownHostsPath) -> Bool {
        Spawn.run("/usr/bin/ssh-keygen", ["-R", knownHostsName(host: host, port: port), "-f", file])?.status == 0
    }
}
