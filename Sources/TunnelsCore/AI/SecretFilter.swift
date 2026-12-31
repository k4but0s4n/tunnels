import Foundation

/// Takes passwords, keys and tokens out of everything that goes to an AI, on
/// this computer. It goes by names, known shapes and which command printed
/// something, so it can miss a password that is a plain word in a sentence.
/// When in doubt it hides.
public struct SecretFilter: Sendable {
    /// Stands for what was taken out.
    static let gone = "…"
    static let leftOut = "(output left out: it can show secrets)"

    public private(set) var text: String
    /// How many were taken out, also a whole output.
    public private(set) var count = 0

    /// `known`: passwords that Tunnels has, such as a saved host's.
    /// `prompt`: the session's own, to see which command printed what.
    public init(_ s: String, known: [String] = [], prompt: String = "") {
        text = s
        for k in known where k.count >= 4 { replace(NSRegularExpression.escapedPattern(for: k)) { _ in Self.gone } }
        keys()
        text = outputs(text, prompt)
        mistyped()
        let lines = text.components(separatedBy: "\n").map { line($0) }
        text = lines.joined(separator: "\n")
        for (p, w) in Self.shapes { replace(p) { g in g.count > 1 ? w.replacingOccurrences(of: "$1", with: g[1]) : w } }
        random()
    }

    /// Replaces each match, unless that was done before.
    private mutating func replace(_ pattern: String, _ with: ([String]) -> String?) {
        (text, count) = Self.replace(pattern, in: text, count, with)
    }

    private static let made = Made()
    /// Compiled once: a session is filtered at each question.
    private final class Made: @unchecked Sendable {
        private var all: [String: NSRegularExpression] = [:]
        private let lock = NSLock()
        func get(_ p: String) -> NSRegularExpression? {
            lock.lock()
            defer { lock.unlock() }
            if let r = all[p] { return r }
            let r = try? NSRegularExpression(pattern: p, options: [.anchorsMatchLines])
            all[p] = r
            return r
        }
    }

    /// `with` gets the groups, "" for one that isn't there; nil leaves it.
    /// `after`: a match that was left ends with this group, so that what comes
    /// behind it is looked at too: "user=ops,password=…".
    private static func replace(_ pattern: String, in s: String, _ count: Int, after: Int = 0, _ with: ([String]) -> String?) -> (String, Int) {
        guard let re = made.get(pattern) else { return (s, count) }
        let whole = s as NSString
        var out = "", at = 0, from = 0, n = count
        while from <= whole.length, let m = re.firstMatch(in: s, options: [.withTransparentBounds, .withoutAnchoringBounds], range: NSRange(location: from, length: whole.length - from)) {
            let g = (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : whole.substring(with: m.range(at: $0)) }
            guard let w = with(g), w != g[0] else {
                from = max(from + 1, NSMaxRange(m.range(at: after)))
                continue
            }
            out += whole.substring(with: NSRange(location: at, length: m.range.location - at)) + w
            at = NSMaxRange(m.range)
            from = max(at, from + 1)
            n += 1
        }
        return at == 0 ? (s, n) : (out + whole.substring(from: at), n)
    }

    private static func has(_ pattern: String, _ s: String) -> Bool {
        made.get(pattern)?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    // MARK: Private keys

    /// Whole ones, and those of which the start or the end isn't there.
    private mutating func keys() {
        replace(#"-----BEGIN [A-Z ]*PRIVATE KEY(?: BLOCK)?-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY(?: BLOCK)?-----|\z)"#) { _ in "(a key, left out)" }
        replace(#"(?:^[ \t]*[A-Za-z0-9+/=]{8,}[ \t]*\n)+[ \t]*-----END [A-Z ]*PRIVATE KEY(?: BLOCK)?-----"#) { _ in "(a key, left out)" }
    }

    // MARK: What a command printed

    /// "ops@web-1:~$ cat .env": all it printed goes, up to the next prompt.
    private mutating func outputs(_ s: String, _ prompt: String) -> String {
        let mine = ShellPrompt(prompt)
        var out: [String] = [], hiding = false, said = false
        for l in s.components(separatedBy: "\n") {
            let typed = mine?.command(in: l) ?? Self.command(l)
            if typed != nil || mine?.isAlone(l) == true || Self.has(Self.bare, l) {
                hiding = typed.map(Self.showsSecrets) ?? false
                said = false
                out.append(l)
            } else if !hiding {
                out.append(l)
            } else if !said, !l.trimmingCharacters(in: .whitespaces).isEmpty {
                said = true
                if l != Self.leftOut { count += 1 }
                out.append(Self.leftOut)
            }
        }
        return out.joined(separator: "\n")
    }

    /// A prompt that isn't the session's own now, such as root's before "exit".
    private static let start = #"^(?:\(\S+\) )?\[?[A-Za-z_][\w.-]*@[\w.-]+[^$#%\n]{0,120}[$#%]"#
    private static let bare = start + #"\s*$"#
    private static func command(_ l: String) -> String? {
        guard let m = made.get(start + #" +(\S.*)$"#)?.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)), let r = Range(m.range(at: 1), in: l) else { return nil }
        return String(l[r])
    }

    /// Files that hold secrets, and commands that print them.
    private static let files = #"(?:^|[\s/='"])(?:\.env(?:\.[\w-]+)*|[\w.-]*\.env|\.netrc|\.pgpass|\.my\.cnf|\.git-credentials|\.htpasswd|\.vault-token|\.npmrc|\.pypirc|g?shadow-?|sudoers\.ldap|id_(?:rsa|dsa|ecdsa|ed25519)(?:_sk)?|[\w.-]*\.(?:pem|key|p12|pfx|jks|kdbx|ovpn|keytab)|wg\d+\.conf|[\w-]*(?:secret|credential|passwords?)[\w-]*\.[\w.-]+|wp-config\.php|environ|\.\w+_history|kubeconfig|admin\.conf)(?=$|[\s'"|;&>)])"#
        + #"|\.(?:aws|docker|kube|gnupg|password-store)/\S+|/run/secrets/|/etc/wireguard"#
    private static let printers = [
        #"^(?:env|export|declare|typeset)(?:\s+-\w+)*\s*$"#, #"^set\s*$"#, #"^(?:printenv|history)\b"#, #"^fc\s+-l"#,
        #"^(?:docker|podman|nerdctl)\s+(?:compose\s+(?:\S+\s+)*?config|(?:container\s+|service\s+)?inspect)\b"#,
        #"^(?:docker|podman|kubectl)\s+.*\bexec\b.*\s(?:env|printenv|export|set)(?:\s|$)"#, #"^docker-compose\s+(?:\S+\s+)*?config\b"#,
        #"^(?:kubectl|k3s|oc|k)\b.*\bsecrets?\b.*(?:\s-o|--output|--template)"#, #"^kubectl\s+config\s+view\b.*--raw"#, #"^helm\s+get\b"#, #"^sops\b"#,
        #"^(?:pass|op|bw|gopass|lpass|keepassxc-cli|secret-tool|vault)\s+\S"#, #"^gpg2?\b.*\s(?:-d|--decrypt|--export-secret\S*)\b"#, #"^security\s+(?:find|dump)-"#,
        #"^openssl\s+(?:rand|passwd|genrsa|genpkey|rsa|pkey)\b"#, #"^(?:pwgen|apg|mkpasswd)\b"#, #"^wg\s+(?:showconf|genkey|genpsk|show\b.*\b(?:private|preshared)-key)"#,
        #"^systemctl\s+show-environment\b"#, #"^terraform\s+(?:output|show|state)\b"#, #"^aws\s+(?:secretsmanager|ssm|sts\s+(?:assume|get-(?:session|federation))|configure\s+(?:get|export))"#,
        #"^gh\s+auth\s+(?:token|status\b.*-t)"#, #"^gcloud\s+auth\s+(?:print|application)"#, #"^az\s+(?:keyvault|account\s+get-access-token)\b"#, #"^ps\s+\w*e\w*$"#,
        #"^journalctl\b.*\b_?ENVIRONMENT"#,
    ]

    /// Whether what a command prints can have secrets in it. Also for the
    /// commands that an AI suggests.
    public static func showsSecrets(_ command: String) -> Bool {
        // With a format, inspect prints what was asked for.
        if has(#"\binspect\b.*\s(?:-f|--format)[ =]"#, command), !has(#"(?i)env|config\b(?!\.image)|json \.\s*\}"#, command) { return false }
        for part in command.components(separatedBy: CharacterSet(charactersIn: "|;&")) {
            var p = part.trimmingCharacters(in: .whitespaces)
            while let r = p.range(of: #"^(?:sudo(?:\s+-\w+(?:\s+(?!-)[\w-]+(?=\s))?)*|time|nice|command|\w+=\S*)\s+"#, options: .regularExpression) { p.removeSubrange(r) }
            if printers.contains(where: { has($0, p) }) { return true }
            // Its name in a listing says nothing; its content does.
            let quiet = ["ls", "ll", "rm", "cp", "mv", "chmod", "chown", "touch", "stat", "mkdir", "cd", "find", "test", "file", "du", "ssh", "scp", "ssh-add", "echo", "vi", "vim", "nano"]
            if has(files, p), !quiet.contains(String(p.prefix { !$0.isWhitespace })) { return true }
        }
        return false
    }

    // MARK: Typed where a command goes

    /// A password typed at the prompt by mistake: the shell doesn't know it.
    private mutating func mistyped() {
        var found: Set<String> = []
        for p in [#"^(?:-?[\w/.-]*sh: (?:line \d+: )?)?([^\s:]{6,}): (?:command )?not found"#, #"command not found: (\S{6,})"#, #"^Command '([^'\s]{6,})' not found"#] {
            guard let re = Self.made.get(p) else { continue }
            for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let r = Range(m.range(at: 1), in: text), Self.isLikePassword(String(text[r]), strict: true) { found.insert(String(text[r])) }
            }
        }
        for w in found { replace(NSRegularExpression.escapedPattern(for: w)) { _ in Self.gone } }
        // Nothing but one such word behind a prompt.
        replace(Self.start + #" +(\S{8,})$"#) { g in Self.isLikePassword(g[1], strict: true) ? String(g[0].dropLast(g[1].count)) + Self.gone : nil }
    }

    /// Kinds of characters in a word: lower case, upper case, digits, others.
    private static func kinds(_ s: String) -> Int {
        [s.contains(where: \.isLowercase), s.contains(where: \.isUppercase), s.contains(where: \.isNumber), s.contains { !$0.isLetter && !$0.isNumber }].filter { $0 }.count
    }

    private static func isLikePassword(_ s: String, strict: Bool) -> Bool {
        guard s.count >= 6, s != gone, !has(#"^(?:[~.]?/|https?:|\d[\d.,:%-]*\w{0,2}$|-)"#, s), !has(#"^[\w-]+(?:\.[\w-]+)+$"#, s) else { return false }
        if strict { return kinds(s) >= 3 && s.contains(where: { $0.isNumber || !$0.isLetter && !"-_./".contains($0) }) }
        // "Unauthorized", "timeout" and "not-found" are words.
        return !has(#"^[A-Z]?[a-z]+(?:[-_'][A-Za-z]?[a-z]+)*[.,!?]?$|^[A-Z]+$"#, s)
    }

    /// What may be a password and may be something else: a word made like one,
    /// alone, with one other in its line, or beside a user or a login. The person decides about these.
    /// `fine`: those that they let go before.
    public func doubts(fine: Set<String> = [], prompt: String = "") -> [String] { Self.doubts(in: text, fine: fine, prompt: prompt) }

    static func doubts(in text: String, fine: Set<String>, prompt: String) -> [String] {
        let mine = ShellPrompt(prompt)
        var out: [String] = []
        for l in text.components(separatedBy: "\n") where l.count <= 160 && mine?.command(in: l) == nil && command(l) == nil && mine?.isAlone(l) != true {
            let words = l.split(whereSeparator: \.isWhitespace).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"',;:()[]")) }
            guard (1...2).contains(words.count) || words.count <= 12 && has(#"(?i)\b(?:user(?:name)?|login|account|admin|credentials?|auth|root)\b"#, l) else { continue }
            for w in words where (8...64).contains(w.count) && !fine.contains(w) && !out.contains(w) && isDoubtful(w) { out.append(w) }
        }
        return Array(out.prefix(5))
    }

    private static func isDoubtful(_ s: String) -> Bool {
        let marks = s.contains { "!@#$%^&*?~+".contains($0) }
        guard s.contains(where: \.isNumber), s.contains(where: \.isLetter), marks || kinds(s) >= 3 && s.contains(where: \.isUppercase) && s.contains(where: \.isLowercase),
              !s.contains(where: { "/=:…<>|()[]{}\\".contains($0) }) else { return false }
        // Versions, addresses, dates, units and names such as "web@2.service".
        return !has(#"\.\w|\d{1,2}:\d\d|^\d{4}-\d\d-|^v?\d+[.\d]*[A-Za-z]{0,3}%?$|^[a-z][\w-]*@[\w-]+$|^(?:address|server)-\d+$"#, s)
    }

    // MARK: Names and their values

    private static let words = "pass|password|passwords|passwd|passphrase|passcode|pwd|pw|secret|secrets|token|credential|credentials|apikey|psk|salt|otp|totp|cookie|requirepass|masterauth|authkey|privatekey|presharedkey|sig|signature"
    private static let strong: Set<String> = Set(words.split(separator: "|").map(String.init))
    private static let plainKeys: Set<String> = ["public", "primary", "foreign", "partition", "sort", "cache", "host", "hot", "unique", "index", "object", "row", "group", "routing", "pub", "known"]

    /// "MYSQL_ROOT_PASSWORD", "clientSecret", "x-api-key", "tls.key".
    static func isSecretName(_ name: String) -> Bool {
        var parts: [String] = [""], before: Character = "_"
        for c in name {
            if "_-. ".contains(c) { parts.append("") } else {
                if c.isUppercase, before.isLowercase || before.isNumber { parts.append("") }
                parts[parts.count - 1].append(contentsOf: c.lowercased())
            }
            before = c
        }
        parts.removeAll(where: \.isEmpty)
        if parts.contains(where: strong.contains) { return true }
        if parts.last == "key" || parts.last == "keys", parts.count > 1 { return !plainKeys.contains(parts[parts.count - 2]) }
        let l = name.lowercased()
        return ["password", "passwd", "passphrase", "secret", "apikey", "accesskey", "credential"].contains(where: l.contains) || (l.contains("token") && !l.contains("tokens") && !l.contains("tokeniz"))
    }

    /// Says nothing: "using password: YES", "max_token: 4096".
    private static func isPlainValue(_ v: String, _ name: String) -> Bool {
        let l = v.lowercased()
        if l.isEmpty || l.hasPrefix(gone) || ["true", "false", "null", "nil", "none", "yes", "no", "on", "off", "required", "optional", "{", "[", "{}", "[]", "\\", "|", ">", "(a", "***", "****", "********", "<none>", "x", "*", "!"].contains(l) { return true }
        if l.hasPrefix("$") && has(#"^\$\{?[A-Za-z_]\w*\}?$|^\$\("#, v) { return true }
        let n = name.lowercased()
        if n.hasSuffix("pwd"), v.hasPrefix("/") || v.hasPrefix("~") { return true }
        // How many tokens a model used, and for how long one lasts.
        return n.contains("token") && l.allSatisfy { $0.isNumber || ".,ms".contains($0) } && l.count <= 7
    }

    private mutating func line(_ l: String) -> String {
        guard !l.isEmpty, l != Self.leftOut else { return l }
        var s = l
        func each(_ pattern: String, after: Int = 0, _ with: ([String]) -> String?) { (s, count) = Self.replace(pattern, in: s, count, after: after, with) }
        // Headers: all that follows.
        each(#"(?i)((?:proxy-)?authorization["']?\s*[:=]\s*["']?(?:(?:basic|bearer|token|digest|negotiate|apikey)\s+)?)([^"'\n]+)"#) { g in Self.isPlainValue(g[2], "") ? nil : g[1] + Self.gone }
        each(#"(?i)(\b(?:set-)?cookie["']?\s*:\s*["']?)([^"'\n]+)"#) { g in Self.isPlainValue(g[2], "") ? nil : g[1] + Self.gone }
        // A file of settings: the value is all of the line.
        each(#"^(\s*(?:export\s+|set\s+|-\s+|Environment=)?["']?)([A-Za-z][\w.-]*)(\s*=\s*)(\S.*)$"#) { g in
            Self.isSecretName(g[2]) && !Self.isPlainValue(Self.unquoted(g[4]), g[2]) ? g[1] + g[2] + g[3] + Self.gone + Self.tail(g[4]) : nil
        }
        // Quoted as a whole: "POSTGRES_PASSWORD=x" in docker inspect.
        each(#"(["'])([A-Za-z][\w.-]*)=((?:(?!\1).)+)\1"#) { g in Self.isSecretName(g[2]) && !Self.isPlainValue(g[3], g[2]) ? "\(g[1])\(g[2])=\(Self.gone)\(g[1])" : nil }
        // name=value and "name": "value", anywhere in it.
        each(#"(?<![\w.-])(["']?)([A-Za-z][\w.-]*)\1(\s*(?:=>|:=|==?|:)\s*)("(?:[^"\\]|\\.)*"?|'[^']*'?|[^\s"']+)"#, after: 3) { g in
            guard Self.isSecretName(g[2]), !Self.isPlainValue(Self.unquoted(g[4]), g[2]) else { return nil }
            // "invalid token: unexpected end": a message, not a value.
            if g[3].hasPrefix(":"), g[3].hasSuffix(" "), g[1].isEmpty, !g[2].lowercased().contains("pass"), !"\"'".contains(g[4].prefix(1)), !Self.isLikePassword(g[4], strict: false) { return nil }
            // In a web address the next one starts at "&".
            let rest = g[3] == "=" && !g[4].hasPrefix("\"") && !g[4].hasPrefix("'") ? g[4].firstIndex(of: "&").map { String(g[4][$0...]) } ?? "" : ""
            return g[1] + g[2] + g[1] + g[3] + Self.gone + rest
        }
        // "passphrase: correct horse": the words after it too.
        each(#"(?i)(\b(?:password|passphrase|passwd|secret)["']?\s*:\s*…)(?:[ \t]+[^\s"',}].*)$"#) { g in g[1] }
        // "Password for ops: x", "password was generated: x", "your code is x".
        each(#"(?i)(\b(?:password|passphrase|passcode|passwd|secret|token|pin|otp|code)\b[^:=\n]{0,60}(?::|\bis|\bto)\s+["'`]?)([^\s"'`]+)(["'`]?\.?\s*)$"#) { g in
            !Self.isPlainValue(g[2], "") && Self.isLikePassword(g[2], strict: false) || Self.has(#"^\d{4,10}$"#, g[2]) ? g[1] + Self.gone + g[3] : nil
        }
        // Options of commands.
        each(#"((?:^|\s)--?([A-Za-z][\w-]*)(?:\s+|=))("[^"]*"|'[^']*'|[^\s-]\S*)"#) { g in Self.isSecretName(g[2]) && !["password-stdin"].contains(g[2]) && !Self.isPlainValue(Self.unquoted(g[3]), g[2]) ? g[1] + Self.gone : nil }
        each(#"(?i)(\b(?:mysql|mysqldump|mysqladmin|mariadb|mariadb-dump|sshpass)\b[^\n|;&]*?\s-p)([^\s]+)"#) { g in g[2] == Self.gone ? nil : g[1] + Self.gone }
        each(#"(?i)(\b(?:sshpass|(?:docker|podman|helm|crane|oras)\s+(?:registry\s+)?login|7z|zip|unzip)\b[^\n|;&]*?\s-[pP]\s+)([^\s-]\S*)"#) { g in g[2] == Self.gone ? nil : g[1] + Self.gone }
        each(#"(\b(?:redis-cli|valkey-cli)\b[^\n|;&]*?\s-a\s+)(\S+)"#) { g in g[2] == Self.gone ? nil : g[1] + Self.gone }
        each(#"(\b(?:curl|wget|http)\b[^\n|;&]*?\s(?:-u|--user|-a)[ =]?["']?[^\s:"']+:)([^\s"']+)"#) { g in g[2] == Self.gone ? nil : g[1] + Self.gone }
        each(#"(\bhtpasswd\s+(?:-\w+\s+)*-\w*b\w*\s+(?:-\w+\s+)*\S+\s+\S+\s+)(\S+)"#) { g in g[2] == Self.gone ? nil : g[1] + Self.gone }
        // echo x | sudo -S, and the same with <<<.
        each(#"(\b(?:echo|printf)\s+(?:-\w+\s+)*)([^|\n]+?)(\s*\|[^|\n]*(?:\bsudo\b[^|\n]*\s-\w*S|passwd\b|--password-stdin|\bcryptsetup\b|\blogin\b|--passphrase-fd|\bsmbpasswd\b))"#) { g in g[2] == Self.gone ? nil : g[1] + Self.gone + g[3] }
        each(#"((?:\bsudo\b[^|\n]*\s-\w*S|passwd\b|--password-stdin)[^|\n]*<<<\s*)(\S.*)$"#) { g in g[2] == Self.gone ? nil : g[1] + Self.gone }
        // SQL, .netrc, .pgpass and /etc/shadow.
        each(#"(?i)(\b(?:identified\s+(?:with\s+\S+\s+)?(?:by|as)\s*|password(?:\s+|\s*\(\s*)))('(?:[^'\\]|\\.|'')*'?|"[^"]*"?)"#) { g in g[2] == "'\(Self.gone)'" ? nil : g[1] + "'\(Self.gone)'" }
        each(#"(\blogin\s+\S+\s+password\s+)(\S+)"#) { g in g[2] == Self.gone ? nil : g[1] + Self.gone }
        each(#"^([\w.*-]+:(?:\d{2,5}|\*):[^:\s]+:[^:\s]+:)(\S+)$"#) { g in g[2] == Self.gone ? nil : g[1] + Self.gone }
        each(#"^([a-z_][\w-]*:)([^:\s*!]{4,}|![^:\s]{4,})(:\d*:\d*:\d*:)"#) { g in g[2] == Self.gone ? nil : g[1] + Self.gone + g[3] }
        return s
    }

    private static func unquoted(_ s: String) -> String { s.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ,;)")) }
    /// The quote that a line was in, so that it still reads as one.
    private static func tail(_ v: String) -> String {
        guard let end = v.last(where: { !", ".contains($0) }), "\"'".contains(end), v.first != end else { return "" }
        return String(end)
    }

    // MARK: Shapes

    /// Known kinds of tokens, wherever they are. "$1" is what stays.
    private static let shapes = [
        (#"SHA256:[A-Za-z0-9+/=]{20,}"#, "SHA256:…"),
        (#"\beyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]*)?"#, "(a token, left out)"),
        (#"(?i)\b(bearer\s+)[A-Za-z0-9._~+/-]{8,}=*"#, "$1…"),
        (#"\b(sk-|sk_|rk_|whsec_|xai-|gsk_|gh[pousr]_|github_pat_|glpat-|gl[a-z]{2,5}-|xox[a-z]-|xapp-|hf_|npm_|pypi-|dop_v1_|doo_v1_|SG\.|AKIA|ASIA|AIza|ya29\.|tskey-|shp[a-z]{2}_|hv[sbr]\.|sq0[a-z]{3}-|AGE-SECRET-KEY-|dckr_[a-z]+_|lin_api_|ntn_|r8_|pplx-|figd_)[A-Za-z0-9_.\-]{8,}"#, "$1…"),
        (#"\b(\d{8,10}:)[A-Za-z0-9_-]{35}\b"#, "$1…"),
        (#"\$(?:1|2[abxy]?|5|6|7|y|gy|apr1|argon2\w*|pbkdf2[\w-]*|scrypt)\$[A-Za-z0-9./$=,+-]{8,}"#, "(a password's hash, left out)"),
        (#"(://[^\s/:@]*:)[^\s/@…][^\s/@]*@"#, "$1…@"),
        (#"(hooks\.slack\.com/services/|discord(?:app)?\.com/api/webhooks/)\S+"#, "$1…"),
    ]

    /// Long strings that nobody would write as words. What names a container,
    /// a commit or an image is left: 7 to 12 or 40 hexadecimal digits, and
    /// those behind "sha256:".
    private mutating func random() {
        replace(#"(?<![A-Za-z0-9+_=-])(sha256:|sha512[-:])?([A-Za-z0-9+_-]{20,}={0,2})(?![A-Za-z0-9+_-])"#) { g in
            guard g[1].isEmpty, Self.isRandom(g[2]) else { return nil }
            return "(a long code, left out)"
        }
    }

    static func isRandom(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "=")), digits = t.filter(\.isNumber).count
        if has(#"^[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$"#, t) || digits == t.count { return false }
        if has(#"^[0-9a-fA-F]+$"#, t) { return t.count >= 32 && t.count != 40 }
        // Words with a line between them, such as a pod's name.
        let pieces = t.split(whereSeparator: { "-_".contains($0) }).map(String.init)
        guard let long = pieces.max(by: { $0.count < $1.count }), long.count >= 12 else { return false }
        var turns = 0, before: Int?
        for c in t {
            let k = c.isNumber ? 0 : c.isUppercase ? 1 : c.isLowercase ? 2 : 3
            if let before, before != k { turns += 1 }
            before = k
        }
        if t.contains(where: \.isUppercase), t.contains(where: \.isLowercase) { return digits >= 2 && turns * 4 >= t.count || turns * 5 >= t.count * 2 }
        return digits >= 4 && turns * 4 >= t.count && long.count >= 20
    }
}
