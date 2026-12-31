import XCTest
@testable import TunnelsCore

/// A server that is deleted, on the Terminal page or under Servers, and what
/// becomes of the connection that monitors it.
final class ServerDeletionTests: XCTestCase {
    private func saved(_ name: String, _ host: String, port: Int = 22, user: String = "ops") -> SavedHost {
        var s = SavedHost(label: name, host: host, port: port, user: user)
        s.auth = .password
        return s
    }
    private func list(_ s: [SavedHost], _ t: [Tunnel] = [], _ c: [Tunnel] = []) -> HostList { HostList.make(tunnels: t, config: c, up: [], recents: [], saved: s) }
    private func tunnel(_ name: String, _ host: String, user: String = "ops") -> Tunnel { Tunnel(name: name, host: host, user: user, keyPath: "/k", forwards: [.local(15432, 5432)]) }

    func testOneRowIsOneAddressAndPort() {
        let l = list([saved("A", "10.0.0.5"), saved("B", "10.0.0.5", user: "root"), saved("C", "10.0.0.5", port: 2222), saved("D", "10.0.0.6")], [tunnel("Web", "10.0.0.5", user: "deploy")])
        XCTAssertEqual(l.sameServer(l.all.first { $0.name == "A" }!).map(\.name).sorted(), ["A", "B", "Web"])
        XCTAssertEqual(l.sameServer(l.all.first { $0.name == "C" }!).map(\.name), ["C"])
    }

    /// The tunnel's entry comes up when the host that stood for it goes. It is
    /// put away with it, and a host saved for that address later is listed.
    func testDeletedAndAddedAgain() {
        let t = tunnel("Web", "10.0.0.5"), s = saved("A", "10.0.0.5")
        let before = list([s], [t]), after = list([], [t]), gone = after.uncovered(since: before)
        XCTAssertEqual(before.all.map(\.name), ["A"])
        XCTAssertEqual(gone, [t.id.uuidString])
        XCTAssertTrue(after.hiding(gone).shown.all.isEmpty)
        XCTAssertEqual(list([saved("Again", "10.0.0.5")], [t]).hiding(gone).shown.all.map(\.name), ["Again"])
    }

    func testMonitoringEndsWithTheHost() {
        let a = saved("A", "10.0.0.5"), twin = saved("Twin", "10.0.0.5"), l = list([a, twin]), h = l.all.first { $0.name == "A" }!
        var m = Monitored()
        m.add(h)
        m.usePassword(h)
        var both = m
        both.deleted(l.all, left: [])
        XCTAssertTrue(both.list.isEmpty)
        // The other one logs in to the same place, but the yes wasn't for it.
        let left = list([twin]).all
        m.deleted([h], left: left)
        XCTAssertEqual(m.list.count, 1)
        m.follow(left)
        XCTAssertFalse(m.list[0].usesPassword)
    }

    func testTheReadingsGoToo() {
        let k = ServerKey(host: "10.0.0.5", port: 22), other = ServerKey(host: "10.0.0.6", port: 22)
        var b = HealthBook()
        for s in [k, other] { _ = b.take(ServerHealth(), from: s, now: Date()) }
        b.setTells(false, .disk, for: k)
        b.forget(k)
        XCTAssertNil(b[k].readAt)
        XCTAssertTrue(b[k].tells(.disk))
        XCTAssertNotNil(b[other].readAt)
    }

    func testTheQuestion() {
        let l = list([saved("A", "10.0.0.5"), saved("B", "10.0.0.5", user: "root")]).all
        let two = Wording.deleteHosts(l, open: 0, inServers: true, monitored: true)
        XCTAssertEqual(two.title, "Delete 2 hosts?")
        for w in ["one server under Servers: A (ops@10.0.0.5), B (root@10.0.0.5)", "All of them go.", "saved passwords", "stops monitoring them", "Your tunnels"] { XCTAssertTrue(two.body.contains(w), w) }
        let one = Wording.deleteHosts([l[0]], open: 1, inServers: true)
        XCTAssertTrue(one.body.contains("It goes from the Terminal list and from Servers") && !one.body.contains("monitoring") && one.body.hasSuffix("stays open."))
        let other = Wording.deleteHosts([l[0]], open: 0, others: [l[1]]).body
        for w in ["\u{201C}B\u{201D} (root@10.0.0.5) in your Terminal list goes to the same server", "\u{201C}Delete Both\u{201D} takes that one away too, with its saved password", "Your tunnels"] { XCTAssertTrue(other.contains(w), w) }
        XCTAssertEqual(Wording.deleteAll(3), "Delete All 3")
        let vm = Wording.deleteHosts([l[0]], open: 0, inServers: true, machine: "build-vm")
        XCTAssertEqual(vm.title, "Delete the SSH login of \u{201C}build-vm\u{201D}?")
        XCTAssertTrue(vm.body.contains("The machine stays in Proxmox"))
        var s = saved("C", "10.0.0.7")
        s.identityID = UUID()
        XCTAssertTrue(Wording.deleteHosts(list([s]).all, open: 0).body.contains("The password of a shared login stays"))
    }

    // MARK: A connection that a session still goes over

    func testKeptWhileItIsUsed() {
        var run = Tunnel(name: "nas", host: "10.0.0.9", user: "ops", keyPath: "", forwards: [])
        run.isMonitor = true
        run.passwordLogin = PasswordLogin(account: "a", helper: "/helper")
        var plain = run
        plain.passwordLogin = nil
        var name = run
        name.name = "nas 2"
        XCTAssertNil(Monitored.kept(run, wanted: nil, isUsed: false))
        XCTAssertEqual(Monitored.kept(run, wanted: plain, isUsed: false), plain)
        XCTAssertEqual(Monitored.kept(nil, wanted: plain, isUsed: true), plain)
        for w in [nil, plain] {
            let k = Monitored.kept(run, wanted: w, isUsed: true)
            XCTAssertEqual(k?.isLeaving, true)
            XCTAssertEqual(k?.configurationOnly, run.configurationOnly, "it isn't started again")
        }
        XCTAssertEqual(Monitored.kept(run, wanted: name, isUsed: true), name)
        // Allowed again while it was still there.
        XCTAssertEqual(Monitored.kept(Monitored.kept(run, wanted: nil, isUsed: true), wanted: run, isUsed: true), run)
    }

    // MARK: Why a session didn't get in

    func testWhyALoginFailed() {
        func why(_ l: String, password: Bool = true) -> LoginTrouble { .of([l], byPassword: password) }
        let denied = "ops@10.0.0.5: Permission denied (publickey,password)."
        XCTAssertEqual(why(denied), .password)
        XCTAssertEqual(why(denied, password: false), .key)
        XCTAssertEqual(why("ssh: connect to host 10.0.0.5 port 22: Operation timed out"), .noAnswer)
        XCTAssertEqual(why("Connection closed by 10.0.0.5 port 22"), .closed)
        XCTAssertEqual(why("Host key verification failed."), .unknownIdentity)
        XCTAssertEqual(why("@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @"), .changedIdentity)
        let odd = why("Send your password to evil.example.com")
        XCTAssertEqual(odd, .other)
        XCTAssertFalse((odd.title + odd.text + odd.short).contains("evil"), "never the server's own words")
    }
}

/// "Don't ask again": an AI that gets the readings of any server.
final class ServerReaderTests: XCTestCase {
    private func own(_ address: String = "http://10.0.0.8:4000/v1") -> AIAccount { AIAccount(id: "a", kind: .key, provider: .compatible, address: address, model: "example-7b") }

    func testAYesIsForOneAIAtOneAddress() throws {
        var s = AISettings(), a = own()
        s.setReads(a, true)
        XCTAssertFalse(s.readsServers(a), "it isn't connected")
        s.accounts = [a, AIAccount(id: "b", kind: .chatgpt)]
        XCTAssertFalse(s.readsServers(a), "off until the person says so")
        s.setReads(a, true)
        XCTAssertTrue(s.readsServers(a))
        XCTAssertFalse(s.readsServers(s.accounts[1]))
        // Kept in the file, also with another model.
        a.model = "example-70b"
        s.accounts[0] = a
        s.dropOldReaders()
        let again = try JSONDecoder().decode(AISettings.self, from: JSONEncoder().encode(s))
        XCTAssertTrue(again.readsServers(a))
        // Another address, or another account with its id: gone, and not back.
        var moved = again
        moved.accounts[0] = own("http://10.0.0.99:4000/v1")
        XCTAssertFalse(moved.readsServers(moved.accounts[0]))
        XCTAssertFalse(moved.readsServers(a))
        moved.dropOldReaders()
        moved.accounts[0] = a
        XCTAssertFalse(moved.readsServers(a))
        var off = again
        off.setReads(a, false)
        XCTAssertFalse(off.readsServers(a))
        var without = again
        without.accounts.removeFirst()
        without.dropOldReaders()
        XCTAssertTrue(without.serverReaders.isEmpty)
        XCTAssertTrue(try JSONDecoder().decode(AISettings.self, from: Data("{}".utf8)).serverReaders.isEmpty)
        XCTAssertTrue(without.wholeReaders.isEmpty)
    }

    func testOneYesCountsForServersAndSessions() throws {
        var s = AISettings(), a = own()
        s.accounts = [a, AIAccount(id: "b", kind: .chatgpt)]
        XCTAssertNil(s.reads(a, [:]), "asked first")
        s.setReads(a, true)
        XCTAssertTrue(s.readsServers(a))
        XCTAssertEqual(s.reads(a, [:]), true)
        XCTAssertNil(s.reads(s.accounts[1], [:]), "another AI is asked about")
        XCTAssertEqual(s.reads(a, [:], never: true), false, "never this host wins")
        XCTAssertEqual(s.reads(a, ["a": false]), false, "Stop, or without it, wins in that session")
        // After a restart, and with another model.
        a.model = "example-70b"
        s.accounts[0] = a
        let again = try JSONDecoder().decode(AISettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(again.reads(a, [:]), true)
        var moved = again
        moved.accounts[0] = own("http://10.0.0.99:4000/v1")
        XCTAssertNil(moved.reads(moved.accounts[0], [:]), "another address")
        XCTAssertNil(moved.reads(a, [:]))
        moved.dropOldReaders()
        moved.accounts[0] = a
        XCTAssertNil(moved.reads(a, [:]), "and not back")
        var off = again
        off.setReads(a, false)
        XCTAssertNil(off.reads(a, [:]), "off asks again")
        XCTAssertFalse(off.readsServers(a))
    }

    /// "Don't ask again" said "Never a session".
    func testAYesFromBeforeIsForServersOnly() throws {
        let a = own()
        var s = AISettings()
        s.accounts = [a]
        s.setReads(a, true)
        for key in ["serverReaders", "readers"] { try beforeWas(key, s, a) }
    }

    private func beforeWas(_ key: String, _ s: AISettings, _ a: AIAccount) throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        json[key] = json.removeValue(forKey: "wholeReaders")
        var old = try JSONDecoder().decode(AISettings.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(old.readsServers(a))
        XCTAssertFalse(old.readsSessions(a))
        XCTAssertNil(old.reads(a, [:]), "a session is asked about once more")
        let kept = try JSONDecoder().decode(AISettings.self, from: JSONEncoder().encode(old))
        XCTAssertNil(kept.reads(a, [:]), "also after it was saved again")
        var off = old
        off.setReads(a, false)
        XCTAssertFalse(off.readsServers(a))
        old.setReads(a, true)
        XCTAssertEqual(old.reads(a, [:]), true)
        XCTAssertTrue(old.serverReaders.isEmpty && old.readers.isEmpty)
    }

    func testTheWords() {
        XCTAssertEqual(Wording.AI.letItSee(own()), "Let example-7b see your servers and Terminal sessions?")
        XCTAssertEqual(Wording.AI.whereItIs(own()), "10.0.0.8:4000")
        for names in [true, false] {
            let t = Wording.AI.seesWhat(names: names)
            XCTAssertTrue(t.contains("Servers") && t.contains("Terminal session") && t.contains("looks like a password replaced"))
            XCTAssertEqual(t.contains("addresses"), names)
        }
        XCTAssertTrue(Wording.AI.askedOnce(own()).contains("Settings"))
        XCTAssertTrue(Wording.AI.askGets(box: false, asks: true).hasSuffix("You are asked first."))
        XCTAssertFalse(Wording.AI.askGets(box: true, asks: false).contains("asked"))
        XCTAssertEqual(Wording.AI.askGets("Ubuntu 24.04", reads: nil, names: false, commands: true), "The AI gets only your question and this server\u{2019}s system (Ubuntu 24.04). It reads this session only if you allow it.")
        XCTAssertEqual(Wording.AI.askGets(nil, reads: false, names: false), "The AI gets only your question. It can\u{2019}t read this session.")
        XCTAssertEqual(Wording.AI.askGets(nil, reads: true, names: false), "The AI gets your question and the last lines here. Anything that looks like a password is hidden.")
        XCTAssertEqual(Wording.AI.askGets("Ubuntu 24.04", reads: true, names: true, commands: true),
                       "The AI gets your question, this server\u{2019}s system (Ubuntu 24.04), the last lines here and your commands with what they printed. Addresses and anything that looks like a password are hidden.")
    }
}
