import XCTest
@testable import TunnelsCore

/// A saved password that a monitored server is logged in to with, by itself.
final class PasswordLoginTests: XCTestCase {
    private let ops = SavedIdentity(name: "ops", user: "ops")
    private func saved(_ address: String = "10.0.0.9", _ f: (inout SavedHost) -> Void = { _ in }) -> SavedHost {
        var s = SavedHost(host: address, port: 22, user: "ops", identity: "")
        s.auth = .password
        f(&s)
        return s
    }
    private func listed(_ s: SavedHost, _ i: [SavedIdentity] = []) -> HostList.Host {
        HostList.make(tunnels: [], config: [], up: [], recents: [], saved: [s.resolved(i)]).all[0]
    }
    private func book(_ h: HostList.Host, yes: Bool = true) -> Monitored {
        var m = Monitored()
        m.add(h)
        if yes { m.usePassword(h) }
        return m
    }
    private func problem(_ h: HostList.Host, _ m: Monitored, has: Bool = true, known: @escaping (ServerKey) -> Bool = { _ in true }) -> Monitored.Reason? {
        Monitored.problem(h, m.entry(h), hasPassword: { _ in has }, isKnown: known)
    }
    private func login(_ h: HostList.Host, _ m: Monitored) -> PasswordLogin? { Monitored.connection(m.entry(h)!, to: h, helper: "/helper").passwordLogin }

    func testOnlyWhenAllOfItHolds() {
        let h = listed(saved()), m = book(h)
        XCTAssertNil(problem(h, m))
        XCTAssertEqual(login(h, m), PasswordLogin(account: h.saved!.id.uuidString, helper: "/helper"))
        XCTAssertEqual(problem(h, book(h, yes: false)), .password)
        XCTAssertNil(login(h, book(h, yes: false)))
        XCTAssertEqual(problem(h, m, has: false), .noPassword)
        XCTAssertEqual(problem(h, m, known: { _ in false }), .unknown)
        for a in ["web-1.example.com", "203.0.113.5", "172.32.0.1"] {
            let h = listed(saved(a))
            XCTAssertEqual(problem(h, book(h)), .publicPassword, a)
        }
        func with(_ f: (inout SavedHost) -> Void) -> Monitored.Reason? { let h = listed(saved("10.0.0.9", f)); return problem(h, book(h), known: { $0.host != "10.0.0.7" }) }
        XCTAssertNil(with { $0.jumps = [JumpHost(host: "10.0.0.1", user: "me", keyPath: "/k/id")] })
        XCTAssertEqual(with { $0.jumps = [JumpHost(host: "jump.example.com", user: "me", keyPath: "/k/id")] }, .publicPassword)
        XCTAssertEqual(with { $0.jumps = [JumpHost(host: "10.0.0.7", user: "me", keyPath: "/k/id")] }, .unknown)
        XCTAssertEqual(with { $0.jumps = [JumpHost(host: "10.0.0.1", user: "me", keyPath: "/k/id_sk")] }, .touch)
        XCTAssertEqual(with { $0.proxy = .command("nc %h %p") }, .proxy)
        XCTAssertEqual(with { $0.proxy = .socks5(host: "10.0.0.2", port: 1080) }, .proxy)
    }

    func testAYesIsForOneLogin() {
        let s = saved(), h = listed(s), m = book(h)
        func after(_ f: (inout SavedHost) -> Void) -> Bool {
            var o = s, b = m
            f(&o)
            let n = listed(o)
            XCTAssertNil(login(n, Monitored.with(b.list[0], n)), "not even before the book follows")
            b.follow([n])
            let was = b.list[0].usesPassword
            // And it doesn't come back with the old address.
            b.follow([h])
            XCTAssertEqual(b.list[0].usesPassword, was)
            return was
        }
        XCTAssertFalse(after { $0.host = "10.0.0.10" })
        XCTAssertFalse(after { $0.port = 2222 })
        XCTAssertFalse(after { $0.user = "root" })
        XCTAssertFalse(after { $0.auth = .key; $0.identity = "/k/id" })
        XCTAssertFalse(after { $0.jumps = [JumpHost(host: "10.0.0.1", user: "me", keyPath: "/k/id")] })
        // The same address from another computer or a file has its own password.
        XCTAssertFalse(after { $0 = SavedHost(id: UUID(), host: $0.host, port: 22, user: "ops", auth: .password) })
        var b = m
        b.follow([listed({ var o = s; o.label = "renamed"; o.theme = "red"; return o }())])
        XCTAssertTrue(b.list[0].usesPassword)
        b.forgetPassword(h)
        XCTAssertFalse(b.list[0].usesPassword)
    }

    func testASharedLogin() {
        var i = ops
        i.auth = .password
        let h = listed(saved { $0.identityID = i.id }, [i])
        var m = book(h)
        XCTAssertEqual(login(h, m)?.account, i.id.uuidString)
        m.passwordStopped(m.list[0].id, .refused)
        m.passwordSaved(UUID().uuidString)
        XCTAssertEqual(problem(h, m), .stopped(.refused), "another login's password")
        m.passwordSaved(i.id.uuidString)
        XCTAssertNil(problem(h, m))
    }

    func testARefusalStaysAfterARestart() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mon-" + UUID().uuidString), store = MonitoredStore(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let h = listed(saved())
        var m = book(h)
        for why in [PasswordLogin.Stop.refused, .more, .keychain] {
            m.passwordStopped(m.list[0].id, why)
            try store.save(m)
            let again = try XCTUnwrap(store.load())
            XCTAssertEqual(again, m)
            XCTAssertEqual(problem(h, again), .stopped(why))
            XCTAssertNil(login(h, again))
        }
        // "Try again" is another yes.
        m.usePassword(h)
        XCTAssertNil(problem(h, m))
        // A file of 516 has no yes in it.
        let old = #"{"list":[{"address":"ops@10.0.0.9","host":"\#(h.id)","id":"\#(UUID().uuidString)"}]}"#
        let b = try JSONDecoder().decode(Monitored.self, from: Data(old.utf8))
        XCTAssertFalse(b.list[0].usesPassword)
        XCTAssertEqual(problem(h, b), .password)
        let next = #""a word of a later version""#
        XCTAssertEqual(try JSONDecoder().decode(PasswordLogin.Stop.self, from: Data(next.utf8)), .refused)
    }

    func testTheWords() {
        typealias R = Monitored.Reason
        XCTAssertEqual(R.password.short, "Needs your OK")
        XCTAssertEqual(R.password.advice?.title, "It logs in with a password")
        XCTAssertEqual(R.noPassword.advice?.title, "Save its password first")
        XCTAssertEqual(R.stopped(.refused).advice?.title, "Its saved password was refused")
        let one = Wording.monitorQuestion(able: [], not: [], passwords: ["nas"])
        XCTAssertEqual(one.title, "Monitor nas?")
        XCTAssertTrue(one.body.hasPrefix("Tunnels logs in by itself with the saved password") && one.body.contains("this server only") && !one.body.contains("Tick"), one.body)
        let many = Wording.monitorQuestion(able: ["a"], not: [("d", "It goes through a proxy.")], passwords: ["b", "c"])
        XCTAssertEqual(many.title, "Monitor 4 servers?")
        XCTAssertTrue(many.body.contains("Tunnels logs in to a once") && many.body.contains("2 servers log in with a password") && many.body.contains("d: It goes through a proxy."), many.body)
    }

    /// "Add and monitor": one button for the server, its monitoring and its password.
    func testOneButtonStartsIt() {
        let h = listed(saved())
        XCTAssertNil(Monitored.whyNot(h))
        var m = Monitored()
        m.start(h)
        XCTAssertNil(problem(h, m))
        XCTAssertEqual(problem(h, m, known: { _ in false }), .unknown, "its identity is still checked first")
        // A login that was refused isn't tried again by saving something else.
        m.passwordStopped(m.list[0].id, .refused)
        m.start(h)
        XCTAssertEqual(m.list.count, 1)
        XCTAssertEqual(problem(h, m), .stopped(.refused))
        // Another login is another yes.
        var o = h.saved!
        XCTAssertFalse(m.isNewYes(h))
        o.user = "root"
        XCTAssertTrue(m.isNewYes(listed(o)))
        m.start(listed(o))
        XCTAssertEqual(m.list.count, 1)
        XCTAssertNil(problem(listed(o), m))
        XCTAssertEqual(Monitored.whyNot(listed(saved("203.0.113.5"))), .publicPassword)
        XCTAssertTrue(Wording.monitorQuestion(able: [], not: [], passwords: ["nas"], check: true).body.contains("you check that first"))
    }

    func testWhichIdentityIsChecked() {
        let one = listed(saved()), hop = listed(saved("10.0.0.9") { $0.jumps = [JumpHost(host: "10.0.0.1", user: "me", keyPath: "/k/id")] })
        XCTAssertEqual(Monitored.toCheck(one, isKnown: { _ in false }), ServerKey(host: "10.0.0.9", port: 22))
        XCTAssertNil(Monitored.toCheck(one, isKnown: { _ in true }))
        XCTAssertEqual(Monitored.toCheck(hop, isKnown: { _ in false }), ServerKey(host: "10.0.0.1", port: 22))
        XCTAssertNil(Monitored.toCheck(hop, isKnown: { $0.host == "10.0.0.1" }), "it can't be asked from here")
    }

    func testWhatSshIsTold() {
        let h = listed(saved()), t = Monitored.connection(book(h).list[0], to: h, helper: "/helper")
        let a = SSHCommandBuilder().arguments(for: t), o = Set(zip(a, a.dropFirst()).filter { $0.0 == "-o" }.map(\.1))
        XCTAssertEqual(a.first, "-N")
        for x in ["NumberOfPasswordPrompts=1", "PreferredAuthentications=password", "PasswordAuthentication=yes", "KbdInteractiveAuthentication=no", "PubkeyAuthentication=no",
                  "StrictHostKeyChecking=yes", "ForwardAgent=no", "IdentityAgent=none", "RequestTTY=no", "ClearAllForwardings=yes", "BatchMode=no"] { XCTAssertTrue(o.contains(x), x) }
        XCTAssertFalse(o.contains("PasswordAuthentication=no") || o.contains("BatchMode=yes") || o.contains("PreferredAuthentications=publickey"))
        XCTAssertFalse(a.contains("-i") || a.contains("-A") || a.contains("-t"))
        XCTAssertEqual(t.passwordLogin?.environment["SSH_ASKPASS"], "/helper")
        XCTAssertEqual(t.passwordLogin?.environment["SSH_ASKPASS_REQUIRE"], "force")
        // Its connection is the one that a session with that password opens.
        XCTAssertEqual(t.connectionIdentity(), h.server.connectionIdentity(saved: h.saved))
        // Never for anything but a monitor, and never saved.
        var plain = t
        plain.isMonitor = false
        XCTAssertTrue(SSHCommandBuilder().arguments(for: plain).contains("PasswordAuthentication=no"))
        XCTAssertFalse(String(decoding: try! JSONEncoder().encode(t), as: UTF8.self).contains("helper"))
    }

    func testWhichQuestionIsAnswered() {
        for p in ["ops@10.0.0.9's password: ", "ops@nas.lan's password:"] { XCTAssertTrue(PasswordLogin.isPrompt(p), p) }
        for p in ["Password: ", "(ops@nas) Password: ", "Verification code: ", "Enter ops@nas's old password: ", "Enter ops@nas's new password: ", "Retype ops@nas's new password: ",
                  "Enter passphrase for key '/k/id': ", "Are you sure you want to continue connecting (yes/no/[fingerprint])? ", "x\nops@nas's password: "] { XCTAssertFalse(PasswordLogin.isPrompt(p), p) }
    }

    func testHowItsEndIsTaken() {
        func stop(_ l: [String], up: Bool = false) -> PasswordLogin.Stop? { PasswordLogin.stop(l, FailureClassifier.classify(lines: l, authenticated: up, exitCode: 255), authenticated: up) }
        let given = [PasswordLogin.reading, PasswordLogin.given], closed = "Connection closed by 10.0.0.9 port 22"
        XCTAssertEqual(stop(given + ["ops@nas: Permission denied (publickey,password)."]), .refused)
        XCTAssertEqual(stop(given + [closed]), .refused, "it can't be told, so it counts")
        XCTAssertEqual(stop(given + ["Connection to 10.0.0.9 timed out"]), .refused)
        XCTAssertEqual(stop(given), .refused)
        XCTAssertEqual(stop(given + ["Authenticated using \"password\" with partial success.", "ops@nas: Permission denied (keyboard-interactive)."]), .more)
        XCTAssertEqual(stop(["ops@nas: Permission denied (publickey)."]), .more)
        XCTAssertEqual(stop(["ops@nas: Permission denied (publickey,password)."]), .refused)
        XCTAssertEqual(stop([PasswordLogin.another]), .more)
        XCTAssertEqual(stop([PasswordLogin.reading]), .keychain)
        for l in [closed, "ssh: connect to host 10.0.0.9 port 22: Connection refused", "ssh: connect to host 10.0.0.9 port 22: Host is down", "ssh: connect to host 10.0.0.9 port 22: Operation timed out"] { XCTAssertNil(stop([l]), l) }
        XCTAssertNil(stop(["Host key verification failed."]), "that stops it anyway, with its own words")
        XCTAssertNil(stop(given + ["Authenticated to nas ([10.0.0.9]:22) using \"password\".", closed], up: true))
    }

    // MARK: With the supervisor and a stand-in for ssh

    private var sups: [Supervisor] = []
    override func tearDown() { sups.forEach { $0.shutdown() } }

    private final class Stops: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [PasswordLogin.Stop] = []
        func add(_ s: PasswordLogin.Stop) { lock.lock(); all.append(s); lock.unlock() }
        var list: [PasswordLogin.Stop] { lock.lock(); defer { lock.unlock() }; return all }
    }

    private func start(_ mode: String, password: String = "secret-word", address: String = "10.0.0.9", _ tweak: (inout Tunnel) -> Void = { _ in }) throws -> (FakeSSH, Supervisor, Tunnel, Stops) {
        let fake = try FakeSSH()
        fake.setMode(mode)
        let helper = fake.dir.appendingPathComponent("helper").path
        try "#!/bin/bash\necho asked >> '\(fake.dir.path)/asked'\necho '\(PasswordLogin.reading)' >&2\necho '\(PasswordLogin.given)' >&2\necho '\(password)'\n".write(toFile: helper, atomically: true, encoding: .utf8)
        chmod(helper, 0o755)
        var p = Policy()
        p.backoff = Backoff(steps: [0.05])
        p.killGrace = 0.3
        p.upGrace = 0.3
        p.passwordGrace = 1
        let s = Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false)), stops = Stops()
        sups.append(s)
        s.onPasswordStop = { _, w in stops.add(w) }
        let h = listed(saved(address))
        var t = Monitored.connection(book(h).list[0], to: h, helper: helper)
        tweak(&t)
        s.apply([t])
        return (fake, s, t, stops)
    }
    private func asked(_ f: FakeSSH) -> Int { ((try? String(contentsOf: f.dir.appendingPathComponent("asked"), encoding: .utf8)) ?? "").split(separator: "\n").count }

    func testItLogsInOnce() throws {
        let (fake, s, t, stops) = try start("pw")
        waitUntil { s.info(t.id)?.state.isUp == true }
        XCTAssertEqual(asked(fake), 1)
        XCTAssertTrue(stops.list.isEmpty)
        XCTAssertFalse(fake.calls.joined().contains("secret-word"))
        XCTAssertEqual(try String(contentsOf: fake.dir.appendingPathComponent("environments"), encoding: .utf8), "0 SSH_ASKPASS_REQUIRE=force\n")
        XCTAssertFalse(s.info(t.id)!.log.joined().contains("secret-word"))
    }

    func testOneRefusalStopsIt() throws {
        for (mode, password, why) in [("pw", "wrong", PasswordLogin.Stop.refused), ("pwclosed", "secret-word", .refused), ("pwhang", "secret-word", .refused), ("pwmore", "secret-word", .more), ("pwnone", "secret-word", .more)] {
            let (fake, s, t, stops) = try start(mode, password: password)
            waitUntil(8, mode) { s.info(t.id)?.state.isFailed == true }
            // A change of the network or the same list again starts nothing.
            s.setNetwork(online: false); s.setNetwork(online: true)
            s.willSleep(); s.didWake()
            s.apply([t])
            Thread.sleep(forTimeInterval: 0.4)
            XCTAssertEqual(fake.calls.count, 1, mode)
            XCTAssertEqual(stops.list, [why], mode)
            XCTAssertEqual(asked(fake), mode == "pwnone" ? 0 : 1, mode)
            let said = (s.info(t.id)?.lastProblem ?? "") + s.info(t.id)!.log.joined() + s.info(t.id)!.events.compactMap(\.detail).joined()
            XCTAssertFalse(said.contains("secret-word") || said.contains("wrong"), said)
        }
    }

    func testALostNetworkIsNoRefusal() throws {
        let (fake, s, _, stops) = try start("pwbefore")
        waitUntil { fake.calls.count == 2 }
        XCTAssertEqual(asked(fake), 0)
        XCTAssertTrue(stops.list.isEmpty)
        s.shutdown()
        let (drop, d, t, none) = try start("pwdrop")
        waitUntil { self.asked(drop) == 2 }
        XCTAssertTrue(none.list.isEmpty)
        XCTAssertLessThan(d.logins(t).used, 10)
    }

    /// "Stop using its password" while a session goes over it: it stays, and
    /// when it breaks no new login is made.
    func testKeptOnlyForASessionItMakesNoNewLogin() throws {
        let (fake, s, t, stops) = try start("pw")
        waitUntil { s.info(t.id)?.state.isUp == true }
        let kept = try XCTUnwrap(Monitored.kept(t, wanted: nil, isUsed: true))
        s.apply([kept])
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(s.info(t.id)?.state.isUp, true)
        XCTAssertEqual(fake.calls.count, 1)
        s.willSleep(); s.didWake()
        s.setNetwork(online: false); s.setNetwork(online: true)
        s.reconnect(t.id)
        Thread.sleep(forTimeInterval: 0.6)
        XCTAssertEqual(asked(fake), 1)
        XCTAssertNotEqual(s.info(t.id)?.state.isUp, true)
        XCTAssertTrue(stops.list.isEmpty)
        // The person allows it again: now it logs in.
        s.apply([t])
        waitUntil { s.info(t.id)?.state.isUp == true }
        XCTAssertEqual(asked(fake), 2)
    }

    func testNeverForAnythingElse() throws {
        let (a, s, t, _) = try start("pw", address: "203.0.113.5")
        waitUntil { s.info(t.id)?.lastProblem == Wording.passwordOnlyPrivate }
        XCTAssertFalse(s.info(t.id)!.state.isFailed)
        let (b, s2, t2, _) = try start("pw") { $0.isMonitor = false }
        waitUntil { s2.info(t2.id)?.state.isFailed == true }
        let (c, s3, t3, _) = try start("pw") { $0.forwards = [.local(18099, 80)] }
        waitUntil { s3.info(t3.id)?.state.isFailed == true }
        XCTAssertTrue(a.calls.isEmpty && b.calls.isEmpty && c.calls.isEmpty)
        // Another way there, over the internet, gets none either.
        let (d, s4, t4, _) = try start("pw") { $0.host = "10.0.0.11" }
        waitUntil { s4.info(t4.id)?.state.isUp == true }
        var w = WaysBook()
        w.set(ServerWays(server: ServerKey(host: "10.0.0.11", port: 22), ways: [ServerWay(name: "Away", host: "nas.example.com")]))
        s4.setWays(w)
        s4.reconnect(t4.id)
        waitUntil { s4.info(t4.id)?.lastProblem == Wording.passwordOnlyPrivate }
        XCTAssertEqual(d.calls.count, 1)
        XCTAssertEqual(asked(d), 1)
    }
}

extension Monitored {
    fileprivate static func with(_ e: Entry, _ h: HostList.Host) -> Monitored {
        var x = e
        (x.host, x.address) = (h.id, h.address)
        return try! JSONDecoder().decode(Monitored.self, from: JSONEncoder().encode(["list": [x]]))
    }
}
