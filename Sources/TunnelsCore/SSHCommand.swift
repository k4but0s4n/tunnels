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

    public init(sshPath: String = SSHCommandBuilder.systemSSH, appleKeychain: Bool = SSHCommandBuilder.isApple) {
        self.sshPath = sshPath
        self.appleKeychain = appleKeychain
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

    public func arguments(for t: Tunnel, mode: SSHMode = .tunnel) -> [String] {
        var a: [String] = []
        if mode == .tunnel {
            // A relay share keeps a session without a shell or terminal (-T):
            // the relay writes the share's address there. Everything else
            // runs no command at all (-N).
            a.append(t.shareRelay == nil ? "-N" : "-T")
        }
        // Read no ssh config file: an `IdentityFile` there would add a second
        // key to the one chosen here. Values from ~/.ssh/config are read by
        // the app when the tunnel is created instead.
        a += ["-F", "none"]
        for o in Self.requiredOptions { a += ["-o", o] }
        if let k = t.agent {
            // The agent's key, and only it: IdentitiesOnly with the public
            // key file makes ssh offer just the matching key from the agent.
            a += ["-o", "IdentityAgent=" + Self.quoteOption(k.socketPath)]
            a += ["-i", k.identityFile.path]
        } else {
            if appleKeychain { a += ["-o", "UseKeychain=yes", "-o", "AddKeysToAgent=yes"] }
            a += ["-i", t.keyPath]
        }
        a += ["-p", String(t.port)]
        if !t.user.isEmpty { a += ["-l", t.user] }
        if mode == .tunnel {
            for f in t.forwards { a += Self.forwardArgument(f) }
        }
        if let j = t.jump { a += ["-o", "ProxyCommand=" + proxyCommand(for: j)] }
        a.append("--")
        a.append(t.host)
        if mode == .test { a.append("true") }
        if case .run(let command) = mode { a.append(command) }
        return a
    }

    /// The command as one line a person can paste in Terminal.
    public func commandLine(for t: Tunnel, mode: SSHMode = .tunnel) -> String {
        ([sshPath] + arguments(for: t, mode: mode)).map(shellQuote).joined(separator: " ")
    }

    public static func forwardArgument(_ f: Forward) -> [String] {
        switch f.kind {
        case .local:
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
    public func proxyCommand(for j: JumpHost) -> String {
        var parts = [sshPath, "-F", "none"]
        let opts = Self.requiredOptions.filter { !$0.hasPrefix("LogLevel=") && !$0.hasPrefix("ExitOnForwardFailure=") }
        for o in opts { parts += ["-o", o] }
        if appleKeychain { parts += ["-o", "UseKeychain=yes"] }
        parts += ["-i", j.keyPath, "-p", String(j.port)]
        if !j.user.isEmpty { parts += ["-l", j.user] }
        // `%` is a token character in ProxyCommand; escape literal ones.
        let quoted = parts.map { shellQuote($0).replacingOccurrences(of: "%", with: "%%") }
        return "exec " + quoted.joined(separator: " ") + " -W '[%h]:%p' -- " + shellQuote(j.host).replacingOccurrences(of: "%", with: "%%")
    }

    /// ssh splits an -o value at spaces unless it is in double quotes
    /// (1Password's socket path has a space in "Group Containers").
    static func quoteOption(_ v: String) -> String {
        v.contains(" ") ? "\"" + v + "\"" : v
    }

    static func bracket(_ host: String) -> String {
        host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    }
}

/// Quotes a word for a POSIX shell, leaving plain words as they are.
public func shellQuote(_ s: String) -> String {
    if s.isEmpty { return "''" }
    let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789@%+=:,./_-")
    if s.unicodeScalars.allSatisfy({ safe.contains($0) }) { return s }
    return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
