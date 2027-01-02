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
        XCTAssertEqual(KeyServer.sorted(all, book, weak: { $0.hasSuffix("id_rsa") }, now: now).map(\.host), ["M.example.com", "erp.example.com", "db.example.com", "web.example.com"])
        book.later[all[3].id] = now.addingTimeInterval(60)
        XCTAssertFalse(book.needsLook(all[3].id, now: now))
        XCTAssertTrue(book.needsLook(all[3].id, now: now.addingTimeInterval(61)))

        // Only one that is reached directly, and isn't the same server.
        XCTAssertEqual(all[1].through(all, book).map(\.name), ["web"])
        XCTAssertEqual(all[2].through(all, book), [])
        XCTAssertEqual(all[3].through(all, book), [])
        let on = all[1].going(through: all[2])
        XCTAssertEqual(on.saved?.server.jumpChain.map(\.host), ["web.example.com"])
        XCTAssertEqual(on.behind, ["web.example.com"])
        XCTAssertEqual(on.id, all[1].id)

        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: u) }
        XCTAssertNoThrow(try book.save(u))
        XCTAssertEqual(ServerCheckBook.load(u).checks.keys.sorted(), book.checks.keys.sorted())
        // What an earlier build kept there is passed over.
        let more = Data(#"{"names":{"k":"Laptop"},"apps":[{"name":"a","host":"b","port":1}],"web":{"b:1":{"at":1,"found":{"none":{}}}}}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(ServerCheckBook.self, from: more).names, ["k": "Laptop"])
        book.keep([all[2].id])
        XCTAssertEqual(book.checks.count, 1)
        XCTAssertTrue(book.later.isEmpty)
    }

    func testRefusingPasswords() throws {
        let new = RefusePasswords.commands(ServerSoftware("OpenSSH_10.0p2 Debian-7"))
        XCTAssertTrue(new.contains("00-no-passwords.conf") && new.contains("KbdInteractiveAuthentication no"), new)
        XCTAssertTrue(RefusePasswords.commands(ServerSoftware("OpenSSH_8.4p1")).contains("ChallengeResponseAuthentication no"))
        let old = RefusePasswords.commands(ServerSoftware("OpenSSH_7.4"))
        XCTAssertFalse(old.contains("sshd_config.d"), old)

        // The old form really puts the lines first and keeps the rest.
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: d) }
        try "Port 22\n".write(to: d.appendingPathComponent("sshd_config"), atomically: true, encoding: .utf8)
        let lines = old.split(separator: "\n").prefix(2).joined(separator: "\n").replacingOccurrences(of: "sudo ", with: "").replacingOccurrences(of: "/etc/ssh", with: d.path)
        XCTAssertEqual(Spawn.run("/bin/sh", ["-c", lines])?.status, 0)
        XCTAssertEqual(try String(contentsOf: d.appendingPathComponent("sshd_config"), encoding: .utf8), "PasswordAuthentication no\nChallengeResponseAuthentication no\nPort 22\n")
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

    func testAVPNThatIsThereAlready() {
        XCTAssertTrue(Wording.remedy(.vpn).text.contains("Add it under Connect"))
        XCTAssertEqual(Wording.remedy(.vpn, networks: ["Home", "Office"]).text, "Turn on Whole network for the one that has this server. You have Home and Office.")
    }
}
