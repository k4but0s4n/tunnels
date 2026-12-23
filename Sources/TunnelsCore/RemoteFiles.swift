import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if os(macOS)
import CoreServices
#endif

/// The file browser of a terminal tab (Files mockup): sftp in batch mode
/// over the tab's shared connection, so browsing, uploads and downloads
/// never log in. Each call runs one short sftp.
public struct RemoteFile: Equatable, Sendable {
    public var name: String
    public var isDirectory: Bool
    public var isLink: Bool
    public var size: Int64
    /// As the server wrote it: "Dec 18 10:02" or "Dec 18  2025".
    public var modified: String

    public init(name: String, isDirectory: Bool, isLink: Bool = false, size: Int64, modified: String) {
        self.name = name
        self.isDirectory = isDirectory
        self.isLink = isLink
        self.size = size
        self.modified = modified
    }
}

public struct RemoteFiles: Sendable {
    public let tunnel: Tunnel
    public let controlPath: String
    public let builder: SSHCommandBuilder
    public var sftpPath = "/usr/bin/sftp"

    public init(tunnel: Tunnel, controlPath: String, builder: SSHCommandBuilder = SSHCommandBuilder()) {
        self.tunnel = tunnel
        self.controlPath = controlPath
        self.builder = builder
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case connectionGone
        case failed(String)
        public var description: String {
            switch self {
            case .connectionGone: return "The connection to the server closed. Open the tab again to browse files."
            case .failed(let s): return s
            }
        }
    }

    /// `ls -la` lines from sftp, without "." and "..".
    public static func parseListing(_ text: String) -> [RemoteFile] {
        var out: [RemoteFile] = []
        for raw in text.split(separator: "\n") {
            let line = String(raw)
            guard let first = line.first, "-dlcbps".contains(first), !line.hasPrefix("sftp>") else { continue }
            // perms links owner group size month day time-or-year name…
            let f = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true).map(String.init)
            guard f.count == 9, let size = Int64(f[4]) else { continue }
            var name = f[8]
            let isLink = first == "l"
            if isLink, let arrow = name.range(of: " -> ") { name = String(name[..<arrow.lowerBound]) }
            if let slash = name.lastIndex(of: "/") {
                name = String(name[name.index(after: slash)...])  // sftp may print the full path
            }
            // The server writes this line, so the name is not to be trusted:
            // it becomes a file name on this computer.
            guard isPlainName(name) else { continue }
            out.append(RemoteFile(name: name, isDirectory: first == "d", isLink: isLink, size: size,
                                  modified: "\(f[5]) \(f[6]) \(f[7])"))
        }
        return out.sorted { a, b in
            a.isDirectory != b.isDirectory ? a.isDirectory : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// One file's own name: no folder part, not "." or "..", nothing that
    /// can't be seen.
    public static func isPlainName(_ n: String) -> Bool {
        !n.isEmpty && n != "." && n != ".." && n.utf8.count <= 255 && !n.utf8.contains(UInt8(ascii: "/")) && !SafeText.hasControl(n)
    }

    /// Where a copy of the server's file `name` goes inside `dir`, or nil
    /// when the name would put it anywhere else.
    public static func localCopy(of name: String, in dir: URL) -> URL? {
        guard isPlainName(name) else { return nil }
        let u = dir.appendingPathComponent(name, isDirectory: false)
        guard u.standardizedFileURL.deletingLastPathComponent().path == dir.standardizedFileURL.path else { return nil }
        return u
    }

    /// A path as one sftp argument.
    public static func quote(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    public static func join(_ dir: String, _ name: String) -> String {
        dir.hasSuffix("/") ? dir + name : dir + "/" + name
    }

    public static func parent(_ path: String) -> String {
        guard path != "/", let slash = path.dropLast(path.hasSuffix("/") ? 1 : 0).lastIndex(of: "/") else { return "/" }
        return slash == path.startIndex ? "/" : String(path[..<slash])
    }

    /// Runs sftp commands; the output, or why not.
    public func run(_ commands: [String]) -> Result<String, Failure> {
        guard SupervisorSocket.exists(controlPath) else { return .failure(.connectionGone) }
        // One command per line: a name with a line break in it can't be sent.
        guard !commands.contains(where: { $0.unicodeScalars.contains { $0 == "\n" || $0 == "\r" || $0 == "\0" } }) else {
            return .failure(.failed("That name has a line break in it, so Tunnels can't use it."))
        }
        let batch = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-sftp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: batch) }
        do { try (commands.joined(separator: "\n") + "\n").write(to: batch, atomically: true, encoding: .utf8) }
        catch { return .failure(.failed("\(error)")) }
        guard let r = Spawn.run(sftpPath, builder.sftpArguments(for: tunnel, over: controlPath, batchFile: batch.path)) else {
            return .failure(.failed("Could not start \(sftpPath)."))
        }
        guard r.status == 0 else {
            if !SupervisorSocket.exists(controlPath) { return .failure(.connectionGone) }
            return .failure(.failed("The server refused: \(commands.last ?? ""). Check the name and your permissions there."))
        }
        return .success(r.stdout)
    }

    /// The home folder (where sftp starts).
    public func home() -> Result<String, Failure> {
        run(["pwd"]).map { out in
            out.split(separator: "\n").compactMap { l -> String? in
                guard let r = l.range(of: "Remote working directory: ") else { return nil }
                return String(l[r.upperBound...])
            }.first ?? "/"
        }
    }

    public func list(_ dir: String) -> Result<[RemoteFile], Failure> {
        run(["ls -la " + Self.quote(dir)]).map(Self.parseListing)
    }

    public func upload(_ local: URL, to dir: String) -> Result<Void, Failure> {
        run(["put " + Self.quote(local.path) + " " + Self.quote(Self.join(dir, local.lastPathComponent))]).map { _ in () }
    }

    public func download(_ remote: String, to local: URL) -> Result<Void, Failure> {
        run(["get " + Self.quote(remote) + " " + Self.quote(local.path)]).map { _ in () }
    }

    /// Puts an edited copy back. `expected` is the file as it was when
    /// downloaded: if the server's copy changed since, nothing is written and
    /// `.changedOnServer` says so (the app then asks).
    public func uploadEdited(_ local: URL, to remote: String, expected: RemoteFile?, force: Bool = false) -> Result<Bool, Failure> {
        if !force, let expected {
            switch stat(remote) {
            case .failure(let e): return .failure(e)
            case .success(let now?) where now.size != expected.size || now.modified != expected.modified:
                return .success(false)
            default: break
            }
        }
        return run(["put " + Self.quote(local.path) + " " + Self.quote(remote)]).map { _ in true }
    }

    /// One file's line, or nil when it isn't there.
    public func stat(_ remote: String) -> Result<RemoteFile?, Failure> {
        run(["ls -la " + Self.quote(remote)]).map { out in
            let name = (remote as NSString).lastPathComponent
            return Self.parseListing(out).first { $0.name == name }
        }
    }

    public func makeFolder(_ path: String) -> Result<Void, Failure> {
        run(["mkdir " + Self.quote(path)]).map { _ in () }
    }
}

/// A server's file opened in an editor on this computer.
public enum EditCopy {
    /// Makes a downloaded copy something to read and edit, never to run:
    /// sftp keeps the server's permissions, execute included. False when it
    /// isn't a plain file, or can't be changed.
    public static func makeEditable(_ local: URL) -> Bool {
        var st = stat()
        guard lstat(local.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, chmod(local.path, 0o600) == 0 else { return false }
        #if os(macOS)
        // As a browser marks a download: macOS asks before ever running it.
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "Tunnels",
                                       kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
        var u = local
        try? u.setResourceValues(values)
        #endif
        return true
    }
}

enum SupervisorSocket {
    static func exists(_ path: String) -> Bool { Supervisor.isSocket(path) }
}

extension Wording {
    /// "840 B", "1.2 KB", "48 MB".
    public static func fileSize(_ bytes: Int64) -> String {
        let b = Double(max(0, bytes))
        if b < 1000 { return "\(Int(b)) B" }
        if b < 10_000 { return String(format: "%.1f KB", b / 1000) }
        if b < 1_000_000 { return "\(Int((b / 1000).rounded())) KB" }
        if b < 10_000_000 { return String(format: "%.1f MB", b / 1_000_000) }
        if b < 1_000_000_000 { return "\(Int((b / 1_000_000).rounded())) MB" }
        return String(format: "%.1f GB", b / 1_000_000_000)
    }
}
