import Foundation

/// The commands of a session, by the marks its shell puts in the output, to
/// jump between them and to copy what one of them printed. A server can fake
/// the marks, so they only ever say *where* something is: nothing is run or
/// copied because of one.
public struct CommandLog<Line: Equatable>: Equatable {
    public struct Command: Equatable {
        public let id: Int
        /// The line its prompt is on, however the view names its lines.
        public var prompt: Line
        /// The first line of its output; nil while it is being typed.
        public var output: Line?
        public var startedAt: Date?
        public var endedAt: Date?
        public var code: Int?

        public var seconds: TimeInterval? {
            guard let startedAt, let endedAt else { return nil }
            return max(0, endedAt.timeIntervalSince(startedAt))
        }
        public var failed: Bool { (code ?? 0) != 0 }
    }

    /// Older ones are forgotten.
    public static var limit: Int { 2_000 }

    public private(set) var commands: [Command] = []
    private var next = 0

    public init() {}

    public mutating func take(_ s: SessionSignal, line: Line, at now: Date) {
        switch s {
        case .prompt:
            if var last = commands.last {
                if last.startedAt == nil {
                    // An empty line, or the prompt drawn again.
                    last.prompt = line
                    commands[commands.count - 1] = last
                    return
                }
                if last.endedAt == nil { commands[commands.count - 1].endedAt = now }
            }
            commands.append(Command(id: next, prompt: line))
            next += 1
            if commands.count > Self.limit { commands.removeFirst(commands.count - Self.limit) }
        case .started:
            guard let i = commands.indices.last, commands[i].startedAt == nil else { return }
            commands[i].startedAt = now
            commands[i].output = line
        case .ended(let code):
            guard let i = commands.indices.last, commands[i].startedAt != nil, commands[i].endedAt == nil else { return }
            commands[i].endedAt = now
            commands[i].code = code
        case .attention: return
        }
    }

    /// Drops those whose lines the terminal no longer keeps.
    public mutating func keep(where kept: (Line) -> Bool) { commands.removeAll { !kept($0.prompt) } }

    public mutating func clear() { commands = [] }

    /// Those that ran, the ones to jump between.
    public var ran: [Command] { commands.filter { $0.startedAt != nil } }

    /// The command above (`up`) or below the one with `id`; without one, the
    /// last. Nil past either end.
    public func neighbour(of id: Int?, up: Bool) -> Command? {
        let r = ran
        guard let id, let i = r.firstIndex(where: { $0.id == id }) else { return up ? r.last : nil }
        let j = up ? i - 1 : i + 1
        return r.indices.contains(j) ? r[j] : nil
    }
}

extension ServerSays {
    /// A command's output, or its text, as it goes on the clipboard: without
    /// hidden characters, and without the blank ends of lines.
    public static func copied(_ s: String) -> String {
        var clean = String.UnicodeScalarView()
        for u in s.unicodeScalars where isPlain(u) { clean.append(u) }
        var lines = String(clean).replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { l in String(l.reversed().drop { $0 == " " || $0 == "\t" }.reversed()) }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n")
    }

    /// A command as text to paste: one line, so pasting it never runs it.
    public static func copiedCommand(_ s: String) -> String {
        copied(s).split(separator: "\n").joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}
