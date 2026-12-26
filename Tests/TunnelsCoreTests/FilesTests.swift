import XCTest
import Foundation
@testable import TunnelsCore
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// What an upload would do, and the words of the questions.
final class FilePlanTests: XCTestCase {
    func testTheSecondName() {
        func second(_ n: String, dir: Bool = false, _ taken: Set<String> = []) -> String {
            TransferPlan.second(n, isDirectory: dir) { taken.contains($0) }
        }
        XCTAssertEqual(second("nginx.conf"), "nginx 2.conf")
        XCTAssertEqual(second("nginx.conf", ["nginx 2.conf", "nginx 3.conf"]), "nginx 4.conf")
        XCTAssertEqual(second("backup.tar.gz"), "backup 2.tar.gz")
        XCTAssertEqual(second(".env"), ".env 2")
        XCTAssertEqual(second(".env.local"), ".env 2.local")
        XCTAssertEqual(second("Makefile"), "Makefile 2")
        XCTAssertEqual(second("photo 2024.jpg"), "photo 2024 2.jpg")
        XCTAssertEqual(second("v1.2", dir: true), "v1.2 2")
    }

    private func file(_ p: String, _ size: Int64 = 10, date: Date? = nil) -> PlannedFile { PlannedFile(id: 0, path: p, from: "/here/" + p, size: size, date: date) }
    private func single(_ n: String) -> PlannedItem { PlannedItem(name: n, isDirectory: false, folders: [], files: [file(n)]) }

    func testWhatIsThereIsNeverReplacedUnlessChosen() {
        var p = TransferPlan(direction: .up, folder: "/app", items: [single("a.txt"), single("new.txt"), single("dir")])
        p.number()
        p.compare { $0.isEmpty ? ["a.txt": FileSide(size: 1, date: nil), "a 2.txt": FileSide(size: 1, date: nil), "dir": FileSide(size: 0, date: nil, isDirectory: true)] : nil }
        let f = p.items.flatMap(\.files)
        XCTAssertEqual(f.map(\.choice), [.keepBoth, .keepBoth, .keepBoth], "never Replace by itself")
        XCTAssertEqual(f.map(\.target), ["a 3.txt", "new.txt", "dir 2"])
        XCTAssertFalse(f[2].canReplace, "a file can't replace a folder")
        var g = f[0]
        g.choice = .replace
        XCTAssertEqual(g.target, "a.txt")
        g.choice = .skip
        XCTAssertNil(g.target)
        g = f[2]
        g.choice = .replace
        XCTAssertNil(g.target)
    }

    /// Two picked files never get the same second name, nor one that is picked.
    func testSecondNamesDontMeet() {
        var p = TransferPlan(direction: .up, folder: "/", items: [single("a.txt"), single("a 2.txt")])
        p.compare { _ in ["a.txt": FileSide(size: 1, date: nil), "a 2.txt": FileSide(size: 1, date: nil)] }
        XCTAssertEqual(p.items.map { $0.files[0].second }, ["a 3.txt", "a 2 2.txt"])
    }

    func testAFolderIntoOneThatIsThere() {
        let there = ["": ["assets": FileSide(size: 0, date: nil, isDirectory: true)],
                     "assets": ["logo.svg": FileSide(size: 5, date: nil), "img": FileSide(size: 0, date: nil, isDirectory: true)],
                     "assets/img": ["x.png": FileSide(size: 5, date: nil)]]
        var p = TransferPlan(direction: .up, folder: "/app", items: [
            PlannedItem(name: "assets", isDirectory: true, folders: ["assets", "assets/img", "assets/css"],
                        files: [file("assets/logo.svg"), file("assets/img/x.png"), file("assets/img/y.png"), file("assets/css/a.css")])])
        p.compare { there[$0] }
        XCTAssertEqual(p.items[0].known, ["assets", "assets/img"], "only what isn't there is made")
        XCTAssertEqual(p.items[0].taken.map(\.target), ["assets/logo 2.svg", "assets/img/x 2.png"])
        XCTAssertEqual(p.items[0].second, "assets 2")
        p.items[0].rename()
        XCTAssertEqual(p.items[0].files.map(\.target), ["assets 2/logo.svg", "assets 2/img/x.png", "assets 2/img/y.png", "assets 2/css/a.css"])
        XCTAssertTrue(p.items[0].taken.isEmpty)
    }

    func testADiskThatIgnoresCase() {
        var p = TransferPlan(direction: .down, folder: "/d", items: [single("README.md")])
        p.compare(anyCase: true) { _ in ["readme.md": FileSide(size: 1, date: nil)] }
        XCTAssertNotNil(p.items[0].files[0].there)
        p = TransferPlan(direction: .down, folder: "/d", items: [single("README.md")])
        p.compare { _ in ["readme.md": FileSide(size: 1, date: nil)] }
        XCTAssertNil(p.items[0].files[0].there)
    }

    func testTheQuestionsWords() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_798_200_000) // 25 Dec 2026, 12:00
        func there(_ n: String, _ a: Double, _ b: Double) -> PlannedFile {
            var f = file(n, 6900, date: now - b)
            (f.there, f.second) = (FileSide(size: 6400, date: now - a), TransferPlan.second(n) { _ in false })
            return f
        }
        var q = TakenQuestion(direction: .up, place: "web-1", folder: "/home/deploy/app", server: "web-1",
                              rows: [there("index.html", 90_000, 1800), there("nginx.conf", 7000, 600_000)], fresh: ["logo.svg"])
        q.rows[0].choice = .replace
        XCTAssertEqual(q.title, "2 of these 3 files are already on web-1")
        XCTAssertEqual(q.intro, "In /home/deploy/app. Nothing has been uploaded yet. Replacing can’t be undone.")
        XCTAssertEqual(q.summary, "logo.svg is new. Your index.html replaces the one there. Your nginx.conf is saved as nginx 2.conf.")
        XCTAssertEqual(q.goTitle, "Upload 3 files")
        XCTAssertFalse(q.rows[0].isOlder)
        XCTAssertTrue(q.rows[1].isOlder)
        q.all(.skip)
        XCTAssertEqual(q.goTitle, "Upload 1 file")
        q.fresh = []
        XCTAssertEqual(q.title, "Both files are already on web-1")
        XCTAssertEqual(q.goTitle, "Skip them all")
        q.rows.removeFirst()
        XCTAssertTrue(q.isOne)
        XCTAssertEqual(q.title, "nginx.conf is already on web-1")
        XCTAssertEqual(q.keepBothLine, "Keep both saves yours as nginx 2.conf.")
        let d = FolderQuestion(direction: .up, place: "web-1", name: "assets", second: "assets 2", fresh: 9, taken: 3, canMerge: true)
        XCTAssertEqual(d.intro, "Your folder’s 12 files go into it. 9 are new and 3 are already there. Files that are only on web-1 stay.")
        XCTAssertEqual(d.next, "Next, you choose what to do with the 3 files.")
        XCTAssertEqual(Wording.fileDate(now - 7200, now: now, calendar: cal), "Today, 10:00")
        XCTAssertEqual(Wording.fileDate(now - 86_400, now: now, calendar: cal), "Yesterday, 12:00")
        XCTAssertEqual(Wording.fileDate(now - 6 * 86_400, now: now, calendar: cal), "19 Dec")
        XCTAssertEqual(Wording.fileDate(now - 400 * 86_400, now: now, calendar: cal), "20 Nov 2025")
        XCTAssertEqual(Wording.fileDate(now - 30, now: now, calendar: cal), "Just now")
    }

    func testListedTimes() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = Date(timeIntervalSince1970: 1_798_200_000)
        func at(_ m: String, _ d: String, _ l: String) -> String { RemoteFiles.date(month: m, day: d, l, now: now, calendar: cal)?.description ?? "nil" }
        XCTAssertEqual(at("Dec", "25", "10:02"), "2026-12-25 10:02:00 +0000")
        XCTAssertEqual(at("Dec", "26", "01:00"), "2026-12-26 01:00:00 +0000", "a clock that is ahead")
        XCTAssertEqual(at("Dec", "30", "10:02"), "2025-12-30 10:02:00 +0000")
        XCTAssertEqual(at("Mar", "3", "2024"), "2024-03-03 00:00:00 +0000")
        XCTAssertEqual(at("Foo", "3", "2024"), "nil")
        XCTAssertEqual(RemoteFiles.octal("rw-r--r--"), "644")
        XCTAssertEqual(RemoteFiles.octal("rwxr-x---"), "750")
        XCTAssertNil(RemoteFiles.octal("rwsr-xr-x"))
    }

    func testTheTerminalsFolder() {
        XCTAssertEqual(RemoteFiles.folder("~/app", home: "/home/deploy"), "/home/deploy/app")
        XCTAssertEqual(RemoteFiles.folder("~", home: "/root"), "/root")
        XCTAssertEqual(RemoteFiles.folder("/srv", home: ""), "/srv")
        XCTAssertNil(RemoteFiles.folder("~/…/src", home: "/home/deploy"))
        XCTAssertNil(RemoteFiles.folder("~bob/x", home: "/home/deploy"))
        XCTAssertNil(RemoteFiles.folder(nil, home: "/home/deploy"))
    }

    func testWhatSftpSays() {
        XCTAssertEqual(RemoteFiles.failure("dest open \"/etc/x\": Permission denied"), .notAllowed)
        XCTAssertEqual(RemoteFiles.failure("Can't ls: \"/nope\" not found"), .missing)
        XCTAssertEqual(RemoteFiles.failure("Connection closed"), .connectionGone)
        XCTAssertEqual(RemoteFiles.failure("subsystem request failed on channel 0\nConnection closed"), .failed(Wording.filesNoSftp))
        XCTAssertEqual(RemoteFiles.failure("remote mkdir \"x\": Failure"), .failed(Wording.filesRefused))
    }
}

/// The Files panel's own logic over the real sftp and sftp-server, without
/// ssh between them.
final class FileSessionTests: XCTestCase {
    private var dir: URL!
    private var remote: URL { dir.appendingPathComponent("server") }
    private var local: URL { dir.appendingPathComponent("here") }
    private var sock: Int32 = -1
    private var session: FileSession!

    override func setUpWithError() throws {
        let server = ["/usr/lib/openssh/sftp-server", "/usr/libexec/sftp-server", "/usr/lib/ssh/sftp-server"].first(where: FileManager.default.isExecutableFile(atPath:))
        guard let server, FileManager.default.isExecutableFile(atPath: "/usr/bin/sftp") else { throw XCTSkip("no sftp-server here") }
        // Short: a socket's path has a limit. Whole: the Mac's /tmp is a link.
        let base = String(cString: realpath("/tmp", nil))
        dir = URL(fileURLWithPath: base + "/tf-\(UUID().uuidString.prefix(6))")
        for d in [remote, local] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let cp = dir.appendingPathComponent("s").path
        sock = socket(AF_UNIX, Self.stream, 0)
        var a = sockaddr_un()
        a.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: cp.utf8) }
        let ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bound(sock, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
        XCTAssertEqual(ok, 0)
        // `slow` in the folder makes it wait after each put; `gone` ends it.
        let fake = dir.appendingPathComponent("sftp")
        try """
        #!/bin/sh
        if [ -e \(dir.path)/gone ]; then echo "Connection closed" >&2; exit 255; fi
        if [ -e \(dir.path)/slow ] && grep -q '^put' "$2"; then sleep 5 & echo $! > \(dir.path)/pid; trap 'kill $!; exit 1' TERM; wait $!; fi
        if [ -e \(dir.path)/die ] && grep -q '^put' "$2"; then echo "Connection closed" >&2; exit 255; fi
        exec /usr/bin/sftp -b "$2" -D \(server)
        """.write(to: fake, atomically: true, encoding: .utf8)
        chmod(fake.path, 0o755)
        var f = RemoteFiles(tunnel: Tunnel(name: "x", host: "h", user: "u", keyPath: "/k", forwards: []), controlPath: cp)
        f.sftpPath = fake.path
        files = f
        session = FileSession(server: "web-1", user: "deploy", computer: "this Mac") { f in DispatchQueue.main.async { f() } }
        let r = remote.path
        session.terminalFolder = { r }
        session.connected(f)
        until("listed") { self.session.path == r && !self.session.isReading }
    }
    private var files: RemoteFiles!

    #if os(Linux)
    private static let stream = Int32(SOCK_STREAM.rawValue)
    #else
    private static let stream = SOCK_STREAM
    #endif

    override func tearDown() {
        session?.close()
        if sock >= 0 { close(sock) }
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    private func until(_ what: String, _ seconds: Double = 15, line: UInt = #line, _ ok: () -> Bool) {
        let end = Date() + seconds
        while !ok() {
            guard Date() < end else {
                return XCTFail("never: \(what). \(session.transfers) \(session.problem ?? "") \(String(describing: session.ask))", line: line)
            }
            RunLoop.main.run(until: Date() + 0.02)
        }
    }
    private func pause(_ seconds: Double) { RunLoop.main.run(until: Date() + seconds) }
    private func still() { until("done") { !self.session.isChecking && self.session.transfers.allSatisfy(\.isOver) } }
    private func write(_ s: String, _ u: URL) throws -> URL {
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try s.write(to: u, atomically: false, encoding: .utf8)
        return u
    }
    private func here(_ n: String, _ s: String) throws -> URL { try write(s, local.appendingPathComponent(n)) }
    private func there(_ n: String, _ s: String) throws { _ = try write(s, remote.appendingPathComponent(n)) }
    private func read(_ n: String) -> String? { try? String(contentsOf: remote.appendingPathComponent(n), encoding: .utf8) }
    private func names(_ u: URL? = nil) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: (u ?? remote).path)) ?? []).sorted() }
    private func item(_ n: String) -> RemoteFile { session.items.first { $0.name == n } ?? { XCTFail("\(n) is not listed: \(session.items.map(\.name))"); return RemoteFile(name: n, isDirectory: false, size: 0, modified: "") }() }

    /// The bug this began with: an upload took the place of a file without a
    /// word.
    func testAnUploadAsksBeforeItReplaces() throws {
        try there("index.html", "old")
        try there("nginx.conf", "old")
        chmod(remote.appendingPathComponent("index.html").path, 0o640)
        session.upload([try here("index.html", "new"), try here("nginx.conf", "new"), try here("logo.svg", "new")])
        until("asked") { self.session.ask != nil }
        guard case .files(var q)? = session.ask else { return XCTFail() }
        XCTAssertEqual(q.title, "2 of these 3 files are already on web-1")
        XCTAssertEqual(names(), ["index.html", "nginx.conf"], "nothing is there before the answer")
        XCTAssertEqual(read("index.html"), "old")
        q.rows[0].choice = .replace
        session.answer(q.rows)
        still()
        XCTAssertEqual(names(), ["index.html", "logo.svg", "nginx 2.conf", "nginx.conf"], "and no temporary file")
        XCTAssertEqual([read("index.html"), read("nginx.conf"), read("nginx 2.conf"), read("logo.svg")], ["new", "old", "new", "new"])
        var st = stat()
        stat(remote.appendingPathComponent("index.html").path, &st)
        XCTAssertEqual(st.st_mode & 0o777, 0o640, "it keeps the old one's permissions")
        XCTAssertEqual(session.transfers.map(\.state).filter { $0 == .done("Replaced") }.count, 1)
        until("listed again") { self.session.items.contains { $0.name == "logo.svg" } }
    }

    func testCancelAndSkipUploadNothing() throws {
        try there("a", "old")
        session.upload([try here("a", "new"), try here("b", "new")])
        until("asked") { self.session.ask != nil }
        session.cancel()
        XCTAssertNil(session.ask)
        XCTAssertTrue(session.transfers.isEmpty)
        session.upload([try here("a", "new")])
        until("asked") { self.session.ask != nil }
        guard case .files(var q)? = session.ask else { return XCTFail() }
        q.all(.skip)
        session.answer(q.rows)
        XCTAssertTrue(session.transfers.isEmpty)
        XCTAssertEqual([names().joined(), read("a")], ["a", "old"])
    }

    /// Odd names, which sftp would take for patterns or two words.
    func testNamesWithSigns() throws {
        let odd = ["a*b.txt", "a[1].txt", "q\"uote.txt", "back\\slash.txt", "é ü.txt", "it's #1", "-x", "axb.txt"]
        session.upload(try odd.map { try here($0, $0) })
        still()
        XCTAssertEqual(names(), odd.sorted())
        for n in odd { XCTAssertEqual(read(n), n) }
        until("listed") { self.session.items.count == odd.count && !self.session.isReading }
        session.delete(item("a*b.txt"))
        session.answerDelete()
        until("deleted") { self.names().count == odd.count - 1 }
        XCTAssertEqual(read("axb.txt"), "axb.txt", "a star deletes only the file called that")
        until("listed") { self.session.items.count == odd.count - 1 && !self.session.isReading }
        session.rename(item("a[1].txt"), to: "axb.txt")
        XCTAssertEqual(session.problem, "axb.txt is already here. Pick another name.")
        session.rename(item("a[1].txt"), to: "b[2].txt")
        until("renamed") { self.read("b[2].txt") == "a[1].txt" }
    }

    func testAFolderGoesIntoOneThatIsThere() throws {
        try there("assets/logo.svg", "old")
        try there("assets/only.txt", "stays")
        _ = try here("assets/logo.svg", "new")
        _ = try here("assets/img/deep/x.png", "x")
        for i in 0..<90 { _ = try here("assets/many/\(i).txt", "\(i)") }
        symlink("logo.svg", local.appendingPathComponent("assets/link").path)
        let folder = local.appendingPathComponent("assets")
        session.upload([folder])
        until("asked") { self.session.ask != nil }
        guard case .folder(let q)? = session.ask else { return XCTFail() }
        XCTAssertEqual([q.fresh, q.taken], [91, 1])
        session.answerFolder(merge: true)
        guard case .files(var f)? = session.ask else { return XCTFail() }
        XCTAssertEqual(f.rows.map(\.path), ["assets/logo.svg"])
        f.all(.replace)
        session.answer(f.rows)
        still()
        XCTAssertEqual([read("assets/logo.svg"), read("assets/only.txt"), read("assets/img/deep/x.png"), read("assets/many/42.txt")], ["new", "stays", "x", "42"])
        XCTAssertEqual(session.transfers[0].state, .done("Uploaded · 92 files, without 1 link"))
        // And beside it.
        session.upload([folder])
        until("asked") { self.session.ask != nil }
        session.answerFolder(merge: false)
        still()
        XCTAssertEqual(names(remote.appendingPathComponent("assets 2")).count, 3)
        XCTAssertNil(session.ask)
        // Deleting says how much it holds.
        until("listed") { self.session.items.contains { $0.name == "assets 2" } }
        session.delete(item("assets 2"))
        until("asked") { self.session.ask != nil }
        guard case .delete(let d)? = session.ask else { return XCTFail() }
        XCTAssertEqual(d.inside, 92)
        session.answerDelete()
        until("gone") { self.names() == ["assets"] }
    }

    func testDownloadsAskToo() throws {
        try there("nginx.conf", "server")
        try there("d/sub/x", "x")
        session.reload()
        until("listed") { self.session.items.count == 2 }
        _ = try here("nginx.conf", "mine")
        session.download(item("nginx.conf"), to: local)
        until("asked") { self.session.ask != nil }
        guard case .files(let q)? = session.ask else { return XCTFail() }
        XCTAssertEqual(q.title, "nginx.conf is already in here")
        session.answer(q.rows)
        session.download(item("d"), to: local)
        until("both") { self.session.transfers.count == 2 && self.session.transfers.allSatisfy(\.isOver) }
        XCTAssertEqual(names(local), ["d", "nginx 2.conf", "nginx.conf"])
        XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("nginx.conf"), encoding: .utf8), "mine")
        XCTAssertEqual(try String(contentsOf: local.appendingPathComponent("d/sub/x"), encoding: .utf8), "x")
        XCTAssertEqual(session.transfers[0].local?.lastPathComponent, "d")
    }

    /// A link stays a link, and what it points to gets the new contents.
    func testALinkIsNotReplacedByAFile() throws {
        try there("real", "old")
        symlink("real", remote.appendingPathComponent("link").path)
        session.upload([try here("link", "new")])
        until("asked") { self.session.ask != nil }
        guard case .files(var q)? = session.ask else { return XCTFail() }
        q.all(.replace)
        session.answer(q.rows)
        still()
        XCTAssertEqual(read("real"), "new")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: remote.appendingPathComponent("link").path), "real")
        XCTAssertEqual(names(), ["link", "real"])
    }

    /// The connection ends during an upload: the old file is whole, the list
    /// says so, and Try again finishes it without asking again.
    func testAnUploadThatStopsLeavesTheOldFile() throws {
        try there("backup.tar.gz", "old")
        session.reload()
        until("listed") { self.session.items.count == 1 }
        _ = try write("", dir.appendingPathComponent("die"))
        session.upload([try here("backup.tar.gz", "new")])
        until("asked") { self.session.ask != nil }
        guard case .files(var q)? = session.ask else { return XCTFail() }
        q.all(.replace)
        session.answer(q.rows)
        still()
        XCTAssertEqual(session.transfers[0].state, .failed("Stopped at 0%", "The backup.tar.gz that was on web-1 is untouched."))
        XCTAssertEqual(session.transfersTitle, "1 upload didn’t finish")
        XCTAssertEqual(read("backup.tar.gz"), "old")
        session.ended()
        XCTAssertFalse(session.isConnected)
        XCTAssertEqual(session.items.map(\.name), ["backup.tar.gz"], "what was read stays")
        try FileManager.default.removeItem(at: dir.appendingPathComponent("die"))
        session.connected(files)
        session.retry(session.transfers[0].id)
        still()
        XCTAssertEqual(session.transfers[0].state, .done("Replaced"))
        XCTAssertEqual([names().joined(), read("backup.tar.gz")], ["backup.tar.gz", "new"])
    }

    func testStop() throws {
        _ = try write("", dir.appendingPathComponent("slow"))
        session.upload([try here("a", "1"), try here("b", "2")])
        until("running") { self.names(self.dir).contains("pid") && self.session.transfers.count == 2 }
        // Uploads run in the order they were picked; the list has the last on top.
        let (b, a) = (session.transfers[0], session.transfers[1])
        session.stop(b.id)
        XCTAssertEqual(session.transfers[0].state, .stopped)
        session.stop(a.id)
        until("stopped", 4) { self.session.transfers[1].state == .stopped }
        XCTAssertEqual(names(), [])
        XCTAssertEqual(session.transfersTitle, "Transfers", "stopped by hand is no failure")
        session.clearFinished()
        XCTAssertTrue(session.transfers.isEmpty)
    }

    func testFinishedTransfersLeaveByThemselves() throws {
        session.tidyAfter = 0.3
        var at = true
        session.isAtTransfers = { at }
        session.upload([try here("a", "1")])
        until("done") { self.session.transfers.first?.isOver == true }
        XCTAssertFalse(session.transfers[0].hasFailed)
        pause(0.8)
        XCTAssertEqual(session.transfers.count, 1, "not from under the pointer")
        at = false
        until("gone") { self.session.transfers.isEmpty }

        // One that is still going keeps the others, and one that failed stays.
        _ = try write("", dir.appendingPathComponent("slow"))
        session.upload([try here("b", "1"), try here("c", "2")])
        until("running") { self.names(self.dir).contains("pid") && self.session.transfers.count == 2 }
        session.stop(session.transfers[0].id)
        pause(0.8)
        XCTAssertEqual(session.transfers.count, 2)
        session.stop(session.transfers[1].id)
        until("gone too") { self.session.transfers.isEmpty }

        try FileManager.default.removeItem(at: dir.appendingPathComponent("slow"))
        _ = try write("", dir.appendingPathComponent("die"))
        session.upload([try here("d", "4")])
        until("failed") { self.session.transfers.first?.hasFailed == true }
        pause(0.8)
        XCTAssertEqual(session.transfers.count, 1)
    }

    /// Started from a thread with its signals blocked, as a Mac's dispatch
    /// queues have them.
    func testStopWithSignalsBlocked() {
        let ended = expectation(description: "ended")
        Thread.detachNewThread {
            var all = sigset_t()
            sigfillset(&all)
            pthread_sigmask(SIG_BLOCK, &all, nil)
            let r = Spawn.start("/bin/sleep", ["20"])
            r?.stop()
            if r?.wait(5) == true { ended.fulfill() }
        }
        wait(for: [ended], timeout: 8)
    }

    func testNotAllowed() throws {
        guard getuid() != 0 else { throw XCTSkip("root may write anywhere") }
        chmod(remote.path, 0o555)
        defer { chmod(remote.path, 0o755) }
        session.upload([try here("robots.txt", "x")])
        until("tried") { self.session.transfers.first?.isOver == true }
        XCTAssertEqual(session.transfers[0].state, .failed("Not allowed", "deploy can’t write to \(remote.path)."))
    }

    /// Someone takes the name after the check: it isn't replaced.
    func testANameTakenInTheMeantime() throws {
        try there("a", "theirs")
        guard case .failure(let e) = files.upload(try here("a", "mine"), to: remote.path + "/a", replacing: false) else { return XCTFail() }
        XCTAssertEqual(e, .exists)
        XCTAssertEqual([names().joined(), read("a")], ["a", "theirs"])
    }

    func testEachSaveInTheEditorGoesBack() throws {
        try there("package.json", "1")
        session.reload()
        until("listed") { self.session.items.count == 1 }
        var copy: URL!
        session.edit(item("package.json"), app: "Zed") { copy = $0 }
        until("open") { copy != nil }
        XCTAssertEqual(session.editing, [remote.path + "/package.json": "Zed"])
        try "22".write(to: copy, atomically: true, encoding: .utf8)
        until("saved") { self.read("package.json") == "22" }
        until("said") { self.session.transfers.first?.state == .done("Saved") }
        // It changes on the server: ask, and leave it when told to.
        try there("package.json", "theirs")
        try "333".write(to: copy, atomically: true, encoding: .utf8)
        until("asked") { self.session.ask != nil }
        guard case .edited(let q)? = session.ask else { return XCTFail() }
        XCTAssertEqual(q.title, "package.json changed on web-1")
        session.answerEdited(replace: false)
        XCTAssertEqual(read("package.json"), "theirs")
        try "4444".write(to: copy, atomically: true, encoding: .utf8)
        until("asked") { self.session.ask != nil }
        session.answerEdited(replace: true)
        until("saved") { self.read("package.json") == "4444" }
    }
}

/// `bind`, out of the test class: on a Mac an NSObject has a `bind` of its own.
private func bound(_ s: Int32, _ a: UnsafePointer<sockaddr>, _ n: socklen_t) -> Int32 { bind(s, a, n) }
