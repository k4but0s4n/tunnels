import Foundation

/// An explanation, after Tunnels checked it. An AI writes words and picks from
/// a fixed list of buttons. Whatever a server put in the log, or the AI made of
/// it, nothing else can come out of here.
public struct AIAnswer: Codable, Equatable, Sendable {
    /// Every button an explanation can have. Each only opens something, or does
    /// what the same button elsewhere does. None is pressed by itself.
    public enum Action: String, Codable, CaseIterable, Sendable {
        case ports, log, edit, key, identity, reconnect, test, command, pair, replay, resend
    }

    public struct Step: Codable, Equatable, Sendable, Identifiable {
        public var id: Int
        public var text: String
        public var action: Action?
        /// For `.command`: what to type on the server.
        public var command: String?
        public var risk: AICommand.Risk?
        public init(id: Int, text: String, action: Action? = nil, command: String? = nil, risk: AICommand.Risk? = nil) {
            self.id = id
            self.text = text
            self.action = action
            self.command = command
            self.risk = risk
        }
    }

    public var title: String
    public var cause: String
    /// The line that shows it, taken from the log and not from the AI.
    public var evidence: String?
    /// "14 times in the log since 9:58 AM"
    public var evidenceNote: String?
    public var evidenceCount: Int?
    public var steps: [Step]

    static let schema: [String: Any] = [
        "type": "object", "additionalProperties": false, "required": ["title", "cause", "evidence", "steps"],
        "properties": [
            "title": ["type": "string"], "cause": ["type": "string"], "evidence": ["type": "string"],
            "steps": ["type": "array", "items": [
                "type": "object", "additionalProperties": false, "required": ["text", "button", "command"],
                "properties": ["text": ["type": "string"], "button": ["type": "string", "enum": Action.allCases.map(\.rawValue) + ["none"]], "command": ["type": "string"]]]],
        ],
    ]

    /// Reads what an AI wrote. `facts` decides which buttons make sense now.
    public static func read(_ raw: String, report: AIReport, followUp: Bool = false, time: (Date) -> String = Wording.AI.time) throws -> AIAnswer {
        // Some put a fence or a sentence around it.
        guard let a = raw.firstIndex(of: "{"), let b = raw.lastIndex(of: "}"), a < b,
              let o = try? JSONSerialization.jsonObject(with: Data(raw[a...b].utf8)) as? [String: Any] else { throw AIProblem.unclear }
        func words(_ v: Any?, _ limit: Int) -> String {
            let one = AIAnswer.plain(v as? String ?? "").split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return SafeText.line(report.mask.restore(one), limit: limit)
        }
        let cause = words(o["cause"], 900)
        guard !cause.isEmpty else { throw AIProblem.unclear }
        var out = AIAnswer(title: words(o["title"], 90), cause: cause, steps: [])
        if out.title.isEmpty { out.title = followUp ? "" : Wording.AI.need(report.facts) }
        if !followUp, let e = evidence(o["evidence"] as? String ?? "", report, time) { (out.evidence, out.evidenceNote, out.evidenceCount) = e }
        let can = possible(report.facts)
        // The prompt is on the server already, so ssh is never the way there.
        // Restarting it can lock the person out, and when nothing listens on
        // the port it works: looking at it leads nowhere.
        func helps(_ c: AICommand) -> Bool {
            if c.text.range(of: #"^(sudo\s+)?(ssh|autossh)\s"#, options: .regularExpression) != nil { return false }
            return (c.risk == .looks && !report.facts.isPortClosed) || c.text.range(of: #"\bsshd?\b"#, options: .regularExpression) == nil
        }
        for s in (o["steps"] as? [[String: Any]] ?? []).prefix(5) {
            let text = words(s["text"], 300)
            guard !text.isEmpty else { continue }
            var step = Step(id: out.steps.count + 1, text: text)
            if let x = (s["button"] as? String).flatMap(Action.init(rawValue:)), can.contains(x) {
                if x != .command { step.action = x } else if let c = AICommand(report.mask.restore(s["command"] as? String ?? "")), helps(c) {
                    (step.action, step.command, step.risk) = (.command, c.text, c.risk)
                }
            } else if let c = AICommand(report.mask.restore(s["command"] as? String ?? "")), s["button"] as? String == "none", can.contains(.command), helps(c) {
                (step.action, step.command, step.risk) = (.command, c.text, c.risk)
            }
            out.steps.append(step)
        }
        // An identity can be an attack: what to do then is never an AI's words.
        if report.facts.isIdentity, !followUp { out.steps = Wording.AI.identitySteps(report.facts.tunnel, can: can) }
        return out
    }

    /// Without the marks some put around code and bold words, which would be
    /// shown as they are. Commands are never read through this.
    static func plain(_ s: String) -> String {
        s.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "")
    }

    /// The buttons that do something for this tunnel, in its state.
    public static func possible(_ f: AIReport.Facts) -> Set<Action> {
        if f.request != nil { return [.replay, .resend] }
        if let c = f.computer {
            // Its key can't be changed or trusted here: only a new invitation
            // from it does that, and the person pastes it.
            if c.pairing { return [] }
            return f.isIdentity ? [.log] : [.log, .reconnect, .pair]
        }
        var all: Set<Action> = [.log, .edit]
        if f.isIdentity { return f.tunnel.jump == nil ? all.union([.identity]) : all }
        var loggedIn = f.state.isUp
        if !f.state.isUp {
            all.formUnion([.reconnect, .test])
            switch f.reason {
            // The key was never tried.
            case .unreachable, .closedBeforeLogin, .localPortInUse: break
            // The login worked.
            case .remotePortBusy: loggedIn = true; all.remove(.test)
            case .dropped: loggedIn = true
            default: all.insert(.key)
            }
            if f.state == .failed(message: Wording.refusedStop) { all.insert(.key) }
        }
        if f.tunnel.shareRelay == nil {
            // Open ports say nothing about a forward that ssh itself refuses.
            if f.state.isUp, !(f.isServiceDown && f.log.last { $0.contains("open failed") }?.contains("administratively prohibited") == true) { all.insert(.ports) }
            // A command needs a login that works.
            if loggedIn { all.insert(.command) }
        }
        return all
    }

    /// The log line an AI pointed at. One that isn't in the log is left out.
    static func evidence(_ said: String, _ r: AIReport, _ time: (Date) -> String) -> (String, String, Int)? {
        let want = AIReport.split(said.trimmingCharacters(in: .whitespacesAndNewlines)).text.trimmingCharacters(in: .whitespaces)
        guard want.count >= 8 else { return nil }
        var mask = r.mask
        var hits: [(time: String, text: String)] = []
        for l in r.facts.log {
            let p = AIReport.split(l)
            if mask.hide(p.text).contains(want) || p.text.contains(want) { hits.append(p) }
        }
        guard let first = hits.first else { return nil }
        // A few words of it say little: then the whole line, once.
        let line = SafeText.line(want.count * 2 < first.text.count ? first.text : r.mask.restore(want), limit: 300)
        guard hits.count > 1 else { return (line, first.time.isEmpty ? "" : Wording.AI.once(at: clock(first.time, time)), 1) }
        return (line, Wording.AI.times(hits.count, since: clock(first.time, time)), hits.count)
    }

    /// "09:58:04" as the person's clock shows it.
    private static func clock(_ s: String, _ time: (Date) -> String) -> String {
        let n = s.split(separator: ":").compactMap { Int($0) }
        guard n.count == 3, let d = Calendar.current.date(bySettingHour: n[0], minute: n[1], second: n[2], of: Date()) else { return s }
        return time(d)
    }

    /// For the next question: what it had answered, in its own shape.
    func asSaid(_ mask: AIMask) -> String {
        var m = mask
        let o: [String: Any] = ["title": m.hide(title), "cause": m.hide(cause), "evidence": evidence.map { m.hide($0) } ?? "",
                                "steps": steps.map { ["text": m.hide($0.text), "button": $0.action?.rawValue ?? "none", "command": $0.command.map { m.hide($0) } ?? ""] }]
        return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// A command an AI wrote for the server. Tunnels never runs it. What only
/// looks, or what restarts a service, can be put at a prompt for the person
/// to run; everything else, and everything unknown, can only be copied.
public struct AICommand: Equatable, Sendable {
    public enum Risk: String, Codable, Sendable {
        case looks
        case changes
        /// Deletes, or Tunnels can't tell what it does.
        case careful
    }

    public let text: String
    public let risk: Risk
    /// What it prints can have passwords or keys in it.
    public let showsSecrets: Bool

    /// Nil when it isn't one plain line.
    public init?(_ raw: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.count <= 300, !SafeText.hasInvisible(t) else { return nil }
        text = t
        risk = Self.risk(t)
        showsSecrets = SecretFilter.showsSecrets(t)
    }

    public var canBeTyped: Bool { risk != .careful && !showsSecrets }

    /// One of the known ways to delete something. False says nothing: then
    /// `risk` decides.
    public var deletes: Bool {
        let words = Self.unquoted(text).lowercased().split { " |;&()".contains($0) }.map { $0.split(separator: "/").last.map(String.init) ?? String($0) }
        let known: Set<String> = ["rm", "rmdir", "rmi", "unlink", "shred", "truncate", "dd", "wipefs", "prune", "purge", "drop", "remove", "autoremove", "erase", "uninstall", "delete", "-delete", "--delete", "dropdb", "userdel", "groupdel"]
        return words.contains { known.contains($0) || $0.hasPrefix("mkfs") || $0.hasPrefix("--vacuum") }
    }

    private static let looks: Set<String> = ["ls", "cat", "head", "tail", "grep", "ss", "netstat", "lsof", "ps", "df", "du", "free", "uptime", "id", "whoami", "groups",
                                            "uname", "stat", "wc", "cut", "pgrep", "dig", "host", "getent", "last", "printenv", "readlink", "nproc", "vmstat",
                                            "cd", "pwd", "which", "echo", "zcat", "zgrep", "tac", "w", "who", "lsblk", "lscpu", "lspci", "lsusb", "findmnt", "pidof", "tr"]
    private static let systemctl: [String: Risk] = ["status": .looks, "is-active": .looks, "is-enabled": .looks, "is-failed": .looks, "list-units": .looks, "list-unit-files": .looks, "list-timers": .looks,
                                                    "show": .looks, "cat": .looks, "start": .changes, "restart": .changes, "reload": .changes]
    private static let docker: [String: Risk] = ["ps": .looks, "logs": .looks, "port": .looks, "inspect": .looks, "stats": .looks, "images": .looks, "top": .looks, "version": .looks, "info": .looks,
                                                 "start": .changes, "restart": .changes]

    /// Quoted words as the shell will read them, with what is special only
    /// outside quotes taken away. What a quoted word says still counts:
    /// '--vacuum-size=1M' does the same with and without its quotes. A
    /// backslash is only itself there, as in "%p\n", unless double quotes
    /// have it before something special. "\e" and "\033" stay suspect: echo
    /// and find would print a control character to the terminal.
    static func unquoted(_ t: String) -> String {
        var out = "", quote: Character?, held = ""
        for (c, next) in zip(t, t.dropFirst().map(Optional.some) + [nil]) {
            if let q = quote {
                if c == q {
                    out += String(held.map { " |;&<>*?~!#()[]{}'\"\\$`".contains($0) ? "_" : $0 })
                    (quote, held) = (nil, "")
                } else if c == "\\", next.map({ "01234567xeEcauU".contains($0) }) == true { return t
                } else if q == "\"", "$`!".contains(c) || (c == "\\" && next.map { "$`\\\"!".contains($0) } != false) { return t } else { held.append(c) }
            } else if c == "'" || c == "\"" { quote = c } else { out.append(c) }
        }
        return quote == nil ? out : t
    }

    static func risk(_ t: String) -> Risk {
        var s = unquoted(t)
        for harmless in ["2>&1", "2>/dev/null", "2> /dev/null", ">/dev/null", "> /dev/null"] { s = s.replacingOccurrences(of: harmless, with: " ") }
        // The home folder.
        s = s.replacingOccurrences(of: #"(?<=\s)~(?=/|\s|$)"#, with: "/home", options: .regularExpression)
        // "/var/log/*" stands for names that all start with that folder, so
        // none of them can be an option.
        s = s.split(separator: " ", omittingEmptySubsequences: false).map { w in w.hasPrefix("/") ? w.replacingOccurrences(of: "*", with: many) : String(w) }.joined(separator: " ")
        // Substitutions, files written, or something in the background: not
        // worth guessing at.
        if s.contains(where: { "`$<>\\\"'{}*?~!#()[]".contains($0) }) { return .careful }
        var worst = Risk.looks
        let parts = s.replacingOccurrences(of: "&&", with: ";").replacingOccurrences(of: "||", with: ";").split(whereSeparator: { "|;".contains($0) })
        for p in parts {
            guard !p.contains("&") else { return .careful }
            switch one(p.split(separator: " ").map(String.init)) {
            case .careful: return .careful
            case .changes: worst = .changes
            case .looks: break
            }
        }
        return parts.isEmpty ? .careful : worst
    }

    private static let many = "\u{1}"

    private static func one(_ all: [String]) -> Risk {
        var w = all[...]
        if w.first == "sudo" { w = w.dropFirst(); if w.first?.hasPrefix("-") == true { return .careful } }
        guard let name = w.first else { return .careful }
        // Only where one more name makes no difference: uniq writes to its second.
        if all.contains(where: { $0.contains(many) }), !looks.contains(name) || name == "ss" { return .careful }
        let rest = Array(w.dropFirst()), words = rest.filter { !$0.hasPrefix("-") }
        // Long options may be cut short: "--rot" is "--rotate".
        switch name {
        case "systemctl": return words.first.flatMap { systemctl[$0] } ?? (words.isEmpty ? .looks : .careful)
        case "service": return words.count == 2 ? ["status": .looks, "start": .changes, "restart": .changes, "reload": .changes][words[1]] ?? .careful : .careful
        case "docker", "podman":
            if words.first == "compose" { return words.count > 1 ? docker[words[1]] ?? .careful : .careful }
            // As harmless as what it runs in there.
            if rest.first == "exec" {
                let inside = rest.dropFirst().drop { ["-i", "-t", "-it", "-ti"].contains($0) }
                return inside.first?.hasPrefix("-") == false && inside.count > 1 && one(Array(inside.dropFirst())) == .looks ? .looks : .careful
            }
            return words.first.flatMap { docker[$0] } ?? .careful
        case "journalctl": return rest.contains { r in ["--va", "--ro", "--rel", "--fl", "--se", "--sm", "--up", "--cursor-"].contains { r.hasPrefix($0) } } ? .careful : .looks
        case "sshd": return rest == ["-T"] || rest == ["-t"] ? .looks : .careful
        case "ip": return rest.contains { ["add", "del", "delete", "set", "flush", "replace", "change", "exec", "-b", "-batch"].contains($0) } ? .careful : .looks
        case "ufw": return words == ["status"] || words == ["status", "verbose"] ? .looks : .careful
        case "nc": return rest.contains("-z") || rest.contains("-zv") || rest.contains("-vz") ? .looks : .careful
        case "curl":
            // A look at a service on the server itself, and nothing sent or kept.
            let flags = rest.filter { $0.hasPrefix("-") }
            let near = words.allSatisfy { w in ["localhost", "127.0.0.1", "http://localhost", "http://127.0.0.1", "https://localhost", "https://127.0.0.1"].contains { w == $0 || w.hasPrefix($0 + ":") || w.hasPrefix($0 + "/") } }
            return near && !words.isEmpty && !words.contains { $0.contains("@") } && flags.allSatisfy { ["-s", "-S", "-sS", "-I", "-sI", "-v", "-i", "-k", "-f", "-fsS", "--head", "--silent"].contains($0) } ? .looks : .careful
        case "hostname": return rest.allSatisfy { ["-f", "-i", "-I", "-s", "-d", "-A"].contains($0) } ? .looks : .careful
        case "date": return rest.allSatisfy { ["-u", "-R", "-I", "--utc"].contains($0) } ? .looks : .careful
        case "uniq": return words.count <= 1 ? .looks : .careful
        case "find": return rest.contains { r in ["-delete", "-exec", "-ok", "-fprint", "-fls"].contains { r.hasPrefix($0) } } ? .careful : .looks
        case "dmesg": return rest.allSatisfy { ["-T", "-H", "-x", "-w", "-k", "-e", "-L"].contains($0) || $0.hasPrefix("--level=") } ? .looks : .careful
        case "ping": return rest.contains("-c") && !rest.contains { $0.hasPrefix("-f") || $0 == "-i" } ? .looks : .careful
        case "crontab": return rest == ["-l"] ? .looks : .careful
        case "env": return rest.isEmpty ? .looks : .careful
        case "git": return ["status", "log"].contains(rest.first ?? "") && !rest.contains { $0.hasPrefix("--ou") || $0.hasPrefix("--ex") } ? .looks : .careful
        case "dpkg": return ["-l", "-L", "-S", "-s"].contains(rest.first ?? "") ? .looks : .careful
        case "apt": return rest.first == "list" ? .looks : .careful
        case "apt-cache": return ["policy", "show", "search"].contains(rest.first ?? "") ? .looks : .careful
        case "sort": return rest.contains { ($0.hasPrefix("-") && !$0.hasPrefix("--") && $0.contains("o")) || $0.hasPrefix("--o") || $0.hasPrefix("--c") } ? .careful : .looks
        case "file": return rest.contains { $0.hasPrefix("-C") || $0.hasPrefix("--c") } ? .careful : .looks
        case "ss": return rest.contains { $0 == "--kill" || ($0.hasPrefix("-") && !$0.hasPrefix("--") && ($0.contains("K") || $0.contains("D"))) } ? .careful : .looks
        default: return looks.contains(name) ? .looks : .careful
        }
    }
}
