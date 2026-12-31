import Foundation

/// ⌥← and ⌥→ go by words. SwiftTerm sends "arrow with Alt" for them, which only
/// some shells are set up for (Ubuntu's bash is). At a prompt they are sent as
/// Esc b and Esc f instead, as other Mac terminals do: bash, zsh, fish and
/// BusyBox all know those. Some command lines of routers and switches don't:
/// they ignore them, or type the letter. They do know the plain arrow keys, so
/// there Tunnels finds the word itself and sends as many of those.
public struct WordJump: Equatable, Sendable {
    /// The line with its prompt, and how many characters are before the cursor.
    public struct Line: Equatable, Sendable {
        public var text: String
        public var at: Int

        public init(text: String, at: Int) {
            self.text = text
            self.at = at
        }

        func isSame(_ other: Line) -> Bool { at == other.at && Self.trimmed(text) == Self.trimmed(other.text) }
        static func trimmed(_ s: String) -> String { s.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression) }
    }

    public enum Answer: Equatable, Sendable {
        /// It jumped, or something else happened meanwhile.
        case leave
        /// Nothing happened.
        case ignored
        /// It typed the letters, this many.
        case typed(Int)
    }

    /// An arrow with Alt, or Esc b or Esc f: true is back. Nil for any other key.
    public static func isBack(_ keys: some Collection<UInt8>) -> Bool? {
        switch String(decoding: keys, as: UTF8.self) {
        case "\u{1b}[1;3D", "\u{1b}b": true
        case "\u{1b}[1;3C", "\u{1b}f": false
        default: nil
        }
    }

    public static func keys(back: Bool) -> [UInt8] { [0x1b, back ? 0x62 : 0x66] }

    /// How many plain arrows go to the start of the word before the cursor, or
    /// to the end of the one after it, as bash does. 0 when there is none; the
    /// prompt is no word.
    public static func steps(in line: Line, back: Bool) -> Int {
        let c = Array(line.text), at = min(max(0, line.at), c.count)
        func isWord(_ i: Int) -> Bool { c[i].isLetter || c[i].isNumber }
        var i = at
        if back {
            let start = promptEnd(c)
            while i > start, !isWord(i - 1) { i -= 1 }
            guard i > start else { return 0 }
            while i > start, isWord(i - 1) { i -= 1 }
            return at - i
        }
        while i < c.count, !isWord(i) { i += 1 }
        guard i < c.count else { return 0 }
        while i < c.count, isWord(i) { i += 1 }
        return i - at
    }

    /// "Router(config)# ", "root@ap:/tmp# ": up to the first such sign and its space.
    private static func promptEnd(_ c: [Character]) -> Int {
        guard c.count > 1 else { return 0 }
        for i in 0..<c.count - 1 where "#$%>❯".contains(c[i]) && c[i + 1] == " " { return i + 2 }
        return 0
    }

    /// The arrows for several presses in a row, and where the cursor is then.
    public static func arrows(_ presses: [Bool], from line: Line, application: Bool) -> (keys: [UInt8], line: Line) {
        var now = line, keys: [UInt8] = []
        for back in presses {
            let n = steps(in: now, back: back)
            for _ in 0..<n { keys += [0x1b, application ? 0x4f : 0x5b, back ? 0x44 : 0x43] }
            now.at += back ? -n : n
        }
        return (keys, now)
    }

    /// What the server did with the presses.
    public static func answer(_ presses: [Bool], before: Line, after: Line) -> Answer {
        if after.isSame(before) { return .ignored }
        let c = Array(before.text), at = min(before.at, c.count), letters = presses.map { Character($0 ? "b" : "f") }
        let typed = String(c[..<at]) + String(letters) + String(c[at...])
        return after.isSame(Line(text: typed, at: before.at + letters.count)) ? .typed(letters.count) : .leave
    }
}
