import XCTest
@testable import TunnelsCore
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// Network rules and on-demand tunnels, with the real supervisor, a fake ssh
/// and real sockets.
final class SmartConnectTests: XCTestCase {
    var fake: FakeSSH!
    var sup: Supervisor!

    override func setUpWithError() throws {
        fake = try FakeSSH()
    }

    override func tearDown() {
        sup?.shutdown()
        sup = nil
    }

    func makeSupervisor(_ tweak: (inout Policy) -> Void = { _ in }) -> Supervisor {
        var p = Policy()
        p.backoff = Backoff(steps: [0.2, 0.4])
        p.upGrace = 5
        p.killGrace = 0.3
        p.idleMinute = 0.5
        p.idleCheckEvery = 0.1
        tweak(&p)
        return Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false))
    }

    func freePort() -> Int { DemandRelay.freeInnerPort()! }

    func tunnel(port: Int, rule: NetworkRule? = nil, onDemand: OnDemand? = nil) -> Tunnel {
        Tunnel(name: "web", host: "server.test", user: "me", keyPath: fake.makeKey(), forwards: [.local(port, 80)],
               networkRule: rule, onDemand: onDemand)
    }

    func state(_ id: UUID) -> TunnelState? { sup.info(id)?.state }

    // MARK: Network rules

    func testRuleText() {
        XCTAssertEqual(NetworkRule.parse("only Home, Studio"), NetworkRule(mode: .onlyOn, networks: ["Home", "Studio"]))
        XCTAssertEqual(NetworkRule.parse("Home"), NetworkRule(mode: .onlyOn, networks: ["Home"]))
        XCTAssertEqual(NetworkRule.parse("NOT Cafe Wi-Fi"), NetworkRule(mode: .notOn, networks: ["Cafe Wi-Fi"]))
        XCTAssertNil(NetworkRule.parse(""))
        XCTAssertNil(NetworkRule.parse("any"))
        XCTAssertNil(NetworkRule.parse("not  , "))
        let r = NetworkRule(mode: .notOn, networks: ["A", "B"])
        XCTAssertEqual(NetworkRule.parse(r.text), r)
    }

    func testRuleAllows() {
        let only = NetworkRule(mode: .onlyOn, networks: ["Home", " Studio ", ""])
        XCTAssertEqual(only.networks, ["Home", "Studio"])
        XCTAssertTrue(only.allows("Home"))
        XCTAssertFalse(only.allows("home"), "Wi-Fi names are compared exactly")
        XCTAssertFalse(only.allows(nil), "wired or unknown is not on the list")
        let not = NetworkRule(mode: .notOn, networks: ["Office"])
        XCTAssertFalse(not.allows("Office"))
        XCTAssertTrue(not.allows("Home"))
        XCTAssertTrue(not.allows(nil))
    }

    func testOldFilesAndRoundTrip() throws {
        var t = tunnel(port: 1)
        t.networkRule = NetworkRule(mode: .notOn, networks: ["Office"])
        t.onDemand = OnDemand(idleMinutes: 0)
        XCTAssertEqual(t.onDemand?.idleMinutes, 1, "at least a minute")
        let back = try TunnelStore.decode(TunnelStore.encode([t]))
        XCTAssertEqual(back.first?.networkRule, t.networkRule)
        XCTAssertEqual(back.first?.onDemand, t.onDemand)
        var moved = t
        moved.networkRule = nil
        XCTAssertEqual(t.configurationOnly, moved.configurationOnly, "a rule change never restarts ssh by itself")
    }

    func testHeldOnOtherNetworksAndStartsOnTheRightOne() {
        sup = makeSupervisor()
        let t = tunnel(port: freePort(), rule: NetworkRule(mode: .onlyOn, networks: ["Home"]))
        sup.setNetworkName("Cafe")
        sup.apply([t])
        waitUntil(2, "held") { state(t.id) == .standby(.network) }
        XCTAssertTrue(fake.calls.isEmpty, "nothing logs in on the wrong network")

        sup.setNetworkName("Home")
        waitUntil(3, "up at home") { state(t.id)?.isUp == true }
        XCTAssertEqual(fake.calls.count, 1)

        sup.setNetworkName("Cafe")
        waitUntil(2, "held again") { state(t.id) == .standby(.network) }
        waitUntil(2, "ssh stopped") { !fake.callPIDs.contains(where: isAlive) }
    }

    func testChangingTheRuleAppliesAtOnce() {
        sup = makeSupervisor()
        var t = tunnel(port: freePort())
        sup.setNetworkName("Office")
        sup.apply([t])
        waitUntil(3, "up") { state(t.id)?.isUp == true }
        t.networkRule = NetworkRule(mode: .notOn, networks: ["Office"])
        sup.apply([t])
        waitUntil(2, "held") { state(t.id) == .standby(.network) }
        t.networkRule = nil
        sup.apply([t])
        waitUntil(3, "up again") { state(t.id)?.isUp == true }
    }

    func testValidation() {
        var t = tunnel(port: 18_001)
        t.networkRule = NetworkRule(mode: .onlyOn, networks: [])
        XCTAssertTrue(TunnelValidator.validate(t, checkSystem: false).contains { $0.message.contains("Wi-Fi name") })
        t.networkRule = nil
        t.onDemand = OnDemand()
        t.healthCheck = HealthCheck(kind: .port, port: 18_001)
        XCTAssertTrue(TunnelValidator.validate(t, checkSystem: false).contains { $0.message.contains("on-demand") })
        t.healthCheck = nil
        t.forwards = [.remote(8080, 3000)]
        XCTAssertTrue(TunnelValidator.validate(t, checkSystem: false).contains { !$0.isWarning && $0.message.contains("On demand") })
        t.forwards = [.local(18_001, 80), .remote(8080, 3000)]
        let p = TunnelValidator.validate(t, checkSystem: false)
        XCTAssertTrue(p.allSatisfy(\.isWarning), "\(p)")
    }

    // MARK: On demand

    func testOnDemandWaitsThenConnectsCarriesBytesAndStopsWhenIdle() throws {
        fake.setMode("echo")
        sup = makeSupervisor()
        let port = freePort()
        let t = tunnel(port: port, onDemand: OnDemand(idleMinutes: 1)) // 0.5 s here
        sup.apply([t])
        waitUntil(2, "standing by") { state(t.id) == .standby(.onDemand) }
        XCTAssertTrue(fake.calls.isEmpty, "no login until something uses it")
        XCTAssertFalse(TunnelValidator.isLocalPortFree(port), "Tunnels holds the port itself")

        let reply = try roundTrip(port: port, "hello\n")
        XCTAssertEqual(reply, "echo: hello\n")
        XCTAssertEqual(fake.calls.count, 1)
        XCTAssertFalse(fake.calls[0].contains("-L \(port):"), "ssh forwards from an inner port")
        XCTAssertTrue(state(t.id)?.isUp == true)

        // Closed, and unused for longer than the idle time: ssh goes, the
        // port stays held.
        waitUntil(4, "idle") { state(t.id) == .standby(.onDemand) }
        waitUntil(2, "ssh stopped") { !fake.callPIDs.contains(where: isAlive) }
        XCTAssertFalse(TunnelValidator.isLocalPortFree(port))

        // Used again: one more login.
        XCTAssertEqual(try roundTrip(port: port, "again\n"), "echo: again\n")
        XCTAssertEqual(fake.calls.count, 2)
    }

    func testAnOpenConnectionKeepsItUp() throws {
        fake.setMode("echo")
        sup = makeSupervisor()
        let port = freePort()
        let t = tunnel(port: port, onDemand: OnDemand(idleMinutes: 1))
        sup.apply([t])
        waitUntil(2, "standing by") { state(t.id) == .standby(.onDemand) }
        let fd = try connectTo(port)
        defer { _ = DemandRelay.closeFD(fd) }
        XCTAssertEqual(try exchange(fd, "one\n"), "echo: one\n")
        Thread.sleep(forTimeInterval: 1.5) // three idle times
        XCTAssertTrue(state(t.id)?.isUp == true, "a connection is still open")
        XCTAssertEqual(sup.info(t.id)?.connections, 1)
        XCTAssertEqual(try exchange(fd, "two\n"), "echo: two\n")
    }

    func testPauseFreesThePortAndResumeHoldsItAgain() {
        sup = makeSupervisor()
        let port = freePort()
        var t = tunnel(port: port, onDemand: OnDemand())
        sup.apply([t])
        waitUntil(2, "standing by") { state(t.id) == .standby(.onDemand) }
        t.paused = true
        sup.apply([t])
        waitUntil(2, "paused") { state(t.id) == .paused }
        waitUntil(2, "port free") { TunnelValidator.isLocalPortFree(port) }
        t.paused = false
        sup.apply([t])
        waitUntil(2, "standing by again") { state(t.id) == .standby(.onDemand) }
        XCTAssertFalse(TunnelValidator.isLocalPortFree(port))
        sup.apply([])
        waitUntil(2, "removed frees the port") { TunnelValidator.isLocalPortFree(port) }
    }

    func testReconnectConnectsAnOnDemandTunnelNow() {
        sup = makeSupervisor()
        let t = tunnel(port: freePort(), onDemand: OnDemand(idleMinutes: 10))
        sup.apply([t])
        waitUntil(2, "standing by") { state(t.id) == .standby(.onDemand) }
        sup.reconnect(t.id)
        waitUntil(3, "up") { state(t.id)?.isUp == true }
    }

    func testSummaryWords() {
        var t = tunnel(port: 1)
        XCTAssertNil(Wording.modeLine(t))
        t.onDemand = OnDemand(idleMinutes: 5)
        t.networkRule = NetworkRule(mode: .onlyOn, networks: ["Home", "Studio"])
        XCTAssertEqual(Wording.modeLine(t), "On demand, stops after 5 min unused · Only on Home, Studio")
        XCTAssertEqual(Wording.statusLine(.standby(.onDemand)), "Ready · connects when used")
        XCTAssertEqual(TunnelState.standby(.network).key, "standby")
        XCTAssertEqual(UptimeLog.kind(.standby(.onDemand)), "paused", "standing by is not downtime")
        XCTAssertEqual(OverallState.from([.standby(.onDemand), .up(since: Date())]), .allUp)
    }

    // MARK: Sockets

    func connectTo(_ port: Int) throws -> Int32 {
        guard let fd = DemandRelay.connectLocal(port: port) else { throw NSError(domain: "connect", code: 1) }
        var tv = timeval(tv_sec: 8, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    func exchange(_ fd: Int32, _ text: String) throws -> String {
        let bytes = Array(text.utf8)
        _ = bytes.withUnsafeBytes { send(fd, $0.baseAddress!, bytes.count, 0) }
        var out = [UInt8]()
        var buf = [UInt8](repeating: 0, count: 256)
        while !out.contains(0x0A) {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            out += buf[0..<n]
        }
        return String(decoding: out, as: UTF8.self)
    }

    func roundTrip(port: Int, _ text: String) throws -> String {
        let fd = try connectTo(port)
        defer { _ = DemandRelay.closeFD(fd) }
        return try exchange(fd, text)
    }
}

final class WiFiNameTests: XCTestCase {
    func testParsers() {
        XCTAssertEqual(WiFiName.fromNmcli("no:Neighbour\nyes:Home\\:5G\nno:\n"), "Home:5G")
        XCTAssertNil(WiFiName.fromNmcli("no:Neighbour\n"))
        XCTAssertEqual(WiFiName.fromIwDev("phy#0\n\tInterface wlan0\n\t\tssid Studio Net\n\t\ttype managed\n"), "Studio Net")
        XCTAssertNil(WiFiName.fromIwDev("phy#0\n\tInterface wlan0\n"))
    }
}
