import Foundation

/// Why an `ssh` process ended, read from its stderr.
public enum ExitReason: Equatable, Sendable {
    /// The server refused the key (or user). Counts toward the 2-failure stop.
    case loginRefused
    /// The server's host key differs from known_hosts. Stops at once.
    case hostKeyChanged
    /// The server is not in known_hosts yet. Stops at once.
    case hostKeyUnknown
    /// A local port (or SOCKS port) is taken by another program.
    case localPortInUse(Int?)
    /// The server could not listen on a reverse-forward port.
    case remotePortBusy(Int?)
    /// ssh never reached the server's login: name not found, timed out,
    /// refused, no route. Not a login attempt as far as the server knows.
    case unreachable(String)
    /// The server closed the connection before login (it may be limiting or
    /// blocking this address).
    case closedBeforeLogin
    /// The connection was up and dropped.
    case dropped
    /// The two have no way to encrypt in common, or none that the person
    /// allows. `here`: this computer's ssh is the one that lacks it.
    case noEncryption(here: Bool)
    /// ssh could not even start (bad option, missing key file).
    case other(String)

    /// False only when the server never saw a login from us.
    public var reachedLogin: Bool {
        if case .unreachable = self { return false }
        return true
    }

    /// For the control socket: which of these it is, without its details.
    public var word: String {
        switch self {
        case .loginRefused: return "refused"
        case .hostKeyChanged: return "changed"
        case .hostKeyUnknown: return "unknown"
        case .localPortInUse, .remotePortBusy, .dropped: return "connected"
        case .unreachable, .closedBeforeLogin, .noEncryption, .other: return "unreachable"
        }
    }

    /// True when retrying cannot help without the person doing something.
    public var isFatal: Bool {
        switch self {
        case .hostKeyChanged, .hostKeyUnknown, .noEncryption: return true
        default: return false
        }
    }
}

public enum FailureClassifier {
    public static func classify(lines: [String], authenticated: Bool, exitCode: Int32) -> ExitReason {
        let text = lines.joined(separator: "\n")
        let lower = text.lowercased()
        func has(_ s: String) -> Bool { lower.contains(s.lowercased()) }

        if has("REMOTE HOST IDENTIFICATION HAS CHANGED") || (has("host key for") && has("has changed")) {
            return .hostKeyChanged
        }
        if has("Host key verification failed") || (has("host key is known for") && has("no ")) {
            return .hostKeyUnknown
        }
        if has("Permission denied (") || has("Too many authentication failures") || has("Authentication failed")
            || has("No more authentication methods") {
            return .loginRefused
        }
        if has("remote port forwarding failed") || has("Warning: remote port forwarding failed") {
            return .remotePortBusy(firstNumber(after: "listen port", in: text))
        }
        if has("Address already in use") || has("cannot listen to port") || has("Could not request local forwarding") {
            return .localPortInUse(firstNumber(after: "listen to port", in: text) ?? firstNumber(after: "]:", in: text))
        }
        if !authenticated {
            if has("no matching key exchange method found") { return .noEncryption(here: false) }
            if has("Bad SSH2 KexAlgorithms") || has("Unsupported KEX algorithm") { return .noEncryption(here: true) }
            if has("Could not resolve hostname") || has("nodename nor servname") || has("Name or service not known") {
                return .unreachable("The server's name could not be found. Check the host name and your network.")
            }
            if has("Connection refused") {
                return .unreachable("The server is not accepting SSH connections on this port. Check the port, or whether the server is up.")
            }
            if has("Operation timed out") || has("Connection timed out") {
                return .unreachable("The server did not answer. It may be down, or the network may be blocking it.")
            }
            if has("Network is unreachable") || has("No route to host") || has("Network is down") {
                return .unreachable("There is no network route to the server right now.")
            }
            if has("kex_exchange_identification") || has("Connection closed by") || has("Connection reset by") {
                return .closedBeforeLogin
            }
        }
        if authenticated { return .dropped }
        if exitCode == 255, let last = lines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("debug") }) {
            return .other(last)
        }
        return authenticated ? .dropped : .other(lines.last ?? "ssh stopped (exit code \(exitCode)).")
    }

    static func firstNumber(after marker: String, in text: String) -> Int? {
        let lower = text.lowercased()
        guard let r = lower.range(of: marker.lowercased()) else {
            return nil
        }
        let tail = lower[r.upperBound...]
        let digits = tail.drop { !$0.isNumber }.prefix { $0.isNumber }
        return Int(digits)
    }

    /// True for the line ssh prints at VERBOSE level once a login worked.
    public static func isAuthenticatedLine(_ line: String) -> Bool {
        line.contains("Authenticated to ")
    }
}
