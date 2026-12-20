import Foundation

/// A free public relay for sharing a port when the person has no server of
/// their own. The relay is someone else's ssh server: Tunnels opens one
/// reverse forward to it, and it answers on a public HTTPS address it picks
/// and prints in the ssh session.
///
/// The person chooses to use it, and the app says plainly that the traffic
/// passes through that service. Tunnels runs no relay of its own.
///
/// Rules that stay the same as for any tunnel: one key, no password tries,
/// host keys checked (a relay's key is trusted the same way as a server's),
/// and the login limit per server. The key is a separate one Tunnels makes
/// for relays only (`ShareRelay.keyPath`), so a relay never sees a key that
/// opens the person's own servers.
public struct ShareRelay: Hashable, Sendable, Identifiable {
    /// Stored in `Tunnel.shareRelay`.
    public var id: String
    /// Shown to people.
    public var name: String
    public var host: String
    public var port: Int
    /// The user name to log in as. The relay ignores it, but a fixed one
    /// means this computer's own user name is never sent.
    public var user: String
    /// The port asked for on the relay (`-R 80:…`).
    public var remotePort: Int
    /// The domains the relay gives out. A URL on one of them in the ssh
    /// session is the share's address; any other URL (docs, sign-up pages)
    /// is not.
    public var domains: [String]
    /// One line on what to expect, in plain words.
    public var note: String
    public var website: String

    /// localhost.run: free, no account. With a key, the address stays the
    /// same for a few hours; it changes after that.
    public static let localhostRun = ShareRelay(
        id: "localhost.run", name: "localhost.run", host: "localhost.run", port: 22, user: "tunnels", remotePort: 80,
        domains: ["lhr.life", "lhr.pro"],
        note: "Free, no account. The address changes after a few hours, and each time you share again.",
        website: "https://localhost.run")

    public static let all: [ShareRelay] = [.localhostRun]
    public static let defaultRelay = ShareRelay.localhostRun

    public static func named(_ id: String?) -> ShareRelay? {
        guard let id = id?.lowercased() else { return nil }
        return all.first { $0.id.lowercased() == id }
    }

    /// The share's public address in one line of the relay's output, if the
    /// line has one: the first https URL on one of the relay's domains.
    public func url(in line: String) -> String? {
        var rest = Substring(line)
        while let r = rest.range(of: "https://") {
            let tail = rest[r.lowerBound...]
            let end = tail.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "\"" || $0 == "'" || $0 == "," || $0 == ")" }) ?? tail.endIndex
            var candidate = String(tail[..<end])
            while candidate.hasSuffix(".") || candidate.hasSuffix("/") { candidate.removeLast() }
            if let host = URL(string: candidate)?.host?.lowercased(),
               domains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
                return candidate
            }
            rest = tail[end...]
        }
        return nil
    }

    // MARK: The relay key

    /// The key Tunnels uses for relays only, in its own folder.
    public static var keyPath: String { AppPaths.directory.appendingPathComponent("relay_ed25519").path }

    public enum KeyError: Error, CustomStringConvertible {
        case keygenFailed(String)
        public var description: String {
            switch self {
            case .keygenFailed(let m): return "Couldn't make the relay key: \(m)"
            }
        }
    }

    /// Makes the relay key if it isn't there yet (ed25519, no passphrase: it
    /// opens nothing but the relay) and returns its path.
    @discardableResult
    public static func ensureKey(at path: String = ShareRelay.keyPath, keygen: String = "/usr/bin/ssh-keygen") throws -> String {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) { return path }
        try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: keygen)
        p.arguments = ["-q", "-t", "ed25519", "-N", "", "-C", "tunnels share relay", "-f", path]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        let err = Pipe()
        p.standardError = err
        do { try p.run() } catch { throw KeyError.keygenFailed(String(describing: error)) }
        p.waitUntilExit()
        guard p.terminationStatus == 0, fm.fileExists(atPath: path) else {
            let m = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw KeyError.keygenFailed(m.isEmpty ? "ssh-keygen exited with \(p.terminationStatus)" : m)
        }
        return path
    }
}

extension Share {
    /// A share through a free relay: one reverse forward from the relay's
    /// public side to `localHost:localPort` here, with Tunnels' relay key.
    /// The address is only known once the relay prints it.
    public static func make(relay: ShareRelay, localPort: Int, localHost: String = "localhost",
                            keyPath: String = ShareRelay.keyPath, stopsAt: Date? = nil, name: String? = nil) -> Tunnel {
        let f = Forward.remote(relay.remotePort, to: localHost, localPort)
        var t = Tunnel(name: name ?? "Share :\(localPort)", host: relay.host, port: relay.port, user: relay.user,
                       keyPath: keyPath, forwards: [f], stopsAt: stopsAt)
        t.shareRelay = relay.id
        return t
    }
}
