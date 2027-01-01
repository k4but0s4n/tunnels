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
        case .password: how = Wording.passwordKept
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
        try AppPaths.writePrivate(try e.encode(list), to: url)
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
        case "ssh-mldsa44-ed25519": return "ed25519 with ML-DSA"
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

    /// Where a key is used, short: "Metrics", "4 tunnels, 5 hosts".
    public static func usedBy(_ uses: [Use]) -> String {
        guard uses.count > 1 else { return uses.first?.name ?? "Nothing yet" }
        func n(_ word: String, _ is: (String) -> Bool) -> String? {
            let c = uses.filter { `is`($0.kind) }.count
            return c == 0 ? nil : "\(c) \(c == 1 ? word : word == "identity" ? "identities" : word + "s")"
        }
        return [n("tunnel") { $0.hasPrefix("tunnel") }, n("host") { $0.hasPrefix("terminal") || $0 == "tunnel and terminal" },
                n("jump host") { $0 == "jump host" }, n("identity") { $0 == "identity" }].compactMap { $0 }.joined(separator: ", ")
    }

    public static func expand(_ p: String) -> String { (p as NSString).expandingTildeInPath }

    /// Whether ssh can use a key now, in words.
    public enum State: Equatable, Sendable {
        case ready, unlocked, locked, needsTouch
        public var words: String {
            switch self {
            case .ready: return "Ready"
            case .unlocked: return "Ready, unlocked"
            case .locked: return "Locked"
            case .needsTouch: return "Ready, needs a touch"
            }
        }
    }

    /// Asks only the ssh agent on this computer.
    public static func state(of k: SSHKeyFile) -> State {
        if k.isSecurityKey { return .needsTouch }
        return !k.encrypted ? .ready : AgentCheck.keyIsUnlocked(k.path) ? .unlocked : .locked
    }

    /// Whether the ssh agent holds the key at `path` now (on a Mac, after
    /// loading what the Keychain has saved). Never prompts.
    public static func isUnlocked(_ path: String) -> Bool { AgentCheck.keyIsUnlocked(path) }

    public static func fingerprint(of k: SSHKeyFile) -> String? { AgentCheck.fingerprint(k.path) }

    public struct CopyProblem: Error, Equatable, CustomStringConvertible { public var description: String }

    /// Copies a key pair into ~/.ssh, readable only by you, and returns the
    /// new private key's path. One that is there already stays as it is.
    public static func copyIn(_ path: String, to dir: String = directory) throws -> String {
        let src = path.hasSuffix(".pub") ? String(path.dropLast(4)) : path
        let name = (src as NSString).lastPathComponent, dest = dir + "/" + name
        let fm = FileManager.default
        guard fm.fileExists(atPath: src), fm.fileExists(atPath: src + ".pub") else {
            throw CopyProblem(description: "Both halves of the key are needed, side by side: \(name) and \(name).pub.")
        }
        if URL(fileURLWithPath: src).resolvingSymlinksInPath() == URL(fileURLWithPath: dest).resolvingSymlinksInPath() { return dest }
        if let p = nameProblem(name, in: dir) { throw CopyProblem(description: p) }
        guard let pub = try? String(contentsOfFile: src + ".pub", encoding: .utf8),
              AgentKey(socket: "", publicKey: pub.split(whereSeparator: \.isNewline).first.map(String.init) ?? "").isWellFormed else {
            throw CopyProblem(description: "\(name).pub isn't an ssh public key.")
        }
        do {
            try fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Never readable by others, not even for a moment.
            let key = try Data(contentsOf: URL(fileURLWithPath: src))
            guard fm.createFile(atPath: dest, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteNoPermission) }
            try key.write(to: URL(fileURLWithPath: dest))
            try fm.copyItem(atPath: src + ".pub", toPath: dest + ".pub")
            return dest
        } catch { throw CopyProblem(description: "Couldn't copy the key: \(error.localizedDescription)") }
    }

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
    /// `postQuantum`: also stands up to a quantum computer. OpenSSH 10.6 and
    /// later, here and on the server.
    public static func generateArguments(name: String, comment: String, securityKey: Bool = false, postQuantum: Bool = false,
                                         in dir: String = directory) -> [String] {
        ["-q", "-t", securityKey ? "ed25519-sk" : postQuantum ? "ssh-mldsa44-ed25519" : "ed25519", "-f", dir + "/" + name, "-N", "", "-C", comment]
    }

    /// The same as a command for a terminal, where ssh-keygen itself asks for
    /// what only the person may type: a passphrase, a security key's PIN.
    /// With `unlock`, ssh-add then asks for the passphrase once more and
    /// gives the key to the agent.
    public static func generateCommand(name: String, comment: String, securityKey: Bool, passphrase: Bool, unlock: Bool,
                                       in dir: String = directory) -> String {
        let path = shellQuote(dir + "/" + name)
        return "ssh-keygen -t \(securityKey ? "ed25519-sk" : "ed25519") -f \(path) -C \(shellQuote(comment))"
            + (passphrase ? "" : " -N ''") + (passphrase && unlock ? " && \(unlockCommand(path: dir + "/" + name))" : "")
    }
    public static func unlockCommand(path: String) -> String { "ssh-add \(shellQuote(path))" }
    /// Adds a passphrase, or changes the one it has.
    public static func passphraseCommand(path: String) -> String { "ssh-keygen -p -f \(shellQuote(path))" }

    /// The command run on a server, over one login, to add `publicKey` to
    /// ~/.ssh/authorized_keys. Keeps the keys already there, adds this one
    /// once, and fixes the permissions sshd insists on. Nil when it isn't
    /// one public key line.
    public static func installCommand(publicKey: String) -> String? {
        let k = AgentKey(socket: "", publicKey: publicKey)
        guard k.isWellFormed, !publicKey.contains("\n"), !publicKey.contains("\r") else { return nil }
        let q = shellQuote(k.publicKey)
        // Run by sh, whatever shell the account has. A last line without its
        // newline is ended first, or the new key would spoil it.
        return "sh -c " + shellQuote("umask 077 && mkdir -p ~/.ssh && touch ~/.ssh/authorized_keys && "
            + "{ grep -qxF \(q) ~/.ssh/authorized_keys || { "
            + "{ test -z \"$(tail -c 1 ~/.ssh/authorized_keys)\" || echo >> ~/.ssh/authorized_keys; } && "
            + "printf '%s\\n' \(q) >> ~/.ssh/authorized_keys; }; } && "
            + "chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys")
    }

    /// The same, short enough to read before pasting it on the server. The
    /// empty line it starts with keeps the key off a last line that has no
    /// newline; sshd skips empty lines.
    public static func manualInstallCommand(publicKey: String) -> String? {
        let k = AgentKey(socket: "", publicKey: publicKey)
        guard k.isWellFormed, !publicKey.contains("\n"), !publicKey.contains("\r") else { return nil }
        return "mkdir -p ~/.ssh && printf '\\n%s\\n' \(shellQuote(k.publicKey)) >> ~/.ssh/authorized_keys"
            + " && chmod 700 ~/.ssh && chmod 600 ~/.ssh/authorized_keys"
    }
}

/// ~/.ssh/known_hosts, as the Known hosts mockup lists it.
public struct KnownHostEntry: Equatable, Sendable, Identifiable {
    /// What a line is for, besides one server's key.
    public enum Mark: String, Sendable { case authority = "@cert-authority", revoked = "@revoked" }

    /// The names on the line ("db.example.net", "[pi.local]:2222"), or
    /// "hashed" when ssh hashed them and none of your servers has that name.
    public var host: String
    public var type: String
    public var fingerprint: String
    /// The line's number in the file, from 1.
    public var line: Int
    public var mark: Mark?

    public var id: String { "\(line)" }
    public var isHashed: Bool { host == Self.hashed }
    static let hashed = "hashed"

    /// "SHA256:7mQ2…kP0c"
    public var shortFingerprint: String {
        guard fingerprint.count > 20, let colon = fingerprint.firstIndex(of: ":") else { return fingerprint }
        let body = fingerprint[fingerprint.index(after: colon)...]
        return fingerprint[...colon] + body.prefix(4) + "…" + body.suffix(4)
    }

    /// One line of the file: "[@mark] names type key [comment]".
    struct Line { var number: Int, mark: Mark?, names: String, type: String, key: String }
    static func lines(of file: String) -> [Line] {
        file.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { i, raw in
            var f = raw.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" }).map(String.init)
            guard let first = f.first, !first.hasPrefix("#") else { return nil }
            var mark: Mark?
            if first.hasPrefix("@") {
                guard let m = Mark(rawValue: first) else { return nil }
                mark = m
                f.removeFirst()
            }
            guard f.count >= 3 else { return nil }
            return Line(number: i + 1, mark: mark, names: f[0], type: f[1], key: f[2])
        }
    }

    /// The entries of `file`, with what `ssh-keygen -l` said of their keys:
    /// "256 SHA256:… 12 (ED25519)", where 12 is the line. (Asked for the file
    /// itself, it leaves out lines and shows a line's comment as its server.)
    static func parse(_ file: String, fingerprints output: String) -> [KnownHostEntry] {
        var prints: [Int: (String, String)] = [:]
        for raw in output.split(separator: "\n") {
            let p = raw.split(separator: " ")
            guard p.count == 4, let n = Int(p[2]), p[3].hasPrefix("("), p[3].hasSuffix(")") else { continue }
            prints[n] = (String(p[1]), p[3].dropFirst().dropLast().lowercased())
        }
        return lines(of: file).compactMap { l in
            guard let (print, type) = prints[l.number] else { return nil }
            return KnownHostEntry(host: l.names.hasPrefix("|1|") ? hashed : l.names, type: type, fingerprint: print, line: l.number, mark: l.mark)
        }
    }

    /// Whether this line is for `host` on `port`.
    public func matches(host h: String, port: Int) -> Bool {
        let name = HostKeys.knownHostsName(host: h, port: port).lowercased()
        return host.lowercased().split(separator: ",").contains { $0 == name }
    }

    /// `ssh-keygen -R` takes out a server's own keys by name. It leaves
    /// marked lines and patterns alone.
    public var canForget: Bool { mark == nil && !isHashed && !host.contains(where: { "*?!".contains($0) }) }
}

/// A server's lines together: ssh keeps one for each type of key it has.
public struct KnownServer: Equatable, Sendable, Identifiable {
    /// Its keys, the one ssh prefers first.
    public var keys: [KnownHostEntry]
    public var id: String { keys[0].isHashed ? "line \(keys[0].line)" : (keys[0].mark?.rawValue ?? "") + keys[0].host }

    /// In the order of the file. A scrambled name stands alone: it can't be
    /// told which others are the same server.
    public static func group(_ all: [KnownHostEntry]) -> [KnownServer] {
        var out: [KnownServer] = [], at: [String: Int] = [:]
        for e in all {
            let s = KnownServer(keys: [e])
            if let i = at[s.id] { out[i].keys.append(e) } else { at[s.id] = out.count; out.append(s) }
        }
        let order = ["mldsa44-ed25519": -1, "ed25519": 0, "ecdsa": 1, "rsa": 2]
        return out.map { s in KnownServer(keys: s.keys.sorted { (order[$0.type] ?? 9, $0.line) < (order[$1.type] ?? 9, $1.line) }) }
    }
}

extension HostKeys {
    /// Every line of known_hosts with its fingerprint. ssh may have hashed
    /// the names; `servers`, those Tunnels knows, get theirs back.
    public static func entries(file: String = knownHostsPath, servers: [ServerKey] = []) -> [KnownHostEntry] {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
        let lines = KnownHostEntry.lines(of: text)
        let keys = lines.map { "\($0.type) \($0.key) \($0.number)" }.joined(separator: "\n")
        guard !lines.isEmpty, let out = run("/usr/bin/ssh-keygen", ["-l", "-E", "sha256", "-f", "-"], input: keys + "\n") else { return [] }
        var all = KnownHostEntry.parse(text, fingerprints: out)
        guard all.contains(where: \.isHashed) else { return all }
        for s in Set(servers) {
            let name = knownHostsName(host: s.host, port: s.port)
            guard let found = run("/usr/bin/ssh-keygen", ["-F", name, "-f", file]) else { continue }
            // "# Host db found: line 6"
            let at = Set(found.split(separator: "\n").filter { $0.hasPrefix("# Host ") }
                .compactMap { $0.components(separatedBy: "found: line ").last?.split(separator: " ").first.flatMap { Int($0) } })
            for i in all.indices where all[i].isHashed && at.contains(all[i].line) { all[i].host = name }
        }
        return all
    }

    static func fingerprint(publicKey: String) -> String? {
        run("/usr/bin/ssh-keygen", ["-l", "-E", "sha256", "-f", "-"], input: publicKey + "\n")?.split(separator: " ").first { $0.hasPrefix("SHA256:") }.map(String.init)
    }

    /// Forgets a server's keys (`ssh-keygen -R`), so the next connection
    /// asks to check its identity again. ssh-keygen keeps a .old copy.
    @discardableResult
    public static func forget(host: String, port: Int, file: String = knownHostsPath) -> Bool {
        forget(name: knownHostsName(host: host, port: port), file: file)
    }

    /// Forgets the server of a line, under each name it has there.
    @discardableResult
    public static func forget(_ e: KnownHostEntry, file: String = knownHostsPath) -> Bool {
        e.canForget && e.host.split(separator: ",").map { forget(name: String($0), file: file) }.allSatisfy { $0 }
    }

    private static func forget(name: String, file: String) -> Bool {
        Spawn.run("/usr/bin/ssh-keygen", ["-R", name, "-f", file])?.status == 0
    }
}
