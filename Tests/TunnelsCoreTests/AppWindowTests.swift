import XCTest
@testable import TunnelsCore

final class AppWindowTests: XCTestCase {
    func testASessionShowsItsFolderAndCommand() {
        var s = SessionTitle()
        XCTAssertEqual(s.line(fallback: "deploy@web-1"), "deploy@web-1", "a shell that says nothing")
        s.title("deploy@web-1: ~/app")
        XCTAssertEqual(s.line(fallback: "x"), "~/app")
        s.title("npm run dev")
        XCTAssertEqual(s.line(fallback: "x"), "~/app · npm run dev")
        XCTAssertEqual(s.line(panes: 2, fallback: "x"), "~/app · 2 panes")
        s.title("deploy@web-1: ~/app/src")
        XCTAssertEqual(s.line(fallback: "x"), "~/app/src", "back at the prompt: the command is over")
        s.title("")
        XCTAssertEqual(s.folder, "~/app/src")
    }

    func testTitlesThatOnlyLookLikeAPrompt() {
        var s = SessionTitle()
        s.title("vim user@host: notes")
        XCTAssertEqual(s.command, "vim user@host: notes")
        XCTAssertNil(s.folder)
        s.title("/var/log")
        XCTAssertEqual(s.folder, "/var/log")
        s.title("a\nb" + String(repeating: "x", count: 200))
        XCTAssertLessThanOrEqual(s.command!.count, 60)
        XCTAssertFalse(s.command!.contains("\n"))
    }

    func testAReportedFolder() {
        var s = SessionTitle()
        s.directory("file://web-1/home/deploy/my%20app", home: "deploy")
        XCTAssertEqual(s.folder, "~/my app")
        s.directory("file://web-1/home/deploy", home: "deploy")
        XCTAssertEqual(s.folder, "~")
        s.directory("file://web-1/home/deployer/x", home: "deploy")
        XCTAssertEqual(s.folder, "/home/deployer/x", "someone else's home")
        s.directory("/root/x", home: "root")
        XCTAssertEqual(s.folder, "~/x")
        s.directory(nil, home: "root")
        s.directory("file://nohost", home: "root")
        XCTAssertEqual(s.folder, "~/x")
    }

    func testTheWindowCanAlwaysBeReached() {
        for dock in AppPresence.Dock.allCases {
            XCTAssertTrue(AppPresence.showsDockIcon(dock, menuIcon: false, windowOpen: false), "\(dock): no menu icon, so a Dock icon")
        }
        XCTAssertTrue(AppPresence.showsDockIcon(.always, menuIcon: true, windowOpen: false))
        XCTAssertFalse(AppPresence.showsDockIcon(.whileOpen, menuIcon: true, windowOpen: false))
        XCTAssertTrue(AppPresence.showsDockIcon(.whileOpen, menuIcon: true, windowOpen: true))
        XCTAssertFalse(AppPresence.showsDockIcon(.never, menuIcon: true, windowOpen: true))
    }

    func testSettingsSearch() {
        XCTAssertEqual(SettingsPage.search(""), SettingsPage.allCases)
        XCTAssertEqual(SettingsPage.search("dock"), [.appearance])
        XCTAssertEqual(SettingsPage.search("theme"), [.appearance])
        XCTAssertEqual(SettingsPage.search("notifications"), [.general])
        XCTAssertEqual(SettingsPage.search("tmux"), [.appearance])
        XCTAssertEqual(SettingsPage.search("sharing"), [.advanced])
        XCTAssertEqual(SettingsPage.search("zzz"), [])
        XCTAssertEqual(SettingsPage.find("menu bar icon").first?.item, "Menu bar icon")
        XCTAssertEqual(SettingsPage.find("menu bar icon").first?.page, .appearance)
        XCTAssertEqual(SettingsPage.find("advanced").map(\.item), ["Advanced"], "a page's own name goes to the page")
        XCTAssertTrue(SettingsPage.find(" ").isEmpty)
        XCTAssertTrue(SettingsPage.allCases.allSatisfy { !$0.items.isEmpty })
    }

    func testRanking() {
        let names = ["prod metrics", "home", "metrics-1", "asymmetric"]
        XCTAssertEqual(FindText.ranked(names, "met", name: { $0 }), ["metrics-1", "prod metrics", "asymmetric"])
        XCTAssertEqual(FindText.ranked(names, "", name: { $0 }), names)
        XCTAssertEqual(FindText.ranked(names, "home lab", name: { $0 }, also: { $0 == "home" ? ["Lab"] : [] }), ["home"])
    }

    func testWhenAHostWasLastUsed() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let us = Locale(identifier: "en_US_POSIX")
        let now = ISO8601DateFormatter().date(from: "2026-12-22T09:00:00Z")!   // a Tuesday
        func used(_ s: String) -> String {
            Wording.lastUsed(ISO8601DateFormatter().date(from: s)!, now: now, calendar: cal, locale: us)
        }
        XCTAssertEqual(used("2026-12-22T00:10:00Z"), "Today")
        XCTAssertEqual(used("2026-12-21T23:50:00Z"), "Yesterday")
        XCTAssertEqual(used("2026-12-18T12:00:00Z"), "Friday")
        XCTAssertEqual(used("2026-12-03T12:00:00Z"), "Dec 3")
    }

    func testTheDayInASentence() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let t: (Date) -> String = { "\(Int(now.timeIntervalSince($0) / 3600)) h ago" }
        func s(_ hours: [Double], _ p: Int? = 99) -> String {
            Wording.daySummary(drops: hours.map { now.addingTimeInterval(-$0 * 3600) }, percentUp: p, now: now, time: t)
        }
        XCTAssertEqual(s([]), "No drops")
        XCTAssertEqual(s([], nil), "No history yet")
        XCTAssertEqual(s([7]), "Reconnected once, at 7 h ago")
        XCTAssertEqual(s([7, 2]), "Dropped twice, last at 2 h ago")
        XCTAssertEqual(s([9, 2, 5, 30]), "Dropped 3 times, last at 2 h ago", "30 h ago is out of the day")
    }

    func testLoginsAreNotShownOnYourOwnNetwork() {
        func t(_ host: String) -> Tunnel { Tunnel(name: "t", host: host, user: "u", keyPath: "~/.ssh/id_ed25519", forwards: []) }
        for h in ["10.0.4.12", "192.168.1.20", "172.16.0.5", "nas.lan", "nas"] { XCTAssertFalse(Wording.showsLogins(t(h)), h) }
        for h in ["203.0.113.7", "172.32.0.1", "web-1.example.com"] { XCTAssertTrue(Wording.showsLogins(t(h)), h) }
    }

    func testLoginsLeft() {
        let now = Date()
        XCTAssertEqual(Wording.loginsLeft(used: 0, limit: 3, freesAt: nil, now: now), "3 of 3")
        XCTAssertEqual(Wording.loginsLeft(used: 1, limit: 3, freesAt: now.addingTimeInterval(600), now: now), "2 of 3, for 10 min")
        XCTAssertEqual(Wording.loginsLeft(used: 5, limit: 3, freesAt: now.addingTimeInterval(60), now: now), "0 of 3, for 1 min")
    }

    func testFoldedGroupNames() {
        XCTAssertEqual(Wording.names(["A", "B"]), "A, B")
        XCTAssertEqual(Wording.names(["A", "B", "C", "D", "E"]), "A, B, C and 2 more")
    }

    func testTheAppsOwnTerminalColoursFollowItsLook() {
        XCTAssertEqual(TerminalTheme.named(TerminalTheme.sameAsApp, dark: false), .appLight)
        XCTAssertEqual(TerminalTheme.named(TerminalTheme.sameAsApp, dark: true), .appDark)
        XCTAssertEqual(TerminalTheme.named("One Dark", dark: false), .oneDark, "a chosen theme stays as it is")
        for t in [TerminalTheme.appLight, .appDark] {
            XCTAssertEqual(t.ansi.count, 16)
            XCTAssertGreaterThanOrEqual(TerminalTheme.contrast(t.foreground, t.background), 7)
            // Every colour but black/background-like ones reads as text.
            for (i, c) in t.ansi.enumerated() where i != 0 {
                XCTAssertGreaterThanOrEqual(TerminalTheme.contrast(c, t.background), 4.5, "\(t.name) colour \(i)")
            }
        }
    }

    func testWhatTheConnectFieldMeans() {
        func t(_ name: String, _ user: String, _ host: String, _ port: Int = 22) -> Tunnel {
            Tunnel(name: name, host: host, port: port, user: user, keyPath: "/k", forwards: [])
        }
        let list = HostList.make(tunnels: [t("web-1", "deploy", "web-1.example.com"), t("web-10", "ops", "10.0.0.10", 2222)],
                                 config: [], up: [], recents: [])
        func name(_ s: String) -> String? { if case .host(let h) = ConnectText.resolve(s, in: list) { return h.name }; return nil }
        XCTAssertEqual(name("WEB-1"), "web-1")
        XCTAssertEqual(name("ssh web-1"), "web-1")
        XCTAssertEqual(name("deploy@web-1.example.com"), "web-1", "a server that's already listed")
        XCTAssertEqual(name("ops@10.0.0.10:2222"), "web-10")
        XCTAssertEqual(name("web"), "web-1", "the best match while typing")
        XCTAssertEqual(ConnectText.resolve("root@web-1.example.com", in: list), .new(QuickHost(user: "root", host: "web-1.example.com", port: 22)),
                       "another user is another login")
        guard case .command(let c) = ConnectText.resolve("ssh -J bastion deploy@db -p 2222", in: list) else { return XCTFail("a command") }
        XCTAssertEqual(c.host, "db")
        XCTAssertEqual(c.port, 2222)
        XCTAssertEqual(ConnectText.resolve("  ", in: list), .unknown)
        XCTAssertEqual(ConnectText.resolve("zz yy", in: list), .unknown)
    }

    func testRouteInARow() {
        var t = Tunnel(name: "DB", host: "db-staging.example.com", user: "deploy", keyPath: "/k/id_ed25519",
                       forwards: [Forward(kind: .local, listenPort: 5432, targetPort: 5432)])
        XCTAssertEqual(Wording.plainRoute(t), "localhost:5432 → db-staging")
        XCTAssertEqual(Wording.place(t), "localhost:5432")
        t.forwards.append(Forward(kind: .local, listenPort: 8080, targetPort: 80))
        XCTAssertEqual(Wording.plainRoute(t), "localhost:5432 → db-staging, 1 more")
        t.forwards.removeFirst()
        XCTAssertEqual(Wording.plainRoute(t), "localhost:8080 → db-staging:80")
        t.forwards = [Forward(kind: .remote, listenPort: 9000, targetPort: 3000)]
        XCTAssertEqual(Wording.plainRoute(t), "db-staging:9000 → \(Wording.here):3000")
        t.forwards = [Forward(kind: .dynamic, listenPort: 1080, targetPort: 0)]
        XCTAssertEqual(Wording.plainRoute(t), "SOCKS proxy at localhost:1080 → db-staging")
    }

    func testStoppedBannerSaysWhyItStoppedTrying() {
        let t = Tunnel(name: "Metrics", host: "metrics-1.example.com", user: "ops", keyPath: "~/.ssh/id_ed25519", forwards: [])
        XCTAssertEqual(Wording.stopped(t, message: Wording.refusedStop),
                       "metrics-1 refused the key id_ed25519 twice. Tunnels stopped trying, so the server won't ban you.")
        XCTAssertEqual(Wording.stopped(t, message: "Port 5432 is taken."), "Port 5432 is taken.")
    }
}
