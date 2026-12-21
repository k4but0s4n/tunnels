import Foundation

/// A plain-text report for bug reports: versions, each tunnel's setup and
/// state, its recent events and the last lines of ssh's output.
///
/// It never contains a private key or passphrase (Tunnels never reads
/// either). By default it also hides what identifies you: tunnel and server
/// names, user names, key paths and names, agent key comments, IP addresses,
/// key fingerprints and your home folder. `showNames` keeps tunnel, server
/// and user names for a report that stays with you.
public enum Diagnostics {
    public struct TunnelSnapshot: Sendable {
        public var tunnel: Tunnel
        public var info: RuntimeInfo?
        /// The service check's last result in words, if the tunnel has one.
        public var service: String?
        public var loginsUsed: Int
        public var loginLimit: Int

        public init(tunnel: Tunnel, info: RuntimeInfo?, service: String?, loginsUsed: Int, loginLimit: Int) {
            self.tunnel = tunnel
            self.info = info
            self.service = service
            self.loginsUsed = loginsUsed
            self.loginLimit = loginLimit
        }
    }

    public struct Environment: Sendable {
        public var appVersion: String
        public var macOS: String
        public var ssh: String
        public var architecture: String

        public init(appVersion: String, macOS: String, ssh: String, architecture: String) {
            self.appVersion = appVersion
            self.macOS = macOS
            self.ssh = ssh
            self.architecture = architecture
        }

        /// This Mac, now. Runs `ssh -V` (local only).
        public static func current(appVersion: String) -> Environment {
            Environment(appVersion: appVersion,
                        macOS: ProcessInfo.processInfo.operatingSystemVersionString,
                        ssh: sshVersion(),
                        architecture: machine())
        }

        static func sshVersion() -> String {
            #if os(Linux)
            // Foundation's Process can hang inside tunnelsd (see Spawn).
            let out = Spawn.run("/bin/sh", ["-c", "\"$0\" -V 2>&1", SSHCommandBuilder.systemSSH])?.stdout ?? ""
            let v = out.trimmingCharacters(in: .whitespacesAndNewlines)
            return v.isEmpty ? "unknown" : v
            #else
            let p = Process()
            p.executableURL = URL(fileURLWithPath: SSHCommandBuilder.systemSSH)
            p.arguments = ["-V"]
            let pipe = Pipe()
            p.standardError = pipe
            p.standardOutput = pipe
            p.standardInput = FileHandle.nullDevice
            guard (try? p.run()) != nil else { return "unknown" }
            let d = pipe.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            #endif
        }

        static func machine() -> String {
            #if os(Linux) && arch(arm64)
            return "aarch64"
            #elseif os(Linux) && arch(x86_64)
            return "x86_64"
            #elseif arch(arm64)
            return "Apple silicon (arm64)"
            #elseif arch(x86_64)
            return "Intel (x86_64)"
            #else
            return "unknown"
            #endif
        }
    }

    public static let eventCount = 10
    public static let logLineCount = 25

    public static func report(_ snapshots: [TunnelSnapshot], environment env: Environment,
                              showNames: Bool = false, now: Date = Date(), home: String = NSHomeDirectory()) -> String {
        let mask = Masker(snapshots.map(\.tunnel), showNames: showNames, home: home)
        let iso = ISO8601DateFormatter()
        var out: [String] = []
        out.append("Tunnels diagnostics")
        out.append("Tunnels \(env.appVersion) · \(env.macOS) · \(env.architecture)")
        out.append(env.ssh)
        out.append("Made \(iso.string(from: now)) · names \(showNames ? "shown" : "hidden")")
        out.append("No private keys or passphrases: Tunnels never reads them.")
        if snapshots.isEmpty { out.append(""); out.append("No tunnels.") }

        for (i, s) in snapshots.enumerated() {
            let t = s.tunnel
            out.append("")
            out.append("── \(mask(t.name)) (tunnel \(i + 1))")
            let state = s.info?.state ?? (t.paused ? .paused : .connecting)
            out.append("State: " + mask(Wording.statusLine(state, now: now)))
            if let p = s.info?.lastProblem { out.append("Last problem: " + mask(p)) }
            out.append("Server: \(mask(t.user.isEmpty ? t.host : t.user + "@" + t.host)), port \(t.port)")
            if let k = t.agent {
                out.append("Key: from \(k.agentName), \(k.type)\(showNames ? ", " + k.label : "")")
            } else {
                let exists = TunnelValidator.keyProblem(t.keyPath) == nil
                let enc = exists && KeyInspector.isEncrypted(path: t.keyPath)
                out.append("Key: file \(mask(t.keyPath)), \(exists ? "readable" : "missing or unreadable")\(enc ? ", has a passphrase" : "")")
            }
            for j in t.jumpChain {
                out.append("Jump host: \(mask(j.user.isEmpty ? j.host : j.user + "@" + j.host)), port \(j.port)")
            }
            for f in t.forwards {
                out.append("Forward: " + mask(Wording.describe(f)) + (f.kind == .local ? " (opens as \(f.webScheme.rawValue))" : ""))
            }
            if let c = t.healthCheck {
                out.append("Service check: \(c.kind.rawValue), \(c.kind == .web ? (c.https ? "https" : "http") + " " + c.path : "port \(c.port)")"
                           + (s.service.map { " · " + mask($0) } ?? ""))
            }
            out.append("Logins to this server in the last 10 min: \(s.loginsUsed) of \(s.loginLimit)")
            if let events = s.info?.events.suffix(eventCount), !events.isEmpty {
                out.append("Recent events:")
                for e in events {
                    out.append("  \(iso.string(from: e.date)) \(e.kind.rawValue)" + (e.detail.map { ": " + mask($0) } ?? ""))
                }
            }
            if let log = s.info?.log.suffix(logLineCount), !log.isEmpty {
                out.append("Last ssh output:")
                for l in log { out.append("  " + mask(l)) }
            }
        }
        return out.joined(separator: "\n") + "\n"
    }

    /// Replaces what identifies a person with neutral names.
    struct Masker {
        var pairs: [(String, String)] = []
        var hidePatterns: Bool

        init(_ tunnels: [Tunnel], showNames: Bool, home: String) {
            hidePatterns = !showNames
            var p: [(String, String)] = []
            for (i, t) in tunnels.enumerated() {
                let n = i + 1
                p.append((t.keyPath, "key-file-\(n)"))
                if !t.keyPath.isEmpty { p.append(((t.keyPath as NSString).lastPathComponent, "key-file-\(n)")) }
                if let k = t.agent {
                    p.append((k.socketPath, "agent-socket"))
                    p.append((k.socket, "agent-socket"))
                    p.append((k.identityFile.path, "agent-key-\(n).pub"))
                    if !k.comment.isEmpty { p.append((k.comment, "agent-key-\(n)")) }
                }
                for (h, j) in t.jumpChain.enumerated() {
                    let tag = h == 0 ? "\(n)" : "\(n)-\(h + 1)"
                    p.append((j.keyPath, "jump-key-file-\(tag)"))
                    if !showNames { p.append((j.host, "jump-\(tag)")); p.append((j.user, "jump-user-\(tag)")) }
                }
                if !showNames {
                    p.append((t.name, "Tunnel \(n)"))
                    p.append((t.host, "server-\(n)"))
                    p.append((t.user, "user-\(n)"))
                    if let a = t.sshConfigHost { p.append((a, "server-\(n)")) }
                }
            }
            p.append((home, "~"))
            // Longest first, so a path is replaced before a name inside it.
            pairs = p.filter { $0.0.count >= 2 }.sorted { $0.0.count > $1.0.count }
        }

        func callAsFunction(_ s: String) -> String {
            var r = s
            for (from, to) in pairs { r = r.replacingOccurrences(of: from, with: to) }
            // Key fingerprints identify a key; masked even when names are shown.
            r = Self.replace(#"SHA256:[A-Za-z0-9+/=]{20,}"#, in: r, with: "SHA256:…")
            if hidePatterns {
                r = Self.replace(#"\b\d{1,3}(\.\d{1,3}){3}\b"#, in: r, with: "x.x.x.x")
                r = Self.replace(#"\b[0-9a-fA-F]{0,4}(:[0-9a-fA-F]{0,4}){3,7}\b"#, in: r, with: "x:x::x")
            }
            return r
        }

        static func replace(_ pattern: String, in s: String, with t: String) -> String {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
            return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: t)
        }
    }
}
