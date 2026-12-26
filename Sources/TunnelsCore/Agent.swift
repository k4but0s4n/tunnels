import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A key held by an ssh agent (1Password, Secretive, yubikey-agent…) instead
/// of a key file. Tunnels stores the agent's socket and the *public* key,
/// nothing secret. At start it writes the public key to a file and runs ssh
/// with `IdentityAgent=<socket>`, `IdentitiesOnly=yes` and that file as the
/// only identity, so ssh offers exactly this one key from the agent.
public struct AgentKey: Codable, Hashable, Sendable {
    /// The agent's socket, as chosen (may start with ~).
    public var socket: String
    /// One public key line: "ssh-ed25519 AAAA… comment".
    public var publicKey: String

    public init(socket: String, publicKey: String) {
        self.socket = socket
        self.publicKey = publicKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var fields: [Substring] { publicKey.split(separator: " ", omittingEmptySubsequences: true) }
    /// "ssh-ed25519"
    public var type: String { fields.first.map(String.init) ?? "" }
    /// The base64 key itself: what identifies it in the agent's list.
    public var blob: String { fields.count > 1 ? String(fields[1]) : "" }
    /// The comment, often the key's name in 1Password or Secretive.
    public var comment: String { fields.count > 2 ? fields[2...].joined(separator: " ") : "" }

    /// True when it looks like one public key line.
    public var isWellFormed: Bool {
        let t = type
        let knownType = t.hasPrefix("ssh-") || t.hasPrefix("ecdsa-") || t.hasPrefix("sk-")
        return knownType && blob.count > 20 && Data(base64Encoded: blob) != nil
    }

    /// The socket with ~ expanded.
    public var socketPath: String { AgentKey.expand(socket) }

    /// "1Password", "Secretive"… or "the ssh agent".
    public var agentName: String { AgentPreset.name(forSocket: socket) }

    /// A short label for menus: "deploy (ED25519)".
    public var label: String {
        let kind = type.replacingOccurrences(of: "ssh-", with: "").replacingOccurrences(of: "sk-", with: "").uppercased()
        let name = comment.isEmpty ? "…" + String(blob.suffix(8)) : comment
        return "\(name) (\(kind))"
    }

    public static func expand(_ p: String) -> String {
        if p == "~" { return NSHomeDirectory() }
        if p.hasPrefix("~/") { return NSHomeDirectory() + String(p.dropFirst()) }
        return p
    }

    /// The file ssh gets as its only identity. Written before each start.
    public var identityFile: URL {
        AppPaths.directory.appendingPathComponent("agent-keys", isDirectory: true)
            .appendingPathComponent("\(Self.fnv1a(blob)).pub")
    }

    /// Writes `identityFile` (only the public key). Returns a problem in plain words.
    @discardableResult
    public func writeIdentityFile() -> String? {
        let url = identityFile
        do {
            try AppPaths.makePrivateFolder(url.deletingLastPathComponent())
            let text = publicKey + "\n"
            if (try? String(contentsOf: url, encoding: .utf8)) != text {
                try text.write(to: url, atomically: true, encoding: .utf8)
            }
            return nil
        } catch {
            return "Could not write the public key for ssh: \(error.localizedDescription)"
        }
    }

    /// A stable, filename-safe name for a key (FNV-1a, 64 bit).
    static func fnv1a(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    enum CodingKeys: String, CodingKey { case socket, publicKey }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        socket = try c.decode(String.self, forKey: .socket)
        publicKey = try c.decode(String.self, forKey: .publicKey)
    }
}

extension Tunnel {
    /// The key in words: "deploy (ED25519) in 1Password" or "id_ed25519".
    public var keyDescription: String {
        if let k = agent { return "\(k.label) in \(k.agentName)" }
        return (keyPath as NSString).lastPathComponent
    }

    /// The public key, for adding to the server's authorized_keys.
    public var publicKeyText: String? {
        if let k = agent { return k.publicKey }
        return (try? String(contentsOfFile: keyPath + ".pub", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Agents Tunnels knows by name.
public struct AgentPreset: Hashable, Sendable {
    public var name: String
    public var socket: String

    public static let all: [AgentPreset] = [
        AgentPreset(name: "1Password", socket: "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"),
        AgentPreset(name: "1Password", socket: "~/.1password/agent.sock"),
        AgentPreset(name: "Secretive", socket: "~/Library/Containers/com.maxgoedjen.Secretive.SecretAgent/Data/socket.ssh"),
        AgentPreset(name: "yubikey-agent", socket: "/opt/homebrew/var/run/yubikey-agent.sock"),
        AgentPreset(name: "yubikey-agent", socket: "/usr/local/var/run/yubikey-agent.sock"),
    ]

    /// The presets whose socket exists on this Mac, one per name.
    public static func available() -> [AgentPreset] {
        var seen = Set<String>()
        return all.filter { p in
            AgentList.isSocket(AgentKey.expand(p.socket)) && seen.insert(p.name).inserted
        }
    }

    public static func name(forSocket s: String) -> String {
        let path = AgentKey.expand(s)
        if let p = all.first(where: { AgentKey.expand($0.socket) == path }) { return p.name }
        if path.contains("1password") { return "1Password" }
        if path.lowercased().contains("secretive") { return "Secretive" }
        if path.contains("yubikey") { return "yubikey-agent" }
        return "the ssh agent"
    }
}

/// An ssh agent that is on this computer, and what it holds now.
public struct LocalAgent: Equatable, Sendable {
    public var name: String
    public var socket: String
    /// The one ssh, and so Tunnels, asks about key files.
    public var isDefault: Bool

    /// Where the agents of a Linux desktop have their sockets. The one in
    /// `$SSH_AUTH_SOCK` comes first; one socket is listed once.
    public static func found(environment env: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory(),
                             isSocket: (String) -> Bool = AgentList.isSocket) -> [LocalAgent] {
        let run = env["XDG_RUNTIME_DIR"] ?? "/run/user/\(getuid())"
        let known = [("GNOME Keyring", run + "/gcr/ssh"), ("GNOME Keyring", run + "/keyring/ssh"), ("1Password", home + "/.1password/agent.sock"),
                     ("Bitwarden", home + "/.bitwarden-ssh-agent.sock"), ("GnuPG", run + "/gnupg/S.gpg-agent.ssh"),
                     ("OpenSSH agent", run + "/ssh-agent.socket"), ("OpenSSH agent", run + "/openssh_agent"), ("yubikey-agent", run + "/yubikey-agent/yubikey-agent.sock")]
        var out: [LocalAgent] = [], seen = Set<String>()
        let own = env["SSH_AUTH_SOCK"] ?? ""
        for (name, path) in [(known.first { $0.1 == own }?.0 ?? "OpenSSH agent", own)] + known where !path.isEmpty && isSocket(path) {
            guard seen.insert(URL(fileURLWithPath: path).resolvingSymlinksInPath().path).inserted else { continue }
            // GNOME's two sockets lead to the same keys.
            if path != own, name == "GNOME Keyring", out.contains(where: { $0.name == name }) { continue }
            out.append(LocalAgent(name: name, socket: path, isDefault: path == own))
        }
        return out
    }

    /// `$SSH_AUTH_SOCK` can name a socket that isn't there, left over from
    /// another session or set for an agent that never started. ssh and
    /// ssh-add then find no agent, though the desktop's is running: point this
    /// process at that one. A socket that is there is left alone.
    @discardableResult
    public static func useRunningAgent(environment env: [String: String] = ProcessInfo.processInfo.environment, home: String = NSHomeDirectory(),
                                       isSocket: (String) -> Bool = AgentList.isSocket,
                                       set: (String) -> Void = { setenv("SSH_AUTH_SOCK", $0, 1) }) -> Bool {
        #if os(Linux)
        let own = env["SSH_AUTH_SOCK"] ?? ""
        if !own.isEmpty, isSocket(own) { return true }
        guard let other = found(environment: env, home: home, isSocket: isSocket).first else { return false }
        set(other.socket)
        return true
        #else
        return true
        #endif
    }
}

/// Reads which keys an agent offers. Only talks to the agent on this Mac;
/// nothing goes to any server, and nothing is signed.
public enum AgentList {
    public enum Failure: Error, Equatable, CustomStringConvertible {
        /// No socket at that path.
        case noSocket(name: String, path: String)
        /// The socket exists but nobody answers (the app is not running).
        case notRunning(name: String)
        /// Answers, but holds no keys.
        case empty(name: String)

        public var description: String {
            switch self {
            case .noSocket(let n, let p):
                if n == "the ssh agent" { return "There is no ssh agent at \(p). Check the socket path, or start the agent." }
                return "\(n)'s ssh agent isn't on \(Wording.here) (no socket at \(p)). Turn on its ssh agent, or check the path."
            case .notRunning(let n):
                if n == "the ssh agent" { return "The ssh agent doesn't answer. Start it, then try again." }
                return "\(n)'s ssh agent doesn't answer. Open \(n == "the ssh agent" ? "it" : n) and make sure its ssh agent is on."
            case .empty(let n):
                if n == "the ssh agent" { return "The ssh agent has no keys to offer. Add or unlock a key there, then try again." }
                return "\(n)'s ssh agent has no keys to offer. Add or unlock a key there, then try again."
            }
        }
    }

    public static func isSocket(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0 || stat(path, &st) == 0 else { return false }
        // Follow a symlink (1Password's ~/.1password/agent.sock is one).
        var target = stat()
        if stat(path, &target) == 0 { st = target }
        return (st.st_mode & S_IFMT) == S_IFSOCK
    }

    /// The public keys the agent at `socket` offers now.
    public static func keys(socket: String) -> Result<[AgentKey], Failure> {
        let path = AgentKey.expand(socket)
        let name = AgentPreset.name(forSocket: socket)
        guard isSocket(path) else { return .failure(.noSocket(name: name, path: socket)) }
        guard let (status, data) = runSSHAdd(socket: path) else { return .failure(.notRunning(name: name)) }
        // ssh-add -L: 0 = keys listed, 1 = no identities, 2 = can't connect.
        switch status {
        case 0:
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
            let keys = lines.map { AgentKey(socket: socket, publicKey: $0) }.filter(\.isWellFormed)
            return keys.isEmpty ? .failure(.empty(name: name)) : .success(keys)
        case 1: return .failure(.empty(name: name))
        default: return .failure(.notRunning(name: name))
        }
    }

    /// Runs `ssh-add -L` against one agent, with posix_spawn and waitpid:
    /// Foundation's Process can hang on Linux while the supervisor's own ssh
    /// children are running. Returns the exit status and stdout.
    static func runSSHAdd(socket: String) -> (Int32, Data)? {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-ssh-add-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: out) }
        guard FileManager.default.createFile(atPath: out.path, contents: nil) else { return nil }
        #if os(Linux)
        var actions = posix_spawn_file_actions_t()
        #else
        var actions: posix_spawn_file_actions_t?
        #endif
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, out.path, O_WRONLY | O_TRUNC, 0o600)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var env = ProcessInfo.processInfo.environment
        env["SSH_AUTH_SOCK"] = socket
        env["SSH_ASKPASS_REQUIRE"] = "never"
        env.removeValue(forKey: "SSH_ASKPASS")
        let envStrings = env.map { "\($0.key)=\($0.value)" }
        let args = ["/usr/bin/ssh-add", "-L"]
        var cargs = args.map { strdup($0) } + [nil]
        var cenv = envStrings.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) }; cenv.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, args[0], &actions, nil, &cargs, &cenv) == 0 else { return nil }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            if errno != EINTR { return nil }
        }
        // WEXITSTATUS, spelled out (the macro is not available in Swift).
        let code = (status >> 8) & 0xff
        return (code, (try? Data(contentsOf: out)) ?? Data())
    }

    /// Before a start: is this exact key offered right now? Saves a failed
    /// login at the server when the agent is closed or the key is gone.
    public static func check(_ k: AgentKey) -> String? {
        switch keys(socket: k.socket) {
        case .failure(let f): return f.description
        case .success(let list):
            if list.contains(where: { $0.blob == k.blob }) { return nil }
            let who = k.agentName == "the ssh agent" ? "The ssh agent" : k.agentName
            return "\(who) doesn't offer the key \(k.label) right now. Unlock it or add it back in \(k.agentName), then press Reconnect."
        }
    }
}
