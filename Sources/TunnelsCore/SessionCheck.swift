import Foundation

/// Whether a command still runs in a session, before it is closed.
///
/// A shell with command marks says so itself, and a full-screen program is
/// seen in the terminal. For the rest, one fixed script looks: it only reads
/// the list of processes, over the session's own open connection, and only at
/// what that connection started, never at other people's sessions. What it
/// answers is the server's, so it only decides whether the person is asked,
/// and a program's name is shown only when it is a plain word.
public enum SessionCheck {
    /// Finds the `sshd` this very script runs under, and what else that one
    /// started in a terminal. "busy": something other than the shell has it.
    public static let script = """
    LC_ALL=C; export LC_ALL
    ps -A -o pid= -o ppid= -o pgid= -o tpgid= -o tty= -o comm= 2>/dev/null | awk -v me=$$ '
    { p = $1; up[p] = $2; group[p] = $3; front[p] = $4; tty[p] = $5; c = $6; sub(/.*\\//, "", c); name[p] = c }
    END {
      s = me
      for (i = 0; i < 12; i++) { s = up[s]; if (s == "" || s + 0 <= 1) exit; if (name[s] ~ /^(sshd|dropbear)/) break }
      if (i == 12) exit
      print "sessions"
      for (p in up) if (up[p] == s && tty[p] !~ /^[?-]/ && n++ < 40) print (front[p] + 0 > 0 && front[p] != group[p]) ? "busy " name[front[p]] : "idle"
      print "end"
    }'

    """

    public static let time: TimeInterval = 2

    /// The sessions of one connection: a program's name, "" for one without a
    /// plain name, or nil for a shell that waits. Nil: it can't be told.
    public static func parse(_ text: String) -> [String?]? {
        let l = text.split(separator: "\n", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
        // A server may print a greeting first.
        guard let a = l.firstIndex(of: "sessions"), l.last == "end", l.count - a - 2 <= 40 else { return nil }
        var out: [String?] = []
        for x in l[(a + 1)..<(l.count - 1)] {
            if x == "idle" { out.append(nil) } else if x == "busy" || x.hasPrefix("busy ") { out.append(plain(String(x.dropFirst(5)))) } else { return nil }
        }
        return out
    }

    static func plain(_ s: String) -> String {
        let n = s.hasPrefix("-") ? s.dropFirst() : Substring(s)
        let fine = n.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || [0x2B, 0x2D, 0x2E, 0x5F].contains($0) }
        return fine && (1...24).contains(n.count) && n.first != "-" ? String(n) : ""
    }

    /// What Tunnels itself knows of a session that is about to close.
    public struct Session: Equatable, Sendable {
        /// In the person's own list.
        public var name: String
        /// It is logged in: else nothing is lost.
        public var isUp: Bool
        /// "tmux", when it goes on there.
        public var kept: String?
        public var hasMarks: Bool
        public var runningSince: Date?
        /// A program such as vim fills the terminal.
        public var isFull: Bool
        /// The connection it goes over. Several may share one.
        public var connection: String?

        public init(name: String, isUp: Bool = true, kept: String? = nil, hasMarks: Bool = false, runningSince: Date? = nil, isFull: Bool = false, connection: String? = nil) {
            (self.name, self.isUp, self.kept, self.hasMarks, self.runningSince, self.isFull, self.connection) = (name, isUp, kept, hasMarks, runningSince, isFull, connection)
        }

        /// Only the server can tell.
        public var asks: Bool { isUp && kept == nil && runningSince == nil && !isFull && !hasMarks }
    }

    /// The connections to ask over, each once.
    public static func connections(_ l: [Session]) -> [String] { l.filter(\.asks).compactMap(\.connection).reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }

    public struct Verdict: Equatable, Sendable {
        /// "pve-mac1 (4 min)", "pve (apt)"
        public var running: [String] = []
        public var unknown: [String] = []
        /// By what keeps them: "tmux" to the names.
        public var kept: [String: [String]] = [:]
        /// Nothing is lost.
        public var isFine: Bool { running.isEmpty && unknown.isEmpty }
        public init(running: [String] = [], unknown: [String] = [], kept: [String: [String]] = [:]) { (self.running, self.unknown, self.kept) = (running, unknown, kept) }
    }

    /// `answers`: what the server said, for each connection that did.
    public static func verdict(_ l: [Session], answers: [String: [String?]], now: Date) -> Verdict {
        var v = Verdict(), done = Set<String>()
        func add(_ s: String, _ to: inout [String]) { if !to.contains(s) { to.append(s) } }
        for s in l where s.isUp {
            if let k = s.kept { v.kept[k, default: []].append(s.name); continue }
            if let t = s.runningSince { v.running.append("\(s.name) (\(Wording.duration(max(1, now.timeIntervalSince(t)))))"); continue }
            if s.isFull { v.running.append(s.name); continue }
            if s.hasMarks { continue }
            guard let c = s.connection, let a = answers[c], !a.isEmpty else { add(s.name, &v.unknown); continue }
            // Which of the sessions on it can't be told, so each server is
            // named once.
            guard done.insert(c).inserted else { continue }
            let busy = a.compactMap { $0 }
            guard !busy.isEmpty else { continue }
            let names = Array(Set(busy.filter { !$0.isEmpty })).sorted()
            let what = names.isEmpty || names.count > 2 ? "" : " (\(names.joined(separator: ", ")))"
            v.running.append((a.count > 1 && busy.count < a.count ? "a session on " : "") + s.name + what)
        }
        return v
    }
}

extension Wording {
    /// The question before sessions close, or nil when nothing is lost.
    /// `pausing`: tunnels that pause with them; `staying`: those that another
    /// session needs.
    public static func closing(_ sessions: Int, of name: String?, _ v: SessionCheck.Verdict, pausing: [String] = [], staying: Int = 0) -> (title: String, body: String, button: String)? {
        guard !v.isFine || !pausing.isEmpty else { return nil }
        var w: [String] = []
        if !v.running.isEmpty { w.append("A command is still running in \(list(v.running)). It ends when you close \(sessions == 1 ? "the session" : "them").") }
        if !v.unknown.isEmpty { w.append("Tunnels can\u{2019}t tell whether something runs in \(list(v.unknown)).") }
        for (k, n) in v.kept.sorted(by: { $0.key < $1.key }) { w.append("What runs in \(list(n)) goes on there, in \(k).") }
        var t: [String] = []
        if !pausing.isEmpty { t.append("\(list(pausing)) pause\(pausing.count == 1 ? "s" : "").") }
        if staying > 0 { t.append("\(count(staying, "tunnel")) stay\(staying == 1 ? "s" : "") up: another session goes over \(staying == 1 ? "it" : "them").") }
        let title = name.map { "Close all of \u{201C}\($0)\u{201D}?" } ?? (sessions == 1 ? "Close this session?" : "Close all \(sessions) sessions?")
        return (title, [w, t].filter { !$0.isEmpty }.map { $0.joined(separator: " ") }.joined(separator: "\n\n"), sessions == 1 && name == nil ? "Close" : "Close all")
    }

    /// "a, b and c"
    static func list(_ l: [String]) -> String {
        l.count < 2 ? l.first ?? "" : l.dropLast().joined(separator: ", ") + " and " + l[l.count - 1]
    }
}
