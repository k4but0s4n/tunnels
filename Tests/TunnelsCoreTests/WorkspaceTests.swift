import XCTest
@testable import TunnelsCore

final class WorkspaceTests: XCTestCase {
    private func host(_ n: String, group: String? = nil, key: String = "/k/id") -> HostList.Host {
        let t = Tunnel(name: n, host: n + ".example.com", user: "me", keyPath: key, forwards: [], group: group)
        return HostList.Host(id: "config:" + n, name: n, detail: "", tunnelUp: nil, server: t)
    }
    private func says(folder: String? = nil, command: String? = nil) -> SessionTitle { SessionTitle(folder: folder, command: command) }
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("ws-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    // MARK: What a server says is only text

    /// The folder comes from the server's title: nothing in it may run.
    func testAFolderIsNeverACommand() throws {
        let marker = dir.appendingPathComponent("ran").path
        for bad in ["/tmp/$(touch \(marker))", "/tmp/`touch \(marker)`", "/tmp'; touch \(marker); '", "~/x; touch \(marker)", "~/'; touch \(marker); '", "/tmp\" ; touch \(marker) ; \"", "~/$(touch \(marker))"] {
            let c = try XCTUnwrap(RemoteFolder(bad)?.start("true"))
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", c]
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            XCTAssertFalse(FileManager.default.fileExists(atPath: marker), bad)
        }
        for none in ["relative", "~root/x", "-", "", "/a\nrm -rf /", "/a\u{1B}[2J", "/a\u{202E}b", "/" + String(repeating: "x", count: 1000)] { XCTAssertNil(RemoteFolder(none), none) }
    }

    func testItStartsInItsFolder() throws {
        let odd = dir.appendingPathComponent("it's a folder")
        try FileManager.default.createDirectory(at: odd, withIntermediateDirectories: true)
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", try XCTUnwrap(RemoteFolder("~/it's a folder")?.start("pwd"))]
        p.environment = ["HOME": dir.path]
        p.standardOutput = out
        try p.run()
        p.waitUntilExit()
        XCTAssertTrue(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).hasSuffix("/it's a folder\n"))
        XCTAssertNil(RemoteFolder("~")?.start(nil), "a plain shell")
        XCTAssertEqual(RemoteFolder("~")?.start(Reattach.tmux.command), Reattach.tmux.command)
        XCTAssertEqual(RemoteFolder("/var/log")?.start(nil), "cd '/var/log'; exec \"$SHELL\" -l")
    }

    /// The command too: only a whole, plain one without a password is kept.
    func testWhichCommandIsKept() {
        XCTAssertEqual(Workspace.Session(host("web-1"), says: says(folder: "~/app", command: "npm run dev")).command, "npm run dev")
        XCTAssertNil(Workspace.command(says(command: String(repeating: "a", count: 60))), "it may be cut in the middle")
        XCTAssertNil(Workspace.command(says(command: "ls\u{202E}x")))
        XCTAssertNil(Workspace.command(says(command: "mysql --password=Hunter2secret")))
        var s = Workspace.Session(host("web-1"))
        s.command = "PGPASSWORD=Hunter2secret psql"
        XCTAssertTrue(s.problem?.contains("password") == true)
        s.command = "ls\nrm x"
        XCTAssertNotNil(s.problem)
        s.command = "tail -f app.log"
        XCTAssertNil(s.problem)
    }

    // MARK: Layout

    func testALayoutGoesThereAndBack() throws {
        let ids = (0..<4).map { _ in UUID() }
        var l = PaneLayout(ids[0])
        XCTAssertTrue(l.insert(ids[1], beside: ids[0], edge: .right))
        XCTAssertTrue(l.insert(ids[2], beside: ids[1], edge: .bottom))
        XCTAssertTrue(l.insert(ids[3], beside: ids[0], edge: .top))
        let back = try XCTUnwrap(PaneLayout(l.shape, sessions: l.sessions))
        XCTAssertEqual(back.frames(width: 1000, height: 700, gap: 10), l.frames(width: 1000, height: 700, gap: 10))
        XCTAssertNil(PaneLayout(.usual(3), sessions: Array(ids.prefix(2))))
        XCTAssertNil(PaneLayout(.split(across: true, fraction: 0.5, .pane(0), .pane(0)), sessions: Array(ids.prefix(2))))
        var v = Workspace.View(sessions: (0..<3).map { Workspace.Session(host("h\($0)")) })
        v.remove(v.sessions[1].id)
        XCTAssertEqual(v.shape.panes, [0, 1])
        XCTAssertEqual(v.sessions.map(\.name), ["h0", "h2"])
    }

    // MARK: Files

    func testSavingAndReading() throws {
        let store = WorkspaceStore(directory: dir)
        XCTAssertEqual(store.load(), WorkspaceBook())
        let four = Workspace.View(sessions: (0..<4).map { Workspace.Session(host("h\($0)"), says: says(folder: "/var/log", command: "top")) },
                                  shape: .split(across: true, fraction: 0.3, .pane(0), .split(across: false, fraction: 0.5, .pane(1), .split(across: true, fraction: 0.5, .pane(2), .pane(3)))))
        var b = WorkspaceBook()
        b.put(Workspace(name: "A", tunnels: [.init(id: UUID(), name: "db")], views: [four], key: 1, used: Date(timeIntervalSince1970: 100)))
        b.put(Workspace(name: "B", views: [four], key: 1, used: Date(timeIntervalSince1970: 200)))
        XCTAssertEqual(b.list.map(\.key), [nil, 1], "a shortcut opens one")
        XCTAssertEqual(b.freeKey, 2)
        XCTAssertEqual(b.ordered.map(\.name), ["B", "A"])
        try store.save(b)
        XCTAssertEqual(store.load(), b)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("workspaces.json").path)[.posixPermissions] as? Int, 0o600)
        try "{".write(to: dir.appendingPathComponent("workspaces.json"), atomically: true, encoding: .utf8)
        XCTAssertNil(store.load(), "not written over")

        XCTAssertNil(store.loadLast())
        try store.saveLast(LastSessions(at: Date(timeIntervalSince1970: 5), views: [four]))
        let l = try XCTUnwrap(store.loadLast())
        XCTAssertEqual(l.count, 4)
        XCTAssertEqual(l.views[0].sessions.compactMap(\.command), [], "what ran is not kept")
        XCTAssertEqual(l.views[0].sessions[0].folder, "/var/log")
        try store.saveLast(nil)
        XCTAssertNil(store.loadLast())
    }

    func testAFileMadeByHandIsChecked() throws {
        let store = WorkspaceStore(directory: dir), url = dir.appendingPathComponent("workspaces.json")
        let id = UUID().uuidString
        func file(_ session: String, shape: String = #"{"pane":0}"#) -> String {
            #"{"list":[{"id":"\#(id)","name":"X","tunnels":[],"views":[{"sessions":[{"id":"\#(id)","host":"h","name":"n","address":"a"\#(session)}],"shape":\#(shape)}]}]}"#
        }
        try file("").write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(store.load()?.list.count, 1)
        try file(#","command":"ls\nrm -rf x""#).write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(store.load()?.list.count, 0)
        try file("", shape: #"{"pane":7}"#).write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(store.load()?.list.first?.views.first?.shape, .pane(0))
        let deep = String(repeating: #"{"across":true,"fraction":0.5,"second":{"pane":0},"first":"#, count: 200) + #"{"pane":0}"# + String(repeating: "}", count: 200)
        try file("", shape: deep).write(to: url, atomically: true, encoding: .utf8)
        XCTAssertNil(store.load())
    }

    // MARK: Logins

    func testHowManyLogins() {
        let web = host("web-1"), db = host("db"), erp = host("erp")
        let tunnel = Tunnel(name: "Web", host: "web-1.example.com", user: "me", keyPath: "/k/id", forwards: [.local(3000, 3000)])
        // All up.
        var p = OpenPlan(sessions: [web, web, db], tunnels: [tunnel], running: [tunnel.id]) { _ in .tunnel }
        XCTAssertEqual(p.logins, 0)
        XCTAssertEqual(Wording.openCost(p).title, "No new login")
        XCTAssertTrue(Wording.openCost(p).body.hasPrefix("All three sessions go over tunnels that are up."))
        // The tunnel first, and its sessions over it; two on another server share one.
        p = OpenPlan(sessions: [web, web, erp, erp, nil], tunnels: [tunnel], running: []) { _ in nil }
        XCTAssertEqual(p.ways, [.tunnel, .tunnel, .login, .session, .gone])
        XCTAssertEqual(p.waitsFor, [0: tunnel.id, 1: tunnel.id])
        XCTAssertEqual(p.logins, 2)
        XCTAssertEqual(Wording.openCost(p).title, "2 new logins")
        // Another key is another login.
        p = OpenPlan(sessions: [host("web-1", key: "/k/other")], tunnels: [tunnel], running: [tunnel.id]) { _ in nil }
        XCTAssertEqual(p.ways, [.login])
    }

    // MARK: Words

    func testWords() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        let us = Locale(identifier: "en_US"), now = ISO8601DateFormatter().date(from: "2026-12-29T14:00:00Z")!
        let v = Workspace.View(sessions: [.init(host("a")), .init(host("b"))])
        var w = Workspace(name: "Acme", tunnels: [.init(id: UUID(), name: "x")], views: [v], folder: "/Users/me/Projects/acme")
        XCTAssertEqual(Wording.workspaceLine(w, groups: ["Work", "Work"], home: "/Users/me"), "1 tunnel, 2 sessions, the folder ~/Projects/acme")
        w.folder = nil
        XCTAssertEqual(Wording.workspaceLine(w, groups: ["Work", "work"], home: "/Users/me"), "1 tunnel, 2 sessions, all on Work servers")
        XCTAssertEqual(Wording.workspaceLine(w, groups: ["Work", nil], home: "/Users/me"), "1 tunnel, 2 sessions")
        XCTAssertEqual(Wording.workspaceUsed(now.addingTimeInterval(-86_400), now: now, calendar: cal, locale: us), "Used yesterday")
        XCTAssertEqual(Wording.workspaceUsed(now.addingTimeInterval(-11 * 86_400), now: now, calendar: cal, locale: us), "Used on Dec 18")
        XCTAssertEqual(Wording.openNow(views: [v], tunnels: 6), "2 sessions side by side, and the 6 tunnels that are on")
        XCTAssertEqual(Wording.openNow(views: [], tunnels: 1), "The tunnel that is on")
        let l = LastSessions(at: ISO8601DateFormatter().date(from: "2026-12-28T23:12:00Z")!, views: [v, v])
        XCTAssertEqual(Wording.closedWith(l, now: now, calendar: cal, locale: us).replacingOccurrences(of: "\u{202F}", with: " "), "Tunnels closed yesterday at 6:12 PM with 4 sessions open.")
    }

    // MARK: Open already

    private func view(_ hosts: [String], _ shape: PaneShape? = nil, folder: String? = nil) -> Workspace.View {
        Workspace.View(sessions: hosts.map { Workspace.Session(host: "config:" + $0, name: $0, address: "root@" + $0, folder: folder) }, shape: shape)
    }
    private func open(_ v: Workspace.View, _ owner: UUID? = nil) -> Workspace.OpenView { .init(view: v, sessions: v.sessions.map { _ in UUID() }, owner: owner) }

    func testAnOpenViewIsRecognised() {
        let lab = Workspace(name: "Lab", views: [view(["a", "b", "c", "d"], folder: "~/x")]), mine = open(view(["a", "b", "c", "d"], folder: "/var/log"))
        XCTAssertEqual(lab.found(in: [open(view(["z"])), mine], others: [lab]), mine.sessions, "its shells went elsewhere since")
        XCTAssertEqual(lab.found(in: [open(view(["a", "b", "c", "d"]), UUID())], others: [lab]), [], "another workspace's isn't taken")
        XCTAssertEqual(lab.found(in: [open(view(["a", "b", "d", "c"]))], others: [lab]), [], "other places")
        XCTAssertEqual(lab.found(in: [open(view(["a", "b", "c"]))], others: [lab]), [])
        // The dividers may have moved.
        let two = Workspace(name: "Two", views: [view(["a", "b"])])
        XCTAssertFalse(two.found(in: [open(view(["a", "b"], .split(across: true, fraction: 0.2, .pane(0), .pane(1))))], others: [two]).isEmpty)
        XCTAssertTrue(two.found(in: [open(view(["a", "b"], .split(across: false, fraction: 0.5, .pane(0), .pane(1))))], others: [two]).isEmpty)
        // Two that look the same: only the folder can tell.
        let web = Workspace(name: "Web", views: [view(["a", "b"], folder: "~/web")]), api = Workspace(name: "API", views: [view(["a", "b"], folder: "~/api")])
        XCTAssertTrue(web.found(in: [open(view(["a", "b"], folder: "~/api"))], others: [web, api]).isEmpty)
        XCTAssertFalse(api.found(in: [open(view(["a", "b"], folder: "~/api"))], others: [web, api]).isEmpty)
        // One session: a shell somewhere else on that host is something else.
        let one = Workspace(name: "One", views: [view(["a"], folder: "~/web")])
        XCTAssertTrue(one.found(in: [open(view(["a"]))], others: [one]).isEmpty)
        XCTAssertFalse(one.found(in: [open(view(["a"], folder: "~/web"))], others: [one]).isEmpty)
        // All of its views, each once.
        let both = Workspace(name: "Both", views: [view(["a", "b"]), view(["a", "b"])])
        XCTAssertTrue(both.found(in: [open(view(["a", "b"]))], others: [both]).isEmpty)
        XCTAssertEqual(both.found(in: [open(view(["a", "b"])), open(view(["a", "b"]))], others: [both]).count, 4)
        XCTAssertTrue(Workspace(name: "Tunnels only").found(in: [mine], others: []).isEmpty)
    }

    func testTheWorkspaceIsKeptForARestart() throws {
        let s = WorkspaceStore(directory: dir), id = UUID()
        var bad = view(["x"])
        bad.sessions[0].folder = "relative"
        try s.saveLast(LastSessions(at: Date(), views: [bad, view(["a", "b"]), view(["c"])], from: [nil, id, nil]))
        let l = try XCTUnwrap(s.loadLast())
        XCTAssertEqual(l.views.count, 2)
        XCTAssertEqual([l.workspace(0), l.workspace(1), l.workspace(2)], [id, nil, nil])
        XCTAssertNil(LastSessions(at: Date(), views: [view(["a"])], from: []).from)
    }
}
