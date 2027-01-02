import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A service on the computer that connects: what it calls it, and where it is
/// as seen from there.
public struct ConnectService: Codable, Hashable, Sendable {
    public var name: String
    public var host: String
    public var port: Int

    public init(name: String, host: String, port: Int) {
        self.name = name
        self.host = host
        self.port = port
    }

    /// Services one computer may offer.
    public static let most = 16
    public static let ssh = ConnectService(name: "SSH", host: "127.0.0.1", port: 22)

    public var isValid: Bool { Self.isLabel(name, max: 32) && Self.isHost(host) && (1...65535).contains(port) }
    /// Only this computer itself. Anything else is another machine that the
    /// Mac would reach through this one.
    public var isLocal: Bool {
        let h = host.lowercased(), name = h.hasSuffix(".") ? String(h.dropLast()) : h
        if name == "localhost" || name.hasSuffix(".localhost") { return true }
        // "127.1" and "0x7f.1" are addresses too, and 0.0.0.0 leads here.
        func here(_ a: UInt32) -> Bool { a >> 24 == 127 || a == 0 }
        var a = in_addr(), b = in6_addr()
        if inet_aton(h, &a) != 0 { return here(UInt32(bigEndian: a.s_addr)) }
        guard inet_pton(AF_INET6, h, &b) == 1 else { return false }
        let bytes = withUnsafeBytes(of: &b) { Array($0) }
        if bytes.dropLast().allSatisfy({ $0 == 0 }) { return bytes[15] <= 1 }
        return bytes.prefix(10).allSatisfy { $0 == 0 } && bytes[10] == 255 && bytes[11] == 255
            && here(bytes.suffix(4).reduce(0) { $0 << 8 | UInt32($1) })
    }
    /// Where looking at 127.0.0.1 tells whether the service answers.
    var isAtTheUsualAddress: Bool { ["127.0.0.1", "::1", "localhost"].contains(host.lowercased()) }

    /// A short name of visible characters, with no space at either end.
    public static func isLabel(_ s: String, max: Int) -> Bool {
        !s.isEmpty && s.unicodeScalars.count <= max && !SafeText.hasInvisible(s) && s == s.trimmingCharacters(in: .whitespaces)
    }

    /// An IP address or a host name that ssh can't read as anything else.
    static func isHost(_ s: String) -> Bool {
        if isIP(s) { return true }
        return !s.isEmpty && s.utf8.count <= 253 && !s.hasPrefix("-") && s.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || [0x2D, 0x2E, 0x5F].contains($0)
        }
    }

    static func isIP(_ s: String) -> Bool {
        var a = in_addr(), b = in6_addr()
        return inet_pton(AF_INET, s, &a) == 1 || inet_pton(AF_INET6, s, &b) == 1
    }
}

/// Tunnels Connect's own settings, in `connect.json`. It holds public keys,
/// names, addresses and ports, and no secret: the receiver's identity is in
/// the Keychain, or on Linux in a file of its own, as is a connector's key.
public struct ConnectFile: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public var version = ConnectFile.currentVersion
    public var incoming = Incoming()
    /// The Macs this computer connects to.
    public var macs: [PairedMac] = []

    public init() {}

    /// The receiver on this computer.
    public struct Incoming: Codable, Equatable, Sendable {
        /// Off until the person turns it on.
        public var on = false
        /// One exact IP address.
        public var address = "127.0.0.1"
        public var port = 8443
        /// Set only after the person confirmed listening on every network.
        public var everyNetwork = false
        public var computers: [PairedComputer] = []
        public init() {}

        /// The ports that Connect opens here for paired computers.
        var localPorts: Set<Int> { Set(computers.flatMap { $0.services.map(\.localPort) }) }

        var listen: String { SSHCommandBuilder.bracket(address) + ":\(port)" }
    }

    /// A computer that may connect to this one.
    public struct PairedComputer: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var name: String
        public var key: String
        public var fingerprint: String
        public var system: String
        public var pairedAt: Date
        public var lastSeen: Date?
        public var services: [ApprovedService]
        /// Offered later, and the owner said no. Not asked about again.
        public var refused: [ConnectService]?
        /// It gets in only with post-quantum encryption.
        public var postQuantum: Bool?
    }

    /// What the owner allowed one computer to offer, and on which port here.
    /// Nothing else is opened for it.
    public struct ApprovedService: Codable, Equatable, Sendable {
        public var service: ConnectService
        public var localPort: Int
    }

    /// A Mac this computer connects to.
    public struct PairedMac: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var name: String
        public var host: String
        public var port: Int
        public var hostKey: String
        public var pairedAt: Date
        /// What the Mac may use here. `localPort` is the port on the Mac, 0
        /// for a service its owner left out or hasn't approved yet.
        public var services: [ApprovedService]
        /// The person stopped the connection.
        public var stopped: Bool?
        /// Turned off here. Remembered for the list, and not offered.
        public var off: [ConnectService]?
    }

    /// Paired computers the receiver takes at once.
    public static let mostComputers = 16

    /// Everything is checked, not only what is used next: a file that is
    /// partly wrong is wrong.
    var isValid: Bool {
        guard version == Self.currentVersion, incoming.computers.count <= Self.mostComputers,
              ConnectService.isIP(incoming.address), (1024...65535).contains(incoming.port) else { return false }
        guard incoming.everyNetwork || !Self.isEveryNetwork(incoming.address) else { return false }
        var ids = Set<UUID>(), keys = Set<String>(), ports = Set([incoming.port])
        for c in incoming.computers {
            guard ids.insert(c.id).inserted, ReceiverPin.isEd25519PublicKey(c.key), keys.insert(c.key).inserted,
                  ConnectService.isLabel(c.name, max: 64), c.services.count <= ConnectService.most,
                  (c.refused ?? []).count <= ConnectService.most, (c.refused ?? []).allSatisfy(\.isValid) else { return false }
            for s in c.services {
                guard s.service.isValid, (1024...65535).contains(s.localPort), ports.insert(s.localPort).inserted else { return false }
            }
        }
        for m in macs {
            guard ids.insert(m.id).inserted, ReceiverPin.isEd25519PublicKey(m.hostKey), ConnectService.isHost(m.host),
                  (1...65535).contains(m.port), ConnectService.isLabel(m.name, max: 64), m.services.count <= ConnectService.most,
                  Set(m.services.map(\.service)).count == m.services.count,
                  (m.off ?? []).count <= ConnectService.most, (m.off ?? []).allSatisfy(\.isValid),
                  m.services.allSatisfy({ $0.service.isValid && ($0.localPort == 0 || (1024...65535).contains($0.localPort)) }) else { return false }
        }
        return true
    }

    /// 0.0.0.0 and ::, however they are written.
    static func isEveryNetwork(_ s: String) -> Bool {
        var a = in_addr(), b = in6_addr()
        if inet_pton(AF_INET, s, &a) == 1 { return a.s_addr == 0 }
        guard inet_pton(AF_INET6, s, &b) == 1 else { return false }
        let bytes = withUnsafeBytes(of: &b) { Array($0) }
        let mapped = Array(repeating: UInt8(0), count: 10) + [255, 255]
        return bytes.suffix(4).allSatisfy { $0 == 0 } && (bytes.prefix(12).allSatisfy { $0 == 0 } || Array(bytes.prefix(12)) == mapped)
    }
}

/// Reads and writes `connect.json`.
public struct ConnectStore: Sendable {
    public let url: URL
    public init(url: URL = AppPaths.directory.appendingPathComponent("connect.json")) { self.url = url }

    public enum Problem: Error, Equatable {
        /// A newer Tunnels wrote it. It is left as it is.
        case newer
        /// It can't be read or is wrong, and is set aside under this name.
        case broken(movedTo: String)
        /// Another user could have changed it. It is left as it is.
        case notPrivate
    }

    /// A missing file is a new one, with Connect off. A wrong one is an
    /// error, and Connect stays off: whom to let in is never guessed.
    public func load() throws -> ConnectFile {
        var st = stat()
        guard lstat(url.path, &st) == 0 else {
            if errno == ENOENT { return ConnectFile() }
            throw Problem.notPrivate
        }
        guard (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid(), st.st_mode & 0o022 == 0 else { throw Problem.notPrivate }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        if let data = try? Data(contentsOf: url) {
            struct Head: Decodable { var version: Int }
            if let h = try? d.decode(Head.self, from: data), h.version > ConnectFile.currentVersion { throw Problem.newer }
            if let f = try? d.decode(ConnectFile.self, from: data), f.isValid { return f }
        }
        let aside = url.deletingLastPathComponent().appendingPathComponent("connect.broken-\(UUID().uuidString.prefix(8)).json")
        try FileManager.default.moveItem(at: url, to: aside)
        throw Problem.broken(movedTo: aside.lastPathComponent)
    }

    /// Reads, changes and saves it, one program after the other: `tunnels`
    /// and `tunnelsd` both do.
    @discardableResult
    func change(_ body: (inout ConnectFile) throws -> Void) throws -> ConnectFile {
        try AppPaths.makePrivateFolder(url.deletingLastPathComponent())
        let fd = open(url.path + ".lock", O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer { if fd >= 0 { close(fd) } }
        let before = try load()
        var f = before
        try body(&f)
        if f != before { try save(f) }
        return f
    }

    public func save(_ f: ConnectFile) throws {
        // Never write what could not be read back.
        guard f.isValid else { throw CocoaError(.coderInvalidValue) }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        try AppPaths.writePrivate(try e.encode(f), to: url)
    }
}

/// Where the receiver's identity is kept: the Keychain on the Mac, a file that
/// only its user can read on Linux, memory in tests.
public protocol ReceiverIdentityStore: AnyObject {
    /// Nil when there is none yet. An identity that can't be read right now
    /// is an error: making a new one would lock out every paired computer.
    func load() throws -> ReceiverIdentity?
    /// Makes a new one, and replaces the old one if there is one.
    func create() throws -> ReceiverIdentity
    func remove() throws
}

// A computer can use others and be used itself. Its services must not run on
// into each other: what one computer lets this one use is not this one's to
// pass on, and two that offer each other's port would go in a circle.
extension ConnectFile {
    /// The computer that a port here leads to, when Connect opened it.
    static func leads(_ s: ConnectService, _ computers: [PairedComputer]) -> String? {
        guard s.isLocal else { return nil }
        return computers.first { $0.services.contains { $0.localPort == s.port } }?.name
    }

    /// Ports here that others may use, on or off: Connect opens none of them.
    var offeredPorts: Set<Int> {
        Set(macs.flatMap { $0.services.map(\.service) + ($0.off ?? []) }.filter(\.isLocal).map(\.port))
    }
}
