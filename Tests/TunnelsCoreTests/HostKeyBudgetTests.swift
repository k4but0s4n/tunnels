import Foundation
import XCTest
@testable import TunnelsCore

/// Reading a server's host key (ssh-keyscan) counts against the same
/// 3-in-10-minutes budget as a login.
final class HostKeyBudgetTests: XCTestCase {
    /// When the login limit doesn't allow asking again, a key that was just
    /// read can still be shown.
    func testAKeyIsKeptForTenMinutes() {
        let key = ScannedHostKey(line: "kept.example ssh-ed25519 AAAA", type: "ssh-ed25519", fingerprint: "SHA256:abc"), t = Date()
        HostKeys.remember([key], host: "kept.example", port: 22, at: t)
        HostKeys.remember([], host: "kept.example", port: 22, at: t)
        XCTAssertEqual(HostKeys.lastRead(host: "kept.example", port: 22, now: t.addingTimeInterval(599)).map(\.fingerprint), ["SHA256:abc"])
        XCTAssertTrue(HostKeys.lastRead(host: "kept.example", port: 22, now: t.addingTimeInterval(600)).isEmpty)
        XCTAssertTrue(HostKeys.lastRead(host: "kept.example", port: 2222, now: t).isEmpty)
    }

    /// A Pi-hole answers 0.0.0.0 for a name it blocks.
    func testANameThatTheNetworkBlocks() {
        for a in [["0.0.0.0"], ["::", "0.0.0.0"]] { XCTAssertTrue(TunnelValidator.leadNowhere(a)) }
        for a in [[], ["192.0.2.7"], ["::", "192.0.2.7"], ["127.0.0.1"]] { XCTAssertFalse(TunnelValidator.leadNowhere(a)) }
        for h in ["localhost", "0.0.0.0", "::"] { XCTAssertFalse(TunnelValidator.isBlockedByDNS(h)) }
        XCTAssertTrue(Wording.noHostKey("nas", host: "localhost").hasPrefix("nas did not answer"))
    }

    func testReserveConnectionSharesTheLoginLimit() {
        var clock = Date(timeIntervalSince1970: 1_000_000)
        let s = Supervisor(now: { clock })
        let server = ServerKey(host: "Example.net", port: 22)

        XCTAssertNil(s.reserveConnection(to: [server]))
        XCTAssertNil(s.reserveConnection(to: [server]))
        XCTAssertNil(s.reserveConnection(to: [server]))
        let budget = s.loginBudget(for: server)
        XCTAssertEqual(budget.used, 3)
        XCTAssertEqual(budget.limit, 3)
        XCTAssertEqual(budget.freesAt, clock.addingTimeInterval(600))

        // A fourth is refused until the first leaves the 10-minute window.
        XCTAssertEqual(s.reserveConnection(to: [server]), clock.addingTimeInterval(600))
        XCTAssertEqual(s.loginBudget(for: server).used, 3)

        clock = clock.addingTimeInterval(600)
        XCTAssertNil(s.reserveConnection(to: [ServerKey(host: "example.net", port: 22)]))
    }

    func testOtherServersHaveTheirOwnBudget() {
        let s = Supervisor()
        for _ in 0..<3 { XCTAssertNil(s.reserveConnection(to: [ServerKey(host: "a.example.com", port: 22)])) }
        XCTAssertNotNil(s.reserveConnection(to: [ServerKey(host: "a.example.com", port: 22)]))
        XCTAssertNil(s.reserveConnection(to: [ServerKey(host: "a.example.com", port: 2222)]))
        XCTAssertEqual(s.loginBudget(for: ServerKey(host: "b.example.com", port: 22)).used, 0)
    }
}

final class HostKeysTests: XCTestCase {
    func testNamesAndGrouping() {
        XCTAssertEqual(HostKeys.knownHostsName(host: "a.example", port: 22), "a.example")
        XCTAssertEqual(HostKeys.knownHostsName(host: "a.example", port: 2222), "[a.example]:2222")
        XCTAssertEqual(HostKeys.grouped("SHA256:abcdefghij"), "SHA256: abcd efgh ij")
        XCTAssertEqual(HostKeys.fingerprints(in: "# Host a found: line 3\n256 SHA256:xyz a (ED25519)\n"), ["SHA256:xyz"])
    }

    #if os(macOS)
    /// Adds a key only for a server that has none, and never replaces one.
    func testTrustAddsOnceAndNeverReplaces() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("known_hosts").path
        // A throwaway key, written as a known_hosts line.
        let keyPath = dir.appendingPathComponent("k").path
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let gen = Process()
        gen.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        gen.arguments = ["-q", "-t", "ed25519", "-N", "", "-f", keyPath]
        try gen.run(); gen.waitUntilExit()
        let pub = try String(contentsOfFile: keyPath + ".pub", encoding: .utf8).split(separator: " ")
        let line = "[test.invalid]:2222 \(pub[0]) \(pub[1])"
        let key = ScannedHostKey(line: line, type: String(pub[0]), fingerprint: "SHA256:x")

        XCTAssertTrue(HostKeys.knownFingerprints(host: "test.invalid", port: 2222, file: file).isEmpty)
        try HostKeys.trust(key, host: "test.invalid", port: 2222, file: file)
        XCTAssertEqual(HostKeys.knownFingerprints(host: "test.invalid", port: 2222, file: file).count, 1)
        XCTAssertThrowsError(try HostKeys.trust(key, host: "test.invalid", port: 2222, file: file))
        let mode = try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }
    #endif
}

final class ShortFailureTests: XCTestCase {
    func testFirstSentenceKeepsPathsWhole() {
        XCTAssertEqual(Wording.shortFailure(Wording.keyMissing("/Users/me/.ssh/id_ed25519")),
                       "the key file /Users/me/.ssh/id_ed25519 is missing or cannot be read")
        XCTAssertEqual(Wording.shortFailure(Wording.refusedStop), "the server refused the key")
        XCTAssertEqual(Wording.shortFailure("The connection dropped."), "the connection dropped")
    }
}
