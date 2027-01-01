import Foundation

/// A server's public host key, as `ssh-keyscan` printed it.
public struct ScannedHostKey: Equatable, Sendable {
    /// The whole known_hosts line: `name type base64`.
    public var line: String
    /// `ssh-ed25519`, `ecdsa-sha2-nistp256`, `ssh-rsa`…
    public var type: String
    /// `SHA256:…`
    public var fingerprint: String

    /// "ED25519", "ECDSA", "RSA"
    public var shortType: String {
        if type.contains("mldsa") { return "ML-DSA with ED25519" }
        if type.contains("ed25519") { return "ED25519" }
        if type.contains("ecdsa") { return "ECDSA" }
        if type.contains("rsa") { return "RSA" }
        return type.uppercased()
    }
}

/// Reads and adds server identities in `~/.ssh/known_hosts`, the same file
/// ssh uses. A key is only ever *added* for a server that has none: a known
/// key is never replaced or removed here, so a changed key always needs the
/// person to act in Terminal.
public enum HostKeys {
    public static var knownHostsPath: String { NSHomeDirectory() + "/.ssh/known_hosts" }

    /// The name ssh files a server under: `host`, or `[host]:port`.
    public static func knownHostsName(host: String, port: Int) -> String {
        port == 22 ? host : "[\(host)]:\(port)"
    }

    /// Fingerprints known for this server (empty when it is unknown). Local
    /// only: nothing goes to the server.
    public static func knownFingerprints(host: String, port: Int, file: String = knownHostsPath) -> [String] {
        guard FileManager.default.fileExists(atPath: file),
              let out = run("/usr/bin/ssh-keygen", ["-F", knownHostsName(host: host, port: port), "-l", "-E", "sha256", "-f", file])
        else { return [] }
        return fingerprints(in: out)
    }

    /// The keys that are this server's own: without a certificate authority's
    /// (many servers share one) and without a key marked as revoked. Two
    /// addresses that have one of these in common are the same server.
    public static func ownFingerprints(host: String, port: Int, file: String = knownHostsPath) -> [String] {
        guard FileManager.default.fileExists(atPath: file),
              let out = run("/usr/bin/ssh-keygen", ["-F", knownHostsName(host: host, port: port), "-l", "-E", "sha256", "-f", file])
        else { return [] }
        var own: [String] = [], revoked: Set<String> = [], mark = ""
        // "# Host web-1 found: line 3 CA", then the key of that line.
        for l in out.split(whereSeparator: \.isNewline).map(String.init) {
            if l.hasPrefix("#") { mark = l.split(separator: " ").last.map(String.init) ?? ""; continue }
            if mark == "REVOKED" { revoked.formUnion(fingerprints(in: l)) } else if mark != "CA" { own += fingerprints(in: l) }
        }
        return own.filter { !revoked.contains($0) }
    }

    /// Every `SHA256:…` token in ssh-keygen's output.
    public static func fingerprints(in output: String) -> [String] {
        output.split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix("#") }
            .flatMap { $0.split(separator: " ") }
            .filter { $0.hasPrefix("SHA256:") }
            .map(String.init)
    }

    /// "SHA256:AbCd EfGh …" in groups of four, easier to compare by eye.
    public static func grouped(_ fingerprint: String) -> String {
        guard fingerprint.hasPrefix("SHA256:") else { return fingerprint }
        let body = Array(fingerprint.dropFirst(7))
        let groups = stride(from: 0, to: body.count, by: 4).map { String(body[$0..<min($0 + 4, body.count)]) }
        return "SHA256: " + groups.joined(separator: " ")
    }

    /// A key as it is shown where its last 4 characters are asked for: they
    /// have to come from the other screen.
    public static func withoutEnd(_ fingerprint: String) -> (shown: String, end: String) {
        let g = grouped(fingerprint), end = String(fingerprint.suffix(4))
        var left = 4
        let shown = g.reversed().map { c -> Character in
            guard left > 0, c != " " else { return c }
            left -= 1
            return "?"
        }
        return (String(shown.reversed()), end)
    }

    /// Asks the server for its host keys with `ssh-keyscan`. This connects to
    /// the server without logging in. The caller must count it against the
    /// login limit first (`Supervisor.reserveConnection`). Ed25519 first.
    public static func scan(host: String, port: Int, timeout: Int = 10) -> [ScannedHostKey] {
        guard let out = run("/usr/bin/ssh-keyscan", ["-T", String(timeout), "-p", String(port), "-t", "ed25519,ecdsa,rsa" + (EncryptionRules.hasKeys ? ",ssh-mldsa44-ed25519" : ""), "--", host]) else { return [] }
        let lines = out.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.hasPrefix("#") && !$0.isEmpty }
        let keys: [ScannedHostKey] = lines.compactMap { line in
            let parts = line.split(separator: " ")
            guard parts.count >= 3,
                  let fpOut = run("/usr/bin/ssh-keygen", ["-l", "-E", "sha256", "-f", "-"], input: line + "\n"),
                  let fp = fingerprints(in: fpOut).first else { return nil }
            return ScannedHostKey(line: line, type: String(parts[1]), fingerprint: fp)
        }
        let order = ["ED25519": 0, "ECDSA": 1, "RSA": 2]
        let sorted = keys.sorted { (order[$0.shortType] ?? 9) < (order[$1.shortType] ?? 9) }
        remember(sorted, host: host, port: port)
        return sorted
    }

    private static let readLock = NSLock()
    nonisolated(unsafe) private static var read: [String: (keys: [ScannedHostKey], at: Date)] = [:]

    static func remember(_ keys: [ScannedHostKey], host: String, port: Int, at: Date = Date()) {
        guard !keys.isEmpty else { return }
        readLock.lock(); defer { readLock.unlock() }
        read[knownHostsName(host: host, port: port)] = (keys, at)
    }

    /// The keys a new server showed in the last 10 minutes, for when the login
    /// limit doesn't allow asking again. ssh still checks the key itself.
    public static func lastRead(host: String, port: Int, now: Date = Date()) -> [ScannedHostKey] {
        readLock.lock(); defer { readLock.unlock() }
        guard let r = read[knownHostsName(host: host, port: port)], now.timeIntervalSince(r.at) < 600 else { return [] }
        return r.keys
    }

    public enum TrustError: Error, CustomStringConvertible {
        case alreadyKnown
        case writeFailed(String)
        public var description: String {
            switch self {
            case .alreadyKnown:
                return "This server already has a key in known_hosts. Tunnels never replaces a known key; if it changed, use ssh-keygen -R in \(Wording.terminal) first."
            case .writeFailed(let m): return "Could not add the key to known_hosts: \(m)"
            }
        }
    }

    /// Adds one scanned key to known_hosts, like answering "yes" to ssh.
    /// Refuses when the server already has any key there.
    public static func trust(_ key: ScannedHostKey, host: String, port: Int, file: String = knownHostsPath) throws {
        guard knownFingerprints(host: host, port: port, file: file).isEmpty else { throw TrustError.alreadyKnown }
        let url = URL(fileURLWithPath: file)
        let dir = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            if !FileManager.default.fileExists(atPath: file) {
                FileManager.default.createFile(atPath: file, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            let h = try FileHandle(forUpdating: url)
            defer { try? h.close() }
            let end = try h.seekToEnd()
            var text = ""
            if end > 0 {
                try h.seek(toOffset: end - 1)
                if h.readData(ofLength: 1) != Data("\n".utf8) { text = "\n" }
                try h.seekToEnd()
            }
            text += key.line + "\n"
            try h.write(contentsOf: Data(text.utf8))
        } catch {
            throw TrustError.writeFailed(error.localizedDescription)
        }
    }

    /// stdout when the command exits 0. `input` is handed over in a private
    /// temporary file named "-"'s place (ssh-keygen reads files as well as
    /// stdin), so no pipe is needed (see `Spawn`).
    static func run(_ path: String, _ args: [String], input: String? = nil) -> String? {
        var args = args
        var tmp: URL?
        if let input {
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-hostkey-\(UUID().uuidString)")
            guard FileManager.default.createFile(atPath: u.path, contents: Data(input.utf8),
                                                 attributes: [.posixPermissions: 0o600]) else { return nil }
            tmp = u
            args = args.map { $0 == "-" ? u.path : $0 }
        }
        defer { if let tmp { try? FileManager.default.removeItem(at: tmp) } }
        guard let r = Spawn.run(path, args) else { return nil }
        return r.status == 0 ? r.stdout : nil
    }
}
