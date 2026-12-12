import Foundation

/// Where Tunnels keeps its files. macOS: `~/Library/Application Support/Tunnels`.
/// Linux: `$XDG_CONFIG_HOME/tunnels` (usually `~/.config/tunnels`), with the
/// control socket in `$XDG_RUNTIME_DIR`. `$TUNNELS_HOME` overrides both (tests,
/// and running two copies side by side).
public enum AppPaths {
    static var env: [String: String] { ProcessInfo.processInfo.environment }

    public static var directory: URL {
        if let home = env["TUNNELS_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        #if os(Linux)
        let config = env["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? NSHomeDirectory() + "/.config"
        return URL(fileURLWithPath: config, isDirectory: true).appendingPathComponent("tunnels", isDirectory: true)
        #else
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Tunnels", isDirectory: true)
        #endif
    }
    public static var tunnelsFile: URL { directory.appendingPathComponent("tunnels.json") }
    public static var socket: URL {
        #if os(Linux)
        if env["TUNNELS_HOME"] == nil, let run = env["XDG_RUNTIME_DIR"], run.hasPrefix("/") {
            return URL(fileURLWithPath: run).appendingPathComponent("tunnels.sock")
        }
        #endif
        return directory.appendingPathComponent("control.sock")
    }
    public static var pidFile: URL { directory.appendingPathComponent("children.pids") }
}

/// The JSON file. Version 2 is an object `{ "version": 2, "tunnels": [...] }`.
/// Version 1 (the first format) was a bare array with one forward per tunnel,
/// `identityFile` and `enabled`; it is still read and is rewritten as version 2
/// on the next save.
public struct TunnelFile: Codable {
    public static let currentVersion = 2
    public var version: Int
    public var tunnels: [Tunnel]
    public init(tunnels: [Tunnel]) {
        self.version = Self.currentVersion
        self.tunnels = tunnels
    }
}

struct LegacyTunnelV1: Decodable {
    var id: UUID?
    var name: String?
    var host: String
    var port: Int?
    var user: String?
    var identityFile: String?
    var type: String?
    var localPort: Int?
    var remoteHost: String?
    var remotePort: Int?
    var enabled: Bool?

    var migrated: Tunnel {
        var forwards: [Forward] = []
        switch type ?? "local" {
        case "remote":
            forwards = [.remote(remotePort ?? 0, to: remoteHost ?? "localhost", localPort ?? 0)]
        case "dynamic":
            forwards = [.socks(localPort ?? 0)]
        default:
            forwards = [.local(localPort ?? 0, to: remoteHost ?? "localhost", remotePort ?? 0)]
        }
        return Tunnel(id: id ?? UUID(), name: name ?? host, host: host, port: port ?? 22, user: user ?? "",
                      keyPath: identityFile ?? "", forwards: forwards, paused: !(enabled ?? true))
    }
}

public enum StoreError: Error, CustomStringConvertible {
    case unreadable(String)
    public var description: String {
        switch self { case .unreadable(let m): return m }
    }
}

public struct TunnelStore {
    public let url: URL
    public init(url: URL = AppPaths.tunnelsFile) { self.url = url }

    /// Reads tunnels from JSON data in any known version.
    public static func decode(_ data: Data) throws -> [Tunnel] {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let trimmed = data.drop { [0x20, 0x0A, 0x0D, 0x09].contains($0) }
        if trimmed.first == UInt8(ascii: "[") {
            return try dec.decode([LegacyTunnelV1].self, from: data).map(\.migrated)
        }
        let file = try dec.decode(TunnelFile.self, from: data)
        if file.version > TunnelFile.currentVersion {
            // A newer app wrote it. Read what we understand; unknown fields
            // are ignored by the decoders above.
        }
        return file.tunnels
    }

    public static func encode(_ tunnels: [Tunnel]) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return try enc.encode(TunnelFile(tunnels: tunnels))
    }

    /// Loads the list. A missing file is an empty list. A file that cannot be
    /// read is moved aside (never silently overwritten) and reported.
    public func load() -> (tunnels: [Tunnel], warning: String?) {
        guard let data = try? Data(contentsOf: url) else { return ([], nil) }
        do {
            return (try Self.decode(data), nil)
        } catch {
            let aside = url.deletingLastPathComponent()
                .appendingPathComponent("tunnels.unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            return ([], "The tunnel list could not be read, so it was set aside as \(aside.lastPathComponent) and the app started with an empty list.")
        }
    }

    public func save(_ tunnels: [Tunnel]) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Self.encode(tunnels).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Export: the same format; tunnels never contain keys, only key paths.
    public static func export(_ tunnels: [Tunnel], to url: URL) throws {
        var list = tunnels
        for i in list.indices { list[i].paused = false }
        try encode(list).write(to: url, options: .atomic)
    }

    /// Import: tunnels from a file, with fresh ids so they never clash.
    public static func importTunnels(from url: URL) throws -> [Tunnel] {
        let data = try Data(contentsOf: url)
        do {
            return try decode(data).map { t in
                var n = t
                n.id = UUID()
                n.forwards = n.forwards.map { var f = $0; f.id = UUID(); return f }
                return n
            }
        } catch {
            throw StoreError.unreadable("\(url.lastPathComponent) is not a tunnel list exported by Tunnels.")
        }
    }
}
