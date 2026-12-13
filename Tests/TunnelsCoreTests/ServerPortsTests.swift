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
