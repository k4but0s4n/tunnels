import XCTest
@testable import TunnelsCore

final class EncryptionRulesTests: XCTestCase {
    private func count(_ a: [String]) -> Int { a.joined(separator: " ").components(separatedBy: "KexAlgorithms=").count - 1 }

    func testOnlyTheFirstHopIsAsked() {
        var b = SSHCommandBuilder(controlDirectory: "/tmp/cm")
        var t = Tunnel(name: "a", host: "A.example.com", user: "me", keyPath: "k", forwards: [])
        XCTAssertEqual(count(b.arguments(for: t)), 0)
        let rules = EncryptionRules(servers: ["a.example.com:22"])
        b.postQuantum = { rules.requires($0) }
        XCTAssertTrue(b.arguments(for: t).contains { $0.hasPrefix("KexAlgorithms=mlkem768x25519-sha256") })
        XCTAssertEqual(count(b.interactiveArguments(for: t, reuse: nil)), 1)
        // Over a connection that is there already, nothing is agreed on.
        XCTAssertEqual(count(b.interactiveArguments(for: t, reuse: "/tmp/x")), 0)
        XCTAssertEqual(count(b.arguments(for: t, mode: .test, overConnection: true)), 0)
        t.viaJumps = [JumpHost(host: "hop1", user: "me", keyPath: "k")]
        t.jump = JumpHost(host: "hop2", user: "me", keyPath: "k")
        for a in [b.arguments(for: t), b.interactiveArguments(for: t, reuse: nil)] {
            XCTAssertEqual(count(a), 1)
            let way = a.first { $0.hasPrefix("ProxyCommand=") }!
            XCTAssertTrue(way.range(of: "KexAlgorithms=")!.lowerBound < way.range(of: "hop1")!.lowerBound)
        }
        t.host = "b.example.com"
        XCTAssertEqual(count(b.arguments(for: t)), 0)
    }

    /// A connection that was opened before it was required is never used:
    /// it is under another name.
    func testAnOlderConnectionIsNotFound() {
        let before = SSHCommandBuilder(controlDirectory: "/tmp/cm")
        var after = before
        let t = Tunnel(name: "a", host: "a.example.com", user: "me", keyPath: "k", forwards: [])
        let other = Tunnel(name: "b", host: "b.example.com", user: "me", keyPath: "k", forwards: [])
        let rules = EncryptionRules(servers: ["a.example.com:22"])
        after.postQuantum = { rules.requires($0) }
        XCTAssertNotEqual(before.controlPath(for: t), after.controlPath(for: t))
        XCTAssertNotEqual(before.terminalControlPath(for: t), after.terminalControlPath(for: t))
        // No longer than before: a socket's path has a limit.
        XCTAssertEqual(before.controlPath(for: t)?.count, after.controlPath(for: t)?.count)
        XCTAssertEqual(before.controlPath(for: other), after.controlPath(for: other))
        XCTAssertEqual(before.terminalControlPath(for: other), after.terminalControlPath(for: other))
        XCTAssertTrue(after.arguments(for: t).contains(SSHCommandBuilder.controlPathOption(after.controlPath(for: t)!)))
    }

    func testTheFile() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: u) }
        XCTAssertEqual(EncryptionRules.load(u), EncryptionRules())
        var r = EncryptionRules()
        r.set(true, host: "B.example.com", port: 2222)
        try r.save(u)
        XCTAssertTrue(EncryptionRules.load(u).requires(host: "b.example.com", port: 2222))
        XCTAssertFalse(EncryptionRules.load(u).requires(host: "b.example.com", port: 22))
        try Data("{".utf8).write(to: u)
        XCTAssertTrue(EncryptionRules.load(u).all, "asked for once, so not dropped")
        XCTAssertEqual(EncryptionRules.methods("curve25519-sha256\nmlkem768nistp256-sha256\nsntrup761x25519-sha512\nmlkem768x25519-sha256\n"), ["mlkem768x25519-sha256", "mlkem768nistp256-sha256"])
    }

    func testTheReasonStopsAtOnce() {
        let no = FailureClassifier.classify(lines: ["Unable to negotiate with 192.0.2.1 port 22: no matching key exchange method found. Their offer: curve25519-sha256"], authenticated: false, exitCode: 255)
        XCTAssertEqual(no, .noEncryption(here: false))
        XCTAssertTrue(no.isFatal)
        XCTAssertEqual(FailureClassifier.classify(lines: ["command-line line 0: Bad SSH2 KexAlgorithms 'mlkem768x25519-sha256'."], authenticated: false, exitCode: 255), .noEncryption(here: true))
    }

    func testWhatASessionSays() {
        let no = ["Unable to negotiate with 192.0.2.1 port 22: no matching key exchange method found. Their offer: curve25519-sha256", ""]
        XCTAssertEqual(EncryptionStop.find(lines: no, required: true), .server)
        XCTAssertEqual(EncryptionStop.find(lines: no, required: false), .server)
        XCTAssertEqual(EncryptionStop.find(lines: ["", " "], required: true), .unsaid)
        XCTAssertNil(EncryptionStop.find(lines: [""], required: false, checked: .classical))
        XCTAssertEqual(EncryptionStop.find(lines: [], required: true, checked: .classical), .server)
        XCTAssertEqual(EncryptionStop.find(lines: [], required: true, checked: .standard), .unsaid)
        XCTAssertNil(EncryptionStop.find(lines: ["me@192.0.2.1: Permission denied (publickey)."], required: true))
        XCTAssertEqual(LoginTrouble.of(no, byPassword: false), .encryption)
    }

    func testNewKeyTypes() {
        XCTAssertEqual(KeyFacts.named("ssh-mldsa44-ed25519"), "ML-DSA with Ed25519")
        XCTAssertFalse(KeyFacts(publicKey: "ssh-mldsa44-ed25519 AAAA").isWeak)
        XCTAssertTrue(KeyScript.isTooOld("OpenSSH_10.5p1", for: KeyFacts(publicKey: "ssh-mldsa44-ed25519 AAAA")))
        XCTAssertFalse(KeyScript.isTooOld("OpenSSH_10.6p2", for: KeyFacts(publicKey: "ssh-mldsa44-ed25519 AAAA")))
    }
}
