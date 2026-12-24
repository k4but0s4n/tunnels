import XCTest
@testable import TunnelsCore

final class FolderTunnelsTests: XCTestCase {
    let dir = "/Users/me/code/acme-web", other = "/Users/me/code/billing"
    let text = "[[tunnel]]\nname = \"Staging DB\"\nserver = \"deploy@db.staging.example.net\"\nforward = \"5433:localhost:5432\"\n"
    var approvals = ProjectApprovals()
    var f = FolderTunnels()
    var living: Set<Int32> = [100, 200, 900]
    let now = Date(timeIntervalSince1970: 1_000_000)

    override func setUp() {
        approvals.approved = [dir: text, other: text]
        approvals.setStartsInFolder(true, dir, text: text)
        approvals.setStartsInFolder(true, other, text: text)
    }

    func tunnel(_ name: String, paused: Bool = true, project: String? = nil) -> Tunnel {
        var t = Tunnel(name: name, host: "db.staging.example.net", port: 22, user: "deploy", keyPath: "/k", forwards: [.local(5433, to: "localhost", 5432)], paused: paused)
        t.project = project ?? dir
        return t
    }

    func enter(_ d: String? = nil, _ t: String? = nil, shell: Int32 = 100, _ tunnels: [Tunnel]) -> FolderTunnels.Entered {
        f.enter(d ?? dir, text: t ?? text, shell: shell, approvals: approvals, tunnels: tunnels, sshHosts: { _ in nil }, alive: living.contains)
    }

    func enter(shell: Int32 = 100, _ tunnels: [Tunnel]) -> FolderTunnels.Entered { enter(nil, nil, shell: shell, tunnels) }

    // MARK: What may start

    func testAFileThatIsNotApprovedStartsNothingAndIsSaidOnce() {
        approvals = ProjectApprovals()
        let t = [tunnel("Staging DB")]
        XCTAssertEqual(enter(t), .notApproved)
        XCTAssertEqual(enter(t), .nothing)
        XCTAssertTrue(f.active.isEmpty)
        XCTAssertEqual(enter(nil, text + "#", t), .notApproved, "another file: said again")
    }

    func testAnyChangeStartsNothing() {
        let t = [tunnel("Staging DB")]
        XCTAssertEqual(enter(nil, text + " ", t), .changed)
        XCTAssertEqual(enter(nil, text.replacingOccurrences(of: "staging", with: "evil"), t), .changed)
        XCTAssertTrue(f.active.isEmpty)
        // As it was again: that is the one approved.
        XCTAssertEqual(enter(t), .start([t[0].id]))
    }

    func testTheSecondYesIsNeededAndIsForThatFileOnly() {
        approvals.setStartsInFolder(false, dir, text: text)
        XCTAssertEqual(enter([tunnel("Staging DB")]), .nothing)
        approvals.setStartsInFolder(true, dir, text: text)
        // Approving a new text, as `tunnels up` does, doesn't bring it along.
        approvals.approved[dir] = text + "#"
        XCTAssertFalse(approvals.startsInFolder(dir, text: text + "#"))
        XCTAssertFalse(approvals.startsInFolder(dir, text: text))
        XCTAssertEqual(enter(nil, text + "#", [tunnel("Staging DB")]), .nothing)
        XCTAssertFalse(approvals.setStartsInFolder(true, dir, text: text), "not for a text that isn't approved")
        var none = ProjectApprovals()
        XCTAssertFalse(none.setStartsInFolder(true, dir, text: text))
        XCTAssertTrue(none.startsInFolder.isEmpty)
    }

    func testOnlyItsOwnPausedTunnelsStart() {
        let db = tunnel("Staging DB"), up = tunnel("Redis", paused: false), els = tunnel("Billing DB", project: other)
        var mine = tunnel("Mine")
        mine.project = nil
        XCTAssertEqual(enter([db, up, els, mine]), .start([db.id]))
        XCTAssertEqual(f.active[dir]?.started, [db.id], "one started by hand isn't paused later")
    }

    func testOneThatIsNotAsTheFileSaysStaysOff() {
        let ok = tunnel("Staging DB")
        // Saved from an earlier file, edited since, or never in the file.
        let changes: [(inout Tunnel) -> Void] = [
            { $0.host = "old.example.net" }, { $0.user = "root" }, { $0.port = 2222 }, { $0.name = "Other" }, { $0.sshConfigHost = "db" },
            { $0.forwards = [.local(5433, to: "10.0.0.9", 5432)] }, { $0.forwards = [.local(5434, to: "localhost", 5432)] },
            { $0.forwards.append(.socks(1080)) }, { $0.forwards[0].bindAddress = "0.0.0.0" }, { $0.forwards = [] },
        ]
        for (i, change) in changes.enumerated() {
            var t = ok
            change(&t)
            f = FolderTunnels()
            XCTAssertEqual(enter([t]), .nothing, "\(i)")
        }
        f = FolderTunnels()
        XCTAssertEqual(enter([ok]), .start([ok.id]))
    }

    func testTheSameLettersInOtherBytesAreAnotherFile() {
        let one = text + "# caf\u{E9}", two = text + "# cafe\u{301}"
        XCTAssertEqual(one, two, "Swift takes them for the same")
        approvals.approved[dir] = one
        XCTAssertTrue(approvals.setStartsInFolder(true, dir, text: one))
        XCTAssertFalse(approvals.startsInFolder(dir, text: two))
        XCTAssertFalse(approvals.setStartsInFolder(true, dir, text: two))
        XCTAssertEqual(enter(nil, two, [tunnel("Staging DB")]), .changed)
    }

    func testAnImportedTunnelBelongsToNoProject() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try TunnelStore.export([tunnel("Staging DB")], to: url)
        let t = try TunnelStore.importTunnels(from: url)
        XCTAssertEqual(t.count, 1)
        XCTAssertNil(t[0].project)
        XCTAssertEqual(enter(t), .nothing)
    }

    // MARK: Leaving

    func testPausedOnlyAfterTheLastShellLeftForAWhile() {
        let db = tunnel("Staging DB")
        XCTAssertEqual(enter([db]), .start([db.id]))
        f.active[dir]?.keeper = 900
        XCTAssertEqual(enter(shell: 200, [db]), .nothing, "a second shell starts nothing, also when the person paused it since")
        XCTAssertTrue(f.leave(shell: 100, at: now, alive: living.contains).isEmpty)
        XCTAssertNil(f.due(dir, at: now + 100, alive: living.contains))
        let left = f.leave(shell: 200, at: now, alive: living.contains)
        XCTAssertEqual(left.map(\.tunnels), [[db.id]])
        XCTAssertNil(f.due(dir, at: now + 29, alive: living.contains))
        XCTAssertEqual(f.due(dir, at: now + 30, alive: living.contains), [db.id])
        XCTAssertTrue(f.active.isEmpty)
        XCTAssertEqual(f.due(dir, at: now + 60, alive: living.contains), [])
    }

    func testOutAndBackIsOneLogin() {
        var db = tunnel("Staging DB")
        XCTAssertEqual(enter([db]), .start([db.id]))
        f.active[dir]?.keeper = 900
        db.paused = false
        for i in 0..<20 {
            f.leave(shell: 100, at: now + Double(i), alive: living.contains)
            XCTAssertEqual(enter([db]), .nothing)
        }
        XCTAssertNil(f.due(dir, at: now + 500, alive: living.contains))
        XCTAssertEqual(f.active[dir]?.started, [db.id], "still paused when it leaves for good")
    }

    func testAClosedWindowCountsAsLeaving() {
        let db = tunnel("Staging DB")
        _ = enter([db])
        living = [900]
        XCTAssertNil(f.due(dir, at: now, alive: living.contains))
        XCTAssertEqual(f.due(dir, at: now + 31, alive: living.contains), [db.id])
    }

    func testFromOneProjectToAnother() {
        let db = tunnel("Staging DB"), bill = tunnel("Staging DB", project: other)
        XCTAssertEqual(enter([db, bill]), .start([db.id]))
        XCTAssertEqual(enter(other, nil, [db, bill]), .start([bill.id]))
        XCTAssertEqual(f.active[dir]?.shells, [])
        XCTAssertEqual(f.active[other]?.shells, [100])
    }

    func testStartedByHandStaysOn() {
        let db = tunnel("Staging DB")
        _ = enter([db])
        f.keep(dir)
        XCTAssertTrue(f.leave(shell: 100, at: now, alive: living.contains).isEmpty)
        XCTAssertTrue(f.active.isEmpty)
    }

    func testAfterARestart() {
        var db = tunnel("Staging DB")
        _ = enter([db])
        f.active[dir]?.keeper = 900
        XCTAssertEqual(f.leftOver(alive: living.contains), [], "the service alone started again")
        db.paused = false
        var g = f
        living = [100]  // the number is another process's now, the keeper is gone
        XCTAssertEqual(g.leftOver(alive: living.contains), [db.id])
        XCTAssertTrue(g.active.isEmpty)
        // A shell there first, before the service said so.
        living = [200]
        XCTAssertEqual(enter(shell: 200, [db]), .start([db.id]))
    }

    func testTheServiceStartsWithoutThem() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("folders-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let db = tunnel("Staging DB", paused: false), mine = tunnel("Redis", paused: false)
        let store = TunnelStore(url: home.appendingPathComponent("tunnels.json"))
        try store.save([db, mine])
        try FolderTunnels.change(at: home.appendingPathComponent("folders.json")) { all in
            var a = FolderTunnels.Active()
            a.shells = [2_000_000_000]
            a.started = [db.id]
            all.active[dir] = a
        }
        let m = TunnelManager(store: store, supervisor: Supervisor(builder: SSHCommandBuilder(sshPath: "/bin/false", appleKeychain: false)))
        XCTAssertEqual(m.tunnels.map(\.paused), [true, false])
        XCTAssertEqual(store.load().tunnels.map(\.paused), [true, false])
    }

    // MARK: The files

    func testApprovalsFromBeforeAreKept() throws {
        let old = #"{"approved":{"/p":"x"},"lastUsed":{"/p":"2026-01-01T00:00:00Z"}}"#
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let a = try dec.decode(ProjectApprovals.self, from: Data(old.utf8))
        XCTAssertEqual(a.approved, ["/p": "x"])
        XCTAssertFalse(a.startsInFolder("/p", text: "x"))
    }

    func testOnlySmallRegularFilesAreRead() throws {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("read-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: d) }
        let p = d + "/.tunnels.toml"
        try FileManager.default.createSymbolicLink(atPath: p, withDestinationPath: "/dev/zero")
        XCTAssertThrowsError(try ProjectFile.read(p))
        try FileManager.default.removeItem(atPath: p)
        XCTAssertEqual(mkfifo(p, 0o600), 0)
        XCTAssertThrowsError(try ProjectFile.read(p))
        try FileManager.default.removeItem(atPath: p)
        try Data(repeating: 0x23, count: ProjectFile.sizeLimit + 1).write(to: URL(fileURLWithPath: p))
        XCTAssertThrowsError(try ProjectFile.read(p))
        try Data(text.utf8).write(to: URL(fileURLWithPath: p))
        XCTAssertEqual(try ProjectFile.read(p), text)
        XCTAssertThrowsError(try ProjectFile.read(d))
    }

    func testWhatChanged() throws {
        let none: (String) -> (host: String, user: String, port: Int)? = { _ in nil }
        let new = try ProjectFile.parse(text.replacingOccurrences(of: "db.staging", with: "db2.staging"), directory: dir, sshHosts: none)
        let c = try XCTUnwrap(new.changes(from: text, sshHosts: none))
        XCTAssertEqual(c.gone.count, 1)
        XCTAssertTrue(c.gone[0].contains("db.staging.example.net"))
        XCTAssertTrue(c.new[0].contains("db2.staging.example.net"))
        XCTAssertNil(new.changes(from: "nonsense", sshHosts: none))
    }

    func testWords() {
        XCTAssertEqual(Wording.folderStarting(["Staging DB", "Redis"], logins: 2), "● Staging DB, Redis: starting  (2 logins)")
        XCTAssertEqual(Wording.folderNotApproved("a\u{1B}[2Jb")[0], "a\\u{1B}[2Jb has a .tunnels.toml you haven't approved.")
    }

    // MARK: The shells

    /// Real shells, with a program that only writes down how it was called.
    func testTheHookInEachShell() throws {
        let fm = FileManager.default
        // A name that needs quoting.
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().path + "/hook it's $(x)-\(UUID().uuidString.prefix(6))"
        defer { try? fm.removeItem(atPath: root) }
        for d in ["/plain", "/proj/deep/er", "/proj2"] { try fm.createDirectory(atPath: root + d, withIntermediateDirectories: true) }
        for d in ["/proj", "/proj2"] { try text.write(toFile: root + d + "/.tunnels.toml", atomically: true, encoding: .utf8) }
        let prog = root + "/tunnels", log = root + "/log", looked = root + "/looked"
        try "#!/bin/sh\necho \"$* ${PWD##*/}\" >> \"\(root.replacingOccurrences(of: "$", with: "\\$"))/log\"\n: > \"\(root.replacingOccurrences(of: "$", with: "\\$"))/looked\"\nexit 3\n"
            .write(toFile: prog, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: prog)
        var ran = 0
        for shell in ShellHook.shells {
            guard let path = Spawn.which(shell) else { continue }
            ran += 1
            try? fm.removeItem(atPath: log)
            try? fm.removeItem(atPath: looked)
            let script = try XCTUnwrap(ShellHook.script(shell, program: prog, looked: looked))
            try script.write(toFile: root + "/hook", atomically: true, encoding: .utf8)
            let R = "\"$ROOT\""
            // "p" is what the shell does before each prompt.
            let p = shell == "zsh" ? "for h in $precmd_functions; do $h; done" : shell == "fish" ? "emit fish_prompt" : "eval \"$PROMPT_COMMAND\""
            // The bash that macOS has compares whole seconds.
            let status = shell == "fish" ? "$status" : "$?"
            var lines = ["source \(R)/hook", "cd \(R)/plain", p, "cd \(R)/proj", p, p, "cd deep/er", p, p, "cd \(R)/proj2", p, "cd \(R)/plain", p, p,
                         "cd \(R)/proj", p, "sleep \(shell == "bash" ? "1.1" : "0.05"); echo '#' >> \(R)/proj/.tunnels.toml", p, p]
            if shell != "zsh" {
                lines += ["false; _tunnels_folder; echo status-\(status)"]
            }
            try lines.joined(separator: "\n").write(toFile: root + "/run", atomically: true, encoding: .utf8)
            let out = Spawn.run(path, shell == "fish" ? ["--no-config", root + "/run"] : shell == "zsh" ? ["-f", root + "/run"] : ["--norc", root + "/run"],
                                environment: ["ROOT": root, "PROMPT_COMMAND": nil])
            let calls = (try? String(contentsOfFile: log, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
            var want = ["folder proj", "folder proj2", "folder plain", "folder proj", "folder proj"]
            if shell == "zsh" { want.append("folder --leave proj") }
            if shell == "fish", calls.count > want.count { want.append("folder --leave proj") }
            XCTAssertEqual(calls, want, shell)
            if shell != "zsh" { XCTAssertEqual(out?.stdout.contains("status-1"), true, "\(shell) keeps the last command's status") }
        }
        XCTAssertGreaterThan(ran, 0)
    }

    func testTheHookNamesTheWholePathAndNothingElse() {
        for s in ShellHook.shells {
            let t = ShellHook.script(s, program: "/opt/tunnels/tunnels", looked: "/l")!
            XCTAssertTrue(t.contains("/opt/tunnels/tunnels") && t.contains(" folder </dev/null"), s)
            XCTAssertFalse(t.contains("&& tunnels"), s)
        }
        XCTAssertNil(ShellHook.script("tcsh", program: "/t", looked: "/l"))
    }
}
