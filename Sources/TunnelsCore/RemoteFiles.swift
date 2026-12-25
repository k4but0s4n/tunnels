import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
#if os(macOS)
import CoreServices
#endif

/// The files of a session: sftp in batch mode over the session's own
/// connection, so browsing, uploads and downloads never log in. Each call
/// runs one sftp.
public struct RemoteFile: Equatable, Sendable {
    public var name: String
    public var isDirectory: Bool
    public var isLink: Bool
    public var size: Int64
    /// As sftp wrote it: "Dec 18 10:02" or "Dec 18 2025".
    public var modified: String
    /// `modified` as a time, to the minute, or to the day when it is old.
    public var date: Date?
    /// "rw-r--r--", and whose it is: what a file put in its place must keep.
    public var mode = ""
    public var owner = ""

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
        /// The server's login may not do that.
        case notAllowed
        /// It isn't there (any more).
        case missing
        /// Something with that name is there already.
        case exists
        /// The person stopped it.
        case stopped
        case failed(String)
        public var description: String {
            switch self {
            case .connectionGone: return Wording.filesConnectionGone
            case .notAllowed: return Wording.filesNotAllowed
            case .missing: return Wording.filesMissing
            case .exists: return Wording.filesExists
            case .stopped: return Wording.filesStopped
            case .failed(let s): return s
            }
        }
    }

    /// `ls -la` lines from sftp, without "." and "..".
    public static func parseListing(_ text: String, now: Date = Date()) -> [RemoteFile] {
        parsePaths(text, now: now).map(\.file).sorted { a, b in
            a.isDirectory != b.isDirectory ? a.isDirectory : a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// The same, each with the folder sftp printed before its name.
    static func parsePaths(_ text: String, now: Date = Date()) -> [(folder: String, file: RemoteFile)] {
        var out: [(String, RemoteFile)] = []
        for raw in text.split(separator: "\n") {
            let line = String(raw)
            guard let first = line.first, "-dlcbps".contains(first), !line.hasPrefix("sftp>") else { continue }
            // perms links owner group size month day time-or-year name…
            let f = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true).map(String.init)
            guard f.count == 9, let size = Int64(f[4]) else { continue }
            var name = f[8], folder = ""
            let isLink = first == "l"
            if isLink, let arrow = name.range(of: " -> ") { name = String(name[..<arrow.lowerBound]) }
            if let slash = name.lastIndex(of: "/") {
                folder = String(name[..<slash])  // sftp prints the full path
                name = String(name[name.index(after: slash)...])
            }
            // The server writes this line, so the name is not to be trusted:
            // it becomes a file name on this computer.
            guard isPlainName(name) else { continue }
            var file = RemoteFile(name: name, isDirectory: first == "d", isLink: isLink, size: size,
                                  modified: "\(f[5]) \(f[6]) \(f[7])")
            file.date = date(month: f[5], day: f[6], f[7], now: now)
            file.mode = String(f[0].dropFirst().prefix(9))
            file.owner = f[2] + " " + f[3]
            out.append((folder, file))
        }
        return out
    }

    /// "Dec 18 10:02" is the last time it was that day; "Dec 18 2025" has no
    /// hour. sftp writes both in this computer's own time.
    static func date(month: String, day: String, _ last: String, now: Date, calendar: Calendar = .current) -> Date? {
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        guard let m = months.firstIndex(of: month), let d = Int(day) else { return nil }
        var c = DateComponents(month: m + 1, day: d)
        let t = last.split(separator: ":").compactMap { Int($0) }
        guard t.count == 2 else {
            c.year = Int(last)
            return c.year == nil ? nil : calendar.date(from: c)
        }
        (c.year, c.hour, c.minute) = (calendar.component(.year, from: now), t[0], t[1])
        // Up to a day ahead: a server's clock can be off.
        guard let this = calendar.date(from: c), this > now.addingTimeInterval(86_400) else { return calendar.date(from: c) }
        c.year! -= 1
        return calendar.date(from: c)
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

    /// Runs sftp commands; the output, or why not. `every` is called about
    /// once a second while they run.
    public func run(_ commands: [String], stop: Stopper? = nil, every: (() -> Void)? = nil) -> Result<String, Failure> {
        guard SupervisorSocket.exists(controlPath) else { return .failure(.connectionGone) }
        // One command per line: a name with a line break in it can't be sent.
        guard !commands.contains(where: { $0.unicodeScalars.contains { $0 == "\n" || $0 == "\r" || $0 == "\0" } }) else {
            return .failure(.failed("That name has a line break in it, so Tunnels can't use it."))
        }
        let batch = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-sftp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: batch) }
        do { try (commands.joined(separator: "\n") + "\n").write(to: batch, atomically: true, encoding: .utf8) }
        catch { return .failure(.failed("\(error)")) }
        // Without a UTF-8 locale, sftp writes "é" as "\303\251".
        #if os(macOS)
        let locale: [String: String?] = ["LC_ALL": nil, "LC_CTYPE": "UTF-8"]
        #else
        let locale: [String: String?] = ["LC_ALL": "C.UTF-8"]
        #endif
        guard let r = Spawn.start(sftpPath, builder.sftpArguments(for: tunnel, over: controlPath, batchFile: batch.path), environment: locale) else {
            return .failure(.failed("Could not start \(sftpPath)."))
        }
        stop?.hold(r)
        while !r.wait(1) { every?() }
        stop?.hold(nil)
        let (status, out, err) = r.result()
        if stop?.isStopped == true { return .failure(.stopped) }
        guard status == 0 else {
            if !SupervisorSocket.exists(controlPath) { return .failure(.connectionGone) }
            return .failure(Self.failure(err))
        }
        return .success(out)
    }

    /// What sftp's own words mean.
    static func failure(_ said: String) -> Failure {
        func has(_ s: String) -> Bool { said.range(of: s, options: .caseInsensitive) != nil }
        if has("subsystem request failed") { return .failed(Wording.filesNoSftp) }
        if has("Permission denied") { return .notAllowed }
        if has("Connection closed") || has("Connection reset") || has("Broken pipe") { return .connectionGone }
        if has("No space left") || has("quota") { return .failed(Wording.filesNoSpace) }
        if has("No such file") || has("not found") { return .missing }
        return .failed(Wording.filesRefused)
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

    /// `-n`: sftp writes the lines itself then, with this computer's time.
    private static func ls(_ path: String) -> String { "ls -lan " + quote(path) }

    public func list(_ dir: String) -> Result<[RemoteFile], Failure> { run([Self.ls(dir)]).map { Self.parseListing($0) } }

    /// One file's line, or nil when it isn't there. For a link, it is the
    /// line of what it points to.
    public func stat(_ remote: String) -> Result<RemoteFile?, Failure> {
        // Listing its folder instead would be slow in a big one. A folder's
        // own line is the "." in it.
        switch run([Self.ls(remote)]) {
        case .failure(.missing): return .success(nil)
        case .failure(let e): return .failure(e)
        case .success(let out):
            let name = (remote as NSString).lastPathComponent
            for l in out.split(separator: "\n") where l.hasPrefix("d") && l.hasSuffix("/.") {
                var f = Self.parsePaths(l.dropLast(1) + name).first?.file
                f?.name = name
                if let f { return .success(f) }
            }
            return .success(Self.parsePaths(out).first { $0.file.name == name }?.file)
        }
    }

    /// Everything in a folder and the folders in it, by its path from there
    /// ("img/logo.svg"). It doesn't follow links.
    public func tree(_ root: String, stop: Stopper? = nil, limit: Int = 20_000) -> Result<[(path: String, file: RemoteFile)], Failure> {
        var found: [(path: String, file: RemoteFile)] = []
        var level = [""]
        while !level.isEmpty {
            var next: [String] = []
            for at in stride(from: 0, to: level.count, by: 100) {
                let some = level[at..<min(at + 100, level.count)]
                let whole = Dictionary(some.map { ($0.isEmpty ? root : Self.join(root, $0), $0) }, uniquingKeysWith: { a, _ in a })
                switch run(whole.keys.sorted().map(Self.ls), stop: stop) {
                case .failure(let e): return .failure(e)
                case .success(let out):
                    for (folder, f) in Self.parsePaths(out) {
                        guard let rel = whole[folder] ?? (root == "/" && folder.isEmpty ? "" : nil) else { continue }
                        let p = rel.isEmpty ? f.name : rel + "/" + f.name
                        found.append((p, f))
                        if f.isDirectory { next.append(p) }
                    }
                }
                if found.count > limit { return .failure(.failed(Wording.filesTooMany(limit))) }
            }
            level = next
        }
        return .success(found)
    }

    public func download(_ remote: String, to local: URL, stop: Stopper? = nil, every: (() -> Void)? = nil) -> Result<Void, Failure> {
        run(["get " + Self.quote(remote) + " " + Self.quote(local.path)], stop: stop, every: every).map { _ in () }
    }

    public func makeFolder(_ path: String) -> Result<Void, Failure> {
        switch run(["mkdir " + Self.quote(path)]) {
        case .success: return .success(())
        case .failure(.failed(let s)):
            // A server says only "Failure" when the name is taken.
            if case .success(.some) = stat(path) { return .failure(.exists) }
            return .failure(.failed(s))
        case .failure(let e): return .failure(e)
        }
    }

    /// A new name, never one that something else has.
    public func rename(_ from: String, to: String) -> Result<Void, Failure> { move(from, to: to) }

    /// Deletes a file, or a folder with everything in it. A link goes, not
    /// what it points to.
    public func delete(_ path: String, isDirectory: Bool) -> Result<Void, Failure> {
        guard isDirectory else { return run(["rm " + Self.quote(path)]).map { _ in () } }
        return tree(path).flatMap { all in
            // sftp's rm takes files only; folders go when they are empty.
            let files = all.filter { !$0.file.isDirectory }.map { "rm " + Self.quote(Self.join(path, $0.path)) }
            let folders = all.filter(\.file.isDirectory).map(\.path).reversed().map { "rmdir " + Self.quote(Self.join(path, $0)) }
            let commands = files + folders + ["rmdir " + Self.quote(path)]
            for at in stride(from: 0, to: commands.count, by: 200) {
                if case .failure(let e) = run(Array(commands[at..<min(at + 200, commands.count)])) { return .failure(e) }
            }
            return .success(())
        }
    }

    // MARK: Uploads

    /// Where a file is while it uploads: next to its place, so that the last
    /// step is only a new name.
    public static let uploading = ".tunnels-upload-"
    static func temporary(in dir: String) -> String { join(dir, uploading + UUID().uuidString.prefix(8).lowercased()) }

    /// `rename -l` never replaces: the server refuses when the name is taken.
    private func move(_ from: String, to: String) -> Result<Void, Failure> {
        switch run(["rename -l " + Self.quote(from) + " " + Self.quote(to)]) {
        case .success: return .success(())
        case .failure(.failed(let s)):
            if case .success(.some) = stat(to) { return .failure(.exists) }
            return .failure(.failed(s))
        case .failure(let e): return .failure(e)
        }
    }

    /// Uploads one file under a temporary name and gives it its own when all
    /// of it is there. Without `replacing`, nothing with that name is ever
    /// touched. With it, the old file stays whole until the new one is.
    /// `at` hears where the bytes go, to follow them, and whether an upload
    /// that stops leaves the old file untouched.
    public func upload(_ local: URL, to remote: String, replacing: Bool, stop: Stopper? = nil,
                       at: (_ path: String, _ safe: Bool) -> Void = { _, _ in }, every: (() -> Void)? = nil) -> Result<Void, Failure> {
        let temp = Self.temporary(in: Self.parent(remote))
        func put(_ to: String) -> Result<Void, Failure> {
            run(["put " + Self.quote(local.path) + " " + Self.quote(to)], stop: stop, every: every).map { _ in () }
        }
        func clean() { _ = run(["rm " + Self.quote(temp)]) }

        var mode: String?
        if replacing {
            // The folder's listing tells a link from the file it points to.
            let name = (remote as NSString).lastPathComponent
            switch list(Self.parent(remote)).map({ $0.first { $0.name == name } }) {
            case .failure(let e): return .failure(e)
            case .success(let old?):
                if old.isDirectory { return .failure(.exists) }
                switch keepable(old, as: temp) {
                case .failure(let e): return .failure(e)
                case .success(let m?): mode = m
                case .success(nil):
                    // Another owner's file, or a link: a new file in its place
                    // would change whose it is. Its contents are written over.
                    clean()
                    at(remote, false)
                    return put(remote)
                }
            case .success(nil): break
            }
        }
        at(temp, true)
        switch put(temp) {
        case .failure(.connectionGone): return .failure(.connectionGone)
        case .failure(let e): clean(); return .failure(e)
        case .success: break
        }
        let last: Result<Void, Failure>
        if let mode {
            last = run(["chmod \(mode) " + Self.quote(temp)]).flatMap { _ in swap(temp, for: remote) }
        } else {
            last = move(temp, to: remote)
        }
        if case .failure(let e) = last, e != .connectionGone { clean() }
        return last
    }

    /// The mode to give a file that takes `old`'s place, or nil when a new
    /// file made here would not belong to the same user and group.
    private func keepable(_ old: RemoteFile, as temp: String) -> Result<String?, Failure> {
        guard !old.isLink, let mode = Self.octal(old.mode) else { return .success(nil) }
        let probe = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-probe-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: probe) }
        guard (try? Data().write(to: probe)) != nil else { return .success(nil) }
        switch run(["put " + Self.quote(probe.path) + " " + Self.quote(temp), Self.ls(temp)]) {
        case .failure(.connectionGone): return .failure(.connectionGone)
        // No new file can be made there, but the old one may be writable.
        case .failure: return .success(nil)
        case .success(let out):
            let mine = Self.parseListing(out).first { $0.name == (temp as NSString).lastPathComponent }
            return .success(mine?.owner == old.owner ? mode : nil)
        }
    }

    /// "644" for "rw-r--r--"; nil for special ones (setuid, sticky).
    static func octal(_ mode: String) -> String? {
        let c = Array(mode)
        guard c.count == 9 else { return nil }
        var out = ""
        for i in stride(from: 0, to: 9, by: 3) {
            var n = 0
            for (j, (letter, value)) in [("r", 4), ("w", 2), ("x", 1)].enumerated() {
                if String(c[i + j]) == letter { n += value } else if c[i + j] != "-" { return nil }
            }
            out += String(n)
        }
        return out
    }

    /// Puts `temp` in the place of `remote`.
    private func swap(_ temp: String, for remote: String) -> Result<Void, Failure> {
        let direct = run(["rename " + Self.quote(temp) + " " + Self.quote(remote)])
        guard case .failure(.failed) = direct else { return direct.map { _ in () } }
        // A server that can't rename over a file: the old one steps aside.
        let aside = Self.temporary(in: Self.parent(remote))
        return move(remote, to: aside).flatMap {
            switch move(temp, to: remote) {
            case .success: _ = run(["rm " + Self.quote(aside)]); return .success(())
            case .failure(let e): _ = move(aside, to: remote); return .failure(e)
            }
        }
    }

    /// Several small new files in one go. It stops at the first that fails.
    func uploadNew(_ files: [(local: URL, remote: String)], stop: Stopper? = nil) -> Result<Void, Failure> {
        var commands: [String] = [], temps: [String] = []
        for f in files {
            let temp = Self.temporary(in: Self.parent(f.remote))
            temps.append(temp)
            commands += ["put " + Self.quote(f.local.path) + " " + Self.quote(temp),
                         "rename -l " + Self.quote(temp) + " " + Self.quote(f.remote)]
        }
        let r = run(commands, stop: stop)
        if case .failure(let e) = r, e != .connectionGone { _ = run(temps.map { "-rm " + Self.quote($0) }) }
        return r.map { _ in () }
    }

    /// Puts an edited copy back. `expected` is the file as it was when
    /// downloaded: if the server's copy changed since, nothing is written and
    /// the answer is false (the app then asks).
    public func uploadEdited(_ local: URL, to remote: String, expected: RemoteFile?, force: Bool = false, stop: Stopper? = nil) -> Result<Bool, Failure> {
        if !force, let expected {
            switch stat(remote) {
            case .failure(let e): return .failure(e)
            case .success(let now?) where now.size != expected.size || now.modified != expected.modified:
                return .success(false)
            default: break
            }
        }
        return upload(local, to: remote, replacing: true, stop: stop).map { true }
    }
}

/// Stops what runs for a transfer.
public final class Stopper: @unchecked Sendable {
    private let lock = NSLock()
    private var running: Spawn.Running?
    private var stopped = false

    public init() {}
    public var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    public func stop() {
        lock.lock()
        stopped = true
        let r = running
        lock.unlock()
        r?.stop()
    }

    func hold(_ r: Spawn.Running?) {
        lock.lock()
        running = r
        let now = stopped
        lock.unlock()
        if now { r?.stop() }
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
        markDownloaded(local)
        return true
    }

    /// As a browser marks a download: macOS asks before ever running it.
    static func markDownloaded(_ local: URL) {
        #if os(macOS)
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "Tunnels",
                                       kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
        var u = local
        try? u.setResourceValues(values)
        #endif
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
