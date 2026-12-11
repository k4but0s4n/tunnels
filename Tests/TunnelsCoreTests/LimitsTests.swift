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
        let jump = ServerKey(host: "bastion", port: 22)
        for i in 0..<3 { l.record([ServerKey(host: "a", port: 22), jump], at: t0.addingTimeInterval(Double(i))) }
        XCTAssertFalse(l.allows([ServerKey(host: "b", port: 22), jump], now: t0.addingTimeInterval(5)))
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
}
