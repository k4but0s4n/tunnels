import Foundation

/// Replaces what identifies a person or a server in a question ("server-1"),
/// and puts it back in the answer. The table never leaves this computer.
public struct AIMask: Sendable {
    /// The real word, and what stands for it. The longest first.
    private var pairs: [(real: String, stand: String)] = []
    /// What a stand-in means in an answer.
    private var back: [String: String] = [:]
    /// Off: only secrets are taken out.
    public let on: Bool
    /// Off for a terminal session: only addresses and secrets are replaced.
    /// A tunnel is often called what runs there. With "LiteLLM" replaced in a
    /// question, nobody can see that the container litellm-1 is meant.
    private let names: Bool

    /// `first`: the tunnel asked about, so that it is number 1.
    public init(_ tunnels: [Tunnel], first: UUID? = nil, on: Bool = true, names replaced: Bool = true, home: String = NSHomeDirectory()) {
        self.on = on
        names = replaced
        guard on else { return }
        var servers = 0, users = 0, keys = 0, names = 0
        func add(_ real: String?, _ stand: () -> String) {
            guard let real, real.count >= 2, !Self.plain.contains(real.lowercased()), !pairs.contains(where: { $0.real == real }) else { return }
            let s = stand()
            pairs.append((real, s))
            if back[s] == nil { back[s] = real }
        }
        let ordered = tunnels.filter { $0.id == first } + tunnels.filter { $0.id != first }
        guard replaced else {
            for h in ordered.flatMap({ t in [t.host] + t.jumpChain.map(\.host) + t.forwards.map(\.targetHost) }) where h.contains(where: { ".:".contains($0) }) {
                add(h) { servers += 1; return "server-\(servers)" }
            }
            pairs.sort { $0.real.count > $1.real.count }
            return
        }
        for t in ordered {
            add(t.name) { names += 1; return "tunnel-\(names)" }
            func server(_ host: String, _ alias: String?) {
                add(host) { servers += 1; return "server-\(servers)" }
                if let mine = pairs.first(where: { $0.real == host })?.stand { add(alias) { mine } }
            }
            func key(_ path: String) {
                guard !path.isEmpty else { return }
                add(path) { keys += 1; return "key-\(keys)" }
                if let mine = pairs.first(where: { $0.real == path })?.stand {
                    if path.hasPrefix(home + "/") { add("~" + path.dropFirst(home.count)) { mine } }
                    add((path as NSString).lastPathComponent) { mine }
                }
            }
            server(t.host, t.sshConfigHost)
            add(t.user) { users += 1; return "user-\(users)" }
            key(t.keyPath)
            if let a = t.agent {
                add(a.comment) { keys += 1; return "key-\(keys)" }
                add(a.socketPath) { "agent-socket" }
                add(a.identityFile.path) { keys += 1; return "key-\(keys)" }
            }
            for j in t.jumpChain {
                server(j.host, nil)
                add(j.user) { users += 1; return "user-\(users)" }
                key(j.keyPath)
            }
            for f in t.forwards {
                if !Wording.isLoopback(f.targetHost) { server(f.targetHost, nil) }
                add(f.label) { names += 1; return "name-\(names)" }
                add(f.container) { names += 1; return "name-\(names)" }
            }
            add(t.group) { names += 1; return "name-\(names)" }
        }
        add(home) { "~" }
        pairs.sort { $0.real.count > $1.real.count }
    }

    /// Words that say nothing about anybody.
    private static let plain: Set<String> = ["localhost", "127.0.0.1", "::1", "root", "ssh", "server", "tunnel", "user", "port", "web", "http", "https",
                                             "connect", "pair"]

    /// Names that look like a host's, and are ssh's own.
    private static func isTechnical(_ s: String) -> Bool {
        let l = s.lowercased()
        if ["openssh.com", "libssh.org", "lysator.liu.se", "openssl.org", "ietf.org"].contains(where: { l == $0 || l.hasSuffix("." + $0) }) { return true }
        // Versions (10.0p2), files and units.
        let end = l.split(separator: ".").last ?? ""
        return ["service", "socket", "conf", "pub", "sock", "log", "toml", "json", "yml", "yaml", "target", "timer", "txt", "pem"].contains(String(end))
    }

    /// "ops@metrics-1" in a prompt: names that only the server knows itself by.
    public mutating func learnLogins(_ text: String) {
        guard on, names, let re = try? NSRegularExpression(pattern: #"(?<![\w.@/-])([a-z_][a-z0-9_-]{0,31})@([A-Za-z0-9][A-Za-z0-9-]{0,62})(?=[:\s~\]]|$)"#, options: .anchorsMatchLines) else { return }
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            for (i, kind) in [(1, "user"), (2, "server")] {
                guard let r = Range(m.range(at: i), in: text) else { continue }
                let real = String(text[r])
                guard real.count >= 2, !Self.plain.contains(real.lowercased()), back[real] == nil, !pairs.contains(where: { $0.real == real }) else { continue }
                let n = back.keys.filter { $0.hasPrefix(kind + "-") }.count + 1
                back["\(kind)-\(n)"] = real
                pairs.append((real, "\(kind)-\(n)"))
            }
        }
        pairs.sort { $0.real.count > $1.real.count }
    }

    /// The text as it is sent. Addresses that nobody named before get a
    /// stand-in as they come, so this changes the table.
    public mutating func hide(_ text: String) -> String {
        var s = Self.withoutSecrets(text)
        guard on else { return s }
        for (real, stand) in pairs { s = Self.swap(real, stand, in: s) }
        // In a session "ghcr.io" and "nginx.conf.bak" look like a host's name.
        for (pattern, kind) in [(Self.address6, "address"), (Self.address4, "address")] + (names ? [(Self.hostName, "host")] : []) {
            for m in Set(Self.matches(pattern, s)).sorted(by: { $0.count > $1.count }) {
                if kind == "host" ? Self.isTechnical(m) : ["127.0.0.1", "0.0.0.0", "::1"].contains(m) { continue }
                if back[m] != nil { continue }
                let n = back.keys.filter { $0.hasPrefix(kind + "-") }.count + 1
                back["\(kind)-\(n)"] = m
                pairs.append((m, "\(kind)-\(n)"))
                s = Self.swap(m, "\(kind)-\(n)", in: s)
            }
        }
        pairs.sort { $0.real.count > $1.real.count }
        return s
    }

    /// The answer, with the real names in it again.
    public func restore(_ text: String) -> String {
        back.sorted { $0.key.count > $1.key.count }.filter { $0.key != "~" }.reduce(text) { Self.swap($1.key, $1.value, in: $0) }
    }

    private static let address4 = #"(?<![\d.])\d{1,3}(?:\.\d{1,3}){3}(?![\d.]*\d)"#
    private static let address6 = #"(?<![0-9A-Za-z:])(?:[0-9a-fA-F]{1,4}:){2,7}[0-9a-fA-F]{0,4}(?:(?::[0-9a-fA-F]{1,4}){1,6})?(?![0-9A-Za-z:])|(?<![0-9A-Za-z:])[0-9a-fA-F]{1,4}::(?:[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4})*)?(?![0-9A-Za-z:])"#
    private static let hostName = #"(?<![A-Za-z0-9._/-])(?:[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?\.)+[A-Za-z][A-Za-z0-9-]*[A-Za-z0-9](?![A-Za-z0-9-])"#

    private static func matches(_ pattern: String, _ s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
            // The time in front of a log line isn't an address.
            .filter { !isTime($0) }
    }
    private static func isTime(_ s: String) -> Bool { s.range(of: #"^\d{1,2}:\d\d:\d\d$"#, options: .regularExpression) != nil }

    /// Whole words only: "ops" is not in "props".
    static func swap(_ a: String, _ b: String, in s: String) -> String {
        guard s.contains(a) else { return s }
        let p = #"(?<![A-Za-z0-9])"# + NSRegularExpression.escapedPattern(for: a) + #"(?![A-Za-z0-9])"#
        guard let re = try? NSRegularExpression(pattern: p) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: NSRegularExpression.escapedTemplate(for: b))
    }

    /// Always, whatever is chosen: a key, a fingerprint or a password that
    /// found its way into a log.
    static func withoutSecrets(_ s: String) -> String {
        let rules = [(#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(-----END [A-Z ]*PRIVATE KEY-----|$)"#, "(a key, left out)"),
                     (#"SHA256:[A-Za-z0-9+/=]{20,}"#, "SHA256:…"),
                     (#"(?i)\b(pass(?:word|phrase|wd)?|secret|token|api[_-]?key)(\s*[=:]\s*)\S+"#, "$1$2…"),
                     (#"(?i)(\s--?pass(?:word|wd|phrase)?\s+)[^\s-]\S*"#, "$1…"),
                     (#"(?i)(\b(?:mysql|mysqldump|mysqladmin|mariadb|sshpass)\b[^\n|;&]*?\s-p)[^\s]+"#, "$1…"),
                     (#"(\bcurl\b[^\n|;&]*?\s(?:-u|--user)[ =]?[^\s:]+:)\S+"#, "$1…"),
                     (#"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*"#, "(a token, left out)"),
                     (#"(?i)\b(bearer\s+)[A-Za-z0-9._~+/-]{8,}=*"#, "$1…"),
                     (#"\b(sk-|xai-|ghp_|gho_|github_pat_|AKIA|AIza)[A-Za-z0-9_-]{8,}"#, "$1…"),
                     (#"(://[^\s/:@]+:)[^\s/@]+@"#, "$1…@")]
        return rules.reduce(s) { Diagnostics.Masker.replace($1.0, in: $0, with: $1.1) }
    }
}
