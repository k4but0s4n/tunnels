import XCTest
@testable import TunnelsCore

/// Project snippets, tmux/zellij, tabs that come back after sleep, and
/// `tunnels ssh NAME`.
final class TerminalExtrasTests: XCTestCase {
    let base = """
    [[tunnel]]
    name = "Staging DB"
    server = "deploy@db.staging.example.net"
    forward = "5433:localhost:5432"

    """

    func testProjectSnippetsAlwaysAskAndCanBeForOneServer() throws {
        let text = base + """
        [[snippet]]
        name = "Tail the app log"
        command = "journalctl -fu acme-web"
        server = "deploy@db.staging.example.net:2222"

        [[snippet]]
        command = "uptime"
        """
        let f = try ProjectFile.parse(text, directory: "/src/acme-web")
        XCTAssertEqual(f.snippets.map(\.name), ["Tail the app log", "uptime"])
        XCTAssertEqual(f.snippets.map(\.host), ["db.staging.example.net", nil])
        XCTAssertTrue(f.snippets.allSatisfy(\.asksFirst), "a repository wrote them, so they ask first")
        XCTAssertEqual(f.snippets.map(\.project), ["acme-web", "acme-web"])
        // Read again: the same ids, so nothing looks changed.
        XCTAssertEqual(try ProjectFile.parse(text, directory: "/src/acme-web").snippets, f.snippets)

        let own = [Snippet(name: "disk", command: "df -h")]
        XCTAssertEqual(Snippet.offered(own: own, projects: f.snippets, host: "DB.staging.example.net").map(\.name),
                       ["disk", "Tail the app log", "uptime"])
        XCTAssertEqual(Snippet.offered(own: own, projects: f.snippets, host: "other.example.net").map(\.name),
                       ["disk", "uptime"])
    }

    func testSnippetServerCanBeAnSSHConfigHost() throws {
        let text = base + "[[snippet]]\ncommand = \"uptime\"\nserver = \"staging\"\n"
        let f = try ProjectFile.parse(text, directory: "/p") { $0 == "staging" ? ("10.0.0.5", "deploy", 22) : nil }
        XCTAssertEqual(f.snippets.first?.host, "10.0.0.5")
    }

    func testBadSnippetsSayWhatsWrong() {
        XCTAssertThrowsError(try ProjectFile.parse(base + "[[snippet]]\nname = \"x\"\n", directory: "/p")) {
            XCTAssertTrue("\($0)".contains("snippet 1: say what to run"), "\($0)")
        }
        XCTAssertThrowsError(try ProjectFile.parse(base + "[[snippet]]\ncommand = \"ls\"\nsudo = true\n", directory: "/p")) {
            XCTAssertTrue("\($0)".contains("sudo isn't something Tunnels reads here"), "\($0)")
        }
        XCTAssertThrowsError(try ProjectFile.parse("[[snippet]]\ncommand = \"ls\"\n", directory: "/p"),
                             "snippets alone are not a project file")
    }

    func testOwnSnippetsSavedBeforeStillLoad() throws {
        let old = #"[{"id":"6F1A6B0E-3D2B-4C51-9C55-0A4B7B0C8A11","name":"disk","command":"df -h","asksFirst":false}]"#
        let list = try JSONDecoder().decode([Snippet].self, from: Data(old.utf8))
        XCTAssertNil(list[0].host)
        XCTAssertNil(list[0].project)
    }

    func testReattachCommands() {
        XCTAssertNil(Reattach.off.command)
        XCTAssertEqual(Reattach.off.note, "")
        XCTAssertTrue(Reattach.tmux.command!.contains("tmux new -A -s tunnels"))
        XCTAssertTrue(Reattach.zellij.command!.contains("zellij attach -c tunnels"))
        for r in [Reattach.tmux, .zellij] {
            XCTAssertTrue(r.command!.hasSuffix("|| exec \"$SHELL\" -l"), "a plain shell when it isn't installed")
        }
        XCTAssertEqual(Reattach.zellij.note, "zellij session \"tunnels\" · ")
    }

    func testTabsComeBackOnlyAfterALostConnection() {
        typealias R = TabReconnect
        XCTAssertEqual(R.decide(exitCode: 255, wasConnected: true, tries: 0, online: true), .now)
        XCTAssertEqual([0, 0xff00, 0x0100, 15, 0x89].map { R.exitCode(waitStatus: $0) }, [0, 255, 1, 143, 137])
        XCTAssertEqual(R.decide(exitCode: 255, wasConnected: true, tries: 0, online: false), .whenOnline)
        XCTAssertEqual(R.decide(exitCode: 0, wasConnected: true, tries: 0, online: true), .no, "the person typed exit")
        XCTAssertEqual(R.decide(exitCode: 1, wasConnected: true, tries: 0, online: true), .no)
        XCTAssertEqual(R.decide(exitCode: 255, wasConnected: false, tries: 0, online: true), .no, "never got in: not a drop")
        XCTAssertEqual(R.decide(exitCode: 255, wasConnected: true, tries: 1, online: true), .now)
        XCTAssertEqual(R.decide(exitCode: 255, wasConnected: true, tries: 2, online: true), .no, "stops after 2 tries")
    }

    func testADropReopensOnceWhenTheNetworkAndWakeBothFire() {
        var book = TabRetryBook()
        let tab = UUID()
        XCTAssertNil(book.dropped(tab: tab, decision: .whenOnline))
        XCTAssertEqual(book.networkBack(open: [tab]), [tab], "the network monitor reopens it")
        XCTAssertEqual(book.networkBack(open: [tab]), [], "the wake a moment later finds nothing to do")
    }

    func testAPauseCutBySleepWaitsForTheNetworkInsteadOfSpendingALogin() {
        var book = TabRetryBook()
        let tab = UUID()
        let attempt = try! XCTUnwrap(book.dropped(tab: tab, decision: .now))
        book.willSleep()
        XCTAssertFalse(book.pauseOver(tab: tab, attempt: attempt), "the timer that ends right after wake does nothing")
        XCTAssertTrue(book.isWaitingForNetwork(tab))
        XCTAssertEqual(book.networkBack(open: [tab]), [tab], "one reopen, once the network is back")
        XCTAssertEqual(book.networkBack(open: [tab]), [])
    }

    func testAPauseWithoutSleepReopensOnceAndWakeLeavesItAlone() {
        var book = TabRetryBook()
        let tab = UUID()
        let attempt = try! XCTUnwrap(book.dropped(tab: tab, decision: .now))
        XCTAssertEqual(book.networkBack(open: [tab]), [], "a wake during the pause doesn't open a second connection")
        XCTAssertTrue(book.pauseOver(tab: tab, attempt: attempt))
        XCTAssertFalse(book.pauseOver(tab: tab, attempt: attempt), "a second timer for the same attempt does nothing")
    }

    func testAClosedTabIsNeverReopened() {
        var book = TabRetryBook()
        let paused = UUID(), waiting = UUID()
        let attempt = try! XCTUnwrap(book.dropped(tab: paused, decision: .now))
        _ = book.dropped(tab: waiting, decision: .whenOnline)
        book.forget(tab: paused)
        XCTAssertFalse(book.pauseOver(tab: paused, attempt: attempt))
        XCTAssertEqual(book.networkBack(open: []), [], "the waiting tab was closed too: it isn't in the window")
        XCTAssertTrue(book.pending.isEmpty, "a closed tab leaves nothing behind")
    }

    func testOneDropSchedulesOneReopenEvenWhenBothPanesEnd() {
        var book = TabRetryBook()
        let tab = UUID()
        let first = try! XCTUnwrap(book.dropped(tab: tab, decision: .now))
        XCTAssertNil(book.dropped(tab: tab, decision: .now), "the second pane ending adds nothing")
        XCTAssertTrue(book.pauseOver(tab: tab, attempt: first))
    }

    func testALateTimerCannotActOnTheReplacementTab() {
        var book = TabRetryBook()
        let old = UUID(), replacement = UUID()
        let attempt = try! XCTUnwrap(book.dropped(tab: old, decision: .now))
        book.forget(tab: old)                         // reopened by hand
        let second = try! XCTUnwrap(book.dropped(tab: replacement, decision: .now))
        XCTAssertFalse(book.pauseOver(tab: replacement, attempt: attempt), "the old attempt doesn't fit the new tab")
        XCTAssertTrue(book.pauseOver(tab: replacement, attempt: second))
    }

    // MARK: tunnels ssh NAME

    var fake: FakeSSH!
    var sup: Supervisor!

    override func tearDown() {
        sup?.shutdown()
        sup = nil
    }

    func testShellRequestGivesSSHArgumentsWithTheRules() throws {
        fake = try FakeSSH()
        let cm = fake.dir.appendingPathComponent("cm").path
        // The fake server is on localhost, which counts as this Mac's own
        // network; hold it to the public 3 so the rule below is tested.
        var p = Policy()
        p.maxPrivateLoginAttempts = 3
        sup = Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false, controlDirectory: cm))
        let store = TunnelStore(url: fake.dir.appendingPathComponent("home/tunnels.json"))
        let t = Tunnel(name: "Staging", host: "localhost", port: 2200, user: "me", keyPath: fake.makeKey(),
                       forwards: [.local(5433, 5432)], paused: true)
        try store.save([t])
        let m = TunnelManager(store: store, supervisor: sup)

        let r = m.handle(ControlRequest(command: "terminal", name: "stag", reattach: "zellij"))
        XCTAssertTrue(r.ok, r.message ?? "")
        let args = try XCTUnwrap(r.arguments)
        XCTAssertTrue(args.contains("-F") && args.contains("none"), "\(args)")
        XCTAssertTrue(args.contains("IdentitiesOnly=yes"), "\(args)")
        XCTAssertTrue(args.contains("StrictHostKeyChecking=yes"), "\(args)")
        XCTAssertTrue(args.last!.contains("zellij attach -c tunnels"), "\(args)")
        XCTAssertTrue(r.message!.contains("counts toward 3 in 10 min"), r.message!)
        XCTAssertEqual(sup.loginAttempts(for: ServerKey(host: "localhost", port: 2200)), 1)

        XCTAssertFalse(m.handle(ControlRequest(command: "terminal", name: "stag", reattach: "screen")).ok)
        XCTAssertFalse(m.handle(ControlRequest(command: "terminal", name: "nope")).ok)
        // The 3-in-10-minutes rule holds for shells too.
        _ = m.handle(ControlRequest(command: "terminal", name: "stag"))
        _ = m.handle(ControlRequest(command: "terminal", name: "stag"))
        let fourth = m.handle(ControlRequest(command: "terminal", name: "stag"))
        XCTAssertFalse(fourth.ok)
        XCTAssertNil(fourth.arguments)
        XCTAssertTrue(fourth.message!.contains("Not connecting now"), fourth.message!)
    }
}

final class TerminalThemeTests: XCTestCase {
    func testThemesAreCompleteAndReadable() {
        XCTAssertEqual(Set(TerminalTheme.all.map(\.name)).count, TerminalTheme.all.count)
        for t in TerminalTheme.all {
            XCTAssertEqual(t.ansi.count, 16, t.name)
            for h in [t.background, t.foreground, t.cursor] + t.ansi { XCTAssertNotNil(TerminalTheme.rgb(h), "\(t.name) \(h)") }
            XCTAssertGreaterThanOrEqual(TerminalTheme.contrast(t.foreground, t.background), 4.5, "\(t.name): text must be readable")
        }
        XCTAssertGreaterThanOrEqual(TerminalTheme.all.count, 20)
        XCTAssertTrue(TerminalTheme.dark.allSatisfy(\.isDark))
        XCTAssertFalse(TerminalTheme.light.contains(where: \.isDark))
        XCTAssertEqual(TerminalTheme.named("One Dark"), .oneDark)
        XCTAssertEqual(TerminalTheme.named("gone"), .tunnels)
        XCTAssertEqual(TerminalTheme.contrast("#000000", "#ffffff"), 21, accuracy: 0.01)
        XCTAssertNil(TerminalTheme.rgb("#12345"))
        XCTAssertEqual(TerminalFont.clamp(4), 9)
        XCTAssertEqual(TerminalFont.clamp(40), 28)
    }

    func testTextSizeSteps() {
        XCTAssertEqual(TerminalFont.stepped(13, .larger), 14)
        XCTAssertEqual(TerminalFont.stepped(13, .smaller), 12)
        // It stops at the ends, and comes back from a size outside them.
        XCTAssertEqual(TerminalFont.stepped(28, .larger), 28)
        XCTAssertEqual(TerminalFont.stepped(9, .smaller), 9)
        XCTAssertEqual(TerminalFont.stepped(40, .smaller), 27)
        XCTAssertEqual(TerminalFont.stepped(4, .larger), 10)
    }

    func testTextSizeKeys() {
        XCTAssertEqual(TerminalFont.Step(key: "+"), .larger)
        XCTAssertEqual(TerminalFont.Step(key: "="), .larger)
        XCTAssertEqual(TerminalFont.Step(key: "-"), .smaller)
        XCTAssertNil(TerminalFont.Step(key: "0"))
        XCTAssertNil(TerminalFont.Step(key: ""))
    }
}

final class ShellListTests: XCTestCase {
    func host(_ id: String) -> HostList.Host {
        HostList.Host(id: id, name: id, detail: "me@\(id)", tunnelUp: nil,
                      server: Tunnel(name: id, host: id, user: "me", keyPath: "/k", forwards: []))
    }

    func testOpenTabsFirstThenRecentWithWhen() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let hosts = ["staging", "home-lab", "cloud-01", "old"].map(host)
        let recents = [TerminalRecents.Entry(id: "home-lab", at: now.addingTimeInterval(-600)),
                       TerminalRecents.Entry(id: "staging", at: now.addingTimeInterval(-60)),
                       TerminalRecents.Entry(id: "gone", at: now),
                       TerminalRecents.Entry(id: "cloud-01", at: now.addingTimeInterval(-2 * 86_400)),
                       TerminalRecents.Entry(id: "old", at: nil)]
        let rows = ShellList.make(hosts: hosts, openTabs: ["staging", "staging"], recents: recents, now: now)
        XCTAssertEqual(rows.map(\.id), ["staging", "home-lab", "cloud-01"], "a host no longer known is left out")
        XCTAssertEqual(rows.map(\.note), ["Connected · 2 tabs", "10 min ago", "2 d ago"])
        XCTAssertEqual(ShellList.make(hosts: hosts, openTabs: ["old"], recents: [], now: now).map(\.note), ["Connected"])
        XCTAssertEqual(ShellList.make(hosts: hosts, openTabs: [], recents: recents, limit: 5, now: now).last?.note, "")
    }

    func testRecentsKeepTimesAndReadTheOldFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("recents-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try JSONEncoder().encode(["a", "b"]).write(to: url)
        let r = TerminalRecents(url: url)
        XCTAssertEqual(r.load(), ["a", "b"])
        let at = Date(timeIntervalSince1970: 5000)
        r.add("b", at: at)
        XCTAssertEqual(r.entries(), [TerminalRecents.Entry(id: "b", at: at), TerminalRecents.Entry(id: "a", at: nil)])
    }
}

final class ShellListPanelTests: XCTestCase {
    func testThePanelListsOnlyConnectedHosts() {
        let h = { (id: String) in HostList.Host(id: id, name: id, detail: "", tunnelUp: nil,
                                                server: Tunnel(name: id, host: id, user: "me", keyPath: "/k", forwards: [])) }
        let recents = [TerminalRecents.Entry(id: "b", at: Date()), TerminalRecents.Entry(id: "c", at: Date())]
        XCTAssertEqual(ShellList.make(hosts: [h("a"), h("b"), h("c")], openTabs: ["a"], recents: recents, recent: false).map(\.id), ["a"])
        XCTAssertEqual(ShellList.make(hosts: [h("a"), h("b"), h("c")], openTabs: [], recents: recents, recent: false), [])
        XCTAssertEqual(ShellList.make(hosts: [h("a"), h("b"), h("c")], openTabs: ["a"], recents: recents).map(\.id), ["a", "b", "c"])
    }
}
