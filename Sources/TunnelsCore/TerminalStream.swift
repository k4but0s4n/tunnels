import Foundation

/// What the Linux window reads in a session's output on its way to the
/// terminal: the signals of `SignalScanner`, a request to put something on
/// the clipboard, and the modes that decide how a key is sent. The terminal
/// itself reads every byte too.
public struct TerminalStream: Sendable {
    public enum Event: Equatable, Sendable {
        case signal(SessionSignal)
        /// The prompt ends here, and what is typed begins (OSC 133 B).
        case input
        /// OSC 52, already checked and cleaned by `ServerSays.clipboard`.
        case clipboard(String)
    }

    /// A full-screen program is running.
    public private(set) var alternate = false
    public private(set) var applicationCursor = false
    public private(set) var bracketedPaste = false
    /// Not inside a sequence: something can be put in here without breaking it.
    public var isBetween: Bool { state == .text && left == 0 }

    private enum State: Equatable { case text, escape, control, osc, oscEscape, string, stringEscape }
    private var state = State.text
    private var body: [UInt8] = []
    /// Bytes still to come of a character of several.
    private var left = 0
    private var signals = SignalScanner()

    public init() {}

    /// The events in `bytes`, each with the number of bytes up to its end.
    public mutating func scan(_ bytes: [UInt8]) -> [(end: Int, event: Event)] {
        var out: [(end: Int, event: Event)] = []
        for (i, b) in bytes.enumerated() {
            switch state {
            case .text:
                if b == 0x1B { state = .escape; left = 0 }
                else if b >= 0xC2, b < 0xF5 { left = b >= 0xF0 ? 3 : b >= 0xE0 ? 2 : 1 }
                else if b & 0xC0 == 0x80 { left = max(0, left - 1) }
                else { left = 0 }
            case .escape: start(b)
            case .control:
                if (0x40...0x7E).contains(b) { set(b); state = .text }
                else if b == 0x1B { state = .escape }
                else if b == 0x18 || b == 0x1A { state = .text }
                else if body.count < 64 { body.append(b) }
            case .osc:
                if b == 0x07 { finish(i + 1, &out) }
                else if b == 0x1B { state = .oscEscape }
                else if b == 0x18 || b == 0x1A { state = .text }
                else if body.count <= Self.longest { body.append(b) }
            case .oscEscape: if b == 0x5C { finish(i + 1, &out) } else { start(b) }
            case .string: if b == 0x1B { state = .stringEscape } else if b == 0x18 || b == 0x1A { state = .text }
            case .stringEscape: if b == 0x5C { state = .text } else { start(b) }
            }
        }
        out += signals.scan(bytes).map { ($0.end, .signal($0.signal)) }
        return out.sorted { $0.end < $1.end }
    }

    private static let longest = ServerSays.clipboardLimit * 4 / 3 + 128

    private mutating func start(_ b: UInt8) {
        body.removeAll(keepingCapacity: body.count < 4_096)
        switch b {
        case 0x5B: state = .control
        case 0x5D: state = .osc
        case 0x50, 0x58, 0x5E, 0x5F: state = .string
        case 0x1B: state = .escape
        case 0x63: (alternate, applicationCursor, bracketedPaste, state) = (false, false, false, .text) // RIS
        default: state = .text
        }
    }

    /// CSI ? … h and l, and the soft reset.
    private mutating func set(_ end: UInt8) {
        if end == 0x70, body == [0x21] { applicationCursor = false; bracketedPaste = false; return }
        guard end == 0x68 || end == 0x6C, body.first == 0x3F else { return }
        let on = end == 0x68
        for m in String(decoding: body.dropFirst(), as: UTF8.self).split(separator: ";") {
            switch m {
            case "1": applicationCursor = on
            case "47", "1047", "1049": alternate = on
            case "2004": bracketedPaste = on
            default: break
            }
        }
    }

    private mutating func finish(_ end: Int, _ out: inout [(end: Int, event: Event)]) {
        state = .text
        guard body.count <= Self.longest else { return }
        if body.starts(with: Array("52;".utf8)) {
            if let s = ServerSays.clipboard(body.dropFirst(3)) { out.append((end, .clipboard(s))) }
        } else if body == Array("133;B".utf8) || body.starts(with: Array("133;B;".utf8)) {
            out.append((end, .input))
        }
        body.removeAll(keepingCapacity: false)
    }

    /// Whether the terminal sent `bytes` by itself, to answer the server or
    /// to say where the mouse or the focus is. That is never something typed.
    public static func isReply(_ bytes: [UInt8]) -> Bool {
        guard bytes.count > 1, bytes[0] == 0x1B else { return false }
        switch bytes[1] {
        case 0x50, 0x5D, 0x5F: return bytes.count > 2 // DCS, OSC, APC
        case 0x5B:
            guard bytes.count > 2, let last = bytes.last else { return false }
            if bytes[2] == 0x3C || bytes[2] == 0x4D || bytes[2] == 0x3F || bytes[2] == 0x3E { return true } // the mouse, and private answers
            switch last {
            case 0x49, 0x4F: return bytes.count == 3 // the focus
            case 0x63, 0x6E, 0x74, 0x79: return true // c n t y
            case 0x52: // R: where the cursor is. F3 with a modifier is 1;2 to 1;8.
                let p = String(decoding: bytes[2..<(bytes.count - 1)], as: UTF8.self).split(separator: ";")
                return p.count == 2 && !(p[0] == "1" && (Int(p[1]).map { (2...8).contains($0) } ?? false))
            default: return false
            }
        default: return false
        }
    }
}
