import Foundation

/// Why the last session to a server didn't get in, in Tunnels' own words. What
/// ssh or the server wrote is only looked at, never shown.
public enum LoginTrouble: Equatable, Sendable {
    case password, key, noAnswer, closed, unknownIdentity, changedIdentity, encryption, other

    /// `lines`: what ssh said before a shell was open. `byPassword`: how the
    /// host logs in.
    public static func of(_ lines: [String], byPassword: Bool) -> LoginTrouble {
        switch FailureClassifier.classify(lines: lines, authenticated: false, exitCode: 255) {
        case .loginRefused: return byPassword ? .password : .key
        case .unreachable: return .noAnswer
        case .closedBeforeLogin: return .closed
        case .hostKeyUnknown: return .unknownIdentity
        case .hostKeyChanged: return .changedIdentity
        case .noEncryption: return .encryption
        default: return .other
        }
    }

    public var title: String {
        switch self {
        case .password: return "The password was refused"
        case .key: return "The key was refused"
        case .noAnswer: return "The server didn\u{2019}t answer"
        case .closed: return "The server closed the connection"
        case .unknownIdentity: return "Its identity isn\u{2019}t known yet"
        case .changedIdentity: return "Its identity has changed"
        case .encryption: return "No encryption method that you allow"
        case .other: return "The login didn\u{2019}t work"
        }
    }

    public var text: String {
        switch self {
        case .password: return "Check the user and the password."
        case .key: return "Check the user and the key, and that the key is on the server."
        case .noAnswer: return "Check the address and the port, and that the server is on."
        case .closed: return "It may be limiting logins for a while."
        case .unknownIdentity: return "Open a session to check it once."
        case .changedIdentity: return "It may be another machine now, or someone is in between. Open a session to compare it."
        case .encryption: return "Keys, Servers shows what it can do, and what helps."
        case .other: return "Open a session to see what it said."
        }
    }

    /// In the table.
    public var short: String {
        switch self {
        case .password: return "Password refused"
        case .key: return "Key refused"
        case .noAnswer: return "No answer"
        case .closed: return "Connection closed"
        case .unknownIdentity: return "Identity not known"
        case .changedIdentity: return "Identity changed"
        case .encryption: return "Encryption not allowed"
        case .other: return "Login failed"
        }
    }
}
