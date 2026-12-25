import Foundation

/// How the app talks to the Tunnels Connect receiver (`receiver/`), one JSON
/// object per line in each direction, over pipes that only the two hold.
/// `receiver/protocol.go` is the other half.
public struct ReceiverSettings: Sendable {
    /// A computer the owner approved: our name for it, and its public key.
    public struct Device: Codable, Hashable, Sendable {
        public let id: String
        public let key: String
        public init(id: String, key: String) { self.id = id; self.key = key }
    }

    /// The receiver's private identity, a 32-byte Ed25519 seed.
    public var identity: ReceiverIdentity
    /// One exact address and port, such as 127.0.0.1:8443.
    public var listen: String
    /// Set only after the person confirmed listening on every network.
    public var everyNetwork = false
    public var devices: [Device]

    public init(identity: ReceiverIdentity, listen: String, devices: [Device]) {
        self.identity = identity
        self.listen = listen
        self.devices = devices
    }

    private struct Start: Encodable {
        let command = "start", version = ReceiverEvent.version
        let identity: String, listen: String, everyNetwork: Bool, devices: [Device]
    }
    private struct Devices: Encodable {
        let command = "devices"
        let devices: [Device]
    }

    var startLine: Data {
        Self.line(Start(identity: identity.seed.base64EncodedString(), listen: listen, everyNetwork: everyNetwork, devices: devices))
    }
    var devicesLine: Data { Self.line(Devices(devices: devices)) }
    static let stopLine = Data("{\"command\":\"stop\"}\n".utf8)

    private static func line(_ v: some Encodable) -> Data {
        // Strings, numbers and lists only: encoding them can't fail.
        (try? JSONEncoder().encode(v)).map { $0 + [0x0A] } ?? Data()
    }
}

/// The receiver's key pair. However it is printed, the private half reads
/// "hidden".
public struct ReceiverIdentity: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let seed: Data
    /// The public half as one line, when it is known. The receiver must then
    /// report the same one.
    public let publicKey: String?

    public init?(seed: Data, publicKey: String?) {
        guard seed.count == 32 else { return nil }
        self.seed = seed
        self.publicKey = publicKey
    }
    public var description: String { "hidden" }
    public var debugDescription: String { "hidden" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// What the receiver reports. It is the part of Tunnels that strangers can
/// reach, so its words are checked like a server's: a message that is not
/// exactly one of these ends it.
public enum ReceiverEvent: Equatable, Sendable {
    case listening(address: String, hostKey: String)
    case devices
    case connected(device: String, session: UInt64, from: String)
    case disconnected(device: String, session: UInt64, reason: String)
    /// `skipped`: refusals left out since the last one reported.
    case refused(reason: String, from: String, fingerprint: String?, skipped: Int)
    case failed(reason: String)

    static let version = 1
    /// Longer than any line the receiver writes.
    static let maxLine = 4096

    private struct Raw: Decodable {
        var event: String
        var version: Int?, address: String?, hostKey: String?, device: String?
        var session: UInt64?, from: String?, fingerprint: String?, reason: String?, skipped: Int?
    }

    /// Nil when the line is not one of the receiver's messages.
    static func parse(_ line: Data) -> ReceiverEvent? {
        guard line.count <= maxLine, let r = try? JSONDecoder().decode(Raw.self, from: line) else { return nil }
        let reason = r.reason ?? ""
        switch r.event {
        case "listening":
            guard r.version == version, let a = r.address, isPrintable(a), let k = r.hostKey,
                  ReceiverPin.isEd25519PublicKey(k) else { return nil }
            return .listening(address: a, hostKey: k)
        case "devices": return .devices
        case "connected":
            guard let d = r.device, let s = r.session, let f = r.from, isAddress(f) else { return nil }
            return .connected(device: d, session: s, from: f)
        case "disconnected":
            guard let d = r.device, let s = r.session, isWord(reason) else { return nil }
            return .disconnected(device: d, session: s, reason: reason)
        case "refused":
            guard let f = r.from, isAddress(f), isWord(reason), (r.skipped ?? 0) >= 0 else { return nil }
            if let p = r.fingerprint, !isFingerprint(p) { return nil }
            return .refused(reason: reason, from: f, fingerprint: r.fingerprint, skipped: r.skipped ?? 0)
        case "failed":
            guard isWord(reason) else { return nil }
            return .failed(reason: reason)
        default: return nil
        }
    }

    private static func all(_ s: String, max: Int, in allowed: (UInt8) -> Bool) -> Bool {
        !s.isEmpty && s.utf8.count <= max && s.utf8.allSatisfy(allowed)
    }
    private static func isAlnum(_ c: UInt8) -> Bool {
        (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c)
    }
    private static func isPrintable(_ s: String) -> Bool { all(s, max: 80) { (0x21...0x7E).contains($0) } }
    /// One of the receiver's fixed reasons, such as unknown-key.
    private static func isWord(_ s: String) -> Bool { all(s, max: 40) { (0x61...0x7A).contains($0) || $0 == 0x2D } }
    /// An IP address, with the interface's name behind % for a local IPv6 one.
    private static func isAddress(_ s: String) -> Bool { all(s, max: 64) { isAlnum($0) || [0x2E, 0x3A, 0x25].contains($0) } }
    private static func isFingerprint(_ s: String) -> Bool {
        s.hasPrefix("SHA256:") && s.utf8.count == 50 && all(String(s.dropFirst(7)), max: 43) { isAlnum($0) || $0 == 0x2B || $0 == 0x2F }
    }
}
