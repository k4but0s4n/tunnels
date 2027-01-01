import XCTest
import Foundation
@testable import TunnelsCore

final class KeyServersTests: XCTestCase {
    func testEachAccountOnce() {
        let hosts = [SavedHost(label: "metrics-1", host: "M.example.com", user: "ops", auth: .password),
                     SavedHost(label: "erp", host: "erp.example.com", user: "admin", identity: "~/.ssh/id_rsa"),
                     SavedHost(label: "web", host: "web.example.com", user: "ops", identity: "~/.ssh/id_ed25519")]
        var t = Tunnel(name: "Grafana", host: "m.example.com", user: "ops", keyPath: "~/.ssh/a", forwards: [])
        let same = t
        t.host = "db.example.com"
        t.jump = JumpHost(host: "bastion.example.com", user: "ops", keyPath: "~/.ssh/a")
        let all = KeyServer.all(tunnels: [same, t], hosts: hosts, identities: [])
        XCTAssertEqual(all.map(\.name), ["metrics-1", "erp", "web", Wording.shortHost("db.example.com")])
        XCTAssertEqual(all[3].behind, ["bastion.example.com"])

        // What needs something comes first.
        var book = ServerCheckBook()
        let now = Date()
        func check(_ x: String) -> ServerCheck {
            .init(at: now, software: .init("OpenSSH_10.0"), exchange: x, offers: [x], hostKey: "ssh-ed25519", fingerprint: "SHA256:x", identity: .known, logins: ["publickey"])
        }
        book.add(check("mlkem768x25519-sha256"), all[2].id)
        book.add(check("curve25519-sha256"), all[3].id)
        func order() -> [String] { KeyServer.sorted(all, book, weak: { $0.hasSuffix("id_rsa") }, now: now).map(\.user) + [] }
        XCTAssertEqual(KeyServer.sorted(all, book, weak: { $0.hasSuffix("id_rsa") }, now: now).map(\.host), ["M.example.com", "erp.example.com", "db.example.com", "web.example.com"])
        book.later[all[3].id] = now.addingTimeInterval(60)
        XCTAssertFalse(book.needsLook(all[3].id, now: now))
        XCTAssertTrue(book.needsLook(all[3].id, now: now.addingTimeInterval(61)))

        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: u) }
        XCTAssertNoThrow(try book.save(u))
        XCTAssertEqual(ServerCheckBook.load(u).checks.keys.sorted(), book.checks.keys.sorted())
        book.keep([all[2].id])
        XCTAssertEqual(book.checks.count, 1)
        XCTAssertTrue(book.later.isEmpty)
    }

    func testMovesOnlyWhatWorked() {
        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ0pnq6vFPHlmoBTWpRH8zv7zJgYI3sWO2lMxwOuSU5W me"
        func run(_ first: String, _ second: String, saves: Bool = true, key: String = key) -> (KeyMove.End, Bool, String) {
            var saved = false, asked = ""
            let e = KeyMove.run(publicKey: key, password: true, ssh: "/bin/sh", limit: 5, first: { asked = $0; return .go(["-c", first], ["A": "b"]) }, second: { _ in .go(["-c", second], [:]) },
                                save: { saved = true; return saves })
            return (e, saved, asked)
        }
        let denied = "echo 'ops@web: Permission denied (publickey,password).' >&2; exit 255"
        var r = run("test $A = b", "exit 0")
        XCTAssertEqual(r.0, .moved)
        XCTAssertTrue(r.1 && r.2.contains("authorized_keys"))
        r = run(denied, "exit 0")
        XCTAssertEqual(r.0, .stays("It didn\u{2019}t accept the password"))
        XCTAssertFalse(r.1)
        r = run("exit 0", denied)
        XCTAssertEqual(r.0, .stays("It didn\u{2019}t accept the key. Your password still works"))
        XCTAssertFalse(r.1)
        XCTAssertEqual(run("exit 1", "exit 0").0, .stays("Its list of keys couldn\u{2019}t be changed"))
        XCTAssertEqual(run("exit 0", "exit 0", saves: false).0, .stays("The change couldn\u{2019}t be saved on this computer"))
        XCTAssertFalse(run("exit 0", "exit 0", key: "nonsense").1)
    }
}
