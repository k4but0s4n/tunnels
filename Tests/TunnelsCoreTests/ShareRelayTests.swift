import XCTest
@testable import TunnelsCore

final class ShareRelayTests: XCTestCase {
    let relay = ShareRelay.localhostRun

    func testFindsTheAddressOnlyOnTheRelaysDomains() {
        XCTAssertEqual(relay.url(in: "4f2a9c.lhr.life tunneled with tls termination, https://4f2a9c.lhr.life"),
                       "https://4f2a9c.lhr.life")
        XCTAssertEqual(relay.url(in: #"{"address":"https://ab12.lhr.pro/","event":"tcpip-forward"}"#), "https://ab12.lhr.pro")
        XCTAssertEqual(relay.url(in: "see https://localhost.run/docs, then https://x.lhr.life."), "https://x.lhr.life")
        XCTAssertNil(relay.url(in: "Connect to https://admin.localhost.run/ for an account"))
        XCTAssertNil(relay.url(in: "https://evil.example/lhr.life"), "the domain must be the host, not the path")
        XCTAssertNil(relay.url(in: "https://lhr.life.evil.example"))
        XCTAssertNil(relay.url(in: "http://plain.lhr.life"), "only https addresses")
        XCTAssertNil(relay.url(in: "Authenticated to localhost.run ([1.2.3.4]:22) using \"publickey\"."))
    }

    func testNamed() {
        XCTAssertEqual(ShareRelay.named("localhost.run"), relay)
        XCTAssertEqual(ShareRelay.named("LOCALHOST.RUN"), relay)
        XCTAssertNil(ShareRelay.named("other.example"))
        XCTAssertNil(ShareRelay.named(nil))
    }

    func testMakeUsesTheRelayAndItsOwnKey() {
        let at = Date(timeIntervalSince1970: 1_000_000)
        let t = Share.make(relay: relay, localPort: 3000, keyPath: "/tunnels/relay_ed25519", stopsAt: at)
        XCTAssertEqual(t.name, "Share :3000")
        XCTAssertEqual([t.host, t.user, t.keyPath], ["localhost.run", "tunnels", "/tunnels/relay_ed25519"])
        XCTAssertEqual(t.port, 22)
        XCTAssertEqual(t.shareRelay, "localhost.run")
        XCTAssertEqual(t.stopsAt, at)
        XCTAssertNil(t.publicURL, "the relay picks the address")
        XCTAssertEqual(t.forwards.map { SSHCommandBuilder.forwardArgument($0) }, [["-R", "80:localhost:3000"]])
        XCTAssertTrue(TunnelValidator.validate(t, checkSystem: false).isEmpty)
    }

    func testArgumentsKeepASessionButNoTerminal() {
        let b = SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false)
        let share = Share.make(relay: relay, localPort: 3000, keyPath: "/k")
        let a = b.arguments(for: share)
        XCTAssertEqual(a.first, "-T")
        XCTAssertFalse(a.contains("-N"))
        XCTAssertEqual(Array(a.suffix(2)), ["--", "localhost.run"], "no command is run on the relay")
        for o in SSHCommandBuilder.requiredOptions { XCTAssertTrue(a.contains(o), o) }
        XCTAssertTrue(a.contains("StrictHostKeyChecking=yes"))
        XCTAssertEqual(a.filter { $0 == "-i" }.count, 1, "one key only")

        var plain = share
        plain.shareRelay = nil
        XCTAssertEqual(b.arguments(for: plain).first, "-N")
        XCTAssertEqual(b.arguments(for: share, mode: .test).last, "true", "a test is the same as for any server")
    }

    func testSavedAndReadBack() throws {
        let t = Share.make(relay: relay, localPort: 8080, keyPath: "/k", name: "Demo")
        let back = try JSONDecoder().decode(Tunnel.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back, t)
        XCTAssertEqual(back.shareRelay, "localhost.run")
        let old = try JSONDecoder().decode(Tunnel.self, from: Data(#"{"host":"h","user":"u"}"#.utf8))
        XCTAssertNil(old.shareRelay, "files from older versions read fine")
    }

    func testValidation() {
        var t = Share.make(relay: relay, localPort: 3000, keyPath: "/k")
        t.forwards.append(.local(9000, 9000))
        XCTAssertTrue(TunnelValidator.validate(t, checkSystem: false).contains { $0.message.contains("exactly one reverse forward") })
        t = Share.make(relay: relay, localPort: 3000, keyPath: "/k")
        t.shareRelay = "nope.example"
        XCTAssertTrue(TunnelValidator.validate(t, checkSystem: false).contains { $0.message.contains("not a relay") })
    }

    func testEnsureKeyMakesOneEd25519KeyOnce() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/ssh-keygen") else { throw XCTSkip("no ssh-keygen") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("relaykey-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("relay_ed25519").path
        XCTAssertEqual(try ShareRelay.ensureKey(at: path), path)
        let pub = try String(contentsOfFile: path + ".pub", encoding: .utf8)
        XCTAssertTrue(pub.hasPrefix("ssh-ed25519 "))
        let first = try Data(contentsOf: URL(fileURLWithPath: path))
        try ShareRelay.ensureKey(at: path)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), first, "an existing key is kept")
    }

    func testAFailedKeygenSaysWhy() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("relaykey-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bad = dir.appendingPathComponent("keygen").path
        FileManager.default.createFile(atPath: bad, contents: Data("#!/bin/sh\necho no room >&2\nexit 3\n".utf8), attributes: [.posixPermissions: 0o700])
        XCTAssertThrowsError(try ShareRelay.ensureKey(at: dir.appendingPathComponent("k").path, keygen: bad)) {
            XCTAssertEqual("\($0)", "Couldn't make the relay key: no room")
        }
    }
}
