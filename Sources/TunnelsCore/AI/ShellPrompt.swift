import Foundation

/// What a session's prompt looks like, taken from the line the cursor is in.
/// Enough to see which command ran last and that one has ended. A server can
/// print a line that looks the same, so it only decides what is shown and when
/// something that the person allowed goes, never whether.
public struct ShellPrompt: Equatable, Sendable {
    private let whole: String
    /// "ops@metrics-1", also after another folder; "" when it has none.
    private let head: String
    /// What it ends with, such as "$".
    private let end: Character

    private static let ends: Set<Character> = ["$", "#", "%", ">", "❯", "➜", "»", "λ"]

    /// `line`: up to the cursor. What was typed behind the prompt is left out.
    public init?(_ line: String) {
        let c = Array(line)
        let bare = Self.trimmed(line)
        if let last = bare.last, Self.ends.contains(last) { (whole, end) = (bare, last) } else {
            guard let i = c.indices.first(where: { Self.ends.contains(c[$0]) && $0 + 1 < c.count && c[$0 + 1] == " " }) else { return nil }
            (whole, end) = (String(c[...i]), c[i])
        }
        head = String(whole.prefix { $0.isLetter || $0.isNumber || "@._-[(".contains($0) })
    }

    /// Itself, without what was typed.
    var bare: String { whole }

    private static func trimmed(_ s: String) -> String { String(s.reversed().drop { $0 == " " }.reversed()) }

    /// Nothing is typed behind it.
    public func isAlone(_ line: String) -> Bool {
        let l = Self.trimmed(line)
        return l == whole || (!head.isEmpty && l.hasPrefix(head) && l.last == end && !l.dropLast().contains("\(end) "))
    }

    /// The command in a line that starts with this prompt.
    public func command(in line: String) -> String? {
        var rest: Substring?
        if line.hasPrefix(whole + " ") { rest = line.dropFirst(whole.count) } else if !head.isEmpty, line.hasPrefix(head), let r = line.range(of: "\(end) ") { rest = line[r.upperBound...] }
        let c = rest?.trimmingCharacters(in: .whitespaces) ?? ""
        return c.isEmpty ? nil : c
    }

    /// The last command that ran. `session`: its lines, with the one the
    /// cursor is in at the end.
    public func last(in session: String) -> String? {
        for l in session.split(whereSeparator: \.isNewline).dropLast().reversed() { if let c = command(in: String(l)) { return SafeText.line(c, limit: 300) } }
        return nil
    }
}

/// Waits for a command that "Ask" suggested: the person presses Return, and
/// when the prompt is back its output can be read.
public struct CommandWatch: Equatable, Sendable {
    public let command: String
    private let prompt: ShellPrompt
    public private(set) var ran = false
    private var still = 0

    /// `line`: the session's, up to the cursor, before the command is in it.
    public init?(_ command: String, line: String) {
        guard let p = ShellPrompt(line) else { return nil }
        (self.command, prompt) = (command, p)
    }

    /// Return was pressed with this line at the cursor. Only with the command
    /// in it: what the person ran instead is not read.
    public mutating func pressedReturn(_ line: String) {
        guard !ran, line.contains(command) else { return }
        ran = true
    }

    /// Looked at about twice a second. True once, when it has ended: the
    /// prompt has to be there twice, as output can look like one for a moment.
    /// The next command may be typed behind it already.
    /// `full`: a program such as vim fills the window.
    public mutating func ended(_ line: String, full: Bool) -> Bool {
        guard ran, !full, prompt.isAlone(line) || prompt.command(in: line).map({ !$0.contains(command) }) == true else { still = 0; return false }
        still += 1
        return still == 2
    }
}

/// Where the keyboard goes when a session with "Ask" comes back on the screen.
public enum AskKeyboard: Equatable, Sendable {
    /// Return still runs what waits at the prompt.
    case terminal
    case field
    /// No field in it now: Esc closes the panel, and nothing goes to the server.
    case panel

    /// `inTerminal`: it was there when the person left. `focused`: of the
    /// sessions side by side, this one has the keyboard; nil otherwise.
    public static func back(inTerminal: Bool, hasField: Bool, focused: Bool) -> AskKeyboard? {
        guard focused else { return nil }
        return inTerminal ? .terminal : hasField ? .field : .panel
    }
}
