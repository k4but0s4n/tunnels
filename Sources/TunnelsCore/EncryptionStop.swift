import Foundation

/// A session that ended before any login, because this computer and the server
/// have no encryption method in common that is allowed.
public enum EncryptionStop: Equatable, Sendable {
    /// The server can't do it.
    case server
    /// This computer's ssh can't do it.
    case here
    /// ssh ended without a word, while post-quantum encryption is required.
    case unsaid

    /// From what ssh printed before a shell was open. `required`: post-quantum
    /// encryption is required for this server. A terminal's ssh is quiet, and
    /// then says nothing at all about this. `checked`: what the last check
    /// under Keys found, if there was one.
    public static func find(lines: [String], required: Bool, checked: KeyExchange? = nil) -> EncryptionStop? {
        if case .noEncryption(let here) = FailureClassifier.classify(lines: lines, authenticated: false, exitCode: 255) { return here ? .here : .server }
        guard required, lines.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
        return checked.map { $0 != .standard } == true ? .server : .unsaid
    }

    public func title(_ name: String) -> String {
        switch self {
        case .server: return "\(name) can\u{2019}t do the encryption you require"
        case .here: return "This computer can\u{2019}t do the encryption you require"
        case .unsaid: return "\(name) didn\u{2019}t connect"
        }
    }

    public func text(required: Bool) -> String {
        switch self {
        case .server where !required: return "The server has no encryption method that is allowed here. Tunnels didn\u{2019}t log in, and nothing was sent."
        case .server: return "You require post-quantum encryption for this server, and it doesn\u{2019}t offer the NIST standard. Tunnels didn\u{2019}t log in, and nothing was sent."
        case .here: return "You require post-quantum encryption for this server, and this computer\u{2019}s ssh is too old for it. Tunnels didn\u{2019}t log in, and nothing was sent."
        case .unsaid: return "ssh ended without giving a reason. You require post-quantum encryption for this server, and it may not be able to do that. A check under Keys shows it."
        }
    }
}
