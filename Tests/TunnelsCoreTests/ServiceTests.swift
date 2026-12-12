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
               forwards: [.local(Int.random(in: 40000...50000), 9443)], paused: paused)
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
