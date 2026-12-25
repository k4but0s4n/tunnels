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

    /// Makes a folder only this user can open. The app's own folder is also
    /// closed to others when an earlier version left it open.
    public static func makePrivateFolder(_ dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let own = directory.standardizedFileURL.path, path = dir.standardizedFileURL.path
        if path == own || path.hasPrefix(own + "/") { chmod(own, 0o700) }
    }

    /// Writes one of the app's files so only this user can read it. Every
    /// file Tunnels keeps goes through here.
    public static func writePrivate(_ data: Data, to url: URL) throws {
        try makePrivateFolder(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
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
    /// Tunnels Connect's own files.
    public static var connectDirectory: URL { directory.appendingPathComponent("connect", isDirectory: true) }
    /// Tunnels removed in the last 30 days, for Undo and `tunnels restore`.
    public static var removedFile: URL { directory.appendingPathComponent("removed.json") }

    /// Where a running tunnel's ssh keeps its shared-connection socket, so
    /// port lists and checks on that server cost no new login. Private to
    /// this user (0700). Nil when no such folder can be made, or its path is
    /// too long for a socket (about 104 bytes on macOS, with ssh's own
    /// suffix); sharing is then simply off.
    public static var controlDirectory: String? {
        var base: String
        if let home = env["TUNNELS_HOME"], !home.isEmpty {
            base = home + "/cm"
        } else {
            #if os(Linux)
            if let run = env["XDG_RUNTIME_DIR"], run.hasPrefix("/") {
                base = run + "/tunnels-cm"
            } else {
                base = "/tmp/tunnels-cm-\(getuid())"
            }
            #else
            // The per-user temporary folder (/var/folders/…/T/), short
            // enough for a socket, unlike Application Support.
            var tmp = NSTemporaryDirectory()
            if tmp.hasSuffix("/") { tmp.removeLast() }
            base = tmp + "/tunnels-cm"
            #endif
        }
        return privateDirectory(base)
    }

    /// The longest folder path that leaves room for a socket name (13) and
    /// the 17 characters ssh adds while it sets the socket up.
    static let maxControlDirectoryLength = 70

    /// Makes `path` a folder only this user can use, or nil when it is too
    /// long, is a link, or belongs to someone else.
    static func privateDirectory(_ path: String) -> String? {
        guard path.utf8.count <= maxControlDirectoryLength else { return nil }
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            guard (try? fm.createDirectory(atPath: path, withIntermediateDirectories: true,
                                           attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        }
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else { return nil }
        if (st.st_mode & 0o077) != 0 { guard chmod(path, 0o700) == 0 else { return nil } }
        return path
    }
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

    /// The format version of a saved file: 1 for the first format (a bare
    /// array), else its "version" field. Nil when it can't be read.
    public static func formatVersion(of data: Data) -> Int? {
        let trimmed = data.drop { [0x20, 0x0A, 0x0D, 0x09].contains($0) }
        if trimmed.first == UInt8(ascii: "[") { return 1 }
        struct Head: Decodable { var version: Int? }
        return (try? JSONDecoder().decode(Head.self, from: data))?.version
    }

    /// Where the copy of a version-`v` file is kept before it is rewritten
    /// in the current format: `tunnels.v1-backup.json`.
    public func backupURL(forVersion v: Int) -> URL {
        url.deletingLastPathComponent().appendingPathComponent("tunnels.v\(v)-backup.json")
    }

    /// Loads the list. A missing file is an empty list. A file that cannot be
    /// read is moved aside (never silently overwritten) and reported. A file
    /// in another format version (older, or written by a newer Tunnels) is
    /// copied aside once before the next save rewrites it.
    public func load() -> (tunnels: [Tunnel], warning: String?) {
        guard let data = try? Data(contentsOf: url) else { return ([], nil) }
        do {
            let list = try Self.decode(data)
            if let v = Self.formatVersion(of: data), v != TunnelFile.currentVersion {
                let backup = backupURL(forVersion: v)
                if !FileManager.default.fileExists(atPath: backup.path) {
                    try? data.write(to: backup, options: .atomic)
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
                }
            }
            return (list, nil)
        } catch {
            let aside = url.deletingLastPathComponent()
                .appendingPathComponent("tunnels.unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: aside)
            return ([], "The tunnel list could not be read, so it was set aside as \(aside.lastPathComponent) and the app started with an empty list.")
        }
    }

    public func save(_ tunnels: [Tunnel]) throws {
        try AppPaths.writePrivate(try Self.encode(tunnels), to: url)
    }

    /// Export: the same format; tunnels never contain keys, only key paths.
    /// A share's password is left out: it is written as "", and importing
    /// makes a new one, so the share never comes back without a password.
    public static func export(_ tunnels: [Tunnel], to url: URL) throws {
        var list = tunnels
        for i in list.indices {
            list[i].paused = false
            if list[i].sharePassword != nil { list[i].sharePassword = "" }
        }
        try encode(list).write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Import: tunnels from a file, with fresh ids so they never clash.
    public static func importTunnels(from url: URL) throws -> [Tunnel] {
        let data = try Data(contentsOf: url)
        let list: [Tunnel]
        do {
            list = try decode(data).map { t in
                var n = t
                n.id = UUID()
                // Whoever wrote the file doesn't say that it belongs to a
                // project here: those can start by entering a folder.
                n.project = nil
                n.forwards = n.forwards.map { var f = $0; f.id = UUID(); return f }
                if n.sharePassword == "" { n.sharePassword = ShareGate.newPassword() }
                return n
            }
        } catch {
            throw StoreError.unreadable("\(url.lastPathComponent) is not a tunnel list exported by Tunnels.")
        }
        for t in list {
            if let p = TunnelValidator.loginProblem(t) {
                throw StoreError.unreadable("\(SafeText.line(t.name, limit: 80)) in \(url.lastPathComponent) can't be used: \(p)")
            }
        }
        return list
    }
}

/// A tunnel that was removed, kept for 30 days so it can be put back.
public struct RemovedTunnel: Codable, Equatable, Sendable {
    public var tunnel: Tunnel
    public var removedAt: Date
    /// Whether it was paused when removed (the kept copy always is), for Undo.
    public var wasPaused: Bool?
    public init(tunnel: Tunnel, removedAt: Date, wasPaused: Bool? = nil) {
        self.tunnel = tunnel
        self.removedAt = removedAt
        self.wasPaused = wasPaused
    }
}

/// `removed.json`: the tunnels removed in the last 30 days, newest first.
public struct RemovedStore {
    public static let keepFor: TimeInterval = 30 * 24 * 3600
    public static let maxCount = 50
    public let url: URL
    public init(url: URL = AppPaths.removedFile) { self.url = url }

    public func load(now: Date = Date()) -> [RemovedTunnel] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let list = (try? dec.decode([RemovedTunnel].self, from: data)) ?? []
        return Self.trimmed(list, now: now)
    }

    public func save(_ list: [RemovedTunnel]) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(list) else { return }
        try? AppPaths.writePrivate(data, to: url)
    }

    /// Newest first, nothing older than 30 days, at most 50.
    static func trimmed(_ list: [RemovedTunnel], now: Date) -> [RemovedTunnel] {
        Array(list.filter { now.timeIntervalSince($0.removedAt) < keepFor }
            .sorted { $0.removedAt > $1.removedAt }
            .prefix(maxCount))
    }

    /// Keeps `t`, paused, as removed now.
    public func add(_ t: Tunnel, now: Date = Date()) {
        var kept = t
        kept.paused = true
        save(Self.trimmed([RemovedTunnel(tunnel: kept, removedAt: now, wasPaused: t.paused)] + load(now: now).filter { $0.tunnel.id != t.id }, now: now))
    }

    /// Takes a tunnel out of the removed list and returns it.
    public func take(_ id: UUID, now: Date = Date()) -> Tunnel? { takeEntry(id, now: now)?.tunnel }

    /// Like `take`, with when it was removed and whether it was paused.
    public func takeEntry(_ id: UUID, now: Date = Date()) -> RemovedTunnel? {
        var list = load(now: now)
        guard let i = list.firstIndex(where: { $0.tunnel.id == id }) else { return nil }
        let e = list.remove(at: i)
        save(list)
        return e
    }
}
