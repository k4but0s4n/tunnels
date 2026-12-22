import XCTest
@testable import TunnelsCore

final class LimitsTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)
    let server = ServerKey(host: "Server.Example", port: 22)

    func testBackoffWaits() {
        let b = Backoff.standard
        XCTAssertEqual((0..<9).map { b.delay(forRetry: $0) }, [5, 15, 30, 60, 120, 180, 180, 180, 180])
    }

    func testNoMoreThanThreeAttemptsInTenMinutes() {
        var l = LoginLimiter()
        for i in 0..<3 {
            let at = t0.addingTimeInterval(Double(i) * 10)
            XCTAssertTrue(l.allows([server], now: at))
            l.record([server], at: at)
        }
        XCTAssertFalse(l.allows([server], now: t0.addingTimeInterval(30)))
        XCTAssertEqual(l.nextAllowed([server], now: t0.addingTimeInterval(30)), t0.addingTimeInterval(600))
        XCTAssertFalse(l.allows([server], now: t0.addingTimeInterval(599)))
        XCTAssertTrue(l.allows([server], now: t0.addingTimeInterval(600)))
    }

    func testSlidingWindowNeverExceedsThree() {
        // Simulate a client that tries as soon as it is allowed, for an hour.
        var l = LoginLimiter()
        var now = t0
        var sent: [Date] = []
        while now < t0.addingTimeInterval(3600) {
            let next = l.nextAllowed([server], now: now)
            now = max(now.addingTimeInterval(1), next)
            l.record([server], at: now)
            sent.append(now)
        }
        for d in sent {
            let inWindow = sent.filter { $0 >= d && $0 < d.addingTimeInterval(600) }.count
            XCTAssertLessThanOrEqual(inWindow, 3)
        }
    }

    func testServerKeyIgnoresCaseAndSharesBudget() {
        var l = LoginLimiter()
        l.record([ServerKey(host: "server.example", port: 22)], at: t0)
        l.record([ServerKey(host: "SERVER.example", port: 22)], at: t0)
        l.record([server], at: t0)
        XCTAssertFalse(l.allows([server], now: t0.addingTimeInterval(1)))
        // Another port is another sshd.
        XCTAssertTrue(l.allows([ServerKey(host: "server.example", port: 2222)], now: t0.addingTimeInterval(1)))
    }

    func testJumpHostCountsForBothServers() {
        var l = LoginLimiter()
        let jump = ServerKey(host: "bastion.example.com", port: 22)
        for i in 0..<3 { l.record([ServerKey(host: "a.example.com", port: 22), jump], at: t0.addingTimeInterval(Double(i))) }
        XCTAssertFalse(l.allows([ServerKey(host: "b.example.com", port: 22), jump], now: t0.addingTimeInterval(5)))
    }

    func testRefund() {
        var l = LoginLimiter()
        for i in 0..<3 { l.record([server], at: t0.addingTimeInterval(Double(i))) }
        l.refund([server], at: t0.addingTimeInterval(2))
        XCTAssertTrue(l.allows([server], now: t0.addingTimeInterval(3)))
        XCTAssertEqual(l.count(for: server, now: t0.addingTimeInterval(3)), 2)
    }

    func testTwoLoginFailuresStop() {
        var c = LoginFailureCounter()
        XCTAssertFalse(c.record(at: t0))
        XCTAssertTrue(c.record(at: t0.addingTimeInterval(60)))
    }

    func testLoginFailuresFarApartDoNotStop() {
        var c = LoginFailureCounter()
        XCTAssertFalse(c.record(at: t0))
        XCTAssertFalse(c.record(at: t0.addingTimeInterval(601)))
        c.reset()
        XCTAssertEqual(c.count, 0)
    }

    // MARK: Servers on this Mac's own network

    func testPrivateServersAreRecognisedByNameAlone() {
        for h in ["10.0.1.195", "192.168.1.4", "172.16.0.9", "172.31.255.1", "127.0.0.1", "169.254.3.3",
                  "100.101.102.103", "localhost", "nas", "wazuh.outcall.lab", "dev-core.lab.internal",
                  "printer.local", "pi.lan", "box.home.arpa", "fd12:3456::1", "fe80::1", "[fd00::2]", "::1",
                  "Hermes.LAB."] {
            XCTAssertTrue(ServerKey(host: h, port: 22).isPrivate, h)
        }
        for h in ["192.241.139.139", "8.8.8.8", "172.32.0.1", "100.128.0.1", "github.com", "example.labs.io",
                  "lab.example.com", "2001:db8::1", "10.0.0", "300.1.1.1"] {
            XCTAssertFalse(ServerKey(host: h, port: 22).isPrivate, h)
        }
    }

    func testPrivateServersGetTheLooserLimit() {
        var l = LoginLimiter(maxAttempts: 3, privateMaxAttempts: 10, window: 600)
        let lab = ServerKey(host: "wazuh.outcall.lab", port: 22)
        let cloud = ServerKey(host: "192.241.139.139", port: 22)
        let t0 = Date(timeIntervalSince1970: 1_000)
        for i in 0..<3 { l.record([lab, cloud], at: t0.addingTimeInterval(Double(i))) }
        let now = t0.addingTimeInterval(5)
        XCTAssertTrue(l.allows([lab], now: now), "3 of 10 used on the lab server")
        XCTAssertFalse(l.allows([cloud], now: now), "3 of 3 used on the public one")
        XCTAssertFalse(l.allows([lab, cloud], now: now), "a route through both waits for the stricter one")
        XCTAssertEqual(l.limit(for: [lab, cloud], now: now), 3)
        for i in 3..<10 { l.record([lab], at: t0.addingTimeInterval(Double(i))) }
        XCTAssertFalse(l.allows([lab], now: t0.addingTimeInterval(20)))
        XCTAssertEqual(l.limit(for: [lab], now: t0.addingTimeInterval(20)), 10)
        XCTAssertEqual(l.nextAllowed([lab], now: t0.addingTimeInterval(20)), t0.addingTimeInterval(600))
    }

    func testThePrivateLimitIsNeverStricter() {
        XCTAssertEqual(LoginLimiter(maxAttempts: 3, privateMaxAttempts: 1, window: 600)
            .limit(for: ServerKey(host: "nas", port: 22)), 3)
    }

    func testTheWaitNamesTheLimitThatApplies() {
        let now = Date(timeIntervalSince1970: 0)
        let text = Wording.loginLimitWait(now.addingTimeInterval(540), now: now,
                                          servers: [ServerKey(host: "wazuh.outcall.lab", port: 22)], limit: 10)
        XCTAssertTrue(text.contains("10 logins to wazuh.outcall.lab"), text)
    }
}
