import Foundation

/// Turns an ssh command someone already uses, such as
/// `ssh -N -L 9443:localhost:9443 -i ~/.ssh/id_ed25519 deploy@192.0.2.10`,
/// into a tunnel. Reads the destination (`user@host`, `ssh://user@host:port`),
/// `-L`, `-R`, `-D`, `-i`, `-p`, `-l`, `-J` and the matching `-o` options.
/// Everything else is left out, with a note saying what and why.
public enum SSHCommandParser {
    public struct Result: Equatable, Sendable {
        public var tunnel: Tunnel
        /// Plain-words notes: options left out, or things to check.
        public var notes: [String]
    }

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case notSSH
        case noDestination
        case badForward(String)
        case missingValue(String)
        case unbalancedQuotes

        public var description: String {
            switch self {
            case .notSSH: return "This doesn't look like an ssh command. Paste a line that starts with ssh."
            case .noDestination: return "The command has no server. It should end with user@server."
            case .badForward(let s): return "Tunnels can't read the forward \"\(s)\". It should look like 9443:localhost:9443."
            case .missingValue(let o): return "The option \(o) has no value after it."
            case .unbalancedQuotes: return "A quote in the command is never closed."
            }
        }
    }

    /// Options that take a value which Tunnels doesn't use.
    static let ignoredWithValue: Set<Character> = ["b", "B", "c", "e", "E", "F", "I", "m", "O", "P", "Q", "S", "w", "W"]
    /// Flags (no value) that change nothing Tunnels needs, or that it always
    /// sets itself.
    static let quietFlags: Set<Character> = ["N", "f", "T", "n", "q", "C", "4", "6", "k", "x", "g", "a", "v", "y", "s", "t", "M", "G", "V", "K", "X", "Y", "A"]

    public static func parse(_ text: String, name: String? = nil) -> Swift.Result<Result, ParseError> {
        // Line continuations from a pasted multi-line command.
        let flat = text.replacingOccurrences(of: "\\\r\n", with: " ")
            .replacingOccurrences(of: "\\\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        guard var words = split(flat) else { return .failure(.unbalancedQuotes) }
        // A pasted prompt ("$ ssh …") or a path ("/usr/bin/ssh").
        while let w = words.first, w == "$" || w == "%" || w == ">" { words.removeFirst() }
        guard let first = words.first, (first as NSString).lastPathComponent == "ssh" else { return .failure(.notSSH) }
        words.removeFirst()

        var host: String?
        var user: String?
        var port: Int?
        var key: String?
        var forwards: [Forward] = []
        var jump: JumpHost?
        var viaJumps: [JumpHost] = []
        var notes: [String] = []
        var ignored: [String] = []
        var agentSocket: String?
        var extraArgs: [String] = []

        var i = 0
        func value(_ option: String, attached: Substring) -> String? {
            if !attached.isEmpty { return String(attached) }
            i += 1
            return i < words.count ? words[i] : nil
        }

        while i < words.count {
            let w = words[i]
            if host != nil, !extraArgs.isEmpty || !w.hasPrefix("-") || w.count == 1 {
                // After the destination: a remote command, which a tunnel never
                // runs. Options may still come first: ssh reads those too.
                extraArgs.append(w)
                i += 1
                continue
            }
            if w == "--" {
                i += 1
                if host != nil { extraArgs += words[i...]; break }
                continue
            }
            if w.hasPrefix("-") && w.count > 1 {
                var chars = Substring(w.dropFirst())
                while let c = chars.first {
                    chars = chars.dropFirst()
                    let opt = "-\(c)"
                    switch c {
                    case "L", "R", "D":
                        guard let v = value(opt, attached: chars) else { return .failure(.missingValue(opt)) }
                        guard let f = forward(kind: c == "L" ? .local : c == "R" ? .remote : .dynamic, v) else {
                            return .failure(.badForward(v))
                        }
                        if c == "L", let b = bindPrefix(v), !isLoopback(b) {
                            notes.append("Tunnels opens port \(f.listenPort) on \(Wording.here) only, not on \(b).")
                        }
                        forwards.append(f)
                        chars = ""
                    case "i":
                        guard let v = value(opt, attached: chars) else { return .failure(.missingValue(opt)) }
                        if key == nil { key = v } else { notes.append("The command offers more than one key. Tunnels uses only the first, \(key!).") }
                        chars = ""
                    case "p":
                        guard let v = value(opt, attached: chars) else { return .failure(.missingValue(opt)) }
                        port = Int(v)
                        chars = ""
                    case "l":
                        guard let v = value(opt, attached: chars) else { return .failure(.missingValue(opt)) }
                        user = v
                        chars = ""
                    case "J":
                        guard let v = value(opt, attached: chars) else { return .failure(.missingValue(opt)) }
                        // -J a,b: through a, then b, then the server.
                        let chain = v.split(separator: ",").map(String.init).compactMap(destination)
                            .map { JumpHost(host: $0.host, port: $0.port ?? 22, user: $0.user ?? "", keyPath: "") }
                        jump = chain.last
                        viaJumps = Array(chain.dropLast())
                        chars = ""
                    case "o":
                        guard let v = value(opt, attached: chars) else { return .failure(.missingValue(opt)) }
                        if v.lowercased().hasPrefix("identityagent") {
                            let raw = v.dropFirst("identityagent".count).drop(while: { $0 == "=" || $0 == " " })
                            let s = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                            if !s.isEmpty && s.lowercased() != "none" && s != "SSH_AUTH_SOCK" { agentSocket = s }
                        } else {
                            applyOption(v, host: &host, user: &user, port: &port, key: &key, jump: &jump,
                                        forwards: &forwards, notes: &notes, ignored: &ignored)
                        }
                        chars = ""
                    default:
                        if ignoredWithValue.contains(c) {
                            guard let v = value(opt, attached: chars) else { return .failure(.missingValue(opt)) }
                            ignored.append("\(opt) \(v)")
                            chars = ""
                        } else if !quietFlags.contains(c) {
                            ignored.append(opt)
                        }
                    }
                }
                i += 1
                continue
            }
            // The destination.
            guard let d = destination(w) else { return .failure(.noDestination) }
            host = d.host
            if user == nil { user = d.user }
            if port == nil { port = d.port }
            i += 1
        }

        guard let h = host, !h.isEmpty else { return .failure(.noDestination) }
        if !extraArgs.isEmpty {
            notes.append("Left out the remote command (\(extraArgs.joined(separator: " "))). A tunnel only holds the forwards open.")
        }
        if !ignored.isEmpty {
            notes.append("Left out \(ignored.joined(separator: ", ")). Tunnels sets its own safe options.")
        }
        if user == nil || user!.isEmpty {
            notes.append("The command names no user. ssh would use \(Wording.here)'s user name; enter the server's user.")
        }
        var agent: AgentKey?
        if let socket = agentSocket {
            // The key is named by its public half (-i key.pub) in agent setups.
            let pubPath = key.map { AgentKey.expand($0.hasSuffix(".pub") ? $0 : $0 + ".pub") }
            let pub = pubPath.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?
                .split(separator: "\n").first.map(String.init) ?? ""
            agent = AgentKey(socket: socket, publicKey: pub)
            if agent?.isWellFormed != true {
                notes.append("The command uses an ssh agent (\(AgentPreset.name(forSocket: socket))). Choose the key from it below.")
            }
        } else if key == nil {
            notes.append("The command names no key. Choose the key file: Tunnels offers only that one key.")
        }
        if forwards.isEmpty {
            notes.append("The command has no -L, -R or -D forward. Add one below.")
        }
        for j in viaJumps + [jump].compactMap({ $0 }) where (!j.user.isEmpty || !j.host.isEmpty) && j.keyPath.isEmpty {
            notes.append("Choose the key for the jump host \(j.host).")
        }

        var t = Tunnel(name: name ?? defaultName(host: h, forwards: forwards), host: h, port: port ?? 22,
                       user: user ?? "", keyPath: agent == nil ? (key.map(AgentKey.expand) ?? "") : "", forwards: forwards, jump: jump, agent: agent)
        if jump != nil && !viaJumps.isEmpty { t.viaJumps = viaJumps }
        return .success(Result(tunnel: t, notes: notes))
    }

    /// "app 9443" style: the host's first label and the first port.
    static func defaultName(host: String, forwards: [Forward]) -> String {
        let isIP = host.allSatisfy { $0.isNumber || $0 == "." || $0 == ":" }
        let base = isIP ? host : String(host.split(separator: ".").first ?? Substring(host))
        guard let f = forwards.first else { return base }
        return "\(base) \(f.listenPort)"
    }

    static func applyOption(_ raw: String, host: inout String?, user: inout String?, port: inout Int?, key: inout String?,
                            jump: inout JumpHost?, forwards: inout [Forward], notes: inout [String], ignored: inout [String]) {
        // -o Key=Value or -o "Key Value"
        let parts: [String]
        if let eq = raw.firstIndex(of: "=") {
            parts = [String(raw[..<eq]), String(raw[raw.index(after: eq)...])]
        } else {
            parts = raw.split(separator: " ", maxSplits: 1).map(String.init)
        }
        guard parts.count == 2 else { ignored.append("-o \(raw)"); return }
        let k = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
        let v = parts[1].trimmingCharacters(in: .whitespaces)
        switch k {
        case "user": user = v
        case "port": port = Int(v)
        case "identityfile": if key == nil { key = v }
        case "hostname": host = host ?? v
        case "proxyjump":
            if let d = destination(String(v.split(separator: ",").first ?? "")) {
                jump = JumpHost(host: d.host, port: d.port ?? 22, user: d.user ?? "", keyPath: "")
            }
        case "localforward", "remoteforward":
            // "LocalForward 9443 localhost:9443"
            let spec = v.replacingOccurrences(of: " ", with: ":")
            if let f = forward(kind: k == "localforward" ? .local : .remote, spec) { forwards.append(f) }
        case "dynamicforward":
            if let f = forward(kind: .dynamic, v) { forwards.append(f) }
        case "identitiesonly", "batchmode", "exitonforwardfailure", "serveraliveinterval", "serveralivecountmax",
             "connecttimeout", "stricthostkeychecking", "usekeychain", "addkeystoagent", "loglevel":
            break // Tunnels always sets these itself.
        default:
            ignored.append("-o \(parts[0])")
        }
    }

    /// `[user@]host[:port]` or `ssh://[user@]host[:port]`.
    static func destination(_ s: String) -> (user: String?, host: String, port: Int?)? {
        var rest = s
        var port: Int?
        if rest.hasPrefix("ssh://") {
            rest = String(rest.dropFirst(6))
            if rest.hasSuffix("/") { rest = String(rest.dropLast()) }
            if let colon = rest.lastIndex(of: ":"), !rest.hasSuffix("]"), let p = Int(rest[rest.index(after: colon)...]) {
                port = p
                rest = String(rest[..<colon])
            }
        }
        var user: String?
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at])
            rest = String(rest[rest.index(after: at)...])
        }
        // A jump host may carry its port: host:2222 (but not a bare IPv6 address).
        if port == nil, rest.filter({ $0 == ":" }).count == 1, let colon = rest.firstIndex(of: ":"),
           let p = Int(rest[rest.index(after: colon)...]) {
            port = p
            rest = String(rest[..<colon])
        }
        if rest.hasPrefix("[") && rest.hasSuffix("]") { rest = String(rest.dropFirst().dropLast()) }
        guard !rest.isEmpty else { return nil }
        return (user?.isEmpty == true ? nil : user, rest, port)
    }

    /// Splits a forward spec on ":" while keeping `[IPv6]` parts whole.
    static func fields(_ spec: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var inBracket = false
        for ch in spec {
            if ch == "[" { inBracket = true; continue }
            if ch == "]" { inBracket = false; continue }
            if ch == ":" && !inBracket { out.append(cur); cur = ""; continue }
            cur.append(ch)
        }
        out.append(cur)
        return out
    }

    /// The bind address in front of a -L/-R/-D spec, if any.
    static func bindPrefix(_ spec: String) -> String? {
        let f = fields(spec)
        return (f.count == 4 || (f.count == 2 && Int(f[0]) == nil)) ? f[0] : nil
    }

    static func isLoopback(_ s: String) -> Bool {
        ["localhost", "127.0.0.1", "::1", ""].contains(s.lowercased())
    }

    static func forward(kind: ForwardKind, _ spec: String) -> Forward? {
        let f = fields(spec)
        switch kind {
        case .dynamic:
            // [bind:]port
            guard let p = Int(f.last ?? ""), (1...65535).contains(p), f.count <= 2 else { return nil }
            return .socks(p)
        case .local, .remote:
            // [bind:]port:host:hostport
            guard f.count == 3 || f.count == 4 else { return nil }
            let o = f.count - 3
            guard let lp = Int(f[o]), let tp = Int(f[o + 2]), (1...65535).contains(lp), (1...65535).contains(tp),
                  !f[o + 1].isEmpty else { return nil }
            let bind = f.count == 4 ? f[0] : nil
            if kind == .local { return .local(lp, to: f[o + 1], tp) }
            return .remote(lp, to: f[o + 1], tp, bind: bind.flatMap { isLoopback($0) ? nil : $0 })
        }
    }

    /// Splits like a shell: spaces separate words, quotes group, backslash escapes.
    /// Returns nil when a quote is never closed.
    static func split(_ s: String) -> [String]? {
        var words: [String] = []
        var cur = ""
        var has = false
        var quote: Character?
        var escape = false
        for ch in s {
            if escape { cur.append(ch); escape = false; has = true; continue }
            if let q = quote {
                if ch == q { quote = nil } else if ch == "\\" && q == "\"" { escape = true } else { cur.append(ch) }
                continue
            }
            switch ch {
            case "\\": escape = true
            case "'", "\"": quote = ch; has = true
            case " ", "\t":
                if has || !cur.isEmpty { words.append(cur); cur = ""; has = false }
            default: cur.append(ch); has = true
            }
        }
        if quote != nil { return nil }
        if has || !cur.isEmpty { words.append(cur) }
        return words
    }
}
