import XCTest
@testable import TunnelsCore

/// Runs the real supervisor and real child processes against a fake `ssh`.
final class SupervisorIntegrationTests: XCTestCase {
    var fake: FakeSSH!
    var sup: Supervisor!
    var notices: [Notice] = []
    let lock = NSLock()

    func makeSupervisor(_ tweak: (inout Policy) -> Void = { _ in }) -> Supervisor {
        var p = Policy()
        p.backoff = Backoff(steps: [0.2, 0.4])
        p.upGrace = 5
        p.killGrace = 0.5
        p.longDown = 300
        tweak(&p)
        let s = Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false))
        s.onNotice = { [weak self] n in self?.lock.lock(); self?.notices.append(n); self?.lock.unlock() }
        return s
    }

    override func setUpWithError() throws {
        fake = try FakeSSH()
        notices = []
    }

    override func tearDown() {
        sup?.shutdown()
        sup = nil
    }

    func tunnel(_ name: String = "web", host: String = "server.test") -> Tunnel {
        Tunnel(name: name, host: host, user: "me", keyPath: fake.makeKey(), forwards: [.local(9443, 9443)])
    }

    func state(_ id: UUID) -> TunnelState? { sup.info(id)?.state }

    func testStartGoesUp() {
        sup = makeSupervisor()
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "up") { state(t.id)?.isUp == true }
        XCTAssertEqual(fake.calls.count, 1)
        let call = fake.calls[0]
        XCTAssertTrue(call.contains("-o IdentitiesOnly=yes"))
        XCTAssertTrue(call.contains("-o BatchMode=yes"))
        XCTAssertTrue(call.contains("-L 9443:localhost:9443"))
        XCTAssertTrue(isAlive(sup.info(t.id)!.pid!))
        XCTAssertTrue(sup.info(t.id)!.events.map(\.kind).contains(.connected))
    }

    func testRelayShareGetsItsAddress() {
        sup = makeSupervisor()
        fake.setMode("relay")
        let t = Share.make(relay: .localhostRun, localPort: 3000, keyPath: fake.makeKey())
        sup.apply([t])
        waitUntil(5, "address") { sup.info(t.id)?.publicURL == "https://4f2a9c.lhr.life" }
        XCTAssertEqual(state(t.id)?.isUp, true)
        let call = fake.calls[0]
        XCTAssertTrue(call.contains("-T "))
        XCTAssertFalse(call.contains("-N "))
        XCTAssertTrue(call.contains("-R 80:127.0.0.1:"), "through the share's gate")
        XCTAssertNotNil(sup.inspector(t.id))
        // ssh's input stays open, so the relay session does not end.
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(state(t.id)?.isUp, true)
        XCTAssertEqual(fake.calls.count, 1)
        lock.lock(); let n = notices; lock.unlock()
        XCTAssertTrue(n.contains { $0.tunnelID == t.id && $0.body == "https://4f2a9c.lhr.life" })
        var paused = t
        paused.paused = true
        sup.apply([paused])
        waitUntil(5, "paused") { state(t.id) == .paused }
        XCTAssertNil(sup.info(t.id)?.publicURL, "an old address is never shown")
    }

    func testPasswordShareForwardsToTheGate() {
        sup = makeSupervisor()
        fake.setMode("relay")
        var t = Share.make(relay: .localhostRun, localPort: 3000, keyPath: fake.makeKey())
        t.sharePassword = "abcd-efgh-jkmn"
        sup.apply([t])
        waitUntil(5, "address") { sup.info(t.id)?.publicURL != nil }
        let call = fake.calls[0]
        XCTAssertFalse(call.contains("-R 80:localhost:3000"), "never straight to the port")
        let gatePort = call.components(separatedBy: "-R 80:127.0.0.1:").dropFirst().first.flatMap { Int($0.prefix { $0.isNumber }) }
        XCTAssertNotNil(gatePort)
        XCTAssertNotNil(gatePort.flatMap { DemandRelay.connectLocal(port: $0) }.map { DemandRelay.closeFD($0) }, "the gate listens")
        // A new password is used at once, with no new login.
        var changed = t
        changed.sharePassword = "kmnp-qrst-uvwx"
        sup.apply([changed])
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(fake.calls.count, 1)
        var paused = changed
        paused.paused = true
        sup.apply([paused])
        waitUntil(5, "paused") { state(t.id) == .paused }
        XCTAssertNil(gatePort.flatMap { DemandRelay.connectLocal(port: $0) }, "the gate closes with the share")
    }

    func testDropAndReconnect() {
        sup = makeSupervisor()
        fake.setMode("drop")
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "first drop") {
            if case .waiting(_, .retry)? = state(t.id) { return true }
            return false
        }
        fake.setMode("ok")
        waitUntil(5, "back up") { state(t.id)?.isUp == true && fake.calls.count >= 2 }
        let kinds = sup.info(t.id)!.events.map(\.kind)
        XCTAssertTrue(kinds.contains(.dropped))
        XCTAssertTrue(kinds.contains(.reconnected))
        XCTAssertTrue(sup.info(t.id)!.log.contains { $0.contains("closed by remote host") })
    }

    func testRefusedKeyStopsAfterTwoTries() {
        sup = makeSupervisor()
        fake.setMode("refuse")
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "failed") { state(t.id)?.isFailed == true }
        XCTAssertEqual(state(t.id), .failed(message: Wording.refusedStop))
        // And it stays stopped: no third login.
        usleep(1_500_000)
        XCTAssertEqual(fake.calls.count, 2)
        lock.lock(); defer { lock.unlock() }
        XCTAssertEqual(notices.count, 1)
        XCTAssertEqual(notices.first?.body, Wording.refusedStop)
    }

    func testReconnectAfterRefusalStillRespectsLoginLimit() {
        sup = makeSupervisor()
        fake.setMode("refuse")
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "failed") { state(t.id)?.isFailed == true }
        // Person presses Reconnect: one more try (3rd login in 10 min)...
        sup.reconnect(t.id)
        waitUntil(5, "third call") { fake.calls.count == 3 }
        // ...refused again, and the next one would be the 4th: held back.
        waitUntil(5, "held back") {
            if case .waiting(_, .loginLimit)? = state(t.id) { return true }
            return false
        }
        sup.reconnect(t.id)
        usleep(800_000)
        XCTAssertEqual(fake.calls.count, 3, "never more than 3 logins to one server in 10 minutes")
        if case .waiting(let until, .loginLimit)? = state(t.id) {
            XCTAssertGreaterThan(until.timeIntervalSinceNow, 500)
        } else {
            XCTFail("expected a login-limit wait, got \(String(describing: state(t.id)))")
        }
    }

    func testLoginLimitIsSharedAcrossTunnelsToOneServer() {
        sup = makeSupervisor()
        let list = (1...4).map { i -> Tunnel in
            var t = tunnel("t\(i)")
            t.forwards = [.local(9000 + i, 80)]
            return t
        }
        sup.apply(list)
        waitUntil(5, "three up") { list.filter { state($0.id)?.isUp == true }.count == 3 }
        usleep(500_000)
        XCTAssertEqual(fake.calls.count, 3)
        if case .waiting(_, .loginLimit)? = state(list[3].id) {} else {
            XCTFail("4th tunnel should wait for the login limit, got \(String(describing: state(list[3].id)))")
        }
        XCTAssertEqual(sup.loginAttempts(for: ServerKey(host: "server.test", port: 22)), 3)
    }

    func testUnreachableDoesNotUseLoginBudget() {
        sup = makeSupervisor()
        fake.setMode("unreachable")
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "several tries") { fake.calls.count >= 4 }
        XCTAssertLessThanOrEqual(sup.loginAttempts(for: ServerKey(host: "server.test", port: 22)), 1)
        XCTAssertFalse(state(t.id)?.isFailed ?? true)
    }

    func testHostKeyChangedStopsAtOnce() {
        sup = makeSupervisor()
        fake.setMode("hostkey")
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "failed") { state(t.id)?.isFailed == true }
        usleep(800_000)
        XCTAssertEqual(fake.calls.count, 1)
        if case .failed(let m)? = state(t.id) { XCTAssertTrue(m.contains("host key")) }
    }

    func testPauseAndResume() {
        sup = makeSupervisor()
        var t = tunnel()
        sup.apply([t])
        waitUntil(5, "up") { state(t.id)?.isUp == true }
        let pid1 = sup.info(t.id)!.pid!
        t.paused = true
        sup.apply([t])
        XCTAssertEqual(state(t.id), .paused)
        waitUntil(3, "child gone") { !isAlive(pid1) }
        usleep(500_000)
        XCTAssertEqual(fake.calls.count, 1, "a paused tunnel does not reconnect")
        t.paused = false
        sup.apply([t])
        waitUntil(5, "up again") { state(t.id)?.isUp == true }
        XCTAssertNotEqual(sup.info(t.id)!.pid, pid1)
    }

    func testStartsPausedWhenSavedPaused() {
        sup = makeSupervisor()
        var t = tunnel()
        t.paused = true
        sup.apply([t])
        usleep(300_000)
        XCTAssertEqual(state(t.id), .paused)
        XCTAssertTrue(fake.calls.isEmpty)
    }

    func testQuitLeavesNoChildProcess() {
        sup = makeSupervisor()
        let list = ["a", "b", "c"].map { tunnel($0, host: "\($0).test") }
        sup.apply(list)
        waitUntil(5, "all up") { list.allSatisfy { state($0.id)?.isUp == true } }
        let pids = sup.childPIDs
        XCTAssertEqual(pids.count, 3)
        XCTAssertTrue(pids.allSatisfy(isAlive))
        sup.shutdown()
        XCTAssertTrue(pids.allSatisfy { !isAlive($0) }, "every ssh child is gone after quit")
        XCTAssertTrue(fake.callPIDs.allSatisfy { !isAlive($0) })
        sup = nil
    }

    func testRemovingATunnelStopsItsChild() {
        sup = makeSupervisor()
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "up") { state(t.id)?.isUp == true }
        let pid = sup.info(t.id)!.pid!
        sup.apply([])
        waitUntil(3, "child gone") { !isAlive(pid) }
        XCTAssertNil(sup.info(t.id))
    }

    func testOfflineWaitsAndReconnectsWhenNetworkReturns() {
        sup = makeSupervisor { $0.backoff = Backoff(steps: [30]) }
        fake.setMode("unreachable")
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "waiting") {
            if case .waiting? = state(t.id) { return true }
            return false
        }
        sup.setNetwork(online: false)
        XCTAssertEqual(state(t.id), .offline)
        fake.setMode("ok")
        sup.setNetwork(online: true)
        // At once, not after the 30 s wait.
        waitUntil(3, "up at once") { state(t.id)?.isUp == true }
    }

    /// Never "up" without a network, and a short break costs no login.
    func testUpWithoutANetwork() {
        sup = makeSupervisor()
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "up") { state(t.id)?.isUp == true }
        let was = state(t.id), pid = sup.info(t.id)?.pid
        sup.setNetwork(online: false)
        XCTAssertEqual(state(t.id), .offline)
        sup.reconnect(t.id)
        XCTAssertTrue(isAlive(pid!), "Reconnect can't help without a network")
        sup.setNetwork(online: true)
        XCTAssertEqual(state(t.id), was)
        XCTAssertEqual(sup.info(t.id)?.pid, pid)
        XCTAssertEqual(fake.calls.count, 1)
        // ssh gives up meanwhile: it waits, and starts again with the network.
        sup.setNetwork(online: false)
        kill(pid!, SIGTERM)
        waitUntil(3, "noticed") { sup.info(t.id)?.pid == nil }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(state(t.id), .offline)
        XCTAssertEqual(fake.calls.count, 1)
        sup.setNetwork(online: true)
        waitUntil(3, "up again") { state(t.id)?.isUp == true }
        // Paused while there is no network: its ssh goes too.
        let last = sup.info(t.id)!.pid!
        sup.setNetwork(online: false)
        var p = t
        p.paused = true
        sup.apply([p])
        waitUntil(3, "gone") { !isAlive(last) }
        sup.setNetwork(online: true)
        XCTAssertEqual(state(t.id), .paused)
        XCTAssertEqual(fake.calls.count, 2)
    }

    /// A connection that is dead after the break is replaced at once, not
    /// when ssh gives up.
    func testDeadAfterTheBreak() throws {
        let dir = "/tmp/tunnels-held-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        var p = Policy()
        p.killGrace = 0.5
        p.heldCheck = 0.3
        p.waySettle = 0.1
        p.portWatchFirst = 60
        let b = SSHCommandBuilder(sshPath: fake.path, appleKeychain: false, controlDirectory: dir)
        sup = Supervisor(policy: p, builder: b)
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "up") { state(t.id)?.isUp == true }
        let pid = sup.info(t.id)!.pid!
        // The shared connection is there, and never answers.
        let s = Process()
        s.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        s.arguments = ["-MIO::Socket::UNIX", "-e", "IO::Socket::UNIX->new(Local => $ARGV[0], Listen => 1) or die", b.controlPath(for: t)!]
        try s.run()
        s.waitUntilExit()
        XCTAssertTrue(Supervisor.isSocket(b.controlPath(for: t)!))
        sup.willSleep()
        sup.didWake()
        waitUntil(5, "a new connection") { state(t.id)?.isUp == true && sup.info(t.id)?.pid != pid }
        XCTAssertTrue(sup.info(t.id)!.events.contains { $0.detail == Wording.lostInBreak })
        XCTAssertEqual(sup.loginAttempts(for: ServerKey(host: t.host, port: 22)), 2)
    }

    /// The connection lived on while the computer slept: one line says so.
    func testSameConnectionAfterSleep() throws {
        let dir = "/tmp/tunnels-held-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        var p = Policy()
        p.killGrace = 0.5
        p.portWatchFirst = 60
        p.waySettle = 0.1
        p.pauseWorthSaying = 0.2
        let b = SSHCommandBuilder(sshPath: fake.path, appleKeychain: false, controlDirectory: dir)
        sup = Supervisor(policy: p, builder: b)
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "up") { state(t.id)?.isUp == true }
        let was = state(t.id)
        let s = Process()
        s.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        s.arguments = ["-MIO::Socket::UNIX", "-e", "IO::Socket::UNIX->new(Local => $ARGV[0], Listen => 1) or die", b.controlPath(for: t)!]
        try s.run()
        s.waitUntilExit()
        fake.setMode("test") // answers
        sup.willSleep()
        Thread.sleep(forTimeInterval: 0.3)
        sup.didWake()
        waitUntil(5, "said") { sup.info(t.id)!.events.contains { $0.detail?.hasPrefix("Slept ") == true } }
        XCTAssertEqual(state(t.id), was)
        XCTAssertEqual(sup.loginAttempts(for: ServerKey(host: t.host, port: 22)), 1)
        XCTAssertEqual(Wording.sameConnection(after: 16 * 60, slept: true), "Slept 16 min, same connection")
        XCTAssertEqual(Wording.sameConnection(after: 120, slept: false), "No network for 2 min, same connection")
    }

    // MARK: Forwards on an open connection

    /// A tunnel that is up, with a socket where its shared connection is.
    private func upWithSocket(_ dir: String) throws -> Tunnel {
        var p = Policy()
        p.killGrace = 0.5
        p.portWatchFirst = 60
        let b = SSHCommandBuilder(sshPath: fake.path, appleKeychain: false, controlDirectory: dir)
        sup = Supervisor(policy: p, builder: b)
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "up") { state(t.id)?.isUp == true }
        let s = Process()
        s.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        s.arguments = ["-MIO::Socket::UNIX", "-e", "IO::Socket::UNIX->new(Local => $ARGV[0], Listen => 1) or die", b.controlPath(for: t)!]
        try s.run()
        s.waitUntilExit()
        return t
    }

    private func socketDirectory() throws -> String {
        let dir = "/tmp/tunnels-live-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        return dir
    }

    /// Adding a port and taking it away again leaves the connection alone.
    func testForwardsChangeWithoutReconnecting() throws {
        let t = try upWithSocket(socketDirectory())
        let was = state(t.id), pid = sup.info(t.id)?.pid
        XCTAssertTrue(sup.keepsConnection(t))
        fake.setMode("test") // the open connection says yes
        var more = t
        more.forwards.append(.local(8053, to: "localhost", 53))
        sup.apply([more])
        waitUntil(5, "added") { fake.calls.count == 2 }
        XCTAssertTrue(fake.calls[1].contains("-O forward") && fake.calls[1].contains("-L 8053:localhost:53"), fake.calls[1])
        XCTAssertFalse(fake.calls[1].contains("9443:"), "only what is new")
        sup.apply([t])
        waitUntil(5, "taken away") { fake.calls.count == 3 }
        XCTAssertTrue(fake.calls[2].contains("-O cancel") && fake.calls[2].contains("-L 8053:localhost:53"), fake.calls[2])
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(state(t.id), was, "its time up goes on")
        XCTAssertEqual(sup.info(t.id)?.pid, pid)
        XCTAssertEqual(fake.calls.count, 3)
        XCTAssertEqual(sup.loginAttempts(for: ServerKey(host: t.host, port: 22)), 1, "no new login")
    }

    /// Two changes right after each other end with what was asked last.
    func testQuickForwardChangesStayInOrder() throws {
        let t = try upWithSocket(socketDirectory())
        let pid = sup.info(t.id)?.pid
        fake.setMode("test")
        var one = t, two = t
        one.forwards.append(.local(8053, to: "localhost", 53))
        two.forwards.append(.local(8631, to: "localhost", 631))
        sup.apply([one])
        sup.apply([two])
        waitUntil(5, "all three") { fake.calls.count == 4 }
        XCTAssertTrue(fake.calls[1].contains("-O forward") && fake.calls[1].contains("8053:"))
        XCTAssertTrue(fake.calls[2].contains("-O cancel") && fake.calls[2].contains("8053:"))
        XCTAssertTrue(fake.calls[3].contains("-O forward") && fake.calls[3].contains("8631:"))
        XCTAssertEqual(sup.info(t.id)?.pid, pid)
    }

    /// When the open connection won't take it, the tunnel starts over with it.
    func testForwardThatIsRefusedReconnects() throws {
        let t = try upWithSocket(socketDirectory())
        let pid = sup.info(t.id)?.pid
        fake.setMode("unreachable")
        var more = t
        more.forwards.append(.local(8053, to: "localhost", 53))
        sup.apply([more])
        waitUntil(5, "asked") { fake.calls.count >= 2 }
        fake.setMode("ok")
        waitUntil(15, "a new connection") { state(t.id)?.isUp == true && sup.info(t.id)?.pid != pid }
        XCTAssertTrue(fake.calls.last!.contains("-L 9443:") && fake.calls.last!.contains("-L 8053:"), fake.calls.last!)
    }

    /// Anything else than a port still starts it over.
    func testAnotherChangeStillReconnects() throws {
        let t = try upWithSocket(socketDirectory())
        let pid = sup.info(t.id)?.pid
        var other = t
        other.user = "you"
        other.forwards.append(.local(8053, to: "localhost", 53))
        sup.apply([other])
        waitUntil(5, "a new connection") { state(t.id)?.isUp == true && sup.info(t.id)?.pid != pid }
        XCTAssertFalse(fake.calls.contains { $0.contains(" -O ") })
    }

    /// A relay that keeps changing the address: told once, then quietly, and
    /// the same address after a reconnect is no news.
    func testShareIsAnnouncedOnce() {
        sup = makeSupervisor { $0.maxLoginAttempts = 9 }
        fake.setMode("relaymoves")
        var t = Share.make(relay: .localhostRun, localPort: 3000, keyPath: fake.makeKey())
        sup.apply([t])
        let said = { () -> [Notice] in self.lock.lock(); defer { self.lock.unlock() }; return self.notices }
        waitUntil(5, "the last address") { sup.info(t.id)?.publicURL == "https://cc3.lhr.life" }
        XCTAssertEqual(said().map(\.kind), [.shared, .moved, .moved])
        XCTAssertEqual(said().first?.title, "Share :3000 is shared")
        XCTAssertEqual(said().last?.title, "Share :3000 has a new address")
        fake.setMode("relay")
        sup.reconnect(t.id)
        waitUntil(5, "again") { said().count == 4 }
        sup.reconnect(t.id)
        waitUntil(5, "up again") { fake.calls.count == 3 && sup.info(t.id)?.publicURL != nil }
        XCTAssertEqual(said().map(\.kind), [.shared, .moved, .moved, .moved], "the same address is no news")
        // Stopped and shared again by the person: that is a new start.
        t.paused = true
        sup.apply([t])
        t.paused = false
        sup.apply([t])
        waitUntil(5, "shared again") { said().count == 5 }
        XCTAssertEqual(said().last?.kind, .shared)
    }

    func testSleepAndWake() {
        sup = makeSupervisor { $0.backoff = Backoff(steps: [30]) }
        fake.setMode("drop")
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "dropped") {
            if case .waiting? = state(t.id) { return true }
            return false
        }
        sup.willSleep()
        XCTAssertEqual(state(t.id), .offline)
        fake.setMode("ok")
        sup.didWake()
        waitUntil(3, "up after wake") { state(t.id)?.isUp == true }
    }

    func testNoticeWhenBackAfterLongDown() {
        sup = makeSupervisor { $0.longDown = 0.3; $0.backoff = Backoff(steps: [0.6]) }
        let t = tunnel()
        sup.apply([t])
        waitUntil(5, "up") { state(t.id)?.isUp == true }
        kill(sup.info(t.id)!.pid!, SIGTERM)
        waitUntil(5, "back up with notice") {
            lock.lock(); defer { lock.unlock() }
            return notices.contains { $0.title.contains("back up") }
        }
    }

    func testTestConnection() {
        sup = makeSupervisor()
        fake.setMode("test")
        let t = tunnel()
        let done = expectation(description: "tested")
        sup.testConnection(t) { ok, msg in
            XCTAssertTrue(ok, msg)
            XCTAssertTrue(msg.contains("Logged in"))
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertTrue(fake.calls[0].hasSuffix("-- server.test true"))
        XCTAssertFalse(fake.calls[0].contains(" -N "))

        fake.setMode("refuse")
        let failed = expectation(description: "refused")
        sup.testConnection(t) { ok, msg in
            XCTAssertFalse(ok)
            XCTAssertEqual(msg, Wording.refusedStop)
            failed.fulfill()
        }
        wait(for: [failed], timeout: 5)
    }

    func testMissingKeyFailsWithoutContactingServer() {
        sup = makeSupervisor()
        var t = tunnel()
        t.keyPath = "/nonexistent/key"
        sup.apply([t])
        waitUntil(3, "failed") { state(t.id)?.isFailed == true }
        XCTAssertTrue(fake.calls.isEmpty)
    }
}

final class ControlSocketTests: XCTestCase {
    func testListPauseResumeOverSocket() throws {
        let fake = try FakeSSH()
        let dir = fake.dir.appendingPathComponent("home")
        var p = Policy()
        p.killGrace = 0.3
        let sup = Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false))
        defer { sup.shutdown() }
        let store = TunnelStore(url: dir.appendingPathComponent("tunnels.json"))
        try store.save([Tunnel(name: "Cloud web", host: "server.test", user: "me", keyPath: fake.makeKey(), forwards: [.local(9443, 9443)])])
        let manager = TunnelManager(store: store, supervisor: sup)
        manager.start()

        // macOS limits a Unix socket path to 104 bytes and the temporary
        // folder is too deep for that, so the socket goes in /tmp.
        let path = "/tmp/tunnels-test-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(path) }
        let server = ControlServer(path: path, handler: manager.handle)
        try server.start()
        defer { server.stop() }
        XCTAssertThrowsError(try ControlServer(path: path) { _ in ControlResponse(ok: true) }.start(), "second app instance")

        let client = ControlClient(path: path)
        waitUntil(5, "up") { manager.summaries().first?.status.hasPrefix("Up for") == true }
        var r = try client.send(ControlRequest(command: "list"))
        XCTAssertTrue(r.ok)
        XCTAssertEqual(r.tunnels?.first?.name, "Cloud web")
        XCTAssertEqual(r.tunnels?.first?.description, "me@server.test: Forward local port 9443 to the server's port 9443")

        r = try client.send(ControlRequest(command: "pause", name: "cloud web"))
        XCTAssertEqual(r.message, "Paused Cloud web.")
        XCTAssertTrue(store.load().tunnels[0].paused, "saved")
        XCTAssertEqual(manager.summaries().first?.status, "Paused")

        r = try client.send(ControlRequest(command: "resume", name: "cloud"))
        XCTAssertTrue(r.ok)
        XCTAssertFalse(store.load().tunnels[0].paused)

        r = try client.send(ControlRequest(command: "pause", name: "nope"))
        XCTAssertFalse(r.ok)
        XCTAssertTrue(r.message!.contains("No tunnel"))

        server.stop()
        XCTAssertThrowsError(try client.send(ControlRequest(command: "list")))
    }
}

extension ControlResponse {
    init(ok: Bool) { self.init(ok: ok, message: nil, tunnels: nil) }
}
