import XCTest
@testable import TunnelsCore

final class ServerPortsTests: XCTestCase {
    func testParsesSs() {
        let l = ServerPorts.parse([
            "debug1: something from ssh",
            "@@tunnels begin",
            "@@tunnels L LISTEN 0      4096       127.0.0.1:5432       0.0.0.0:*    users:((\"postgres\",pid=812,fd=5))",
            "@@tunnels L LISTEN 0      511          0.0.0.0:80         0.0.0.0:*",
            "@@tunnels L LISTEN 0      511             [::]:80            [::]:*",
            "@@tunnels L LISTEN 0      128                *:22               *:*",
            "@@tunnels L LISTEN 0      4096   [::1]:6379     [::]:*    users:((\"redis-server\",pid=9,fd=7))",
            "@@tunnels end",
        ])
        XCTAssertTrue(l.complete)
        XCTAssertFalse(l.docker)
        XCTAssertEqual(l.ports.map(\.port), [22, 80, 5432, 6379])
        XCTAssertEqual(l.ports[1].addresses, ["0.0.0.0", "::"])
        XCTAssertEqual(l.ports[2].process, "postgres")
        XCTAssertTrue(l.ports[2].localOnly)
        XCTAssertTrue(l.ports[3].localOnly)
        XCTAssertEqual(l.ports[3].process, "redis-server")
        XCTAssertFalse(l.ports[1].localOnly)
    }

    func testParsesNetstatAndLsof() {
        XCTAssertEqual(ServerPorts.parseListen("tcp        0      0 127.0.0.1:3000          0.0.0.0:*               LISTEN      4242/node").map { "\($0.0) \($0.1) \($0.2 ?? "-")" },
                       "127.0.0.1 3000 node")
        XCTAssertEqual(ServerPorts.parseListen("tcp6       0      0 :::8080                 :::*                    LISTEN      -").map { "\($0.0) \($0.1) \($0.2 ?? "-")" },
                       ":: 8080 -")
        XCTAssertEqual(ServerPorts.parseListen("node    4242 me   21u  IPv4 0x1234      0t0  TCP 127.0.0.1:3000 (LISTEN)").map { "\($0.0) \($0.1) \($0.2 ?? "-")" },
                       "127.0.0.1 3000 node")
        XCTAssertNil(ServerPorts.parseListen("Active Internet connections (only servers)"))
    }

    func testNamesFromTheServerAreSafeToPrint() {
        let l = ServerPorts.parse([
            "@@tunnels begin",
            "@@tunnels L LISTEN 0 5 127.0.0.1:3000 0.0.0.0:* users:((\"no\u{1B}]0;x\u{07}de\u{1B}[2J\",pid=1,fd=5))",
            "@@tunnels L LISTEN 0 5 127.0.0.1:3001 0.0.0.0:* users:((\"\u{202E}edon\u{200B}\",pid=1,fd=5))",
            "@@tunnels L LISTEN 0 5 127.0.0.1:3002 0.0.0.0:* users:((\"\u{1B}\u{9B}\",pid=1,fd=5))",
            "@@tunnels L Code\\x20Helper 9 me 5u IPv4 0x1 0t0 TCP *:3003 (LISTEN)",
            "@@tunnels L LISTEN 0 5 127.0.0.1:3004 0.0.0.0:* users:((\"\(String(repeating: "a", count: 5000))\",pid=1,fd=5))",
            "@@tunnels D we\u{1B}[31mb\t0.0.0.0:8080->80/tcp\tacme/\u{08}web",
            "@@tunnels end",
        ])
        XCTAssertEqual(l.ports.map(\.process).prefix(4), ["no]0;xde[2J", "edon", nil, "Code Helper"])
        XCTAssertEqual(l.ports[4].process?.count, 100)
        XCTAssertEqual(l.ports[5].container, "we[31mb")
        XCTAssertEqual(l.ports[5].image, "acme/web")
        XCTAssertEqual(ServerPorts.plainName("café-接続_1.2"), "café-接続_1.2", "ordinary names stay as they are")
    }

    /// The command as a server that is itself a Mac runs it: no `ss`, a
    /// `netstat` that refuses `-p` and lists no listening port, then `lsof`.
    func testAMacServerIsListedWithLsof() throws {
        func run(_ tools: [String: String]) throws -> ServerPorts.Listing {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ports-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            // Only these tools, so what this computer has doesn't matter.
            for real in ["sed", "grep"] {
                let from = ["/usr/bin/", "/bin/"].map { $0 + real }.first { FileManager.default.isExecutableFile(atPath: $0) }
                try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent(real).path, withDestinationPath: XCTUnwrap(from))
            }
            for (name, body) in tools {
                let p = dir.appendingPathComponent(name).path
                try ("#!/bin/sh\n" + body + "\n").write(toFile: p, atomically: true, encoding: .utf8)
                chmod(p, 0o755)
            }
            let sh = Process(), err = Pipe()
            sh.executableURL = URL(fileURLWithPath: "/bin/sh")
            sh.arguments = ["-c", ServerPorts.command]
            sh.environment = ["PATH": dir.path]
            sh.standardError = err
            try sh.run()
            let out = err.fileHandleForReading.readDataToEndOfFile()
            sh.waitUntilExit()
            return ServerPorts.parse(String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init))
        }
        let lsof = "echo 'COMMAND PID USER FD TYPE DEVICE SIZE/OFF NODE NAME'; echo 'redis-server 7 me 6u IPv4 0x1 0t0 TCP 127.0.0.1:6379 (LISTEN)'"
        let mac = try run(["netstat": "case \"$*\" in *p*) echo usage >&2; exit 1;; esac; echo 'Active Internet connections'; echo 'tcp4 0 0 127.0.0.1.53401 127.0.0.1.9119 ESTABLISHED'",
                           "lsof": lsof])
        XCTAssertTrue(mac.complete)
        XCTAssertEqual(mac.ports.map(\.port), [6379])
        XCTAssertEqual(mac.ports.first?.process, "redis-server", "the whole name, which picks the app that opens it")

        // A Linux server without `ss` still uses its own netstat.
        let linux = try run(["netstat": "case \"$*\" in *p*) exit 1;; esac; echo 'Proto'; echo 'tcp 0 0 0.0.0.0:80 0.0.0.0:* LISTEN'", "lsof": lsof])
        XCTAssertEqual(linux.ports.map(\.port), [80])
    }

    func testDockerNamesTheirPorts() {
        let l = ServerPorts.parse([
            "@@tunnels begin",
            "@@tunnels L LISTEN 0 4096 0.0.0.0:8080 0.0.0.0:*",
            "@@tunnels D web\t0.0.0.0:8080->80/tcp, :::8080->80/tcp",
            "@@tunnels D db\t5432/tcp",
            "@@tunnels D grafana\t127.0.0.1:3000->3000/tcp",
            "@@tunnels end",
        ])
        XCTAssertTrue(l.docker)
        XCTAssertEqual(l.ports.map(\.port), [3000, 8080])
        XCTAssertEqual(l.ports[1].label, "web (Docker)")
        XCTAssertEqual(l.ports[0].container, "grafana")
    }

    func testSuggestedPortAndAdding() {
        XCTAssertEqual(ServerPorts.suggestedLocalPort(for: 5432, taken: [], isFree: { _ in true }), 5432)
        XCTAssertEqual(ServerPorts.suggestedLocalPort(for: 5432, taken: [5432], isFree: { _ in true }), 5433)
        XCTAssertEqual(ServerPorts.suggestedLocalPort(for: 80, taken: [], isFree: { _ in true }), 8080)
        XCTAssertEqual(ServerPorts.suggestedLocalPort(for: 3000, taken: [], isFree: { $0 != 3000 }), 3001)
        let t = Tunnel(name: "a", host: "h", user: "u", keyPath: "/k", forwards: [.local(9443, 443)])
        XCTAssertNil(ServerPorts.existingForward(in: t, to: 5432))
        let u = ServerPorts.adding(5432, local: 15432, to: t)
        XCTAssertEqual(ServerPorts.existingForward(in: u, to: 5432)?.listenPort, 15432)
    }

    /// Forward and Stop in "What's on this server".
    func testForwardAndStop() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("ports-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: u) }
        let fake = try FakeSSH()
        let sup = Supervisor(builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false))
        defer { sup.shutdown() }
        let m = TunnelManager(store: TunnelStore(url: u), supervisor: sup)
        var t = Tunnel(name: "Desk", host: "127.0.0.1", user: "u", keyPath: fake.makeKey(), forwards: [.local(3389, 3389)])
        t.paused = true
        m.upsert(t)
        let port = ServerPorts.suggestedLocalPort(for: 53, taken: [])
        let added = m.addForward(t, remote: 53, local: nil, service: "dns")
        XCTAssertTrue(added.ok, added.message ?? "")
        XCTAssertEqual(added.message, Wording.forwardAdded(remote: 53, local: port, tunnel: t))
        var now = try XCTUnwrap(m.tunnel(t.id))
        guard now.forwards.map(\.listenPort) == [3389, port] else { return XCTFail("\(now.forwards)") }
        // Stopped, and back again as it was.
        now.forwards[1].label = "Names"
        m.upsert(now)
        let f = now.forwards[1]
        XCTAssertTrue(m.stopForward(now, remote: 53).ok)
        now = try XCTUnwrap(m.tunnel(t.id))
        XCTAssertEqual(now.forwards.map(\.listenPort), [3389])
        XCTAssertTrue(m.addForward(now, remote: 53, local: nil, as: f).ok)
        now = try XCTUnwrap(m.tunnel(t.id))
        XCTAssertEqual(now.forwards.last, f)
        // Undo puts it where it was, once.
        let first = now.forwards[0]
        XCTAssertTrue(m.stopForward(now, first).ok)
        XCTAssertTrue(m.putBack(first, in: t.id, at: 0).ok)
        XCTAssertTrue(m.putBack(first, in: t.id, at: 0).ok)
        XCTAssertEqual(m.tunnel(t.id)?.forwards, now.forwards)
        XCTAssertFalse(m.putBack(.local(3389, 22), in: t.id, at: 0).ok, "its port was taken meanwhile")
        XCTAssertFalse(m.putBack(first, in: UUID(), at: 0).ok)
        XCTAssertFalse(m.stopForward(now, remote: 9999).ok, "nothing goes there")
        // One that goes anywhere else, from the tunnel's menu.
        let proxy = Forward(kind: .dynamic, listenPort: ServerPorts.suggestedLocalPort(for: 1080, taken: []))
        now.forwards.append(proxy)
        m.upsert(now)
        XCTAssertEqual(m.stopForward(now, proxy).message, "Stopped: localhost:\(proxy.listenPort) is no longer a proxy through 127.0.0.1.")
        XCTAssertFalse(m.stopForward(now, proxy).ok, "an old menu: it is gone")
        now = try XCTUnwrap(m.tunnel(t.id))
        // The last one is the tunnel itself.
        XCTAssertTrue(m.stopForward(now, remote: 53).ok)
        let last = m.stopForward(try XCTUnwrap(m.tunnel(t.id)), remote: 3389)
        XCTAssertFalse(last.ok)
        XCTAssertEqual(last.message, Wording.onlyForward(t))
        XCTAssertEqual(m.tunnel(t.id)?.forwards.count, 1)
        XCTAssertTrue(Wording.forwardAdded(remote: 53, local: 8053, tunnel: { var x = t; x.paused = false; return x }(), stays: true).hasSuffix("as part of the Desk tunnel."))
    }

    func testCommandIsTheFixedOneAndRunsThroughSsh() throws {
        let fake = try FakeSSH()
        let bin = fake.dir.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        func tool(_ name: String, _ body: String) throws {
            let p = bin.appendingPathComponent(name).path
            try ("#!/bin/bash\n" + body).write(toFile: p, atomically: true, encoding: .utf8)
            chmod(p, 0o755)
        }
        try tool("ss", "printf 'LISTEN 0 4096 127.0.0.1:5432 0.0.0.0:* users:((\"postgres\",pid=1,fd=5))\\nLISTEN 0 511 0.0.0.0:8080 0.0.0.0:*\\n'")
        try tool("docker", "printf 'web\\t0.0.0.0:8080->80/tcp\\n'")
        fake.setMode("run")

        let sup = Supervisor(builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false))
        let t = Tunnel(name: "Web", host: "example.net", user: "me", keyPath: fake.makeKey(), forwards: [.local(19443, 443)])
        let done = expectation(description: "listed")
        var listing: ServerPorts.Listing?
        sup.serverPorts(t) { o, l in XCTAssertTrue(o.ok, o.message); listing = l; done.fulfill() }
        wait(for: [done], timeout: 20)
        XCTAssertEqual(listing?.complete, true)
        XCTAssertEqual(listing?.ports.map(\.port), [5432, 8080])
        XCTAssertEqual(listing?.ports.last?.container, "web")
        XCTAssertEqual(sup.loginAttempts(for: ServerKey(host: "example.net", port: 22)), 1, "one login, inside the limit")
        let call = fake.calls.last ?? ""
        XCTAssertTrue(call.contains("-F none"))
        XCTAssertTrue(call.hasSuffix(ServerPorts.command), "the fixed command, last")
        XCTAssertFalse(call.contains(" -N "))
    }
}
