import Foundation

/// Reads `~/.ssh/config` (and its `Include`s). Never writes to it.
public struct SSHConfig {
    struct Block {
        var patterns: [String]   // empty = never matches (a `Match` block)
        var options: [(key: String, args: [String])] = []
    }

    var blocks: [Block]
    public let home: String

    public struct Resolved: Equatable {
        public var alias: String
        public var hostName: String
        public var port: Int
        public var user: String
        public var identityFile: String?
        public var proxyJump: String?
        /// `IdentityAgent`: an agent socket (1Password, Secretive…), if any.
        public var identityAgent: String? = nil
        public var forwards: [Forward]
        /// Things the app could not carry over, in plain words.
        public var notes: [String]
    }

    public static var defaultPath: String { NSHomeDirectory() + "/.ssh/config" }

    public static func load(path: String = SSHConfig.defaultPath, home: String = NSHomeDirectory()) -> SSHConfig {
        let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        return parse(text, home: home)
    }

    public static func parse(_ text: String, home: String = NSHomeDirectory()) -> SSHConfig {
        var blocks = [Block(patterns: ["*"])]
        var lines: [(String, [String])] = []
        flatten(text, home: home, depth: 0, into: &lines)
        for (key, args) in lines {
            switch key {
            case "host": blocks.append(Block(patterns: args))
            case "match": blocks.append(Block(patterns: []))
            default: blocks[blocks.count - 1].options.append((key, args))
            }
        }
        return SSHConfig(blocks: blocks, home: home)
    }

    /// Splits into (lowercased keyword, args), splicing `Include`d files in place.
    static func flatten(_ text: String, home: String, depth: Int, into out: inout [(String, [String])]) {
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let (key, args) = splitLine(line) else { continue }
            if key == "include" {
                guard depth < 16 else { continue }
                for pattern in args {
                    var p = expandTilde(pattern, home: home)
                    if !p.hasPrefix("/") { p = home + "/.ssh/" + p }
                    for file in globFiles(p) {
                        if let t = try? String(contentsOfFile: file, encoding: .utf8) {
                            flatten(t, home: home, depth: depth + 1, into: &out)
                        }
                    }
                }
                continue
            }
            out.append((key, args))
        }
    }

    static func splitLine(_ line: String) -> (String, [String])? {
        var keyEnd = line.startIndex
        while keyEnd < line.endIndex, !line[keyEnd].isWhitespace, line[keyEnd] != "=" { keyEnd = line.index(after: keyEnd) }
        let key = line[..<keyEnd].lowercased()
        var rest = line[keyEnd...].trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("=") { rest = String(rest.dropFirst()).trimmingCharacters(in: .whitespaces) }
        guard !key.isEmpty else { return nil }
        return (key, tokenize(rest))
    }

    static func tokenize(_ s: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var inQuote = false
        var hasToken = false
        for ch in s {
            if ch == "\"" { inQuote.toggle(); hasToken = true; continue }
            if ch.isWhitespace && !inQuote {
                if hasToken { out.append(cur); cur = ""; hasToken = false }
                continue
            }
            if ch == "#" && !inQuote && !hasToken { break }
            cur.append(ch)
            hasToken = true
        }
        if hasToken { out.append(cur) }
        return out
    }

    static func expandTilde(_ s: String, home: String) -> String {
        if s == "~" { return home }
        if s.hasPrefix("~/") { return home + s.dropFirst() }
        return s
    }

    static func globFiles(_ pattern: String) -> [String] {
        guard pattern.contains("*") || pattern.contains("?") else {
            return FileManager.default.fileExists(atPath: pattern) ? [pattern] : []
        }
        let dir = (pattern as NSString).deletingLastPathComponent
        let filePattern = (pattern as NSString).lastPathComponent
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []
        return names.filter { wildcardMatch(filePattern, $0, caseInsensitive: false) }.sorted().map { dir + "/" + $0 }
    }

    /// ssh's `*` and `?` patterns.
    static func wildcardMatch(_ pattern: String, _ text: String, caseInsensitive: Bool = true) -> Bool {
        let p = Array(caseInsensitive ? pattern.lowercased() : pattern)
        let t = Array(caseInsensitive ? text.lowercased() : text)
        var pi = 0, ti = 0, star = -1, mark = 0
        while ti < t.count {
            if pi < p.count && (p[pi] == "?" || p[pi] == t[ti]) { pi += 1; ti += 1 }
            else if pi < p.count && p[pi] == "*" { star = pi; mark = ti; pi += 1 }
            else if star >= 0 { pi = star + 1; mark += 1; ti = mark }
            else { return false }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    static func matches(_ b: Block, _ host: String) -> Bool {
        guard !b.patterns.isEmpty else { return false }
        var positive = false
        for p in b.patterns {
            if p.hasPrefix("!") {
                if wildcardMatch(String(p.dropFirst()), host) { return false }
            } else if wildcardMatch(p, host) {
                positive = true
            }
        }
        return positive
    }

    /// Concrete `Host` names a person can pick (no wildcards or negations).
    public var hostAliases: [String] {
        var seen = Set<String>()
        var out: [String] = []
        for b in blocks.dropFirst() {
            for p in b.patterns where !p.contains("*") && !p.contains("?") && !p.hasPrefix("!") {
                if seen.insert(p.lowercased()).inserted { out.append(p) }
            }
        }
        return out
    }

    /// What ssh would use for `alias`: first value wins, like ssh itself.
    public func resolve(_ alias: String, currentUser: String = NSUserName()) -> Resolved {
        var single: [String: [String]] = [:]
        var identity: [String] = []
        var forwards: [Forward] = []
        var notes: [String] = []
        for b in blocks where Self.matches(b, alias) {
            for (key, args) in b.options {
                switch key {
                case "identityfile":
                    if let a = args.first { identity.append(a) }
                case "localforward":
                    if args.count >= 2, let (bind, port) = Self.splitBindPort(args[0]), let (h, p) = Self.splitHostPort(args[1]) {
                        _ = bind
                        forwards.append(.local(port, to: h, p))
                    }
                case "remoteforward":
                    if args.count >= 2, let (bind, port) = Self.splitBindPort(args[0]), let (h, p) = Self.splitHostPort(args[1]) {
                        forwards.append(.remote(port, to: h, p, bind: bind))
                    } else if args.count == 1 {
                        notes.append("A reverse SOCKS forward (RemoteForward \(args[0])) is not supported and was left out.")
                    }
                case "dynamicforward":
                    if let a = args.first, let (_, port) = Self.splitBindPort(a) { forwards.append(.socks(port)) }
                default:
                    if single[key] == nil { single[key] = args }
                }
            }
        }
        let hostName = expandTokens(single["hostname"]?.first ?? alias, alias: alias, host: alias, user: currentUser)
        let port = Int(single["port"]?.first ?? "") ?? 22
        let user = single["user"]?.first ?? currentUser
        if identity.count > 1 {
            notes.append("This host lists \(identity.count) keys; the app uses only the first one, \(identity[0]), so the server never sees more than one.")
        }
        let key = identity.first.map { expandTokens($0, alias: alias, host: hostName, user: user) }
        var jump = single["proxyjump"]?.first
        if jump?.lowercased() == "none" { jump = nil }
        if let j = jump, j.contains(",") {
            notes.append("Only the first jump host of \(j) is used.")
            jump = String(j.split(separator: ",")[0])
        }
        if single["proxycommand"] != nil && jump == nil {
            notes.append("ProxyCommand is not carried over; set a jump host instead if one is needed.")
        }
        // IdentityAgent: a path (may be quoted, with spaces, or start with ~).
        // "none" and "SSH_AUTH_SOCK" mean the usual agent: nothing to set.
        var agent: String?
        if let a = single["identityagent"], !a.isEmpty {
            let v = a.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if v.lowercased() != "none" && v != "SSH_AUTH_SOCK" && v != "$SSH_AUTH_SOCK" {
                agent = Self.expandTilde(v, home: home)
            }
        }
        return Resolved(alias: alias, hostName: hostName, port: port, user: user, identityFile: key,
                        proxyJump: jump, identityAgent: agent, forwards: forwards, notes: notes)
    }

    /// Builds a tunnel from a `Host` entry, resolving the jump host's own
    /// entry too.
    public func tunnel(from alias: String, currentUser: String = NSUserName()) -> (Tunnel, notes: [String]) {
        let r = resolve(alias, currentUser: currentUser)
        var notes = r.notes
        var jump: JumpHost?
        if let j = r.proxyJump {
            // user@host:port, where host may itself be an alias.
            var spec = j
            var juser: String?
            if let at = spec.lastIndex(of: "@") { juser = String(spec[..<at]); spec = String(spec[spec.index(after: at)...]) }
            var jport: Int?
            if let (h, p) = Self.splitHostPort(spec) { spec = h; jport = p }
            let jr = resolve(spec, currentUser: currentUser)
            jump = JumpHost(host: jr.hostName, port: jport ?? jr.port, user: juser ?? jr.user,
                            keyPath: jr.identityFile ?? r.identityFile ?? "")
            if jr.identityFile == nil { notes.append("The jump host has no key of its own in the config; the tunnel's key is used for it. Check it in the editor.") }
        }
        var t = Tunnel(name: alias, host: r.hostName, port: r.port, user: r.user, keyPath: r.identityFile ?? "",
                       forwards: r.forwards, jump: jump, sshConfigHost: alias)
        if let socket = r.identityAgent {
            // The key is named by its public half: IdentityFile …pub (the
            // usual 1Password and Secretive setup), or a .pub beside the file.
            let file = r.identityFile ?? ""
            let pubPath = file.hasSuffix(".pub") ? file : file + ".pub"
            let pub = file.isEmpty ? nil : (try? String(contentsOfFile: pubPath, encoding: .utf8))?
                .split(separator: "\n").first.map(String.init)
            t.agent = AgentKey(socket: Self.collapseHome(socket, home: home), publicKey: pub ?? "")
            t.keyPath = ""
            if t.agent?.isWellFormed != true {
                notes.append("This host uses an ssh agent (\(AgentPreset.name(forSocket: socket))) but names no public key file. Choose the key from the agent in the editor.")
            }
            if jump != nil {
                notes.append("The jump host still needs a key file; Tunnels uses an agent key for the main server only.")
            }
        }
        return (t, notes)
    }

    /// "/Users/me/x" → "~/x", so a saved socket path survives a new home folder.
    static func collapseHome(_ p: String, home: String) -> String {
        p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
    }

    func expandTokens(_ s: String, alias: String, host: String, user: String) -> String {
        var out = ""
        var it = Self.expandTilde(s, home: home).makeIterator()
        while let c = it.next() {
            guard c == "%" else { out.append(c); continue }
            switch it.next() {
            case "%": out.append("%")
            case "d": out += home
            case "h": out += host
            case "n": out += alias
            case "r": out += user
            case "u": out += NSUserName()
            case let other?: out.append("%"); out.append(other)
            case nil: out.append("%")
            }
        }
        return out
    }

    /// "8080", "localhost:8080", "[::1]:8080", "*:8080" → (bind, port)
    static func splitBindPort(_ s: String) -> (String?, Int)? {
        if let p = Int(s) { return (nil, p) }
        guard let (h, p) = splitHostPort(s) else { return nil }
        return (h, p)
    }

    /// "host:port", "[v6]:port", "host/port" → (host, port)
    static func splitHostPort(_ s: String) -> (String, Int)? {
        if s.hasPrefix("["), let close = s.firstIndex(of: "]") {
            let host = String(s[s.index(after: s.startIndex)..<close])
            let rest = s[s.index(after: close)...]
            guard rest.hasPrefix(":") || rest.hasPrefix("/"), let p = Int(rest.dropFirst()) else { return nil }
            return (host, p)
        }
        guard let i = s.lastIndex(where: { $0 == ":" || $0 == "/" }), let p = Int(s[s.index(after: i)...]) else { return nil }
        return (String(s[..<i]), p)
    }
}
