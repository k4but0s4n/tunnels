import Foundation

/// The few requests in a session's output that Tunnels acts on. Everything
/// here is written by the server, so a signal carries no text: at most a
/// number, and the words shown for it are always Tunnels' own.
public enum SessionSignal: Equatable, Sendable {
    /// The shell shows its prompt (OSC 133 A).
    case prompt
    /// A command starts printing (OSC 133 C).
    case started
    /// The command ended, with its exit code when the shell says it (OSC 133 D).
    case ended(Int?)
    /// A program asks for the person: a bell, or OSC 9, 99 or 777.
    case attention
}

/// Finds the signals in a session's output, also when one is cut in two by
/// how the output arrives.
public struct SignalScanner: Sendable {
    private enum State: Equatable { case text, escape, osc, oscEscape, string, stringEscape }
    private var state = State.text
    private var body: [UInt8] = []
    /// Longer ones (a file sent in one, say) are none of ours.
    static let longest = 4_096

    public init() {}

    /// The signals in `bytes`, each with the number of bytes up to and
    /// including its end.
    public mutating func scan(_ bytes: some Collection<UInt8>) -> [(end: Int, signal: SessionSignal)] {
        var out: [(end: Int, signal: SessionSignal)] = []
        var n = 0
        for b in bytes {
            n += 1
            switch state {
            case .text:
                if b == 0x1B { state = .escape } else if b == 0x07 { out.append((n, .attention)) }
            case .escape: start(b)
            case .osc:
                if b == 0x07 { finish(n, &out) }
                else if b == 0x1B { state = .oscEscape }
                else if b == 0x18 || b == 0x1A { state = .text }
                else if body.count <= Self.longest { body.append(b) }
            case .oscEscape:
                // ESC \ ends it. Any other ESC drops it and starts anew.
                if b == 0x5C { finish(n, &out) } else { start(b) }
            case .string:
                if b == 0x1B { state = .stringEscape } else if b == 0x18 || b == 0x1A { state = .text }
            case .stringEscape:
                if b == 0x5C { state = .text } else { start(b) }
            }
        }
        return out
    }

    private mutating func start(_ b: UInt8) {
        switch b {
        case 0x5D: state = .osc; body.removeAll(keepingCapacity: true)
        case 0x50, 0x58, 0x5E, 0x5F: state = .string // DCS, SOS, PM, APC: a bell in one is not a bell
        case 0x1B: state = .escape
        default: state = .text
        }
    }

    private mutating func finish(_ n: Int, _ out: inout [(end: Int, signal: SessionSignal)]) {
        state = .text
        guard body.count <= Self.longest, let s = Self.signal(String(decoding: body, as: UTF8.self)) else { return }
        out.append((n, s))
    }

    static func signal(_ osc: String) -> SessionSignal? {
        let f = osc.split(separator: ";", maxSplits: 3, omittingEmptySubsequences: false)
        switch f[0] {
        case "133":
            guard f.count > 1 else { return nil }
            switch f[1] {
            case "A": return f.dropFirst(2).contains { $0.hasPrefix("k=") && $0 != "k=i" } ? nil : .prompt
            case "C": return .started
            case "D": return .ended(f.count > 2 ? Int(f[2]).flatMap { (0...255).contains($0) ? $0 : nil } : nil)
            default: return nil
            }
        case "9": return f.count > 1 && f[1] != "4" ? .attention : nil // 9;4 is a progress bar
        case "99": return f.count > 2 ? .attention : nil
        case "777": return f.count > 2 && f[1] == "notify" ? .attention : nil
        default: return nil
        }
    }
}

/// When a session tells the person that a command is done, or that a program
/// needs them. The clock is this computer's; the server only says "now".
public struct SessionWatch: Equatable, Sendable {
    /// What the sidebar shows beside the session until it is looked at.
    public enum Mark: String, Equatable, Sendable { case done, needsYou }

    public enum Notice: Equatable, Sendable {
        case done(seconds: TimeInterval, failed: Bool)
        case needsYou
    }

    public struct Settings: Equatable, Sendable {
        public var commands: Bool
        public var longerThan: TimeInterval
        public var attention: Bool
        public static let choices: [TimeInterval] = [10, 30, 60, 300]

        public init(commands: Bool = true, longerThan: TimeInterval = 30, attention: Bool = true) {
            self.commands = commands
            // Never less than the shortest choice, whatever was stored.
            self.longerThan = longerThan.isFinite ? max(longerThan, Self.choices[0]) : 30
            self.attention = attention
        }
    }

    /// At most one notification of each kind per session in this time, so a
    /// server can't flood the person.
    public static let quiet: TimeInterval = 60

    public private(set) var mark: Mark?
    public private(set) var runningSince: Date?
    /// The shell says when a command starts and ends.
    public private(set) var hasMarks = false
    private var lastDone: Date?
    private var lastAttention: Date?

    public init() {}

    /// Takes a signal in. The result is the notification to send, if any.
    /// `watching`: the session is on screen, in the window being used.
    public mutating func take(_ s: SessionSignal, at now: Date, watching: Bool, settings: Settings) -> Notice? {
        if s != .attention { hasMarks = true }
        switch s {
        case .started:
            runningSince = now
            return nil
        case .prompt, .ended:
            guard let start = runningSince else { return nil }
            runningSince = nil
            let took = now.timeIntervalSince(start)
            guard !watching, settings.commands, took >= settings.longerThan else { return nil }
            if mark == nil { mark = .done }
            guard Self.due(lastDone, now) else { return nil }
            lastDone = now
            if case .ended(let code?) = s { return .done(seconds: took, failed: code != 0) }
            return .done(seconds: took, failed: false)
        case .attention:
            guard !watching, settings.attention else { return nil }
            mark = .needsYou
            guard Self.due(lastAttention, now) else { return nil }
            lastAttention = now
            return .needsYou
        }
    }

    /// Something of Tunnels' own beside the session: Ask has an answer, or
    /// waits for the person. Only a mark, no notification.
    public mutating func note(_ m: Mark, watching: Bool) {
        guard !watching, mark != .needsYou else { return }
        mark = m
    }

    /// The person looks at the session.
    public mutating func seen() { mark = nil }

    /// The connection ended: a command that was running has no known end.
    public mutating func ended() { (runningSince, hasMarks) = (nil, false) }

    private static func due(_ last: Date?, _ now: Date) -> Bool {
        guard let last else { return true }
        let d = now.timeIntervalSince(last)
        return d >= quiet || d < 0
    }
}

extension Wording {
    public static let markDone = "Done"
    public static let markNeedsYou = "Needs you"

    /// The notification for a session. `host` is the name in the person's own
    /// list; nothing in it comes from the server.
    public static func session(_ n: SessionWatch.Notice, host: String) -> (title: String, body: String) {
        let name = SafeText.line(host, limit: 60)
        switch n {
        case .done(let s, let failed):
            return ("\(name): command finished", failed ? "It failed after \(took(s))." : "It took \(took(s)).")
        case .needsYou:
            return ("\(name) needs you", "A program there is waiting for an answer.")
        }
    }

    /// "0.8 s", "18 s", "4 min 12 s", "1 h 5 min".
    public static func took(_ t: TimeInterval) -> String {
        guard t.isFinite, t > 0 else { return "0 s" }
        if t < 9.95 { return String(format: "%.1f s", t) }
        let s = Int(min(t, 1e9).rounded())
        if s < 60 { return "\(s) s" }
        if s < 3600 { return s % 60 == 0 ? "\(s / 60) min" : "\(s / 60) min \(s % 60) s" }
        let m = s % 3600 / 60
        return m == 0 ? "\(s / 3600) h" : "\(s / 3600) h \(m) min"
    }
}
