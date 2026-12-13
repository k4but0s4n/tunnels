import XCTest
@testable import TunnelsCore

/// Groups, putting removed tunnels back, and the backup made before a
/// format change.
final class OrganiseTests: XCTestCase {
    var fake: FakeSSH!
    var sup: Supervisor!
    var store: TunnelStore!
    var manager: TunnelManager!

    override func setUpWithError() throws {
        fake = try FakeSSH()
        var p = Policy()
        p.killGrace = 0.3
        sup = Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false))
        store = TunnelStore(url: fake.dir.appendingPathComponent("home/tunnels.json"))
    }

    override func tearDown() {
        sup?.shutdown()
        sup = nil
    }

    func tunnel(_ name: String, group: String? = nil, paused: Bool = true) -> Tunnel {
        Tunnel(name: name, host: "localhost", port: 2200, user: "me", keyPath: fake.makeKey(),
               forwards: [.local(Int.random(in: 40000...50000), 9443)], paused: paused, group: group)
    }

    func start(_ list: [Tunnel]) throws {
        try store.save(list)
        manager = TunnelManager(store: store, supervisor: sup)
    }

    // MARK: Groups

    func testGroupIsSavedTrimmedAndEmptyMeansNone() throws {
        let t = Tunnel(name: "a", host: "h", user: "u", keyPath: "/k", forwards: [], group: "  Work ")
        XCTAssertEqual(t.group, "Work")
        XCTAssertNil(Tunnel(name: "a", host: "h", user: "u", keyPath: "/k", forwards: [], group: "  ").group)
        let back = try TunnelStore.decode(TunnelStore.encode([t]))
        XCTAssertEqual(back.first?.group, "Work")
        // Files written before groups existed still read.
        let old = #"{"version":2,"tunnels":[{"host":"h","name":"x"}]}"#
        XCTAssertNil(try TunnelStore.decode(Data(old.utf8)).first?.group)
    }

    func testChangingTheGroupDoesNotRestartTheTunnel() {
        let t = Tunnel(name: "a", host: "h", user: "u", keyPath: "/k", forwards: [.local(1, 2)])
        var moved = t
        moved.group = "Work"
        XCTAssertEqual(t.configurationOnly, moved.configurationOnly)
    }

    func testSectionsKeepListOrderAndPutUngroupedLast() {
        let names = ["a", "b", "c", "d", "e"]
        let groups: [String?] = [nil, "Work", "home", "work", "Home"]
        let sections = GroupSections.make(Array(zip(names, groups)), group: { $0.1 })
        XCTAssertEqual(sections.map(\.name), ["Work", "home", nil])
        XCTAssertEqual(sections.map { $0.items.map(\.0) }, [["b", "d"], ["c", "e"], ["a"]])
        XCTAssertTrue(GroupSections.make([String](), group: { _ in nil }).isEmpty)
    }

    func testFindGroup() {
        let list = [tunnel("a", group: "Work"), tunnel("b", group: "Home lab"), tunnel("c", group: "Homework")]
        XCTAssertEqual(try TunnelManager.findGroup("@work", in: list), "Work")
        XCTAssertEqual(try TunnelManager.findGroup("home l", in: list), "Home lab")
        XCTAssertThrowsError(try TunnelManager.findGroup("@home", in: list)) {
            XCTAssertEqual($0 as? ManagerError, .ambiguous("@home", ["Home lab", "Homework"]))
        }
        XCTAssertThrowsError(try TunnelManager.findGroup("@play", in: list)) {
            XCTAssertEqual($0 as? ManagerError, .noGroup("play"))
        }
    }

    func testPauseAndResumeAGroupOverTheControlSocket() throws {
        try start([tunnel("Web", group: "Work"), tunnel("Db", group: "work"), tunnel("Blog")])
        let r = manager.handle(ControlRequest(command: "resume", name: "@Work"))
        XCTAssertTrue(r.ok)
        XCTAssertEqual(r.message, "Resumed Work (2 tunnels).")
        XCTAssertEqual(manager.tunnels.map(\.paused), [false, false, true])
        _ = manager.handle(ControlRequest(command: "pause", name: "@work"))
        XCTAssertEqual(manager.tunnels.map(\.paused), [true, true, true])
        XCTAssertEqual(manager.summaries().map(\.group), ["Work", "work", nil])
        XCTAssertEqual(manager.groups, ["Work"])
        XCTAssertFalse(manager.handle(ControlRequest(command: "pause", name: "@nope")).ok)
    }

    func testMoveToAGroupOverTheControlSocket() throws {
        try start([tunnel("Web")])
        XCTAssertEqual(manager.handle(ControlRequest(command: "group", name: "web", group: " Work ")).message, "Moved Web to Work.")
        XCTAssertEqual(manager.tunnels[0].group, "Work")
        XCTAssertEqual(manager.handle(ControlRequest(command: "group", name: "web", group: nil)).message, "Web is in no group now.")
        XCTAssertNil(manager.tunnels[0].group)
        XCTAssertNil(try TunnelStore.decode(Data(contentsOf: store.url)).first?.group)
    }

    // MARK: Removed tunnels

    func testRemoveKeepsItAndRestorePutsItBackPaused() throws {
        var web = tunnel("Web", group: "Work", paused: false)
        web.paused = false
        try start([web, tunnel("Db")])
        let r = manager.handle(ControlRequest(command: "remove", name: "web"))
        XCTAssertEqual(r.message, "Removed Web. It can be put back for 30 days: tunnels restore Web")
        XCTAssertEqual(manager.tunnels.map(\.name), ["Db"])
        let removed = manager.handle(ControlRequest(command: "removed")).removed
        XCTAssertEqual(removed?.map(\.name), ["Web"])

        let back = manager.handle(ControlRequest(command: "restore", name: "we"))
        XCTAssertTrue(back.ok, back.message ?? "")
        XCTAssertEqual(manager.tunnels.map(\.name), ["Db", "Web"])
        XCTAssertEqual(manager.tunnels[1].id, web.id)
        XCTAssertEqual(manager.tunnels[1].group, "Work")
        XCTAssertTrue(manager.tunnels[1].paused, "nothing logs in by surprise")
        XCTAssertTrue(manager.recentlyRemoved().isEmpty)
        XCTAssertFalse(manager.handle(ControlRequest(command: "restore", name: "web")).ok)
    }

    func testForwardCommandAddsOneForward() throws {
        try start([tunnel("Web")])
        let r = manager.handle(ControlRequest(command: "forward", name: "web", port: 5432, localPort: 25432))
        XCTAssertTrue(r.ok, r.message ?? "")
        XCTAssertEqual(manager.tunnels[0].forwards.count, 2)
        XCTAssertEqual(manager.tunnels[0].forwards.last?.listenPort, 25432)
        XCTAssertEqual(manager.tunnels[0].forwards.last?.targetPort, 5432)
        let again = manager.handle(ControlRequest(command: "forward", name: "web", port: 5432))
        XCTAssertEqual(again.message, "Web already reaches port 5432 on localhost:25432.")
        XCTAssertEqual(manager.tunnels[0].forwards.count, 2)
        XCTAssertFalse(manager.handle(ControlRequest(command: "forward", name: "web", port: 70000)).ok)
    }

    func testSharesPauseAtTheirEndTime() throws {
        var share = Share.make(from: tunnel("Base"), localPort: 3000, serverPort: 8000, mode: .proxy,
                               publicURL: "https://s.example.net", stopsAt: Date().addingTimeInterval(-1))
        share.paused = false
        try start([tunnel("Web"), share])
        let ended = manager.expireShares()
        XCTAssertEqual(ended.map(\.name), ["Share :3000"])
        XCTAssertTrue(manager.tunnels[1].paused)
        XCTAssertNil(manager.tunnels[1].stopsAt)
        XCTAssertTrue(manager.expireShares().isEmpty, "once")
        XCTAssertEqual(Notice.shareEnded(share).title, "Sharing stopped")
    }

    func testUndoPutsItBackAsItWas() throws {
        var web = tunnel("Web")
        web.paused = false
        try start([web])
        _ = manager.handle(ControlRequest(command: "remove", name: "web"))
        let back = manager.restore(web.id, asItWas: true)
        XCTAssertEqual(back?.paused, false)
        XCTAssertFalse(manager.tunnels[0].paused)
    }

    func testRestoreRenamesWhenTheNameIsTaken() throws {
        try start([tunnel("Web")])
        let first = manager.tunnels[0]
        manager.remove(first.id)
        manager.upsert(tunnel("Web"))
        let t = manager.restore(first.id)
        XCTAssertEqual(t?.name, "Web (restored)")
        XCTAssertEqual(manager.tunnels.count, 2)
    }

    func testRemovedListForgetsAfter30DaysAndKeepsAtMost50() {
        let rs = RemovedStore(url: fake.dir.appendingPathComponent("home/removed.json"))
        let now = Date()
        rs.add(tunnel("old"), now: now.addingTimeInterval(-31 * 24 * 3600))
        rs.add(tunnel("new"), now: now)
        XCTAssertEqual(rs.load(now: now).map(\.tunnel.name), ["new"])
        for i in 0..<60 { rs.add(tunnel("t\(i)"), now: now.addingTimeInterval(Double(i))) }
        let list = rs.load(now: now.addingTimeInterval(100))
        XCTAssertEqual(list.count, RemovedStore.maxCount)
        XCTAssertEqual(list.first?.tunnel.name, "t59", "newest first")
    }

    // MARK: Backups

    func testAnOlderFileIsBackedUpOnceBeforeItIsRewritten() throws {
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let v1 = #"[{"host":"h","name":"Old","localPort":8080,"remotePort":80,"identityFile":"/k"}]"#
        try Data(v1.utf8).write(to: store.url)
        let (list, warning) = store.load()
        XCTAssertNil(warning)
        XCTAssertEqual(list.map(\.name), ["Old"])
        let backup = store.backupURL(forVersion: 1)
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), v1)

        try store.save(list)
        _ = store.load()
        XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), v1, "kept, not overwritten")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backupURL(forVersion: 2).path), "current files are not copied")
    }

    func testAFileFromANewerTunnelsIsBackedUp() throws {
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let v3 = #"{"version":3,"tunnels":[{"host":"h","name":"New","newThing":true}]}"#
        try Data(v3.utf8).write(to: store.url)
        XCTAssertEqual(store.load().tunnels.map(\.name), ["New"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.backupURL(forVersion: 3).path))
    }
}
