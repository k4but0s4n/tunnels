import XCTest
@testable import TunnelsCore

final class MonitoredTests: XCTestCase {
    private func host(_ n: String, _ a: String? = nil, key: String = "/k/id_ed25519", saved: SavedHost? = nil) -> HostList.Host {
        HostList.Host(id: "config:" + n, name: n, detail: "", tunnelUp: nil, server: Tunnel(name: n, host: a ?? n + ".example.net", user: "ops", keyPath: key, forwards: [.local(8080, 80)]), saved: saved)
    }

    func testTheBook() throws {
        var m = Monitored()
        XCTAssertTrue(m.add(host("a")))
        XCTAssertFalse(m.add(host("a")))
        // Saved in Tunnels later: another id, the same place.
        var h = host("a")
        h.id = "saved:1"
        XCTAssertNotNil(m.entry(h))
        m.follow([h])
        XCTAssertEqual(m.list[0].host, "saved:1")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mon-" + UUID().uuidString), s = MonitoredStore(directory: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        XCTAssertEqual(s.load(), Monitored())
        try s.save(m)
        XCTAssertEqual(s.load(), m)
        let f = dir.appendingPathComponent("monitored.json")
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int), 0o600)
        XCTAssertFalse(try String(contentsOf: f, encoding: .utf8).contains("id_ed25519"), "no key, not even its path")
        try "junk".write(to: f, atomically: true, encoding: .utf8)
        XCTAssertNil(s.load())
        m.remove(h)
        XCTAssertTrue(m.list.isEmpty)
    }

    func testWhoItLogsInToByItself() {
        let all: (ServerKey) -> Bool = { _ in true }
        XCTAssertNil(Monitored.problem(host("a"), isKnown: all))
        XCTAssertEqual(Monitored.problem(host("a"), isKnown: { _ in false }), .unknown)
        XCTAssertEqual(Monitored.problem(host("a", key: "/k/id_ed25519_sk"), isKnown: all), .touch)
        XCTAssertEqual(Monitored.problem(host("a", key: ""), isKnown: all), .noKey)
        var p = SavedHost(host: "a.example.net", port: 22, user: "ops", identity: "")
        p.auth = .password
        XCTAssertEqual(Monitored.problem(host("a", saved: p), isKnown: { _ in false }), .publicPassword, "the first thing to do")
        var hop = host("a")
        hop.server.jump = JumpHost(host: "bastion", user: "me", keyPath: "/k/id")
        XCTAssertNotNil(Monitored.problem(hop, isKnown: { $0.host != "bastion" }), "the way there has to be known too")
    }

    func testWhatToDoAboutIt() {
        typealias R = Monitored.Reason
        let own: [R] = [.publicPassword, .noKey, .unknown], others: [R] = [.touch, .agent("1Password"), .proxy, .notAServer]
        XCTAssertEqual(own.map(\.short), ["Needs a key", "Needs a key", "Check its identity"])
        XCTAssertTrue(own.allSatisfy { $0.advice != nil })
        for r in others { XCTAssertNil(r.advice); XCTAssertEqual(r.short, "Nothing open to it") }
        XCTAssertEqual(R.publicPassword.advice?.title, "It needs a key to be read all the time")
        XCTAssertTrue(R.publicPassword.advice!.text.hasPrefix("Tunnels uses a saved password by itself only on your own network."))
        XCTAssertTrue(R.agent("1Password").text.contains("1Password"))
        XCTAssertEqual(Set((own + others).map(\.text)).count, 7)
    }

    /// After its key was set up it is the same host in the list, now with a key.
    func testAKeyThatWasSetUp() {
        let ops = SavedIdentity(name: "ops", user: "ops")
        for shared in [false, true] {
            var s = SavedHost(host: "a.example.net", port: 22, user: "ops", identity: "")
            s.auth = .password
            var i = ops; i.auth = .password
            if shared { s.identityID = i.id }
            func list() -> HostList.Host { HostList.make(tunnels: [], config: [], up: [], recents: [], saved: [s.resolved([i])]).all[0] }
            var m = Monitored()
            m.add(list())
            XCTAssertEqual(Monitored.problem(list(), isKnown: { _ in true }), .publicPassword)
            (s.identityID, s.auth, s.identity) = (nil, .key, "/k/tunnels_a")
            XCTAssertNil(Monitored.problem(list(), isKnown: { _ in true }))
            XCTAssertEqual(m.entry(list())?.id, m.list[0].id)
        }
    }

    func testItSaysWhyItWaitsAfterAKeyWasSetUp() {
        let now = Date()
        XCTAssertEqual(Wording.monitorWait(now.addingTimeInterval(540), now: now, used: 2, limit: 3),
                       "It connects by itself in 9 min. 2 of the 3 logins allowed in 10 minutes were used, and the last one is kept for you.")
    }

    func testItsConnectionForwardsNothing() {
        let t = Monitored.connection(.init(host: "config:a", address: ""), to: host("a"))
        XCTAssertTrue(t.isMonitor && t.forwards.isEmpty && !t.paused)
        let a = SSHCommandBuilder().arguments(for: t)
        XCTAssertEqual(a.first, "-N")
        for o in SSHCommandBuilder.requiredOptions { XCTAssertTrue(a.contains(o), o) }
        XCTAssertFalse(a.contains { ["-L", "-R", "-D", "-A"].contains($0) })
        XCTAssertFalse(String(decoding: try! JSONEncoder().encode(t), as: UTF8.self).contains("isMonitor"))
    }

    func testWhichRun() {
        func c(_ s: String, _ f: (inout Monitored.Candidate) -> Void = { _ in }) -> Monitored.Candidate { var x = Monitored.Candidate(id: UUID(), server: ServerKey(host: s, port: 22)); f(&x); return x }
        let new = c("a"), twin = c("A"), open = c("b") { $0.isOpenElsewhere = true }, up = c("c") { $0.isRunning = true; $0.isUp = true; $0.isOpenElsewhere = true },
            stopped = c("d") { $0.isRunning = true; $0.hasFailed = true; $0.isOpenElsewhere = true }, trying = c("e") { $0.isRunning = true; $0.isOpenElsewhere = true },
            off = c("f") { $0.isWanted = false; $0.isRunning = true; $0.isUp = true }, used = c("g") { $0.isWanted = false; $0.isRunning = true; $0.isUp = true; $0.isUsed = true }
        XCTAssertEqual(Monitored.running([new, twin, open, up, stopped, trying, off, used]), [new.id, up.id, stopped.id, used.id])
    }

    func testTheQuestion() {
        XCTAssertEqual(Wording.monitorQuestion(able: ["pve"], not: []).title, "Monitor pve?")
        XCTAssertTrue(Wording.monitorQuestion(able: ["pve"], not: []).body.hasPrefix("Tunnels logs in to it once and keeps that connection open"))
        let q = Wording.monitorQuestion(able: ["a", "b"], not: [("c", "It logs in with a password.")])
        XCTAssertEqual(q.title, "Monitor 3 servers?")
        XCTAssertTrue(q.body.contains("each of 2 servers once, one after the other") && q.body.contains("c: It logs in with a password."), q.body)
        XCTAssertTrue(Wording.monitorQuestion(able: [], not: [("c", "It logs in with a password.")]).body.contains("only while a session or tunnel is open"))
    }

    // MARK: With the supervisor and a stand-in for ssh

    private func supervisor(_ fake: FakeSSH, _ tweak: (inout Policy) -> Void) -> Supervisor {
        var p = Policy()
        p.backoff = Backoff(steps: [0.05])
        p.killGrace = 0.5
        p.monitorApart = 0.4
        p.portWatchFirst = 0.05
        tweak(&p)
        return Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false))
    }
    private func monitor(_ fake: FakeSSH, _ host: String) -> Tunnel {
        var t = Tunnel(name: host, host: host, user: "me", keyPath: fake.makeKey(), forwards: [])
        t.isMonitor = true
        return t
    }

    func testOneAfterTheOther() throws {
        let fake = try FakeSSH(), sup = supervisor(fake) { _ in }
        defer { sup.shutdown() }
        let l = (1...3).map { monitor(fake, "m\($0).example.net") }
        let began = Date()
        sup.apply(l)
        XCTAssertLessThanOrEqual(fake.calls.count, 1)
        waitUntil { l.allSatisfy { sup.info($0.id)?.state.isUp == true } }
        XCTAssertGreaterThan(Date().timeIntervalSince(began), 0.75)
        XCTAssertEqual(fake.calls.count, 3, "and no list of ports is asked for")
        // Another list of the same ones changes nothing.
        sup.apply(l)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(fake.calls.count, 3)
    }

    func testItLeavesALoginAndStopsAfterTwoRefusals() throws {
        let fake = try FakeSSH(), sup = supervisor(fake) { $0.monitorApart = 0.01; $0.stableAfter = 0 }
        defer { sup.shutdown() }
        let notices = NSLock()
        var said = 0
        sup.onNotice = { _ in notices.lock(); said += 1; notices.unlock() }
        fake.setMode("drop", for: "m1.example.net")
        fake.setMode("refuse", for: "m2.example.net")
        let a = monitor(fake, "m1.example.net"), b = monitor(fake, "m2.example.net")
        sup.apply([a, b])
        waitUntil { if case .waiting(_, .loginLimit)? = sup.info(a.id)?.state { return sup.info(b.id)?.state.isFailed == true }; return false }
        XCTAssertEqual(sup.logins(a).used, 2, "one of three is left for the person")
        XCTAssertEqual(sup.logins(b).used, 2)
        XCTAssertEqual(sup.info(b.id)?.lastProblem, Wording.refusedStop)
        notices.lock(); defer { notices.unlock() }
        XCTAssertEqual(said, 0)
    }
}
