import XCTest
@testable import TunnelsCore

/// A host's own theme, picked beside the list of hosts.
final class HostThemeTests: XCTestCase {
    private let key = "/Users/me/.ssh/id_ed25519"

    private func config(_ alias: String, _ host: String = "build.example.com", user: String = "ci") -> Tunnel {
        Tunnel(name: alias, host: host, port: 2222, user: user, keyPath: key, forwards: [], sshConfigHost: alias)
    }

    private func args(_ t: Tunnel, _ s: SavedHost?) -> [String] {
        SSHCommandBuilder(appleKeychain: false).interactiveArguments(for: t, reuse: nil, saved: s)
    }

    func testSavingAServerKeepsHowItLogsIn() throws {
        let jumps = [JumpHost(host: "a.example.com", port: 22, user: "ops", keyPath: "/k/a"),
                     JumpHost(host: "b.example.com", port: 2200, user: "ops", keyPath: "/k/b")]
        var t = Tunnel(name: "db", host: "db.example.com", port: 2222, user: "deploy", keyPath: key, forwards: [],
                       jump: jumps[1], group: "Work")
        t.viaJumps = [jumps[0]]
        let s = SavedHost(from: t, name: "db")
        XCTAssertEqual(s.name, "db")
        XCTAssertEqual(s.address, "deploy@db.example.com:2222")
        XCTAssertEqual(s.group, "Work")
        XCTAssertEqual(s.jumps, jumps)
        XCTAssertEqual(args(s.server, s), args(t, nil), "the same ssh command as before it was saved")

        var a = config("agent")
        a.agent = AgentKey(socket: "~/agent.sock", publicKey: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAA")
        a.keyPath = ""
        let sa = SavedHost(from: a, name: "agent")
        XCTAssertEqual(sa.auth, .agent)
        XCTAssertEqual(args(sa.server, sa), args(a, nil))

        var k = config("touch")
        k.keyPath = "/k/id_ed25519_sk"
        XCTAssertEqual(SavedHost(from: k, name: "touch").auth, .securityKey)
    }

    func testPickingSavesAnUnsavedHostOnceAndOnlyForATheme() throws {
        let h = try XCTUnwrap(HostList.make(tunnels: [], config: [config("build")], up: [], recents: []).all.first)
        XCTAssertTrue(h.isFromConfig)
        XCTAssertNil(h.themed(nil), "As in Settings saves nothing")
        let one = try XCTUnwrap(h.themed("Dracula"))
        XCTAssertEqual(one.id, "saved:" + (try XCTUnwrap(one.saved)).id.uuidString)
        XCTAssertEqual(one.server, h.server, "an open session keeps its server")
        XCTAssertNil(one.themed("Dracula"))
        let two = try XCTUnwrap(one.themed("Nord"))
        XCTAssertEqual(two.id, one.id)
        XCTAssertEqual(two.saved?.theme, "Nord")
        let none = try XCTUnwrap(two.themed(nil))
        XCTAssertNil(none.saved?.theme)
        XCTAssertEqual(none.id, one.id, "it stays saved")
    }

    func testASavedHostReplacesItsOwnCardOnly() throws {
        let both = [config("build"), config("build-arm")]
        let list = HostList.make(tunnels: [], config: both, up: [], recents: [])
        XCTAssertEqual(list.all.map(\.name), ["build", "build-arm"])
        let first = try XCTUnwrap(list.all[0].themed("Nord")?.saved)
        let after = HostList.make(tunnels: [], config: both, up: [], recents: [], saved: [first])
        XCTAssertEqual(after.all.map(\.name), ["build", "build-arm"])
        XCTAssertEqual(after.all.map(\.isFromConfig), [false, true])
        let second = try XCTUnwrap(after.all[1].themed("Dracula")?.saved)
        let last = HostList.make(tunnels: [], config: both, up: [], recents: [], saved: [first, second])
        XCTAssertEqual(last.all.map { $0.saved?.theme }, ["Nord", "Dracula"])
        // A host saved under a name of its own still stands for the server.
        let own = SavedHost(label: "Builder", host: "build.example.com", port: 2222, user: "ci", identity: key)
        XCTAssertEqual(HostList.make(tunnels: [], config: both, up: [], recents: [], saved: [own]).all.map(\.name), ["Builder"])
    }

    func testASavedTunnelServerStillKnowsItsTunnel() throws {
        let t = Tunnel(name: "Metrics", host: "metrics.example.com", user: "ops", keyPath: key, forwards: [])
        let h = try XCTUnwrap(HostList.make(tunnels: [t], config: [], up: [], recents: []).all.first)
        XCTAssertFalse(h.isFromConfig)
        let s = try XCTUnwrap(h.themed("Nord")?.saved)
        let list = HostList.make(tunnels: [t], config: [], up: [], recents: [], saved: [s])
        XCTAssertEqual(list.all.count, 1)
        XCTAssertNotEqual(list.all[0].server.id, t.id)
        XCTAssertEqual(list.all[0].tunnel(in: [t])?.id, t.id, "Ports and port offers go by the tunnel")
        var other = t
        other.id = UUID()
        other.user = "root"
        XCTAssertNil(list.all[0].tunnel(in: [other]))
    }

    func testTheNoteSaysWhatAPickDoes() throws {
        let t = Tunnel(name: "Metrics", host: "metrics.example.com", user: "ops", keyPath: key, forwards: [])
        let all = HostList.make(tunnels: [t], config: [config("build")], up: [], recents: [t.id.uuidString]).all
        XCTAssertEqual(all[0].themeNote, "Picking one saves this host in Tunnels.")
        XCTAssertEqual(all[1].themeNote, "Picking one saves this host in Tunnels. Your ~/.ssh/config stays as it is.")
        XCTAssertEqual(all[1].themed("Nord")?.themeNote, "Changes this host only, also in sessions that are open.")
    }

    func testRecentsFollowAHostThatGetsSaved() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("recents-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let r = TerminalRecents(url: url)
        let at = Date(timeIntervalSince1970: 1_000_000)
        r.add("config:old", at: at)
        r.add("other", at: at.addingTimeInterval(60))
        r.rename("config:old", to: "saved:1")
        XCTAssertEqual(r.entries(), [.init(id: "other", at: at.addingTimeInterval(60)), .init(id: "saved:1", at: at)])
        r.rename("never", to: "x")
        XCTAssertEqual(r.load(), ["other", "saved:1"])
    }
}
