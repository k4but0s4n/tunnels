import Foundation

/// What a press on "Put at the prompt" does. A second press must not type the
/// command behind itself, and nothing that is typed there is ever deleted.
public struct PromptPut: Equatable, Sendable {
    public enum Act: Equatable, Sendable {
        case type
        /// It is there already, or on its way: only the keyboard goes there.
        case there
        /// Something else is typed there.
        case taken
    }

    /// The last command that Tunnels typed in a session, until Return.
    public struct Last: Equatable, Sendable {
        public let command: String
        private let at: Date
        /// Something was typed or pressed since, or it has shown.
        private var settled = false

        public init(_ command: String, at: Date) { (self.command, self.at) = (command, at) }
        public mutating func touched() { settled = true }
        /// A slow server hasn't shown it yet.
        public func isOnItsWay(_ now: Date) -> Bool { !settled && (0..<5).contains(now.timeIntervalSince(at)) }
    }

    public let act: Act
    /// The line without the command, for `CommandWatch`.
    public let before: String

    /// `line`: up to the cursor. `after`: behind it, also in the rows below
    /// when the line took several.
    public init(_ command: String, line: String, after: String, last: Last?, now: Date) {
        if let r = Self.place(of: command, line, after) { (act, before) = (.there, String((line + after)[..<r.lowerBound])); return }
        before = line
        if let last, last.isOnItsWay(now) { act = last.command == command ? .there : .taken; return }
        guard let prompt = ShellPrompt(line) else { act = .type; return }
        // Far to the right is a clock or a branch that the shell shows there.
        if !after.hasPrefix("  "), !after.trimmingCharacters(in: .whitespaces).isEmpty { act = .taken; return }
        guard !prompt.isAlone(line), let typed = prompt.command(in: line) else { act = .type; return }
        act = line.last != " " || last.map { typed.hasSuffix($0.command) } == true ? .taken : .type
    }

    /// The command is what Return would run, on its own or after "sudo ".
    public static func isThere(_ command: String, line: String, after: String) -> Bool { place(of: command, line, after) != nil }

    /// Where it is in the line, with the cursor in it or at its end.
    private static func place(of command: String, _ line: String, _ after: String) -> Range<String.Index>? {
        let whole = line + after, cursor = line.count
        guard !command.isEmpty, let r = whole.range(of: command, options: [.backwards, .literal]) else { return nil }
        let start = whole.distance(from: whole.startIndex, to: r.lowerBound), end = start + command.count
        guard start == 0 || whole[whole.index(before: r.lowerBound)] == " ", start <= cursor else { return nil }
        // Only spaces up to the cursor, and then nothing, or what the shell
        // shows at the right.
        let rest = whole[r.upperBound...]
        guard cursor <= end || rest.prefix(cursor - end).allSatisfy({ $0 == " " }) else { return nil }
        return rest.allSatisfy { $0 == " " } || rest.hasPrefix("  ") ? r : nil
    }
}
