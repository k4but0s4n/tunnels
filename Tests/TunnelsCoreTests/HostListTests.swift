import XCTest
@testable import TunnelsCore

/// The one list of hosts on the Terminal page: each once, all editable.
final class HostListTests: XCTestCase {
    private func server(_ name: String, _ user: String = "ops", _ host: String, group: String? = nil) -> Tunnel {
        Tunnel(name: name, host: host, user: user, keyPath: "/k/id_ed25519", forwards: [], group: group)
    }

    private func config(_ alias: String, _ user: String = "ops", _ host: String) -> Tunnel {
        var t = server(alias, user, host)
        t.sshConfigHost = alias
        return t
    }

    private func list(_ saved: [SavedHost] = [], tunnels: [Tunnel] = [], config: [Tunnel] = [], recents: [String] = []) -> HostList {
        HostList.make(tunnels: tunnels, config: config, up: [], recents: recents, saved: saved)
    }

    func testANameIsListedOnceAndTheSavedOneWins() {
        let saved = SavedHost(label: "Media", host: "10.0.0.5", user: "sam", identity: "/k")
        let l = list([saved], tunnels: [server("media", "root", "media.example.net")],
                     config: [config("media", "sam", "media.example.com"), config("nas", "sam", "nas.example.com")])
        XCTAssertEqual(l.all.map(\.name), ["Media", "nas"])
        XCTAssertEqual(l.all[0].address, "sam@10.0.0.5")
        XCTAssertEqual(l.all[0].also, ["root@media.example.net in your tunnels", "sam@media.example.com in ~/.ssh/config"])
        XCTAssertEqual(l.all[1].also, [])
        // The same address has nothing more to say.
        let same = SavedHost(label: "nas", host: "NAS.example.com", user: "sam", identity: "/k")
        XCTAssertEqual(list([same], config: [config("nas", "sam", "nas.example.com")]).all.map(\.also), [[]])
    }

    func testAnEditedConfigHostKeepsItsPlaceWhateverChanges() throws {
        let both = [config("build", "ci", "build.example.com"), config("build-arm", "ci", "build.example.com")]
        var s = try XCTUnwrap(list(config: both).all.first { $0.name == "build" }).editable
        XCTAssertEqual(s.configAlias, "build")
        s.label = "Builder"
        s.host = "10.0.0.7"
        s.user = "root"
        let l = list([s], config: both)
        XCTAssertEqual(l.all.map(\.name), ["build-arm", "Builder"], "not the old entry too, and the other name stays")
        XCTAssertEqual(l.all[1].also, ["ci@build.example.com in ~/.ssh/config"])
        XCTAssertEqual(list([s]).all.map(\.name), ["Builder"], "also once ~/.ssh/config no longer has it")
        let back = try JSONDecoder().decode(SavedHost.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.configAlias, "build")
    }

    func testEverySavedHostIsListed() {
        // Two logins of one server, as Duplicate makes them.
        let a = SavedHost(label: "web", host: "web.example.com", user: "ops", identity: "/k")
        let b = SavedHost(label: "web copy", host: "web.example.com", user: "ops", identity: "/other")
        XCTAssertEqual(list([a, b], tunnels: [server("Site", "ops", "web.example.com")]).all.map(\.name), ["web", "web copy"])
    }

    func testEveryHostCanBeEdited() {
        let own = SavedHost(label: "mine", host: "mine.example.com", user: "sam", identity: "/k")
        let l = list([own], tunnels: [server("Metrics", "ops", "metrics.example.com", group: "Work")], config: [config("edge", "admin", "edge.example.com")])
        XCTAssertEqual(l.all.count, 3)
        for h in l.all {
            XCTAssertNil(h.editable.problem, h.name)
            XCTAssertEqual(h.editable.name, h.name)
            XCTAssertEqual(h.editable.address, h.address)
        }
        let by = Dictionary(uniqueKeysWithValues: l.all.map { ($0.name, $0) })
        XCTAssertEqual(by["mine"]?.editable, own)
        XCTAssertNil(by["mine"]?.origin)
        XCTAssertNil(by["mine"]?.editNote)
        XCTAssertEqual(by["Metrics"]?.origin, "Your tunnels")
        XCTAssertEqual(by["Metrics"]?.editNote, "Saved in Tunnels. The tunnel stays as it is.")
        XCTAssertEqual(by["Metrics"]?.editable.group, "Work")
        XCTAssertNil(by["Metrics"]?.editable.configAlias)
        XCTAssertEqual(by["edge"]?.origin, "~/.ssh/config")
        XCTAssertEqual(by["edge"]?.editNote, "Saved in Tunnels. Your ~/.ssh/config stays as it is.")
    }

    func testAHostWithoutAKeySaysSo() throws {
        var c = config("bare", "u", "bare.example.com")
        XCTAssertFalse(try XCTUnwrap(list(config: [c]).all.first).needsKey)
        c.keyPath = ""
        XCTAssertTrue(try XCTUnwrap(list(config: [c]).all.first).needsKey)
        c.agent = AgentKey(socket: "~/agent.sock", publicKey: "")
        XCTAssertFalse(try XCTUnwrap(list(config: [c]).all.first).needsKey)
        let pw = SavedHost(label: "pw", host: "pw.example.com", user: "u", auth: .password)
        XCTAssertFalse(try XCTUnwrap(list([pw]).all.first).needsKey)
    }

    func testGroupsComeInOrderWithNoGroupLast() {
        let l = list([SavedHost(label: "loose", host: "a.example.com", user: "u", identity: "/k"),
                      SavedHost(label: "b", host: "b.example.com", user: "u", group: "Work", identity: "/k"),
                      SavedHost(label: "a", host: "c.example.com", user: "u", group: "work", identity: "/k")],
                     tunnels: [server("db", "u", "db.example.com", group: "Home")], config: [config("edge", "u", "edge.example.com")],
                     recents: ["config:edge"])
        XCTAssertEqual(l.sections.map(\.title), ["Work", "Home", "No group"])
        XCTAssertEqual(l.sections.map { $0.hosts.map(\.name) }, [["a", "b"], ["db"], ["edge", "loose"]], "last used first, then by name")
    }

    func testHidingAndShowingAgain() {
        let l = list(tunnels: [server("db", "u", "db.example.com", group: "Home")], config: [config("aur", "aur", "aur.example.org")])
        let (shown, hidden) = l.hiding(["config:aur", "gone"])
        XCTAssertEqual(shown.sections.map(\.title), ["Home"], "an empty group isn't shown")
        XCTAssertEqual(hidden.map(\.name), ["aur"])
        XCTAssertEqual(l.hiding([]).shown, l)
    }

    func testAnOpenSessionFollowsAHostThatGetsSaved() throws {
        let h = try XCTUnwrap(list(config: [config("edge", "admin", "edge.example.com")]).all.first)
        var s = h.editable
        s.label = "Edge"
        s.theme = "Nord"
        let same = try XCTUnwrap(h.adopting(s))
        XCTAssertEqual(same.id, "saved:" + s.id.uuidString)
        XCTAssertEqual(same.name, "Edge")
        XCTAssertEqual(same.saved, s)
        XCTAssertEqual(same.server, h.server, "it keeps the connection it has")
        s.identity = "/k/other"
        let other = try XCTUnwrap(h.adopting(s))
        XCTAssertEqual(other.id, same.id)
        XCTAssertNil(other.saved, "another key counts from the next session")
        s.host = "10.0.0.9"
        XCTAssertNil(h.adopting(s), "that is another server")
    }

    func testRecentsKeepMoreHostsThanAnyListHas() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("recents-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let r = TerminalRecents(url: url)
        for i in 0..<60 { r.add("h\(i)") }
        XCTAssertEqual(r.load().count, 60)
    }
}
