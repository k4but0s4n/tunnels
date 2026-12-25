import CryptoKit
import Foundation
import Security
import TunnelsCore

/// The receiver's identity in the login Keychain. The item is made without
/// syncing, and only Tunnels may read it without asking the person.
final class KeychainIdentityStore: ReceiverIdentityStore {
    enum Problem: Error, Equatable {
        /// Locked, refused, or anything else that isn't "there is none".
        case keychain(OSStatus)
        case damaged
    }

    private let service: String
    private static let account = "receiver"

    init(service: String = "Tunnels Connect receiver") { self.service = service }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: Self.account,
         kSecAttrSynchronizable as String: false]
    }

    func load() throws -> ReceiverIdentity? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Problem.keychain(status) }
        guard let d = out as? Data, let i = Self.identity(d) else { throw Problem.damaged }
        return i
    }

    func create() throws -> ReceiverIdentity {
        let seed = Curve25519.Signing.PrivateKey().rawRepresentation
        guard let i = Self.identity(seed) else { throw Problem.damaged }
        var status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: seed] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query
            q[kSecValueData as String] = seed
            q[kSecAttrLabel as String] = service
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Problem.keychain(status) }
        // What starts next time has to be what was made now.
        guard try load() == i else { throw Problem.damaged }
        return i
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Problem.keychain(status) }
    }

    /// With its public half, so that a receiver with another key is noticed.
    private static func identity(_ seed: Data) -> ReceiverIdentity? {
        guard let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else { return nil }
        let name = Data("ssh-ed25519".utf8), key = k.publicKey.rawRepresentation
        let wire = Data([0, 0, 0, UInt8(name.count)]) + name + Data([0, 0, 0, UInt8(key.count)]) + key
        return ReceiverIdentity(seed: seed, publicKey: "ssh-ed25519 " + wire.base64EncodedString())
    }
}
