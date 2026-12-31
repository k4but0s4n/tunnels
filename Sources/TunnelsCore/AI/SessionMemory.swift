import Foundation

/// The commands of a session and what each printed, for "Ask": an AI that may
/// read the session gets the list with each question, and can look up what an
/// older one printed. It is only in the app's memory, and goes when the
/// session closes. Nothing leaves it except through `AILines`, which takes the
/// secrets out.
public struct SessionMemory: Equatable, Sendable {
    public struct Command: Equatable, Sendable, Identifiable {
        /// 1 for the first of the session, and never used again.
        public let id: Int
        /// Its line, with the prompt in front: which command printed something
        /// decides what is hidden.
        public var line: String
        var prompt: ShellPrompt
        public var text: String
        public var output: String
        /// How many lines it printed, also those not kept.
        public var lines: Int
        /// Nil when the shell doesn't say.
        public var code: Int?
        /// The prompt isn't back.
        public var runs = false
        /// It printed something that isn't kept any more.
        public var forgotten = false
    }

    /// Of one command: the start and the end matter most.
    static let head = 8_000, tail = 16_000
    /// Of all outputs together. The oldest go first; their commands stay.
    static let all = 2_000_000
    static let most = 1_000

    public private(set) var commands: [Command] = []
    private var next = 1, size = 0

    public init() {}
    public var isEmpty: Bool { commands.isEmpty }

    /// `line`: with its prompt. `lines`: how many it printed, when `output`
    /// doesn't have them all. Without a command in it, nothing is kept.
    public mutating func add(_ line: String, prompt: ShellPrompt, output: String, lines: Int? = nil, code: Int? = nil, runs: Bool = false) {
        guard let c = prompt.command(in: line) else { return }
        let whole = output.isEmpty ? 0 : output.split(separator: "\n", omittingEmptySubsequences: false).count
        let kept = Self.cut(output, head: Self.head, tail: Self.tail)
        commands.append(Command(id: next, line: line, prompt: prompt, text: SafeText.line(c, limit: 1000), output: kept, lines: max(whole, lines ?? 0), code: code, runs: runs))
        next += 1
        size += kept.utf8.count
        if commands.count > Self.most { size -= commands.removeFirst().output.utf8.count }
        var i = 0
        while size > Self.all, i < commands.count - 1 {
            if !commands[i].output.isEmpty {
                size -= commands[i].output.utf8.count
                (commands[i].output, commands[i].forgotten) = ("", true)
            }
            i += 1
        }
    }

    /// The start and the end, in whole lines where there are any.
    static func cut(_ s: String, head: Int, tail: Int) -> String {
        guard s.count > head + tail else { return s }
        var a = String(s.prefix(head)), b = String(s.suffix(tail))
        if let i = a.lastIndex(of: "\n") { a = String(a[..<i]) }
        if let i = b.firstIndex(of: "\n"), i != b.indices.last { b = String(b[b.index(after: i)...]) }
        return a + "\n" + between + "\n" + b
    }
    public static let between = "(lines in between are left out)"
}

// MARK: - As it goes to an AI

extension SessionMemory {
    /// What is hidden, as for the session's text.
    struct Rules { var known: [String], fine: Set<String> }

    /// Without what may be a password: here nobody is asked, so it is hidden.
    private static func safe(_ s: String, _ prompt: String, _ r: Rules) -> (text: String, hidden: Int) {
        let f = SecretFilter(s, known: r.known, prompt: prompt)
        var text = f.text, n = f.count
        // It says only the first few at a time.
        for _ in 0..<40 {
            let d = SecretFilter.doubts(in: text, fine: r.fine, prompt: prompt)
            if d.isEmpty { break }
            for w in d.sorted(by: { $0.count > $1.count }) { text = text.replacingOccurrences(of: w, with: SecretFilter.gone); n += 1 }
        }
        return (text, n)
    }

    /// A command as it is listed. What was typed by mistake at the prompt, such
    /// as a password, shows only in what the shell said about it.
    private static func name(_ c: Command, _ r: Rules) -> (text: String, hidden: Int) {
        let start = c.output.split(separator: "\n", omittingEmptySubsequences: false).prefix(4).joined(separator: "\n")
        let f = SecretFilter(c.line + "\n" + start, known: r.known, prompt: c.prompt.bare)
        let first = String(f.text.prefix { $0 != "\n" })
        guard let t = c.prompt.command(in: first) ?? (first == c.line ? c.text : nil) else { return (SecretFilter.gone, 1) }
        // A single word that looks like one.
        let s = safe(t, "", r)
        return (SafeText.line(s.text, limit: 200), (first == c.line ? 0 : 1) + s.hidden)
    }

    /// "3. docker ps (failed with 1, 12 lines)", the oldest first.
    func list(_ r: Rules, most: Int, longest: Int) -> (text: String, hidden: Int) {
        var out: [String] = [], size = 0, hidden = 0
        for c in commands.suffix(most).reversed() {
            let n = Self.name(c, r)
            var about: [String] = []
            if c.runs { about.append("still running") } else if let k = c.code { about.append(k == 0 ? "worked" : "failed with \(k)") }
            about.append(c.lines == 0 ? "printed nothing" : c.lines == 1 ? "1 line" : "\(c.lines) lines")
            if c.forgotten { about.append("not kept") }
            let l = "\(c.id). \(n.text) (\(about.joined(separator: ", ")))"
            size += l.count + 1
            if size > longest, !out.isEmpty { break }
            out.append(l)
            hidden += n.hidden
        }
        let older = commands.count - out.count
        if older > 0 { out.append("(\(older) older not listed)") }
        return (out.reversed().joined(separator: "\n"), hidden)
    }

    /// What one printed, without secrets. Nil: there is no such command.
    func output(_ id: Int, _ r: Rules, longest: Int) -> (name: String, text: String, hidden: Int)? {
        guard let c = commands.first(where: { $0.id == id }) else { return nil }
        let n = Self.name(c, r)
        guard !c.output.isEmpty else { return (n.text, c.forgotten ? "(not kept any more)" : "(nothing)", n.hidden) }
        let s = Self.safe(c.line + "\n" + c.output, c.prompt.bare, r)
        let body = s.text.split(separator: "\n", omittingEmptySubsequences: false).dropFirst().map { SafeText.line(String($0).replacingOccurrences(of: "\t", with: "    "), limit: 1000) }.joined(separator: "\n")
        return (n.text, Self.cut(body, head: longest / 3, tail: longest - longest / 3), n.hidden + s.hidden)
    }
}

// MARK: - Taking it from a terminal

/// Follows a session's commands from the Return that starts each one. The
/// terminal is only looked at then and when a question is asked: what a command
/// printed is taken before the next one can clear it away.
public struct SessionFollower<Anchor> {
    /// What waits for its output: where its line is, and the line as it was at
    /// Return. The server may not have shown its last letters yet.
    public struct Open {
        public var anchor: Anchor
        public var line: String
        public var prompt: ShellPrompt
        public var code: Int?
        var ended = 0
    }

    public private(set) var memory = SessionMemory()
    public private(set) var open: Open?

    public init() {}

    /// What the terminal has of the open command: its line as it is now, nil
    /// when it is gone, and what is below it.
    public struct Seen {
        public var line: String?, output: String, lines: Int?
        public init(line: String?, output: String, lines: Int? = nil) { (self.line, self.output, self.lines) = (line, output, lines) }
    }

    /// Return is pressed at `line`, which is up to the cursor and behind it.
    /// `same`: the cursor is in the line of the open command.
    /// Something that isn't at a prompt, such as an answer or a password, is
    /// part of what the open command does.
    public mutating func pressedReturn(_ line: String, upToCursor: String, anchor: Anchor, same: Bool, seen: (Open) -> Seen) {
        // One that is known says best where a command such as "echo 50%" starts.
        guard let p = (open?.prompt).flatMap({ $0.command(in: line) == nil ? nil : $0 }) ?? ShellPrompt(upToCursor) else { return }
        // Pressed again before the server showed anything.
        if same, let o = open, o.ended == 0, line.hasPrefix(Self.end(o.line)) { open?.line = line; return }
        // Else the screen was cleared, and its line is this one's now.
        if let o = open { Self.add(o, same ? Seen(line: o.line, output: "") : seen(o), to: &memory, runs: false) }
        open = Open(anchor: anchor, line: line, prompt: p)
    }

    /// The shell says that a command ended. Several since one Return, as after
    /// a paste: which one it was isn't known.
    public mutating func ended(_ code: Int?) {
        guard let n = open?.ended else { return }
        open?.ended = n + 1
        open?.code = n == 0 ? code : nil
    }

    /// With the newest command, as it is now. `atPrompt`: the line the cursor
    /// is in, which is a prompt again when it has ended.
    public func now(_ seen: (Open) -> Seen, atPrompt line: String, full: Bool) -> SessionMemory {
        guard let o = open else { return memory }
        var m = memory
        Self.add(o, seen(o), to: &m, runs: full || !(o.prompt.isAlone(line) || o.prompt.command(in: line) != nil))
        return m
    }

    private static func end(_ s: String) -> String { String(s.reversed().drop { $0 == " " }.reversed()) }

    private static func add(_ o: Open, _ s: Seen, to m: inout SessionMemory, runs: Bool) {
        // Cleared away, or something else is there now: what is below isn't its.
        guard let l = s.line, l.hasPrefix(end(o.line)) else { return m.add(o.line, prompt: o.prompt, output: s.line == nil ? s.output : "", lines: s.lines, code: o.code, runs: runs) }
        m.add(l, prompt: o.prompt, output: s.output, lines: s.lines, code: o.code, runs: runs)
    }
}
