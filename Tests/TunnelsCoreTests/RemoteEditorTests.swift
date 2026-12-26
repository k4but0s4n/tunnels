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
        XCTAssertEqual(lines, ["Host web-1", "  HostName 192.0.2.10", "  User deploy", "  PubkeyAuthentication no"])
        XCTAssertEqual(RemoteEditor.check(t, name: "web-1", password: true, config: try config(lines.joined(separator: "\n")), keys: { _, _ in [] }), .ready(alias: "web-1", address: nil))
        // Its entry without them would offer every key.
        guard case .manyKeys(_, let add) = RemoteEditor.check(t, name: "web-1", password: true, config: try config("Host web-1\n  HostName 192.0.2.10\n  User deploy\n"), keys: { _, _ in [] })
        else { return XCTFail() }
        XCTAssertEqual(add, ["  PubkeyAuthentication no"])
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

    func testAMatchBlockThatDecidesTheLoginIsNotGuessedAt() throws {
        let web = "Host web-1\n  HostName 192.0.2.10\n  User deploy\n  IdentityFile ~/.ssh/id_web\n  IdentitiesOnly yes\n"
        for o in ["IdentityFile ~/.ssh/b", "HostName 192.0.2.99", "ProxyJump x"] {
            XCTAssertEqual(RemoteEditor.check(server(), name: "web-1", config: try config(web + "Match user deploy\n  \(o)\n"), keys: { _, _ in [] }), .unclear)
        }
        XCTAssertEqual(RemoteEditor.check(server(), name: "web-1", config: try config(web + "Match all\n  ServerAliveInterval 30\n"), keys: { _, _ in [] }),
                       .ready(alias: "web-1", address: nil))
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

    func testAJumpHostsOwnJumpHostIsSeen() throws {
        let j = JumpHost(host: "203.0.113.5", user: "me", keyPath: "~/.ssh/k")
        let one = "\n  IdentityFile ~/.ssh/k\n  IdentitiesOnly yes\n"
        let web = "Host web-1\n  HostName 192.0.2.10\n  User deploy\n  ProxyJump gate" + one
        let gate = "Host gate\n  HostName 203.0.113.5\n  User me" + one
        func check(_ c: String) throws -> RemoteEditor.Check { RemoteEditor.check(server(jump: j), name: "web-1", config: try config(c), keys: { _, _ in [] }) }
        XCTAssertEqual(try check(web + gate), .ready(alias: "web-1", address: nil))
        // gate is reached through another host, which Tunnels knows nothing of.
        for more in ["  ProxyJump hidden\n", "  ProxyJump hidden,gate\n", "  ProxyJump web-1\n"] {
            guard case .missing(_, _, "web-1") = try check(web + gate + more) else { return XCTFail(more) }
        }
        // The same for everything: gate names itself, and ends there.
        XCTAssertEqual(try check(web + gate + "Host *\n  ProxyJump gate\n"), .ready(alias: "web-1", address: nil))
    }

    func testOnlyAServersOwnKeyShowsItIsTheSame() throws {
        let f = NSTemporaryDirectory() + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: f) }
        let a = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f"
        let b = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIB8eHRwbGhkYFxYVFBMSERAPDg0MCwoJCAcGBQQDAgEA"
        func own(_ text: String, _ h: String) throws -> [String] {
            try text.write(toFile: f, atomically: true, encoding: .utf8)
            return HostKeys.ownFingerprints(host: h, port: 22, file: f)
        }
        XCTAssertEqual(try own("web-1 \(a)\n192.0.2.10 \(a)\n", "web-1"), try own("192.0.2.10 \(a)\n", "192.0.2.10"))
        XCTAssertEqual(try own("web-1 \(a)\n", "web-1").count, 1)
        // One authority signs for many servers.
        XCTAssertEqual(try own("@cert-authority *.example.com \(a)\n", "web-1.example.com"), [])
        XCTAssertEqual(try own("@cert-authority *.example.com \(a)\nweb-1.example.com \(b)\n", "web-1.example.com").count, 1)
        XCTAssertEqual(try own("web-1 \(a)\n@revoked * \(a)\n", "web-1"), [])
    }

    func testLinuxCommandTakesTheFolderAsOneWord() {
        XCTAssertEqual(RemoteEditor.vscode.arguments(alias: "web-1", folder: "/srv/my app"),
                       ["--folder-uri", "vscode-remote://ssh-remote+web-1/srv/my%20app"])
        XCTAssertEqual(RemoteEditor.cursor.arguments(alias: "web-1", folder: "/"),
                       ["--folder-uri", "vscode-remote://ssh-remote+web-1/"])
        XCTAssertNil(RemoteEditor.vscode.arguments(alias: "-oProxyCommand=x", folder: "/srv"))
        XCTAssertNil(RemoteEditor.vscode.arguments(alias: "web-1", folder: "/srv/../etc"))
    }

    func testCommandIsLookedForOnlyAtWholePaths() {
        XCTAssertEqual(RemoteEditor.vscode.installed(path: ".:bin:/opt/x", home: "/home/me") { _ in true }, "/opt/x/code")
        XCTAssertEqual(RemoteEditor.cursor.installed(path: "", home: "/home/me") { $0 == "/home/me/.local/bin/cursor" }, "/home/me/.local/bin/cursor")
        XCTAssertNil(RemoteEditor.cursor.installed(path: "/usr/bin", home: "/home/me") { _ in false })
    }

    func testAnEditorWithNoCommandIsFoundByItsDesktopEntry() {
        let files = [
            "/home/me/.local/share/applications": ["cursor.desktop", "old.desktop"],
            "/usr/share/applications": ["cursor-url-handler.desktop", "old.desktop", "notes.txt"],
        ]
        let text = [
            "/home/me/.local/share/applications/cursor.desktop": "[Desktop Entry]\nExec=/opt/c %F\nMimeType=text/plain;\n",
            "/home/me/.local/share/applications/old.desktop": "[Desktop Entry]\nHidden=true\n",
            "/usr/share/applications/cursor-url-handler.desktop": "[Desktop Entry]\nExec=/usr/share/cursor/cursor --open-url %U\nMimeType=x-scheme-handler/cursor;\n",
            "/usr/share/applications/old.desktop": "MimeType=x-scheme-handler/vscode;\n",
        ]
        func found(_ e: RemoteEditor) -> String? {
            e.desktopEntry(data: ["relative", "/home/me/.local/share", "/usr/share"], list: { files[$0] ?? [] }, read: { text[$0] })
        }
        XCTAssertEqual(found(.cursor), "/usr/share/applications/cursor-url-handler.desktop")
        // Hidden by the person's own file of the same name.
        XCTAssertNil(found(.vscode))
    }
}
