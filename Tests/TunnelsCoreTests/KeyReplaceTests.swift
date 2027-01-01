import XCTest
@testable import TunnelsCore

final class KeyReplaceTests: XCTestCase {
    private var home: URL!
    private var file: URL { home.appendingPathComponent(".ssh/authorized_keys") }
    private let old = "ssh-rsa " + Data((0..<60).map { UInt8($0) }).base64EncodedString() + " me@old"
    private let new = "ssh-ed25519 " + Data((0..<51).map { UInt8($0 + 100) }).base64EncodedString() + " it's $(new) \"key\" \\n"
    private let other = "ssh-ed25519 " + Data((0..<51).map { UInt8($0 + 7) }).base64EncodedString() + " someone@else"

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("kr-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".ssh"), withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    /// Stands in for ssh: runs the last argument here, with its own home.
    private func ssh(_ before: String = "") throws -> String {
        let u = home.appendingPathComponent("ssh-" + UUID().uuidString)
        try "#!/bin/sh\nHOME='\(home.path)'; export HOME\nPATH='\(home.path)/bin':$PATH; export PATH\n\(before)\neval \"$1\"\n".write(to: u, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: u.path)
        return u.path
    }
    private func version(_ v: String) throws {
        let bin = home.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let u = bin.appendingPathComponent("ssh")
        try "#!/bin/sh\necho '\(v)' >&2\n".write(to: u, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: u.path)
    }
    private func put(_ s: String) throws { try s.write(to: file, atomically: true, encoding: .utf8) }
    private var text: String { (try? String(contentsOf: file, encoding: .utf8)) ?? "" }
    private func run(_ ssh: String, second: String? = nil, save: @escaping () -> Bool = { true }) -> KeyRollout.State {
        // A second fake for the second login, when it differs.
        if let second {
            return KeyWork.run(old: old, new: new, ssh: "/bin/sh", limit: 10, first: { .go([ssh, $0], [:]) }, second: { .go([second, $0], [:]) }, checking: {}, save: save)
        }
        return KeyWork.run(old: old, new: new, ssh: ssh, limit: 10, first: { .go([$0], [:]) }, second: { .go([$0], [:]) }, checking: {}, save: save)
    }
    private var newLine: String { AgentKey(socket: "", publicKey: new).fields.joined(separator: " ") }

    // MARK: On the server

    func testOnlyItsOwnLineChanges() throws {
        try version("OpenSSH_9.6p1 Ubuntu, OpenSSL 3.0.13")
        // Restrictions stay, comments and other keys too; the last line has no end.
        let blob = AgentKey(socket: "", publicKey: old).blob
        try put("# keys, \(old)\n\(other)\n\nfrom=\"10.0.0.0/8, a b\",no-pty \(old)\ncert-authority \(old)\nssh-rsa \(blob)x not mine")
        XCTAssertEqual(run(try ssh()), .replaced(old: .removed))
        XCTAssertEqual(text, "# keys, \(old)\n\(other)\n\nfrom=\"10.0.0.0/8, a b\",no-pty \(newLine)\ncert-authority \(old)\nssh-rsa \(blob)x not mine\n")
        XCTAssertTrue(try String(contentsOf: home.appendingPathComponent(".ssh/authorized_keys.tunnels-old"), encoding: .utf8).contains("no-pty \(old)"), "a copy is kept")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.appendingPathComponent(".ssh").path).sorted(), ["authorized_keys", "authorized_keys.tunnels-old"])
    }

    // MARK: Who can get in

    func testReadsWhoCanGetInAndTakesOneOff() throws {
        let fake = try ssh()
        let sk = "sk-ssh-ed25519@openssh.com " + Data((0..<70).map { UInt8($0) }).base64EncodedString()
        try put("# old\n\(new)\n\(other)\nfrom=\"10.0.0.0/8, \\\"a b\",no-pty \(old)\ncert-authority \(sk)\nnonsense\n\(other)")
        guard case .success(let a) = KeyAccess.read(.go([KeyAccess.command], [:]), ssh: fake) else { return XCTFail("not read") }
        XCTAssertEqual(a.keys.map(\.comment), ["it's $(new) \"key\" \\n", "someone@else", "me@old", ""])
        XCTAssertEqual(a.keys.map(\.limited), [false, false, true, false])
        XCTAssertEqual(a.keys.map(\.vouches), [false, false, false, true])
        let real = FoundKey(line: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ0pnq6vFPHlmoBTWpRH8zv7zJgYI3sWO2lMxwOuSU5W me")
        XCTAssertEqual(real?.fingerprint().count, 50)

        // The same one on two servers is one key.
        let hosts = [SavedHost(label: "a", host: "a.example.com", user: "me", identity: "k"), SavedHost(label: "b", host: "b.example.com", user: "me", identity: "k")]
        let servers = KeyServer.all(tunnels: [], hosts: hosts, identities: [])
        var book = ServerCheckBook()
        book.access = [servers[0].id: a, servers[1].id: KeyAccess(keys: [a.keys[1]])]
        book.names[a.keys[2].blob] = "Old laptop"
        let list = ForeignKey.all(servers, book, here: [a.keys[0].blob])
        XCTAssertEqual(list.map(\.title), ["someone@else", "A key without a name", "Old laptop"])
        XCTAssertEqual(list[0].servers.map(\.name), ["a", "b"])

        func off(_ gone: String, _ mine: String, _ s: String? = nil) -> KeyTakeOff.End { KeyTakeOff.run(gone: gone, mine: mine, ssh: s ?? fake, limit: 10) { .go([$0], [:]) } }
        let before = text
        XCTAssertEqual(off(list[0].key.publicKey, new), .removed)
        XCTAssertFalse(text.contains("someone@else"))
        XCTAssertTrue(text.contains(new) && text.contains(old) && text.contains(sk))
        XCTAssertEqual(try String(contentsOf: home.appendingPathComponent(".ssh/authorized_keys.tunnels-old"), encoding: .utf8), before)
        XCTAssertEqual(off(list[0].key.publicKey, new), .wasGone)
        XCTAssertEqual(off(new, new), .stays("That is the key you log in with"))
        // Without the person's own key there, nothing is taken away.
        let now = text
        guard case .stays = off(old, other) else { return XCTFail("took one off") }
        XCTAssertEqual(text, now)
        XCTAssertEqual(off(old, new, try ssh("echo 'me@x: Permission denied (publickey).' >&2; exit 255")), .stays("It didn\u{2019}t accept your key"))

        // No file is an empty list; an answer cut short is none.
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(try KeyAccess.read(.go([KeyAccess.command], [:]), ssh: fake).get().keys, [])
        XCTAssertNil(KeyAccess.parse("TUNNELS-KEY line \(other)\n"))
    }

    /// The order that keeps the door open: new line, login, saved, old gone.
    func testNothingIsTakenAwayBeforeItIsSaved() throws {
        try put(old + "\n")
        var atSave = ""
        XCTAssertEqual(run(try ssh(), save: { atSave = self.text; return true }), .replaced(old: .removed))
        XCTAssertEqual(atSave, old + "\n" + newLine + "\n", "both keys while it is saved")
        try put(old + "\n")
        guard case .failed = run(try ssh(), save: { false }) else { return XCTFail("not saved") }
        XCTAssertEqual(text, old + "\n" + newLine + "\n")
        // Again later: no second line.
        XCTAssertEqual(run(try ssh()), .replaced(old: .removed))
        XCTAssertEqual(text, newLine + "\n")
    }

    func testARefusedNewKeyLeavesTheOldOne() throws {
        try put(old + "\n")
        var saved = false
        let no = try ssh("echo 'me@x: Permission denied (publickey).' >&2; exit 255")
        XCTAssertEqual(run(try ssh(), second: no, save: { saved = true; return true }), .failed("It refused the new key. The old one still works"))
        XCTAssertFalse(saved)
        XCTAssertTrue(text.hasPrefix(old + "\n"))
    }

    func testServersThatStay() throws {
        let s = try ssh()
        try version("OpenSSH_6.4p1, OpenSSL 1.0.1e")
        try put(old + "\n")
        XCTAssertEqual(run(s), .stays("Its ssh is too old for Ed25519"))
        XCTAssertEqual(text, old + "\n")
        try version("OpenSSH_9.6p1")
        try put(other + "\n")
        XCTAssertEqual(run(s), .stays("The old key isn\u{2019}t in its authorized_keys"))
        // Managed by something else.
        let real = home.appendingPathComponent("managed")
        try (old + "\n").write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: real)
        XCTAssertEqual(run(s), .stays("Its keys are kept in another place"))
        XCTAssertEqual(try String(contentsOf: real, encoding: .utf8), old + "\n")
    }

    func testTheOtherFileIsNamed() throws {
        try put(old + "\n")
        try old.write(to: home.appendingPathComponent(".ssh/authorized_keys2"), atomically: true, encoding: .utf8)
        XCTAssertEqual(run(try ssh()), .replaced(old: .alsoElsewhere))
    }

    /// Whatever a server prints, only the known words count.
    func testWhatAServerSays() {
        XCTAssertNil(KeyScript.said("Welcome! TUNNELS-KEY removed"))
        XCTAssertNil(KeyScript.said("TUNNELS-KEY has 1"))
        XCTAssertNil(KeyScript.said("TUNNELS-KEY has -1 99999999999999999999"))
        XCTAssertEqual(KeyScript.said("TUNNELS-KEY has 1 0 OpenSSH_9.6p1 x"), .has(old: 1, new: 0, ssh: "OpenSSH_9.6p1 x"))
        XCTAssertNil(KeyScript.add(old: old, new: old))
        XCTAssertNil(KeyScript.add(old: old, new: new + "\nssh-rsa x"))
        XCTAssertNil(KeyScript.add(old: "x", new: new))
        XCTAssertTrue(KeyScript.isTooOld("OpenSSH_8.1", for: KeyFacts(publicKey: "sk-ssh-ed25519@openssh.com AAAA")))
        XCTAssertFalse(KeyScript.isTooOld("OpenSSH_10.0p2", for: KeyFacts(publicKey: new)))
        XCTAssertFalse(KeyScript.isTooOld("Dropbear v2022", for: KeyFacts(publicKey: new)))
    }

    // MARK: Here

    private func uses() -> KeyUses {
        let id = SavedIdentity(name: "ops", user: "ops", identity: "~/.ssh/id_rsa")
        var web = SavedHost(label: "web-1", host: "web-1.example.com", user: "x", identity: ""), db = SavedHost(label: "db", host: "db.example.com", user: "x", identity: "")
        web.identityID = id.id
        db.identityID = id.id
        var t = Tunnel(name: "Web", host: "web-1.example.com", user: "ops", keyPath: NSHomeDirectory() + "/.ssh/id_rsa", forwards: [])
        t.jump = JumpHost(host: "bastion", user: "me", keyPath: "~/.ssh/id_rsa")
        let plain = Tunnel(name: "Web 2", host: "WEB-1.example.com", user: "ops", keyPath: "~/.ssh/id_rsa", forwards: [])
        let mine = Tunnel(name: "Other", host: "other", user: "ops", keyPath: "~/.ssh/other", forwards: [])
        let ways = ServerWays(server: ServerKey(host: "web-1.example.com", port: 22), ways: [ServerWay(name: "b", host: "web", jumps: [JumpHost(host: "Bastion", user: "me", keyPath: "~/.ssh/id_rsa")])])
        return KeyUses(tunnels: [t, plain, mine], hosts: [web, db], identities: [id], ways: [ways])
    }

    func testEveryAccountOnce() {
        let a = uses().accounts(of: "~/.ssh/id_rsa")
        // Behind the bastion it may be another machine: an account of its own.
        XCTAssertEqual(a.map(\.name), ["web-1", "bastion", "web-1", "db"])
        XCTAssertEqual(a.filter { $0.saved != nil }.map(\.name), ["web-1", "db"])
        XCTAssertEqual(a[2].with(key: "/n").saved?.identity, "/n")
    }

    func testSwitchingOneAccount() throws {
        let before = uses(), a = before.accounts(of: "~/.ssh/id_rsa")
        var u = before.switched(a[1], from: "~/.ssh/id_rsa", to: "/n")
        XCTAssertEqual(u.tunnels[0].jump?.keyPath, "/n")
        XCTAssertEqual(u.ways[0].ways[0].jumps[0].keyPath, "/n")
        XCTAssertEqual(u.tunnels.map(\.keyPath), before.tunnels.map(\.keyPath))
        u = u.switched(a[2], from: "~/.ssh/id_rsa", to: "/n")
        XCTAssertEqual(u.tunnels[1].keyPath, "/n")
        XCTAssertEqual(u.hosts[0].identity, "/n")
        XCTAssertEqual(u.hosts[0].user, "ops")
        XCTAssertNil(u.hosts[0].identityID)
        XCTAssertEqual(u.identities, before.identities, "the other host still has the old key")
        XCTAssertEqual(u.relinked(before, from: "~/.ssh/id_rsa", to: "/n"), u)
        u = u.switched(a[3], from: "~/.ssh/id_rsa", to: "/n").relinked(before, from: "~/.ssh/id_rsa", to: "/n")
        XCTAssertEqual(u.identities[0].identity, "/n")
        XCTAssertEqual(u.hosts.map(\.identityID), [before.identities[0].id, before.identities[0].id])
        XCTAssertEqual(u.accounts(of: "~/.ssh/id_rsa").map(\.name), ["web-1"], "the one behind the bastion")
    }

    /// The new key is saved and used from then on, and what is up stays up.
    func testTheConnectionStaysUp() throws {
        let u = home.appendingPathComponent("tunnels.json")
        let fake = try FakeSSH(), first = fake.makeKey(), second = fake.makeKey()
        let sup = Supervisor(builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false))
        defer { sup.shutdown() }
        let m = TunnelManager(store: TunnelStore(url: u), supervisor: sup)
        var t = Tunnel(name: "a", host: "h", user: "u", keyPath: first, forwards: [.local(18765, 80)])
        m.upsert(t)
        let end = Date().addingTimeInterval(5)
        while sup.info(t.id)?.state.isUp != true, Date() < end { usleep(20_000) }
        let before = sup.loginAttempts(for: ServerKey(host: "h", port: 22))
        XCTAssertEqual(before, 1)
        t.keyPath = second
        try m.takeKeys([t], ways: WaysBook())
        XCTAssertEqual(m.tunnel(t.id)?.keyPath, second)
        XCTAssertEqual(TunnelStore(url: u).load().tunnels.first?.keyPath, second)
        XCTAssertEqual(sup.info(t.id)?.state.isUp, true)
        XCTAssertEqual(sup.loginAttempts(for: ServerKey(host: "h", port: 22)), before)
        XCTAssertEqual(sup.logins(t).used, 1)
    }

    func testOneThenAsk() {
        var r = KeyRollout(count: 4)
        XCTAssertEqual(r.next(), 0)
        XCTAssertNil(r.next())
        r.finished(0, .stays("old"))
        XCTAssertEqual(r.next(), 1, "nothing changed there")
        r.checking(1)
        r.finished(1, .replaced(old: .removed))
        XCTAssertEqual(r.pause, .first)
        XCTAssertNil(r.next())
        r.goOn()
        XCTAssertEqual(r.next(), 2)
        r.finished(2, .failed("no"))
        XCTAssertEqual(r.pause, .failed(2))
        XCTAssertNil(r.next())
        r.goOn()
        XCTAssertEqual(r.next(), 3, "not the failed one again")
        r.finished(3, .replaced(old: .removed))
        XCTAssertTrue(r.isDone)
        XCTAssertEqual(r.done, 2)
        XCTAssertTrue(r.again(2))
    }

    func testCheckUp() {
        func rsa(_ bytes: Int) -> String {
            func part(_ d: [UInt8]) -> [UInt8] { let n = d.count; return [UInt8(n >> 24 & 255), UInt8(n >> 16 & 255), UInt8(n >> 8 & 255), UInt8(n & 255)] + d }
            return "ssh-rsa " + Data(part(Array("ssh-rsa".utf8)) + part([1, 0, 1]) + part([0] + [UInt8](repeating: 0xC1, count: bytes))).base64EncodedString()
        }
        XCTAssertEqual(KeyFacts(publicKey: rsa(256)).name, "RSA 2048")
        XCTAssertFalse(KeyFacts(publicKey: rsa(512)).isWeak)
        let keys = [("id_ed25519", other, true, 4), ("test_key", other, true, 0), ("old_deploy", other, false, 1), ("id_rsa", rsa(256), true, 5)]
        let c = KeyCheck.sorted(keys.map { KeyCheck(SSHKeyFile(path: "/k/" + $0.0, publicKey: $0.1, encrypted: $0.2), servers: $0.3, made: "March 2025") })
        XCTAssertEqual(c.map(\.title), ["id_rsa is short for today", "old_deploy has no passphrase", "test_key is used nowhere", "id_ed25519 is fine"])
        XCTAssertEqual(c.map(\.text), ["RSA 2048. New keys are Ed25519.", "Anyone who copies the file can use it.", "Made in March 2025.", "Has a passphrase, on 4 servers."])
    }
}
