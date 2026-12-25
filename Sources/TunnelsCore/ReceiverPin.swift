import Foundation

/// The one identity a connector accepts (Tunnels Connect): the receiver's
/// public key, in a file of its own. The user's known_hosts is neither read
/// nor changed, and a receiver is known by this key, not by its address.
public struct ReceiverPin: Hashable, Sendable {
    /// The name the key is filed under. Never looked up on a network.
    public let alias: String
    public let knownHostsPath: String

    /// Writes the file for `id`. `hostKey` is the receiver's public key as
    /// one line ("ssh-ed25519 AAAA…"). Anything else is an error: a line that
    /// is only half understood must not decide whom to trust.
    public static func write(id: UUID, hostKey: String, in directory: URL = AppPaths.connectDirectory) throws -> ReceiverPin {
        guard isEd25519PublicKey(hostKey) else { throw Problem.badKey }
        let name = id.uuidString.lowercased()
        let pin = ReceiverPin(alias: "tunnels-connect-" + name,
                              knownHostsPath: directory.appendingPathComponent(name + ".known_hosts").path)
        try AppPaths.writePrivate(Data("\(pin.alias) \(hostKey)\n".utf8), to: URL(fileURLWithPath: pin.knownHostsPath))
        return pin
    }

    public enum Problem: Error, Equatable { case badKey }

    /// Exactly one Ed25519 public key: no options, comment or second line.
    public static func isEd25519PublicKey(_ s: String) -> Bool {
        let type = "ssh-ed25519"
        guard s.hasPrefix(type + " ") else { return false }
        let body = String(s.dropFirst(type.count + 1))
        guard let data = Data(base64Encoded: body), data.base64EncodedString() == body else { return false }
        // Each part with its length in front: the type, then 32 bytes.
        return data.count == 51 && data.starts(with: [0, 0, 0, 11] + Array(type.utf8) + [0, 0, 0, 32])
    }

    /// ssh's options. StrictHostKeyChecking=yes is on every connection
    /// already, so without a match in this file there is no connection.
    var options: [String] {
        ["HostKeyAlias=" + alias,
         "UserKnownHostsFile=" + SSHCommandBuilder.quoteOption(knownHostsPath.replacingOccurrences(of: "%", with: "%%")),
         "GlobalKnownHostsFile=/dev/null",
         "UpdateHostKeys=no",
         "HostKeyAlgorithms=ssh-ed25519"]
    }
}
