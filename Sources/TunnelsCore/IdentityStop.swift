import Foundation

/// A session that ssh ended before any login, because this computer doesn't
/// know the server's host key, or knows another one.
public struct IdentityStop: Equatable, Sendable {
    public let changed: Bool
    /// The server to look at. Nil when its key can't be read from here: it is
    /// behind a jump host or a proxy, or it isn't clear which one it was.
    public let server: ServerKey?

    /// From what ssh printed. `lines` must be ssh's own words, so only from a
    /// session that never connected: a server can print anything after that.
    public static func find(lines: [String], server t: Tunnel, saved: SavedHost? = nil,
                            known: (String, Int) -> Bool = { !HostKeys.knownFingerprints(host: $0, port: $1).isEmpty }) -> IdentityStop? {
        let changed: Bool
        switch FailureClassifier.classify(lines: lines, authenticated: false, exitCode: 255) {
        case .hostKeyChanged: changed = true
        case .hostKeyUnknown: changed = false
        default: return nil
        }
        guard saved?.proxy == nil else { return IdentityStop(changed: changed, server: nil) }
        guard let first = t.jumpChain.first else { return IdentityStop(changed: changed, server: ServerKey(host: t.host, port: t.port)) }
        // Only the first jump host answers this computer directly.
        let reachable = !changed && !known(first.host, first.port)
        return IdentityStop(changed: changed, server: reachable ? ServerKey(host: first.host, port: first.port) : nil)
    }
}
