import Foundation

/// A login with a saved password that nobody watches: only for a server that
/// is monitored (see `Monitored`), at a private address, whose identity is
/// known, after the person said yes for that server.
///
/// It says where the password is, never the password. ssh asks Tunnels' own
/// helper for it, once. A tunnel never has one: it isn't saved, and the
/// supervisor refuses it for anything but a monitor.
public struct PasswordLogin: Hashable, Sendable {
    /// Its account in the Keychain (`SavedHost.keychainAccount`).
    public var account: String
    /// ssh's askpass helper: Tunnels itself.
    public var helper: String
    public init(account: String, helper: String) { (self.account, self.helper) = (account, helper) }

    public var environment: [String: String] {
        SSHCommandBuilder.askpassEnvironment(account: account, helper: helper).merging([Self.variable: "1"]) { $1 }
    }
    /// Tells the helper that nobody watches.
    public static let variable = "TUNNELS_ASKPASS_MONITOR"

    /// What ssh's options become: a password, once, and nothing else. Not
    /// keyboard-interactive too, which would be a second try with the same
    /// password on many servers.
    static let options: [String: String] = [
        "BatchMode": "BatchMode=no",
        "PreferredAuthentications": "PreferredAuthentications=password",
        "PasswordAuthentication": "PasswordAuthentication=yes",
    ]
    static let more = ["NumberOfPasswordPrompts=1", "PubkeyAuthentication=no", "IdentityAgent=none", "ForwardAgent=no",
                       "ForwardX11=no", "ClearAllForwardings=yes", "PermitLocalCommand=no", "RequestTTY=no"]

    // MARK: What the helper says, in ssh's own output

    /// Before it asks the Keychain, and before it hands the password over.
    public static let reading = "Tunnels reads the saved password from the Keychain."
    public static let given = "Tunnels gave ssh the saved password."
    /// ssh asked for something that isn't the login's password.
    public static let another = "Tunnels was asked for something else than the password."

    /// ssh's own question for the password of a login, and no other: not for
    /// a new one when it has expired, and not one that a server words.
    public static func isPrompt(_ prompt: String) -> Bool {
        let p = prompt.trimmingCharacters(in: .whitespaces)
        return !p.contains("\n") && !p.contains("(") && p.contains("@") && p.hasSuffix("'s password:")
    }

    /// Why Tunnels doesn't try again until the person says so.
    public enum Stop: String, Codable, Equatable, Sendable {
        case refused
        /// The server wants something else too, or takes no passwords.
        case more
        /// The Keychain didn't give it. Nothing was sent.
        case keychain

        /// Another version's words count as a refusal.
        public init(from decoder: Decoder) throws {
            self = Stop(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .refused
        }

        public var title: String {
            switch self {
            case .refused: return "Its saved password was refused"
            case .more: return "Its password isn\u{2019}t enough"
            case .keychain: return "Its password couldn\u{2019}t be read"
            }
        }
        public var text: String {
            switch self {
            case .refused: return "Tunnels tried it once and doesn\u{2019}t try again until you say so."
            case .more: return "The server asks for more than the password, such as a one-time code, or takes no passwords. Tunnels can\u{2019}t answer that by itself."
            case .keychain: return "Your Keychain didn\u{2019}t give it to Tunnels. Nothing was sent to the server."
            }
        }
    }

    /// How an ssh that ended is to be taken. Nil: it isn't about the
    /// password, so it is tried again after the usual wait. Once the password
    /// was handed over, everything but a login that worked is a refusal.
    static func stop(_ lines: [String], _ reason: ExitReason, authenticated: Bool) -> Stop? {
        func has(_ s: String) -> Bool { lines.contains { $0.contains(s) } }
        switch reason { case .hostKeyChanged, .hostKeyUnknown: return nil; default: break }
        let asked = has(given)
        if has("with partial success") || has(another) { return .more }
        if reason == .loginRefused {
            if asked { return .refused }
            if has(reading) { return .keychain }
            let methods = lines.last { $0.contains("Permission denied (") }?.components(separatedBy: "Permission denied (").last?.prefix { $0 != ")" }.split(separator: ",")
            return methods.map { !$0.contains("password") } == true ? .more : .refused
        }
        if authenticated { return nil }
        return asked ? .refused : has(reading) ? .keychain : nil
    }
}
