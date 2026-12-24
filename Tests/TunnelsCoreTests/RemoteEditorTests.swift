import XCTest
@testable import TunnelsCore

final class RemoteEditorTests: XCTestCase {
    private func config(_ s: String) throws -> SSHConfig {
        let f = NSTemporaryDirectory() + UUID().uuidString
        try s.write(toFile: f, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: f) }
        return SSHConfig.load(path: f, home: "/home/me")
    }
    private func server(_ host: String = "192.0.2.10", port: Int = 22, user: String = "deploy", key: String = "~/.ssh/id_web",
                        jump: JumpHost? = nil) -> Tunnel {
        var t = Tunnel(name: "web-1", host: host, port: port, user: user, keyPath: key, forwards: [])
        t.jump = jump
        return t
    }

    func testTheAddress() {
        XCTAssertEqual(RemoteEditor.vscode.url(alias: "web-1", folder: "/home/deploy/my app#1?x%")?.absoluteString,
                       "vscode://vscode-remote/ssh-remote+web-1/home/deploy/my%20app%231%3Fx%25")
        XCTAssertEqual(RemoteEditor.cursor.url(alias: "a.b_c", folder: "/")?.absoluteString, "cursor://vscode-remote/ssh-remote+a.b_c/")
        XCTAssertEqual(RemoteEditor.vscode.url(alias: "w", folder: "/srv/é")?.absoluteString, "vscode://vscode-remote/ssh-remote+w/srv/%C3%A9")
    }

    func testOnlyPlainNamesAndWholePaths() {
        for a in ["", "-oProxyCommand=x", ".x", "a b", "a/b", "a+b", "a%2Fb", "a@b", "a;b", "a\nb", "é", String(repeating: "a", count: 300)] {
            XCTAssertNil(RemoteEditor.vscode.url(alias: a, folder: "/srv"), a)
        }
        for f in ["", "srv", "~/app", "/srv/../etc", "/srv/./x", "/a\nb", "/a\u{1B}b", "/a\u{202E}b", "/" + String(repeating: "a", count: 5_000)] {
            XCTAssertNil(RemoteEditor.vscode.url(alias: "web-1", folder: f), f)
        }
    }

    func testOnlyAHostThatGoesToTheSamePlaceWithOneKey() throws {
        let good = "Host other web-1\n  HostName 192.0.2.10\n  User deploy\n  IdentityFile ~/.ssh/id_web\n  IdentitiesOnly yes\n"
        XCTAssertEqual(RemoteEditor.check(server(), name: "web-1", config: try config(good), keys: { _, _ in [] }), .ready(alias: "web-1", address: nil))
        XCTAssertEqual(RemoteEditor.check(server(), name: "Web", config: try config(good), keys: { _, _ in [] }), .ready(alias: "other", address: nil))
        // From a `Host *` too, as ssh does.
        let shared = "Host web-1\n  HostName 192.0.2.10\n  User deploy\n  IdentityFile ~/.ssh/k\nHost *\n  IdentitiesOnly yes\n"
        XCTAssertEqual(RemoteEditor.check(server(), name: "web-1", config: try config(shared), keys: { _, _ in [] }), .ready(alias: "web-1", address: nil))
        // The same name, somewhere else.
        for (h, u, p) in [("192.0.2.99", "deploy", 22), ("192.0.2.10", "root", 22), ("192.0.2.10", "deploy", 2222)] {
            guard case .missing(let alias, _, "web-1") = RemoteEditor.check(server(h, port: p, user: u), name: "web-1", config: try config(good), keys: { _, _ in [] })
            else { return XCTFail("\(h) \(u) \(p)") }
            XCTAssertEqual(alias, "web-1-tunnels")
        }
        let j = JumpHost(host: "203.0.113.5", user: "me", keyPath: "~/.ssh/k")
        guard case .missing = RemoteEditor.check(server(jump: j), name: "web-1", config: try config(good), keys: { _, _ in [] }) else { return XCTFail() }
    }

    func testAnEntryThatCouldTryEveryKey() throws {
        XCTAssertEqual(RemoteEditor.check(server(), name: "web-1", config: try config("Host web-1\n  HostName 192.0.2.10\n  User deploy\n"), keys: { _, _ in [] }),
                       .manyKeys(alias: "web-1", add: ["  IdentityFile ~/.ssh/id_web", "  IdentitiesOnly yes"]))
        XCTAssertEqual(RemoteEditor.check(server(), name: "web-1", config: try config("Host web-1\n  HostName 192.0.2.10\n  User deploy\n  IdentityFile ~/k\n  IdentitiesOnly no\n"), keys: { _, _ in [] }),
                       .manyKeys(alias: "web-1", add: ["  IdentitiesOnly yes"]))
    }

    func testTheLinesToAddWorkOnceAdded() throws {
        let j = JumpHost(host: "203.0.113.5", port: 2200, user: "me", keyPath: "~/.ssh/k")
        for t in [server(), server(port: 2222), server(key: "~/.ssh/my key"), server(jump: j)] {
            guard case .missing(let a, let lines?, nil) = RemoteEditor.check(t, name: "my web!", config: try config(""), keys: { _, _ in [] }) else { return XCTFail() }
            XCTAssertEqual(a, "my-web-")
            XCTAssertEqual(RemoteEditor.check(t, name: "my web!", config: try config(lines.joined(separator: "\n")), keys: { _, _ in [] }), .ready(alias: a, address: nil))
        }
        XCTAssertEqual(RemoteEditor.check(server(), name: "web-1", config: try config(""), keys: { _, _ in [] }),
                       .missing(alias: "web-1", lines: ["Host web-1", "  HostName 192.0.2.10", "  User deploy", "  IdentityFile ~/.ssh/id_web", "  IdentitiesOnly yes"], elsewhere: nil))
    }

    func testNothingCanSlipALineIntoTheFile() throws {
        for t in [server("h\n  ProxyCommand x"), server(user: "u\nHost *"), server(key: "k\" x"), server("-oX"), server(key: "")] {
            guard case .missing(_, let lines, _) = RemoteEditor.check(t, name: "web-1", config: try config(""), keys: { _, _ in [] }) else { return XCTFail() }
            XCTAssertNil(lines)
        }
        guard case .missing(let a, _, _) = RemoteEditor.check(server(), name: "--\nHost *", config: try config(""), keys: { _, _ in [] }) else { return XCTFail() }
        XCTAssertEqual(a, "Host--")
    }

    func testAPasswordHostGetsLinesThatTryNoKey() throws {
        let t = server(key: "")
        guard case .missing(_, let lines?, nil) = RemoteEditor.check(t, name: "web-1", password: true, config: try config(""), keys: { _, _ in [] }) else { return XCTFail() }
        XCTAssertEqual(lines, ["Host web-1", "  HostName 192.0.2.10", "  User deploy", "  PubkeyAuthentication no", "  PreferredAuthentications password,keyboard-interactive"])
        XCTAssertEqual(RemoteEditor.check(t, name: "web-1", password: true, config: try config(lines.joined(separator: "\n")), keys: { _, _ in [] }), .ready(alias: "web-1", address: nil))
        // Its entry without them would offer every key.
        guard case .manyKeys(_, let add) = RemoteEditor.check(t, name: "web-1", password: true, config: try config("Host web-1\n  HostName 192.0.2.10\n  User deploy\n"), keys: { _, _ in [] })
        else { return XCTFail() }
        XCTAssertEqual(add, Array(lines.suffix(2)))
    }

    func testAnAgentsKey() throws {
        var t = server(key: "")
        t.agent = AgentKey(socket: "~/Library/Group Containers/x/agent.sock", publicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAA me")
        guard case .missing(let a, let lines?, nil) = RemoteEditor.check(t, name: "web-1", config: try config(""), keys: { _, _ in [] }) else { return XCTFail() }
        XCTAssertTrue(lines.contains("  IdentityAgent \"~/Library/Group Containers/x/agent.sock\""), "\(lines)")
        XCTAssertEqual(RemoteEditor.check(t, name: "web-1", config: try config(lines.joined(separator: "\n")), keys: { _, _ in [] }), .ready(alias: a, address: nil))
    }

    func testJumpHostsAreLimitedToOneKeyToo() throws {
        let j = JumpHost(host: "203.0.113.5", port: 2200, user: "me", keyPath: "~/.ssh/k")
        let web = "Host web-1\n  HostName 192.0.2.10\n  User deploy\n  IdentityFile ~/.ssh/id_web\n  IdentitiesOnly yes\n"
        XCTAssertEqual(RemoteEditor.check(server(jump: j), name: "web-1", config: try config(web + "  ProxyJump me@203.0.113.5:2200\n"), keys: { _, _ in [] }),
                       .manyKeys(alias: "203.0.113.5", add: ["Host 203.0.113.5", "  IdentityFile ~/.ssh/k", "  IdentitiesOnly yes"]))
        XCTAssertEqual(RemoteEditor.check(server(jump: j), name: "web-1", config: try config(web + "  ProxyJump me@203.0.113.5:2200\nHost 203.0.113.5\n  IdentityFile ~/.ssh/k\n  IdentitiesOnly yes\n"), keys: { _, _ in [] }),
                       .ready(alias: "web-1", address: nil))
        // Through another server than Tunnels goes.
        guard case .missing(_, _, "web-1") = RemoteEditor.check(server(jump: j), name: "web-1", config: try config(web + "  ProxyJump me@203.0.113.99:2200\n"), keys: { _, _ in [] }) else { return XCTFail() }
        var two = server(jump: j)
        two.viaJumps = [JumpHost(host: "198.51.100.7", user: "me", keyPath: "~/.ssh/first")]
        guard case .missing(let a, let lines?, nil) = RemoteEditor.check(two, name: "web-1", config: try config(""), keys: { _, _ in [] }) else { return XCTFail() }
        XCTAssertTrue(lines.contains("  ProxyJump web-1-jump1,web-1-jump2"))
        XCTAssertEqual(RemoteEditor.check(two, name: "web-1", config: try config(lines.joined(separator: "\n")), keys: { _, _ in [] }), .ready(alias: a, address: nil))
    }

    func testAShortNameCountsOnlyWithTheSameHostKey() throws {
        let c = try config("Host web-1\n  HostName 192.0.2.10\n  User deploy\n  IdentityFile ~/.ssh/k\n  IdentitiesOnly yes\n")
        let t = server("WEB-1", key: "")
        func check(_ known: [String: [String]], _ t: Tunnel, name: String = "My web") -> RemoteEditor.Check {
            RemoteEditor.check(t, name: name, password: true, config: c, keys: { h, _ in known[h] ?? [] })
        }
        XCTAssertEqual(check(["WEB-1": ["SHA256:a", "SHA256:b"], "192.0.2.10": ["SHA256:b"]], t), .ready(alias: "web-1", address: "192.0.2.10"))
        for known in [[:], ["WEB-1": ["SHA256:a"]], ["192.0.2.10": ["SHA256:a"]], ["WEB-1": ["SHA256:a"], "192.0.2.10": ["SHA256:b"]]] {
            guard case .missing(_, .some, "web-1") = check(known, t) else { return XCTFail("\(known)") }
        }
        // The same key under a name that has nothing to do with it, or for another user.
        let all = ["other": ["SHA256:a"], "WEB-1": ["SHA256:a"], "192.0.2.10": ["SHA256:a"]]
        guard case .missing(_, _, nil) = check(all, server("other", key: "")) else { return XCTFail() }
        guard case .missing = check(all, server("WEB-1", user: "root", key: "")) else { return XCTFail() }
        XCTAssertTrue(Wording.editorLogins(.cursor, alias: "web-1", address: "192.0.2.10").body.contains("192.0.2.10"))
    }

    func testSeveralKeysAreNotOne() throws {
        let c = "Host web-1\n  HostName 192.0.2.10\n  User deploy\n  IdentityFile ~/.ssh/a\nHost *\n  IdentityFile ~/.ssh/b\n  IdentitiesOnly yes\n"
        XCTAssertEqual(RemoteEditor.check(server(), name: "web-1", config: try config(c), keys: { _, _ in [] }), .manyKeys(alias: "web-1", add: []))
    }

    func testTheWordsNeverSpeakOfLinesThatArentThere() {
        for other in [nil, "web-1"] as [String?] {
            XCTAssertFalse(Wording.editorMissing(.cursor, host: "web-1", elsewhere: other, lines: false, password: false).body.contains("these lines"))
            XCTAssertTrue(Wording.editorMissing(.cursor, host: "web-1", elsewhere: other, lines: true, password: true).body.contains("these lines"))
        }
        XCTAssertFalse(Wording.editorManyKeys(.cursor, alias: "web-1", lines: false).body.contains("Add this"))
    }
}
