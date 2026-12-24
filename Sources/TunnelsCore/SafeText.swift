import Foundation

/// Text that came from somewhere else (a visitor's request, a project file)
/// made safe to print in a terminal or hand to an AI agent.
public enum SafeText {
    /// `s` on one line: control characters, escape sequences and invisible
    /// direction marks are written out (`\u{1B}`), and anything past `limit`
    /// characters is cut.
    public static func line(_ s: String, limit: Int = .max) -> String {
        var out = ""
        var n = 0
        for u in s.unicodeScalars {
            if n >= limit { return out + "…" }
            n += 1
            if isInvisible(u) {
                out += "\\u{" + String(u.value, radix: 16, uppercase: true) + "}"
            } else {
                out.unicodeScalars.append(u)
            }
        }
        return out
    }

    static func hasInvisible(_ s: String) -> Bool { s.unicodeScalars.contains(where: isInvisible) }

    static func hasControl(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    private static func isInvisible(_ u: Unicode.Scalar) -> Bool {
        switch u.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator: return true
        default: return false
        }
    }
}
