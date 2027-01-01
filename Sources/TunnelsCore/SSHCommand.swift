import Foundation

public enum SSHMode: Equatable, Sendable {
    /// `ssh -N …` holding the forwards open.
    case tunnel
    /// One login that runs `true` and exits ("Test connection").
    case test
    /// One login that runs a fixed command of Tunnels' own and exits
    /// ("What's on this server?"). Never a command a person typed.
    case run(String)
}

/// Builds the exact `ssh` argument list. This is where the anti-ban rules
/// live: one key only, no config file that could add more keys, no password
/// or keyboard-interactive tries, and host keys always checked.
public struct SSHCommandBuilder: Sendable {
    public static let systemSSH = "/usr/bin/ssh"

    public var sshPath: String
    /// Adds `UseKeychain=yes` so a key with a passphrase stored in the macOS
    /// Keychain works without a prompt. Apple's ssh only, so off on Linux.
    public var appleKeychain: Bool
    /// Where a running tunnel keeps its shared connection (ssh's
    /// ControlMaster), so a port list or check on the same server goes over
    /// it instead of logging in again. Nil turns sharing off.
    public var controlDirectory: String?
    /// Whether a server may only be reached with post-quantum encryption.
    public var postQuantum: @Sendable (Tunnel) -> Bool = { _ in false }

    /// As the person set it, looked up at each connection.
    public static func standard() -> SSHCommandBuilder {
        var b = SSHCommandBuilder(controlDirectory: AppPaths.controlDirectory)
        b.postQuantum = { EncryptionRules.load().requires($0) }
        return b
    }

    /// For the connection that leaves this computer: the server's own, or the
    /// first jump host's, which everything else then travels in.
    private func encryption(_ t: Tunnel, first: Bool) -> [String] {
        first && postQuantum(t) ? ["-o", EncryptionRules.option] : []
    }

    public init(sshPath: String = SSHCommandBuilder.systemSSH, appleKeychain: Bool = SSHCommandBuilder.isApple,
                controlDirectory: String? = nil) {
        self.sshPath = sshPath
        self.appleKeychain = appleKeychain
        self.controlDirectory = controlDirectory
    }

    /// The shared-connection socket of a tunnel, or nil when it has none.
    /// A relay share has none: the relay runs no commands. Nor does a
    /// Connect receiver.
    /// It has another name when post-quantum encryption is required, so a
    /// connection that was opened without it is never found and used.
    public func controlPath(for t: Tunnel) -> String? {
        guard let dir = controlDirectory, t.shareRelay == nil, t.receiver == nil else { return nil }
        let name = String(t.id.uuidString.lowercased().filter { $0 != "-" }.prefix(12))
        return dir + "/" + (postQuantum(t) ? String(name.dropLast()) + "q" : name)
    }

    /// ssh expands `%` tokens in ControlPath and splits at spaces.
    static func controlPathOption(_ path: String) -> String {
        "ControlPath=" + quoteOption(path.replacingOccurrences(of: "%", with: "%%"))
    }

    public static var isApple: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    /// Options present on every connection, in this order.
    public static let requiredOptions: [String] = [
        "IdentitiesOnly=yes",
        "BatchMode=yes",
        "ExitOnForwardFailure=yes",
        "ServerAliveInterval=30",
        "ServerAliveCountMax=3",
        "ConnectTimeout=15",
        // Never turned off: an unknown or changed host key stops the tunnel.
        "StrictHostKeyChecking=yes",
        // Only the one key is tried; no password or keyboard-interactive
        // attempts that a server would count as failed logins.
        "PreferredAuthentications=publickey",
        "PasswordAuthentication=no",
        "KbdInteractiveAuthentication=no",
        "ConnectionAttempts=1",
        // Makes ssh print "Authenticated to …", which is how the app knows a
        // login succeeded (as opposed to a network failure).
        "LogLevel=VERBOSE",
    ]

    /// With `overConnection`, a test or command goes through the running
    /// tunnel's shared connection and nothing else: if that connection is
    /// gone, ssh fails at once (ProxyCommand=false) instead of logging in.
    public func arguments(for t: Tunnel, mode: SSHMode = .tunnel, overConnection: Bool = false) -> [String] {
        var a: [String] = []
        if mode == .tunnel {
            // A relay share keeps a session without a shell or terminal (-T):
            // the relay writes the share's address there. Everything else
            // runs no command at all (-N).
            a.append(t.shareRelay == nil && t.receiverCommand == nil ? "-N" : "-T")
        }
        // Read no ssh config file: an `IdentityFile` there would add a second
        // key to the one chosen here. Values from ~/.ssh/config are read by
        // the app when the tunnel is created instead.
        a += ["-F", "none"]
        let password = t.isMonitor && mode == .tunnel && t.passwordLogin != nil
        for o in Self.requiredOptions { a += ["-o", password ? PasswordLogin.options[String(o.prefix { $0 != "=" })] ?? o : o] }
        if password { for o in PasswordLogin.more { a += ["-o", o] } }
        for o in t.receiver?.options ?? [] { a += ["-o", o] }
        a += encryption(t, first: t.jumpChain.isEmpty && !(overConnection && mode != .tunnel))
        a += Self.identityOptions(t)
        let control = controlPath(for: t)
        if mode == .tunnel, let cp = control {
            // This tunnel's connection can carry other sessions to the same
            // server. It ends with the tunnel (ControlPersist=no), and the
            // forwards stay this connection's own.
            a += ["-o", "ControlMaster=yes", "-o", Self.controlPathOption(cp), "-o", "ControlPersist=no"]
        }
        let reuse = overConnection && mode != .tunnel ? control : nil
        if let cp = reuse {
            // -n: no input. A shared session otherwise stays open after the
            // command ends, waiting for input that never comes.
            a.append("-n")
            a += ["-o", "ControlMaster=no", "-o", Self.controlPathOption(cp), "-o", "ProxyCommand=false"]
        }
        if let k = t.agent {
            // The agent's key, and only it: IdentitiesOnly with the public
            // key file makes ssh offer just the matching key from the agent.
            a += ["-o", "IdentityAgent=" + Self.quoteOption(k.socketPath)]
            a += ["-i", k.identityFile.path]
        } else if !password {
            if appleKeychain { a += ["-o", "UseKeychain=yes", "-o", "AddKeysToAgent=yes"] }
            a += ["-i", t.keyPath]
        }
        a += ["-p", String(t.port)]
        if !t.user.isEmpty { a += ["-l", t.user] }
        if mode == .tunnel {
            for f in t.forwards { a += Self.forwardArgument(f) }
        }
        if !t.jumpChain.isEmpty, reuse == nil { a += ["-o", "ProxyCommand=" + proxyCommand(chain: t.jumpChain, postQuantum: postQuantum(t))] }
        a.append("--")
        a.append(t.host)
        if mode == .tunnel, let c = t.receiverCommand { a.append(c) }
        if mode == .test { a.append("true") }
        if case .run(let command) = mode { a.append(command) }
        return a
    }

    /// Adds one forward to a running tunnel's connection, or takes it away.
    /// It only talks to the ssh that is there: it never connects.
    public func changeArguments(for t: Tunnel, _ f: Forward, add: Bool) -> [String] {
        var a = ["-F", "none", "-O", add ? "forward" : "cancel"]
        if let cp = controlPath(for: t) { a += ["-o", Self.controlPathOption(cp)] }
        a += ["-o", "ProxyCommand=false"] + Self.forwardArgument(f)
        return a + ["-p", String(t.port)] + (t.user.isEmpty ? [] : ["-l", t.user]) + ["--", t.host]
    }

    /// The shared connection a terminal tab opens when it logs in itself,
    /// one per login (`Tunnel.connectionIdentity`), so more tabs and the file
    /// browser on that server go over it instead of logging in again.
    public func terminalControlPath(for t: Tunnel, saved: SavedHost? = nil) -> String? {
        guard let dir = controlDirectory else { return nil }
        var h: UInt64 = 0xcbf29ce484222325
        for b in t.connectionIdentity(saved: saved).utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return dir + (postQuantum(t) ? "/q" : "/t") + String(String(h, radix: 16).suffix(11))
    }

    /// An interactive session for the built-in terminal: the same single
    /// key and host-key rules, but quiet (no "Authenticated to" lines in the
    /// terminal) and with a terminal. With `reuse`, it goes over that shared
    /// connection and never logs in; otherwise it logs in once and, with
    /// `master`, shares its connection for as long as it lasts. `command` is
    /// a fixed command of Tunnels' own, such as attaching to tmux.
    public func interactiveArguments(for t: Tunnel, reuse: String?, master: String? = nil, command: String? = nil,
                                     saved: SavedHost? = nil, tty: Bool = true) -> [String] {
        var a: [String] = ["-F", "none"]
        a += sessionOptions(for: t, reuse: reuse, saved: saved)
        if reuse == nil, let m = master {
            a += ["-o", "ControlMaster=auto", "-o", Self.controlPathOption(m), "-o", "ControlPersist=no"]
        }
        a += ["-p", String(t.port)]
        if !t.user.isEmpty { a += ["-l", t.user] }
        if command != nil { a.append(tty ? "-t" : "-T") }
        a += ["--", t.host]
        if let command { a.append(command) }
        return a
    }

    /// sftp in batch mode over a shared connection only: it never logs in
    /// (ProxyCommand=false when the connection is gone).
    public func sftpArguments(for t: Tunnel, over controlPath: String, batchFile: String) -> [String] {
        var a: [String] = ["-b", batchFile, "-F", "none"]
        a += sessionOptions(for: t, reuse: controlPath)
        a += ["-P", String(t.port)]
        a.append((t.user.isEmpty ? "" : t.user + "@") + (t.host.contains(":") ? "[\(t.host)]" : t.host))
        a.insert("--", at: a.count - 1)
        return a
    }

    /// `sh` on the server, over an open connection only (see RemoteScript).
    /// `command`: one of Tunnels' own scripts instead (see KeyScript).
    public func scriptArguments(for t: Tunnel, over controlPath: String, command: String = "sh") -> [String] {
        var a: [String] = ["-T", "-F", "none"]
        a += sessionOptions(for: t, reuse: controlPath)
        a += ["-p", String(t.port), "--", (t.user.isEmpty ? "" : t.user + "@") + t.host, command]
        return a
    }

    /// Going another way to a server: its identity is looked up under the name
    /// it was trusted by, so anything else that answers is turned away before
    /// the login.
    private static func identityOptions(_ t: Tunnel) -> [String] {
        guard let s = t.wayOf else { return [] }
        return ["-o", "HostKeyAlias=" + (s.port == 22 ? s.host : "[\(s.host)]:\(s.port)"), "-o", "CheckHostIP=no"]
    }

    private func sessionOptions(for t: Tunnel, reuse: String?, saved: SavedHost? = nil) -> [String] {
        var a: [String] = []
        let changes = saved.map { savedHostOptions($0, reuse: reuse) }
        for o in Self.requiredOptions where !o.hasPrefix("LogLevel=") && !o.hasPrefix("ExitOnForwardFailure=") {
            let key = String(o.prefix { $0 != "=" })
            a += ["-o", changes?.replacing[key] ?? o]
        }
        a += ["-o", "LogLevel=ERROR"]
        for o in t.receiver?.options ?? [] { a += ["-o", o] }
        // A saved host's own proxy carries it to somewhere unknown: the whole
        // way has to do.
        a += encryption(t, first: t.jumpChain.isEmpty && reuse == nil)
        a += Self.identityOptions(t)
        if let cp = reuse {
            a += ["-o", "ControlMaster=no", "-o", Self.controlPathOption(cp), "-o", "ProxyCommand=false"]
        }
        if let k = t.agent {
            a += ["-o", "IdentityAgent=" + Self.quoteOption(k.socketPath), "-i", k.identityFile.path]
        } else if saved?.auth != .password {
            if appleKeychain { a += ["-o", "UseKeychain=yes", "-o", "AddKeysToAgent=yes"] }
            a += ["-i", t.keyPath]
        }
        if let c = changes { a += c.extra }
        if !t.jumpChain.isEmpty, reuse == nil { a += ["-o", "ProxyCommand=" + proxyCommand(chain: t.jumpChain, postQuantum: postQuantum(t))] }
        return a
    }

    /// The command as one line a person can paste in Terminal.
    public func commandLine(for t: Tunnel, mode: SSHMode = .tunnel) -> String {
        ([sshPath] + arguments(for: t, mode: mode)).map(shellQuote).joined(separator: " ")
    }

    public static func forwardArgument(_ f: Forward) -> [String] {
        switch f.kind {
        case .local:
            if let s = f.targetSocket { return ["-L", "\(f.listenPort):\(s)"] }
            return ["-L", "\(f.listenPort):\(bracket(f.targetHost)):\(f.targetPort)"]
        case .remote:
            var spec = "\(f.listenPort):\(bracket(f.targetHost)):\(f.targetPort)"
            if let b = f.bindAddress?.trimmingCharacters(in: .whitespaces), !b.isEmpty, b.lowercased() != "localhost" {
                spec = "\(bracket(b)):" + spec
            }
            return ["-R", spec]
        case .dynamic:
            return ["-D", String(f.listenPort)]
        }
    }

    /// The jump host gets the same rules and its own single key. Built by
    /// hand instead of `-J`, which would read the ssh config for the jump.
    public func proxyCommand(for j: JumpHost) -> String { proxyCommand(chain: [j]) }

    /// A chain of jump hosts: the last hop's ssh reaches its host through a
    /// ProxyCommand for the hops before it. ssh expands `%` once per level,
    /// so the inner command's `%` are doubled once more for each level out.
    public func proxyCommand(chain: [JumpHost], postQuantum: Bool = false) -> String {
        guard let j = chain.last else { return "" }
        var parts = [sshPath, "-F", "none"]
        let opts = Self.requiredOptions.filter { !$0.hasPrefix("LogLevel=") && !$0.hasPrefix("ExitOnForwardFailure=") }
        for o in opts { parts += ["-o", o] }
        if postQuantum, chain.count == 1 { parts += ["-o", EncryptionRules.option] }
        if appleKeychain { parts += ["-o", "UseKeychain=yes"] }
        parts += ["-i", j.keyPath, "-p", String(j.port)]
        if !j.user.isEmpty { parts += ["-l", j.user] }
        if chain.count > 1 {
            let inner = proxyCommand(chain: Array(chain.dropLast()), postQuantum: postQuantum)
            parts += ["-o", "ProxyCommand=" + inner]
        }
        // `%` is a token character in ProxyCommand; escape literal ones.
        let quoted = parts.map { shellQuote($0).replacingOccurrences(of: "%", with: "%%") }
        // No "exec" in front: ssh runs a ProxyCommand as "exec COMMAND"
        // itself, and "exec exec …" fails in the shell.
        return quoted.joined(separator: " ") + " -W '[%h]:%p' -- " + shellQuote(j.host).replacingOccurrences(of: "%", with: "%%")
    }

    /// ssh splits an -o value at spaces unless it is in double quotes
    /// (1Password's socket path has a space in "Group Containers").
    static func quoteOption(_ v: String) -> String {
        v.contains(" ") ? "\"" + v + "\"" : v
    }

    public static func bracket(_ host: String) -> String {
        host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    }
}

extension Tunnel {
    /// What makes two connections the same one: the account, the server, the
    /// way there (every jump host, or a saved host's proxy) and what it logs
    /// in with. The same private address behind two jump hosts is two
    /// servers, so a session may only go over a connection with the same
    /// identity.
    public func connectionIdentity(saved: SavedHost? = nil) -> String {
        var parts = [user, host.lowercased(), String(port)]
        if saved?.auth == .password || passwordLogin != nil {
            parts.append("password")
        } else if let k = agent {
            parts += ["agent", k.socketPath, k.blob]
        } else {
            parts += ["key", AgentKey.expand(keyPath)]
        }
        for j in jumpChain { parts += ["jump", j.user, j.host.lowercased(), String(j.port), AgentKey.expand(j.keyPath)] }
        if jumpChain.isEmpty, let p = saved?.proxy { parts += ["proxy", p.proxyCommand] }
        if let r = receiver { parts += ["receiver", r.alias, r.knownHostsPath, receiverCommand ?? ""] }
        // Each part with its length, so no two lists read the same.
        return parts.map { "\($0.utf8.count):\($0)" }.joined()
    }
}

/// Quotes a word for a POSIX shell, leaving plain words as they are.
public func shellQuote(_ s: String) -> String {
    if s.isEmpty { return "''" }
    let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./_-")
    if s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
    return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
