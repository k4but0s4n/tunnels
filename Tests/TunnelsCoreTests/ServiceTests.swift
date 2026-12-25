import XCTest
@testable import TunnelsCore
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// The parts the Linux service, `tunnels watch` and the Omarchy bar use: the
/// streamed status, the richer summaries and the add/trust requests.
final class ServiceTests: XCTestCase {
    var fake: FakeSSH!
    var sup: Supervisor!
    var store: TunnelStore!
    var manager: TunnelManager!

    override func setUpWithError() throws {
        fake = try FakeSSH()
        var p = Policy()
        p.killGrace = 0.3
        p.backoff = Backoff(steps: [0.2, 0.4])
        sup = Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false))
        store = TunnelStore(url: fake.dir.appendingPathComponent("home/tunnels.json"))
    }

    override func tearDown() {
        sup?.shutdown()
        sup = nil
    }

    func tunnel(_ name: String, paused: Bool = false) -> Tunnel {
        Tunnel(name: name, host: "localhost", port: 2200, user: "me", keyPath: fake.makeKey(),
               forwards: [.local(DemandRelay.freeInnerPort()!, 9443)], paused: paused)
    }

    func start(_ list: [Tunnel]) throws {
        try store.save(list)
        manager = TunnelManager(store: store, supervisor: sup)
        manager.start()
    }

    func testSummaryCarriesWhatTheBarShows() throws {
        try start([tunnel("Web"), tunnel("Db", paused: true)])
        waitUntil(5, "up") { manager.summaries().first?.state == "up" }
        let s = manager.summaries()
        XCTAssertNotNil(s[0].upSince)
        XCTAssertEqual(s[0].upSince!, Date().timeIntervalSince1970, accuracy: 10)
        XCTAssertEqual(s[0].server, "me@localhost:2200")
        XCTAssertNil(s[0].problem)
        XCTAssertEqual(s[1].state, "paused")
        XCTAssertNil(s[1].upSince)
        XCTAssertEqual(manager.statusResponse().overall, "allUp", "paused ones do not count against all up")
    }

    func testFailedSummaryHasTheProblem() throws {
        fake.setMode("hostkey")
        try start([tunnel("Web")])
        waitUntil(5, "failed") { manager.summaries().first?.state == "failed" }
        XCTAssertNotNil(manager.summaries().first?.problem)
        XCTAssertEqual(manager.statusResponse().overall, "failed")
    }

    func testAddKeepsPausedSoNothingLogsIn() throws {
        try start([])
        let r = manager.handle(ControlRequest(command: "add", tunnel: tunnel("Imported", paused: true)))
        XCTAssertTrue(r.ok, r.message ?? "")
        XCTAssertEqual(r.message, "Added Imported, paused.")
        usleep(500_000)
        XCTAssertEqual(manager.summaries().first?.state, "paused")
        XCTAssertTrue(fake.calls.isEmpty, "no login for a paused import")
        XCTAssertTrue(store.load().tunnels[0].paused)
    }

    func testUnknownServerPrefersTheJumpHost() {
        var t = tunnel("Web")
        t.jump = JumpHost(host: "bastion.test", user: "me", keyPath: "")
        let none: (String, Int) -> Bool = { _, _ in false }
        XCTAssertEqual(TunnelManager.unknownServer(of: t, known: none), ServerKey(host: "bastion.test", port: 22))
        let onlyJump: (String, Int) -> Bool = { h, _ in h == "bastion.test" }
        XCTAssertEqual(TunnelManager.unknownServer(of: t, known: onlyJump), ServerKey(host: "localhost", port: 2200))
        XCTAssertNil(TunnelManager.unknownServer(of: t, known: { _, _ in true }))
    }

    // MARK: Sessions of the Linux app

    private func policy(_ most: Int) {
        var p = Policy()
        p.killGrace = 0.3
        p.maxPrivateLoginAttempts = most
        sup = Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false))
    }

    /// The window runs ssh itself, so the service must have counted the login
    /// before it says how.
    func testASessionAndATunnelShareOneLoginLimit() throws {
        policy(3)
        let web = tunnel("Web")
        try start([web])
        waitUntil(5, "up") { manager.summaries().first?.state == "up" }
        var other = tunnel("Db")
        other.id = UUID()
        for used in 2...3 {
            let r = manager.handle(ControlRequest(command: "session", tunnel: other))
            XCTAssertTrue(r.ok, r.message ?? "")
            XCTAssertEqual(r.login, true)
            XCTAssertEqual(r.logins?.used, used, "the tunnel's own login counts too")
            XCTAssertEqual(r.logins?.limit, 3)
        }
        let no = manager.handle(ControlRequest(command: "session", tunnel: other))
        XCTAssertFalse(no.ok)
        XCTAssertNil(no.arguments, "nothing to run ssh with")
        XCTAssertNotNil(no.logins?.freesAt)
        XCTAssertEqual(manager.handle(ControlRequest(command: "logins", tunnel: other)).logins?.used, 3, "a refused one isn't counted")
        // A test login and a scan wait for the same limit.
        XCTAssertFalse(manager.handle(ControlRequest(command: "test", tunnel: other)).ok)
        XCTAssertEqual(manager.handle(ControlRequest(command: "logins", tunnel: other)).logins?.used, 3)
    }

    /// The server counted is the one that ssh goes to, not one sent beside it.
    func testASavedHostDecidesWhereASessionGoes() throws {
        policy(3)
        try start([])
        let key = fake.makeKey()
        let host = SavedHost(host: "localhost", port: 2200, user: "me", identity: key)
        var decoy = tunnel("Decoy")
        decoy.host = "127.0.0.9"
        let r = manager.handle(ControlRequest(command: "session", tunnel: decoy, saved: host))
        XCTAssertTrue(r.ok, r.message ?? "")
        XCTAssertEqual(r.arguments?.contains { $0.contains("127.0.0.9") }, false)
        XCTAssertEqual(manager.handle(ControlRequest(command: "logins", tunnel: host.server)).logins?.used, 1)
        XCTAssertEqual(manager.handle(ControlRequest(command: "logins", tunnel: decoy)).logins?.used, 0)
    }

    /// A session keeps every rule of a tunnel's ssh.
    func testASessionsSSHKeepsTheRules() throws {
        policy(3)
        try start([])
        let a = try XCTUnwrap(manager.handle(ControlRequest(command: "session", tunnel: tunnel("Web"))).arguments).joined(separator: " ")
        for rule in ["-F none", "IdentitiesOnly=yes", "PasswordAuthentication=no", "StrictHostKeyChecking="] { XCTAssertTrue(a.contains(rule), "\(rule) in \(a)") }
        XCTAssertFalse(a.contains("StrictHostKeyChecking=no") || a.contains("StrictHostKeyChecking=accept-new"), a)
        XCTAssertFalse(manager.handle(ControlRequest(command: "session", tunnel: tunnel("Web"), reattach: "rm -rf")).ok, "only tmux and zellij")
    }

    /// Putting a key on a server is two logins of the same count, and what
    /// they run there isn't up to who asks.
    func testInstallingAKeyIsTwoCountedLogins() throws {
        policy(3)
        try start([])
        let h = SavedHost(host: "localhost", port: 2200, user: "me", identity: fake.makeKey())
        let pub = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK3mZr8b0bW2y1n5u6PZb6t1yJ8m0kR4j3cN2s7x9QwA new"
        XCTAssertFalse(manager.handle(ControlRequest(command: "key-login", saved: h, publicKey: "rm -rf ~")).ok)
        XCTAssertFalse(manager.handle(ControlRequest(command: "key-login", tunnel: h.server)).ok)
        XCTAssertEqual(manager.handle(ControlRequest(command: "logins", tunnel: h.server)).logins?.used, 0, "a bad request costs nothing")
        XCTAssertTrue(manager.handle(ControlRequest(command: "session", tunnel: h.server, saved: h)).ok)
        let add = manager.handle(ControlRequest(command: "key-login", saved: h, publicKey: pub))
        XCTAssertEqual(add.arguments?.last, SSHKeys.installCommand(publicKey: pub))
        let a = try XCTUnwrap(add.arguments).joined(separator: " ")
        for rule in ["-F none", "IdentitiesOnly=yes", "StrictHostKeyChecking=yes"] { XCTAssertTrue(a.contains(rule), "\(rule) in \(a)") }
        let check = manager.handle(ControlRequest(command: "key-login", saved: h))
        XCTAssertEqual(check.arguments?.last, "true")
        XCTAssertEqual(check.logins?.used, 3, "with the session's")
        let no = manager.handle(ControlRequest(command: "key-login", saved: h))
        XCTAssertFalse(no.ok)
        XCTAssertNil(no.arguments)
    }

    func testTrustNeedsTheFingerprintThatWasShown() throws {
        try start([tunnel("Web", paused: true)])
        let r = manager.handle(ControlRequest(command: "trust", name: "Web", fingerprint: "SHA256:made-up"))
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.message?.contains("not the one") == true, r.message ?? "")
    }

    func testWatchStreamsEachChangeOnce() throws {
        // Paused, so the snapshot does not change with the clock ("Up for 3 s").
        try start([tunnel("Web", paused: true)])
        let path = "/tmp/tunnels-test-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(path) }
        let server = ControlServer(path: path, handler: manager.handle)
        server.snapshot = { [manager] in manager!.statusResponse() }
        try server.start()
        defer { server.stop() }

        final class Seen: @unchecked Sendable {
            let lock = NSLock()
            var updates: [ControlResponse] = []
            var count: Int { lock.lock(); defer { lock.unlock() }; return updates.count }
            var last: ControlResponse? { lock.lock(); defer { lock.unlock() }; return updates.last }
        }
        let seen = Seen()
        let done = expectation(description: "watch ends when the service stops")
        Thread.detachNewThread {
            try? ControlClient(path: path).watch { r in
                seen.lock.lock(); seen.updates.append(r); seen.lock.unlock()
                return true
            }
            done.fulfill()
        }
        waitUntil(5, "first snapshot") { seen.count == 1 }
        XCTAssertEqual(seen.last?.tunnels?.first?.state, "paused")
        XCTAssertEqual(server.watcherCount, 1)

        server.broadcast()
        usleep(200_000)
        XCTAssertEqual(seen.count, 1, "an unchanged snapshot is not sent again")

        manager.setPaused(manager.tunnels[0].id, false)
        waitUntil(5, "up update") { server.broadcast(); return seen.last?.tunnels?.first?.state == "up" }
        XCTAssertEqual(seen.last?.overall, "allUp")

        server.stop()
        wait(for: [done], timeout: 5)
    }
}
