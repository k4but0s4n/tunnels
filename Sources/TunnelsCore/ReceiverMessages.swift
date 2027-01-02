import Foundation

/// How the app talks to the Tunnels Connect receiver (`receiver/`), one JSON
/// object per line in each direction, over pipes that only the two hold.
/// `receiver/protocol.go` is the other half.
public struct ReceiverSettings: Sendable {
    /// A computer the owner approved: our name for it, and its public key.
    public struct Device: Codable, Hashable, Sendable {
        public let id: String
        public let key: String
        /// What the owner approved for it, and the port on 127.0.0.1 here
        /// that leads to each. No port belongs to two computers.
        public let services: [ApprovedService]
        /// It gets in only with post-quantum encryption.
        public let postQuantum: Bool?
        public init(id: String, key: String, services: [ApprovedService] = [], postQuantum: Bool? = nil) {
            self.id = id
            self.key = key
            self.services = services
            self.postQuantum = postQuantum
        }
    }

    /// A service with its port here, as the receiver and the connector
    /// write it.
    public struct ApprovedService: Codable, Hashable, Sendable {
        public let name: String, host: String, port: Int, at: Int
        init(_ s: ConnectFile.ApprovedService) {
            name = s.service.name
            host = s.service.host
            port = s.service.port
            at = s.localPort
        }
        var service: ConnectService { ConnectService(name: name, host: host, port: port) }
        var isValid: Bool { service.isValid && (1024...65535).contains(at) }
    }

    /// The receiver's private identity, a 32-byte Ed25519 seed.
    public var identity: ReceiverIdentity
    /// One exact address and port, such as 127.0.0.1:8443.
    public var listen: String
    /// Set only after the person confirmed listening on every network.
    public var everyNetwork = false
    /// The app can keep the same setup: paired computers are told.
    public var setup = false
    public var devices: [Device]

    public init(identity: ReceiverIdentity, listen: String, devices: [Device]) {
        self.identity = identity
        self.listen = listen
        self.devices = devices
    }

    private struct Start: Encodable {
        let command = "start", version = ReceiverEvent.version
        let identity: String, listen: String, everyNetwork: Bool, devices: [Device]
        let setup: Bool?
    }
    private struct Devices: Encodable {
        let command = "devices"
        let devices: [Device]
    }

    var startLine: Data {
        Self.line(Start(identity: identity.seed.bytes.base64EncodedString(), listen: listen, everyNetwork: everyNetwork, devices: devices, setup: setup ? true : nil))
    }
    var devicesLine: Data { Self.line(Devices(devices: devices)) }
    static let stopLine = Data("{\"command\":\"stop\"}\n".utf8)
    static let uninviteLine = Data("{\"command\":\"uninvite\"}\n".utf8)

    private struct Invite: Encodable {
        let command = "invite"
        let token: String, seconds: Int
    }
    private struct Answer: Encodable {
        let command = "answer"
        let request: UInt64, approve: Bool, name: String, ports: [Int]
    }
    static func inviteLine(_ token: Secret, seconds: Int) -> Data {
        line(Invite(token: token.bytes.base64EncodedString(), seconds: seconds))
    }
    private struct SetupPart: Encodable {
        let command = "setup"
        let session: UInt64, data: String
    }
    static func setupLine(_ part: Data, session: UInt64) -> Data { line(SetupPart(session: session, data: part.base64EncodedString())) }
    static func answerLine(_ request: UInt64, approve: Bool, name: String, ports: [Int]) -> Data {
        line(Answer(request: request, approve: approve, name: name, ports: ports))
    }

    private static func line(_ v: some Encodable) -> Data {
        // Strings, numbers and lists only: encoding them can't fail.
        (try? JSONEncoder().encode(v)).map { $0 + [0x0A] } ?? Data()
    }
}

/// Bytes that must never be shown: however they are printed, they read
/// "hidden". Getting at them takes `bytes`.
public struct Secret: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let bytes: Data
    public init(_ bytes: Data) { self.bytes = bytes }
    /// `count` bytes from the system's random generator.
    public static func random(_ count: Int) -> Secret {
        var g = SystemRandomNumberGenerator()
        return Secret(Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &g) }))
    }
    public var description: String { "hidden" }
    public var debugDescription: String { "hidden" }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

/// The receiver's key pair.
public struct ReceiverIdentity: Equatable, Sendable {
    /// The private half, 32 bytes.
    public let seed: Secret
    /// The public half as one line, when it is known. The receiver must then
    /// report the same one.
    public let publicKey: String?

    public init?(seed: Data, publicKey: String?) {
        guard seed.count == 32 else { return nil }
        self.seed = Secret(seed)
        self.publicKey = publicKey
    }
}

/// A computer that used the invitation and waits for the owner's answer. The
/// name, system and services are its own words.
public struct PairingRequest: Codable, Equatable, Sendable {
    public let id: UInt64
    public let key: String
    public let fingerprint: String
    public let name: String
    public let system: String
    public let services: [ConnectService]
}

/// What the receiver reports. It is the part of Tunnels that strangers can
/// reach, so its words are checked like a server's: a message that is not
/// exactly one of these ends it.
public enum ReceiverEvent: Equatable, Sendable {
    case listening(address: String, hostKey: String)
    case devices
    /// `exchange`: how the keys were agreed on, such as "mlkem768x25519-sha256".
    case connected(device: String, session: UInt64, from: String, exchange: String? = nil)
    case disconnected(device: String, session: UInt64, reason: String)
    /// A login, or something a connected computer (`device`) asked for.
    /// `skipped`: refusals left out since the last one reported.
    case refused(reason: String, from: String, fingerprint: String?, device: String?, port: Int?, skipped: Int)
    /// What a connected computer offers now.
    case offer(device: String, session: UInt64, services: [ConnectService])
    case service(device: String, session: UInt64, port: Int, state: ServiceState)
    /// A part of a connected computer's setup (see SetupParts), not checked.
    case setup(device: String, session: UInt64, part: Data)
    /// It has read the last part it was given: the next one may follow.
    case setupNext
    case failed(reason: String)
    case invited
    case invitationClosed(reason: String)
    case pairing(PairingRequest)
    /// Both sides have it now.
    case paired(request: UInt64)
    case pairingEnded(request: UInt64, reason: String)

    /// A computer's approved port here.
    public enum ServiceState: Codable, Equatable, Sendable {
        /// The port is open. Whether anything answers isn't known yet.
        case open
        /// The other computer reached its service. `ssh`: an SSH server
        /// answered.
        case available(ssh: Bool)
        /// It is connected, but nothing answers there.
        case unreachable
        /// The port could not be opened here, such as port-in-use.
        case refused(reason: String)
        case closed
    }

    static let version = 1

    private struct Raw: Decodable {
        var event: String
        var version: Int?, address: String?, hostKey: String?, device: String?
        var session: UInt64?, from: String?, exchange: String?, fingerprint: String?, reason: String?, skipped: Int?
        var request: UInt64?, key: String?, name: String?, system: String?, services: [ConnectService]?
        var port: Int?, state: String?, speaks: String?, data: String?
    }

    /// Nil when the line is not one of the receiver's messages.
    static func parse(_ line: Data) -> ReceiverEvent? {
        guard line.count <= PipedChild.usualLine, let r = OthersJSON.decode(Raw.self, from: line) else { return nil }
        let reason = r.reason ?? ""
        switch r.event {
        case "listening":
            guard r.version == version, let a = r.address, isPrintable(a), let k = r.hostKey,
                  ReceiverPin.isEd25519PublicKey(k) else { return nil }
            return .listening(address: a, hostKey: k)
        case "devices": return .devices
        case "connected":
            guard let d = r.device, let s = r.session, let f = r.from, isAddress(f) else { return nil }
            if let x = r.exchange, x.utf8.count > 64 || !isPrintable(x) { return nil }
            return .connected(device: d, session: s, from: f, exchange: r.exchange)
        case "disconnected":
            guard let d = r.device, let s = r.session, isWord(reason) else { return nil }
            return .disconnected(device: d, session: s, reason: reason)
        case "refused":
            guard let f = r.from, isAddress(f), isWord(reason), (r.skipped ?? 0) >= 0 else { return nil }
            if let p = r.fingerprint, !isFingerprint(p) { return nil }
            if let p = r.port, !(0...65535).contains(p) { return nil }
            return .refused(reason: reason, from: f, fingerprint: r.fingerprint, device: r.device, port: r.port, skipped: r.skipped ?? 0)
        case "offer":
            let services = r.services ?? []
            guard let d = r.device, let s = r.session, services.count <= ConnectService.most, services.allSatisfy(\.isValid) else { return nil }
            return .offer(device: d, session: s, services: services)
        case "service":
            guard let d = r.device, let s = r.session, let p = r.port, (1024...65535).contains(p) else { return nil }
            let state: ServiceState
            switch r.state {
            case "open": state = .open
            case "available": state = .available(ssh: r.speaks == "ssh")
            case "unreachable": state = .unreachable
            case "closed": state = .closed
            case "refused":
                guard isWord(reason) else { return nil }
                state = .refused(reason: reason)
            default: return nil
            }
            return .service(device: d, session: s, port: p, state: state)
        case "setup":
            guard let d = r.device, let s = r.session, let p = r.data.flatMap({ Data(base64Encoded: $0) }), !p.isEmpty else { return nil }
            return .setup(device: d, session: s, part: p)
        case "setup-next": return .setupNext
        case "failed":
            guard isWord(reason) else { return nil }
            return .failed(reason: reason)
        case "invited": return .invited
        case "invitation-closed":
            guard isWord(reason) else { return nil }
            return .invitationClosed(reason: reason)
        case "pairing":
            guard let id = r.request, let k = r.key, ReceiverPin.isEd25519PublicKey(k), let p = r.fingerprint, isFingerprint(p),
                  let n = r.name, ConnectService.isLabel(n, max: 64), let s = r.system, isWord(s) else { return nil }
            let services = r.services ?? []
            guard services.count <= ConnectService.most, services.allSatisfy(\.isValid) else { return nil }
            return .pairing(PairingRequest(id: id, key: k, fingerprint: p, name: n, system: s, services: services))
        case "paired":
            guard let id = r.request else { return nil }
            return .paired(request: id)
        case "pairing-ended":
            guard let id = r.request, isWord(reason) else { return nil }
            return .pairingEnded(request: id, reason: reason)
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
