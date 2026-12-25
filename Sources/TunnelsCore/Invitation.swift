import Foundation

/// What the Mac gives to a computer it wants to pair with: where the receiver
/// is, its whole public key, and a token that works once. Whoever holds it
/// can ask to pair, so it is treated like a password: pasted at a prompt that
/// shows nothing, never an argument, and "hidden" when printed.
public struct Invitation: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// The receiver's address as the other computer sees it.
    public let host: String
    public let port: Int
    /// "ssh-ed25519 AAAA…"
    public let hostKey: String
    let token: Secret

    static let prefix = "tunnels1-"
    static let tokenSize = 16
    /// How long one is good for.
    public static let lasts: TimeInterval = 600

    public enum Problem: Error, Equatable { case notAnInvitation, badAddress }

    init(host: String, port: Int, hostKey: String, token: Secret = .random(tokenSize)) throws {
        guard ConnectService.isHost(host), (1...65535).contains(port) else { throw Problem.badAddress }
        guard ReceiverPin.isEd25519PublicKey(hostKey), token.bytes.count == Self.tokenSize else { throw Problem.notAnInvitation }
        self.host = host
        self.port = port
        self.hostKey = hostKey
        self.token = token
    }

    private struct Wire: Codable { var h: String, p: Int, k: String, t: Data }

    /// The text to copy.
    public var text: String {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        let w = Wire(h: host, p: port, k: String(hostKey.dropFirst("ssh-ed25519 ".count)), t: token.bytes)
        let b = ((try? e.encode(w)) ?? Data()).base64EncodedString()
        return Self.prefix + b.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    /// Reads a pasted invitation. Spaces and line breaks from copying are
    /// left out; anything else that isn't right is an error.
    public init(text: String) throws {
        let t = String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
        guard t.hasPrefix(Self.prefix), t.utf8.count <= 1024 else { throw Problem.notAnInvitation }
        var b = t.dropFirst(Self.prefix.count).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let d = Data(base64Encoded: b), let w = try? JSONDecoder().decode(Wire.self, from: d) else { throw Problem.notAnInvitation }
        try self.init(host: w.h, port: w.p, hostKey: "ssh-ed25519 " + w.k, token: Secret(w.t))
    }

    public var description: String { "hidden" }
    public var debugDescription: String { "hidden" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}
