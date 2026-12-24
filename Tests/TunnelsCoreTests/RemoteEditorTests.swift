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
        XCTAssertEqual(RemoteEditor.check(server(), name: "web-1", config: try config(good)), .ready(alias: "web-1"))
        XCTAssertEqual(RemoteEditor.check(server(), name: "Web", config: try config(good)), .ready(alias: "other"))
        // From a `Host *` too, as ssh does.
        let shared = "Host web-1\n  HostName 192.0.2.10\n  User deploy\n  IdentityFile ~/.ssh/k\nHost *\n  IdentitiesOnly yes\n"
        XCTAssertEqual(RemoteEditor.check(server(), name: "web-1", config: try config(shared)), .ready(alias: "web-1"))
        // The same name, somewhere else.
        for (h, u, p) in [("192.0.2.99", "deploy", 22), ("192.0.2.10", "root", 22), ("192.0.2.10", "deploy", 2222)] {
            guard case .missing(let alias, _) = RemoteEditor.check(server(h, port: p, user: u), name: "web-1", config: try config(good))
            else { return XCTFail("\(h) \(u) \(p)") }
            XCTAssertEqual(alias, "web-1-tunnels")
        }
        let j = JumpHost(host: "203.0.113.5", user: "me", keyPath: "~/.ssh/k")
        guard case .missing = RemoteEditor.check(server(jump: j), name: "web-1", config: try config(good)) else { return XCTFail() }
    }

    func testAnEntryThatCouldTryEveryKey() throws {
        XCTAssertEqual(RemoteEditor.check(server(), name: "web-1", config: try config("Host web-1\n  HostName 192.0.2.10\n  User deploy\n")),
                       .manyKeys(alias: "web-1", add: ["  IdentityFile ~/.ssh/id_web", "  IdentitiesOnly yes"]))
        XCTAssertEqual(RemoteEditor.check(server(), name: "web-1", config: try config("Host web-1\n  HostName 192.0.2.10\n  User deploy\n  IdentityFile ~/k\n  IdentitiesOnly no\n")),
                       .manyKeys(alias: "web-1", add: ["  IdentitiesOnly yes"]))
    }

    func testTheLinesToAddWorkOnceAdded() throws {
        let j = JumpHost(host: "203.0.113.5", port: 2200, user: "me", keyPath: "~/.ssh/k")
        for t in [server(), server(port: 2222), server(key: "~/.ssh/my key"), server(jump: j)] {
            guard case .missing(let a, let lines?) = RemoteEditor.check(t, name: "my web!", config: try config("")) else { return XCTFail() }
            XCTAssertEqual(a, "my-web-")
            XCTAssertEqual(RemoteEditor.check(t, name: "my web!", config: try config(lines.joined(separator: "\n"))), .ready(alias: a))
        }
        XCTAssertEqual(RemoteEditor.check(server(), name: "web-1", config: try config("")),
                       .missing(alias: "web-1", lines: ["Host web-1", "  HostName 192.0.2.10", "  User deploy", "  IdentityFile ~/.ssh/id_web", "  IdentitiesOnly yes"]))
    }

    func testNothingCanSlipALineIntoTheFile() throws {
        for t in [server("h\n  ProxyCommand x"), server(user: "u\nHost *"), server(key: "k\" x"), server("-oX"), server(key: "")] {
            guard case .missing(_, let lines) = RemoteEditor.check(t, name: "web-1", config: try config("")) else { return XCTFail() }
            XCTAssertNil(lines)
        }
        guard case .missing(let a, _) = RemoteEditor.check(server(), name: "--\nHost *", config: try config("")) else { return XCTFail() }
        XCTAssertEqual(a, "Host--")
    }
}
