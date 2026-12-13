import XCTest
@testable import TunnelsCore

final class ShareTests: XCTestCase {
    let base = Tunnel(name: "Cloud", host: "example.net", port: 2222, user: "me", keyPath: "/k/id",
                      forwards: [.local(9443, 443)], group: "Work")

    func testMakeCopiesTheServerAndKeyOnly() {
        let at = Date(timeIntervalSince1970: 1_000_000)
        let s = Share.make(from: base, localPort: 3000, serverPort: 8000, mode: .proxy,
                           publicURL: " https://share.example.net ", stopsAt: at)
        XCTAssertEqual(s.name, "Share :3000")
        XCTAssertEqual([s.host, s.user, s.keyPath], ["example.net", "me", "/k/id"])
        XCTAssertEqual(s.port, 2222)
        XCTAssertEqual(s.group, "Work")
        XCTAssertEqual(s.forwards.count, 1)
        XCTAssertEqual(s.forwards[0].kind, .remote)
        XCTAssertNil(s.forwards[0].bindAddress, "through a web server: the server's loopback only")
        XCTAssertEqual(s.publicURL, "https://share.example.net")
        XCTAssertEqual(s.stopsAt, at)
        XCTAssertEqual(SSHCommandBuilder.forwardArgument(s.forwards[0]), ["-R", "8000:localhost:3000"])

        let d = Share.make(from: base, localPort: 3000, serverPort: 8001, mode: .direct,
                           publicURL: Share.directURL(host: base.host, serverPort: 8001))
        XCTAssertEqual(SSHCommandBuilder.forwardArgument(d.forwards[0]), ["-R", "0.0.0.0:8001:localhost:3000"])
        XCTAssertEqual(d.publicURL, "http://example.net:8001")
        XCTAssertTrue(TunnelValidator.validate(d, checkSystem: false).contains { $0.isWarning && $0.message.contains("plain HTTP") })
    }

    func testSavedAndReadBack() throws {
        let s = Share.make(from: base, localPort: 3000, serverPort: 8000, mode: .proxy,
                           publicURL: "https://share.example.net", stopsAt: Date(timeIntervalSince1970: 1_000_000))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = TunnelStore(url: url)
        try store.save([s])
        let back = store.load().tunnels
        XCTAssertEqual(back, [s])
        XCTAssertEqual(back.first?.publicURL, "https://share.example.net")
    }

    func testURLsAndSnippets() {
        XCTAssertEqual(Share.normalizedURL("share.example.net"), "https://share.example.net")
        XCTAssertEqual(Share.normalizedURL("http://x.net"), "http://x.net")
        XCTAssertEqual(Share.domain(of: "https://share.example.net/a"), "share.example.net")
        XCTAssertEqual(Share.directURL(host: "2001:db8::1", serverPort: 8000), "http://[2001:db8::1]:8000")
        XCTAssertTrue(Share.caddySnippet(domain: "s.example.net", serverPort: 8000).contains("reverse_proxy 127.0.0.1:8000"))
        XCTAssertEqual(Share.suggestedServerPort(used: [8000, 8001]), 8002)
    }

    func testValidation() {
        var t = Share.make(from: base, localPort: 3000, serverPort: 8000, mode: .proxy, publicURL: "share.example.net")
        XCTAssertTrue(TunnelValidator.validate(t, checkSystem: false).contains { !$0.isWarning && $0.message.contains("public address") })
        t.forwards[0].publicURL = "https://share.example.net"
        XCTAssertTrue(TunnelValidator.validate(t, checkSystem: false).filter { !$0.isWarning }.isEmpty)
    }

    func testParseCheckAndProblems() {
        let c = Share.parseCheck([
            "@@tunnels S gatewayports no",
            "@@tunnels S allowtcpforwarding yes",
            "@@tunnels S GatewayPorts yes",
            "@@tunnels T caddy",
            "@@tunnels begin",
            "@@tunnels L LISTEN 0 4096 0.0.0.0:8000 0.0.0.0:*",
            "@@tunnels end",
        ])
        XCTAssertEqual(c.forwardingAllowed, true)
        XCTAssertEqual(c.gatewayPorts, "no", "sshd uses the first value")
        XCTAssertEqual(c.directPossible, false)
        XCTAssertEqual(c.webServers, ["caddy"])
        XCTAssertEqual(c.usedPorts, [8000])
        XCTAssertEqual(Share.problems(c, mode: .proxy, serverPort: 8001), [])
        XCTAssertEqual(Share.problems(c, mode: .proxy, serverPort: 8000).count, 1)
        XCTAssertTrue(Share.problems(c, mode: .direct, serverPort: 8001)[0].contains("GatewayPorts"))

        let off = Share.parseCheck(["@@tunnels S AllowTcpForwarding local", "@@tunnels begin", "@@tunnels end"])
        XCTAssertEqual(off.forwardingAllowed, false)
        XCTAssertEqual(off.gatewayPorts, "no", "unset means ssh's default")
        XCTAssertTrue(Share.problems(off, mode: .proxy, serverPort: 8000).contains { $0.contains("AllowTcpForwarding") })
        XCTAssertTrue(Share.problems(off, mode: .proxy, serverPort: 8000).contains { $0.contains("Caddy") })
    }

    func testDurations() {
        XCTAssertEqual(Wording.parseDuration("30m"), 1800)
        XCTAssertEqual(Wording.parseDuration("2h"), 7200)
        XCTAssertEqual(Wording.parseDuration("1d"), 86400)
        XCTAssertEqual(Wording.parseDuration("90"), 5400)
        XCTAssertNil(Wording.parseDuration("soon"))
        XCTAssertNil(Wording.parseDuration("-1h"))
    }

    func testCheckRunsThroughSsh() throws {
        let fake = try FakeSSH()
        let bin = fake.dir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        for (name, body) in [("sshd", "printf 'gatewayports clientspecified\\nallowtcpforwarding yes\\n'"),
                             ("caddy", "exit 0"),
                             ("ss", "printf 'LISTEN 0 4096 127.0.0.1:8000 0.0.0.0:*\\n'"),
                             ("docker", "exit 1")] {
            let p = bin.appendingPathComponent(name).path
            try ("#!/bin/bash\n" + body).write(toFile: p, atomically: true, encoding: .utf8)
            chmod(p, 0o755)
        }
        fake.setMode("run")
        let sup = Supervisor(builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false))
        var t = base
        t.keyPath = fake.makeKey()
        let done = expectation(description: "checked")
        var check: Share.Check?
        sup.shareCheck(t) { o, c in XCTAssertTrue(o.ok, o.message); check = c; done.fulfill() }
        wait(for: [done], timeout: 20)
        XCTAssertEqual(check?.directPossible, true)
        XCTAssertEqual(check?.forwardingAllowed, true)
        XCTAssertEqual(check?.webServers.first, "caddy", "first; the runner may have its own httpd too")
        XCTAssertEqual(check?.usedPorts, [8000])
        XCTAssertEqual(check?.complete, true)
    }
}
