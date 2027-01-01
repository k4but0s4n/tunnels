import Foundation

/// Which servers may only be reached with post-quantum encryption. Off for
/// all at first: an older server can't do it, and would stop answering.
public struct EncryptionRules: Codable, Equatable, Sendable {
    public var all = false
    /// "host:port", in small letters.
    public var servers: Set<String> = []
    public init(all: Bool = false, servers: Set<String> = []) { (self.all, self.servers) = (all, servers) }

    public static func name(_ host: String, _ port: Int) -> String { "\(host.lowercased()):\(port)" }

    public func requires(host: String, port: Int) -> Bool { all || servers.contains(Self.name(host, port)) }
    /// Also for a server that is reached another way now.
    public func requires(_ t: Tunnel) -> Bool {
        requires(host: t.host, port: t.port) || t.wayOf.map { requires(host: $0.host, port: $0.port) } == true
    }
    public mutating func set(_ on: Bool, host: String, port: Int) {
        if on { servers.insert(Self.name(host, port)) } else { servers.remove(Self.name(host, port)) }
    }

    public static var url: URL { AppPaths.directory.appendingPathComponent("encryption.json") }
    /// No file: nothing is required. One that can't be read: everything is,
    /// because someone asked for it once.
    public static func load(_ url: URL = url) -> EncryptionRules {
        guard FileManager.default.fileExists(atPath: url.path) else { return EncryptionRules() }
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(EncryptionRules.self, from: $0) } ?? EncryptionRules(all: true)
    }
    public func save(_ url: URL = url) throws { try AppPaths.writePrivate(try JSONEncoder().encode(self), to: url) }

    /// The methods of NIST's standard that this computer's ssh has.
    static let here: [String] = methods(Spawn.run(SSHCommandBuilder.systemSSH, ["-Q", "kex"])?.stdout ?? "")
    static func methods(_ out: String) -> [String] {
        let all = out.split(whereSeparator: \.isNewline).map(String.init).filter { KeyExchange($0) == .standard && !$0.contains(",") }
        // The one every new server has comes first.
        return all.filter { $0 == usual } + all.filter { $0 != usual }
    }
    static let usual = "mlkem768x25519-sha256"

    /// This computer's ssh can do it.
    public static var canHere: Bool { !here.isEmpty }
    /// ssh's option. Without a method here, ssh refuses this one and doesn't
    /// connect, which is what was asked for.
    static var option: String { "KexAlgorithms=" + (here.isEmpty ? [usual] : here).joined(separator: ",") }

    /// This computer's ssh has keys with ML-DSA (OpenSSH 10.6 and later).
    public static let hasKeys: Bool = (Spawn.run(SSHCommandBuilder.systemSSH, ["-Q", "key"])?.stdout ?? "").split(whereSeparator: \.isNewline).contains { $0 == "ssh-mldsa44-ed25519" }
}
