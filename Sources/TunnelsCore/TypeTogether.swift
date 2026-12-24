import Foundation

/// Typing in several sessions at once: which sessions of one view get each
/// key, and when it stops. It is never saved, so it is never on again after a
/// restart, and it stops at the first thing that isn't as it was when the
/// person chose the sessions.
public struct TypeTogether: Equatable, Sendable {
    public enum Stop: Equatable, Sendable {
        /// A session was opened, closed or moved.
        case changed
        /// This one's connection ended.
        case dropped(UUID)
        /// A program in this one reads keys in another way than where they
        /// are typed, so the same key would be something else there.
        case keys(UUID)
    }

    /// The view they are in, and its sessions then.
    public let layout: UUID
    public let sessions: [UUID]
    /// All the sessions that were open then.
    public let open: Set<UUID>
    /// The sessions that get what is typed, in the order they are shown.
    public private(set) var receiving: [UUID]
    /// Ticked, and left out since because they ask for a password.
    public private(set) var leftOut: Set<UUID> = []

    /// Nil when fewer than two of `picked` are connected sessions of `view`.
    public init?(view: PaneLayout, picked: Set<UUID>, connected: Set<UUID>, open: Set<UUID>) {
        let all = view.sessions
        let list = view.inReadingOrder.filter { picked.contains($0) && connected.contains($0) }
        guard list.count > 1 else { return nil }
        layout = view.id
        sessions = all
        receiving = list
        self.open = open
    }

    /// The other sessions that get a key typed in `source`. None when that
    /// one isn't among them: then it is typed there only.
    public func others(from source: UUID) -> [UUID] {
        receiving.contains(source) ? receiving.filter { $0 != source } : []
    }

    /// It asks for a password: out, until the person ticks it again.
    public mutating func leaveOut(_ session: UUID) {
        guard receiving.contains(session) else { return }
        receiving.removeAll { $0 == session }
        leftOut.insert(session)
    }

    /// Why it has to stop now, if it does.
    public func stop(view: PaneLayout?, connected: Set<UUID>, open now: Set<UUID>) -> Stop? {
        // Said first: a session that drops is opened again as a new one.
        if let gone = sessions.first(where: { (receiving.contains($0) || leftOut.contains($0)) && !connected.contains($0) }) { return .dropped(gone) }
        guard let view, view.id == layout, view.sessions == sessions, now == open else { return .changed }
        return nil
    }

    /// A key as another session's terminal would send it. The arrows, Home and
    /// End have two forms, and a full-screen program picks one of them. The
    /// backspace key's byte is set for each host.
    public static func key(_ bytes: [UInt8], applicationCursor: Bool, controlH: (here: Bool, there: Bool) = (false, false)) -> [UInt8] {
        if controlH.here != controlH.there, bytes == [controlH.here ? 0x08 : 0x7F] { return [controlH.there ? 0x08 : 0x7F] }
        guard bytes.count == 3, bytes[0] == 0x1B, bytes[1] == 0x5B || bytes[1] == 0x4F, "ABCDHF".utf8.contains(bytes[2]) else { return bytes }
        return [0x1B, applicationCursor ? 0x4F : 0x5B, bytes[2]]
    }
}

/// Says whether a session asks for a password. A server doesn't tell, so this
/// goes by the words on the line with the cursor. When in doubt it says yes:
/// then a session gets less than it could, never a password that isn't its own.
public struct PasswordWatch: Equatable, Sendable {
    /// The question on the line now, up to its colon.
    private var asked: String?
    /// The person ticked the session again at this question.
    private var allowed: String?
    private var lastTyped: UInt8?

    public init() {}

    /// The last byte typed in the session, for `asks`.
    public mutating func typed(_ byte: UInt8?) { lastTyped = byte }

    /// `line`: the text before the cursor, with what it was wrapped from.
    public mutating func asks(_ line: String) -> Bool {
        if let a = allowed {
            if line.hasPrefix(a) { return false }
            allowed = nil
        }
        if let a = asked {
            // Whatever comes after the question is the answer to it, shown
            // as it is, as stars, or not at all.
            if line.hasPrefix(a) { return true }
            asked = nil
        }
        guard Self.isQuestion(line) else { return false }
        // The person wrote "password:" there: its last character is theirs.
        if let t = lastTyped, (0x20..<0x7F).contains(t), line.utf8.last == t { return false }
        asked = Self.stem(line)
        return true
    }

    /// Ticked again: this question doesn't leave the session out any more.
    public mutating func allow(_ line: String) {
        asked = nil
        allowed = Self.isQuestion(line) ? Self.stem(line) : nil
    }

    private static func stem(_ line: String) -> String {
        var s = Substring(line)
        while let c = s.last, c.isWhitespace || "*•·●".contains(c) { s.removeLast() }
        return String(s)
    }

    private static let words = ["password", "passphrase", "passcode", "passwd", "pass phrase", "pin", "otp", "one-time", "token", "secret", "verification code",
                                "authenticator", "2fa", "mfa",
                                "passwort", "kennwort", "mot de passe", "contraseña", "clave", "senha", "wachtwoord", "lösenord", "adgangskode", "passord",
                                "salasana", "hasło", "heslo", "parola", "пароль", "şifre", "密码", "密碼", "口令", "パスワード", "암호", "비밀번호"]

    static func isQuestion(_ line: String) -> Bool {
        let s = stem(String(line.suffix(400))).lowercased()
        guard let end = s.last, ":：?>".contains(end) else { return false }
        return words.contains { w in
            guard let r = s.range(of: w, options: .backwards) else { return false }
            // Short words only on their own: "pin", not "pinned".
            guard w.count <= 5, w.allSatisfy(\.isASCII) else { return true }
            let before = r.lowerBound == s.startIndex ? nil : s[s.index(before: r.lowerBound)]
            let after = s[r.upperBound...].first
            return !(before?.isLetter ?? false) && !(after?.isLetter ?? false)
        }
    }
}

/// Text pasted into several sessions at once.
public enum PasteTogether {
    /// Without control and invisible characters, so that what is asked about
    /// is what is sent, and nothing in it can end the terminal's own paste
    /// brackets.
    public static func clean(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for u in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").unicodeScalars where ServerSays.isPlain(u) {
            out.append(u)
        }
        return String(out)
    }

    /// A line end runs what is before it: then the person is asked first.
    public static func asksFirst(_ clean: String) -> Bool { clean.contains("\n") }

    public static func lines(_ clean: String) -> Int { shown(clean).split(separator: "\n", omittingEmptySubsequences: false).count }

    /// The text as it is shown: the last line's end isn't a line more.
    public static func shown(_ clean: String) -> String { clean.hasSuffix("\n") ? String(clean.dropLast()) : clean }

    /// What one session gets.
    public static func bytes(_ clean: String, bracketed: Bool) -> [UInt8] {
        bracketed ? [UInt8]("\u{1B}[200~\(clean)\u{1B}[201~".utf8) : [UInt8](clean.utf8)
    }
}

extension Wording {
    /// "web-1", "web-1 and web-2", "web-1, web-2 and web-3".
    public static func sessionNames(_ list: [String]) -> String {
        let l = list.map { SafeText.line($0, limit: 40) }
        guard l.count > 1 else { return l.first ?? "" }
        return l.dropLast().joined(separator: ", ") + " and " + l.last!
    }

    /// Above the sessions. `here`: the one with the keyboard; `receiving`:
    /// those that get what is typed in it, itself included.
    public static func typingBanner(here: String, receiving: [String]) -> String {
        receiving.count > 1 ? "What you type goes to \(receiving.count) sessions: \(sessionNames(receiving))" : "What you type goes to \(sessionNames([here])) only"
    }

    public static func typingStopped(_ s: TypeTogether.Stop, name: (UUID) -> String?) -> String {
        switch s {
        case .changed: return "Typing in several sessions stopped: a session was opened, closed or moved"
        case .dropped(let id): return "Typing in several sessions stopped: \(session(id, name)) is not connected any more"
        case .keys(let id): return "Typing in several sessions stopped: a program on \(session(id, name)) reads keys differently"
        }
    }

    private static func session(_ id: UUID, _ name: (UUID) -> String?) -> String { name(id).map { SafeText.line($0, limit: 40) } ?? "a session" }

    public static let typingLeftOut = "Left out: asks for a password"

    public static func pasteAsk(lines: Int, sessions: Int) -> String { "Paste \(lines) line\(lines == 1 ? "" : "s") into \(sessions) sessions?" }
}
