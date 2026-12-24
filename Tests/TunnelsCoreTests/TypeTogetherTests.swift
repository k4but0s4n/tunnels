import XCTest
@testable import TunnelsCore

final class TypeTogetherTests: XCTestCase {
    let a = UUID(), b = UUID(), c = UUID(), d = UUID(), elsewhere = UUID()
    var view: PaneLayout {
        var l = PaneLayout(a, id: layoutID)
        l.insert(b, beside: a, edge: .right)
        l.insert(c, beside: a, edge: .bottom)
        l.insert(d, beside: b, edge: .bottom)
        return l
    }
    let layoutID = UUID()
    var all: Set<UUID> { [a, b, c, d, elsewhere] }

    func start(_ picked: Set<UUID>, connected: Set<UUID>? = nil) -> TypeTogether? {
        TypeTogether(view: view, picked: picked, connected: connected ?? all, open: all)
    }

    func testOnlyTheTickedSessionsGetKeys() throws {
        let t = try XCTUnwrap(start([a, b, c]))
        XCTAssertEqual(Set(t.others(from: a)), [b, c])
        XCTAssertEqual(Set(t.others(from: c)), [a, b])
        XCTAssertEqual(t.others(from: d), [], "typed in one that isn't included: only there")
        XCTAssertEqual(t.others(from: elsewhere), [])
    }

    func testTheyAreNamedAsTheyAreRead() throws {
        XCTAssertEqual(view.sessions, [a, c, b, d], "column by column")
        XCTAssertEqual(view.inReadingOrder, [a, b, c, d])
        XCTAssertEqual(try XCTUnwrap(start([a, b, c])).receiving, [a, b, c])
        XCTAssertEqual(PaneLayout(a).inReadingOrder, [a])
    }

    func testItNeedsTwoConnectedSessionsOfThisView() {
        XCTAssertNil(start([a]))
        XCTAssertNil(start([]))
        XCTAssertNil(start([a, elsewhere]), "one that isn't in view can't be included")
        XCTAssertNil(start([a, b], connected: [a]))
        XCTAssertEqual(start([a, b, elsewhere]).map { Set($0.receiving) }, [a, b])
    }

    func testItStopsWhenAnythingChanges() throws {
        let t = try XCTUnwrap(start([a, b]))
        XCTAssertNil(t.stop(view: view, connected: all, open: all))
        XCTAssertEqual(t.stop(view: view, connected: all.subtracting([b]), open: all), .dropped(b))
        XCTAssertNil(t.stop(view: view, connected: all.subtracting([d]), open: all), "one that isn't included may drop")
        XCTAssertEqual(t.stop(view: view, connected: all, open: all.union([UUID()])), .changed, "opened")
        XCTAssertEqual(t.stop(view: view, connected: all, open: all.subtracting([elsewhere])), .changed, "closed")
        var moved = view
        moved.insert(a, beside: d, edge: .right)
        XCTAssertEqual(t.stop(view: moved, connected: all, open: all), .changed)
        var less = view
        less.remove(d)
        XCTAssertEqual(t.stop(view: less, connected: all, open: all), .changed)
        XCTAssertEqual(t.stop(view: nil, connected: all, open: all), .changed)
        var focused = view
        focused.focus(on: b)
        XCTAssertNil(t.stop(view: focused, connected: all, open: all), "going to another one is fine")
    }

    func testASessionThatAsksForAPasswordIsLeftOutBothWays() throws {
        var t = try XCTUnwrap(start([a, b, c]))
        t.leaveOut(b)
        XCTAssertEqual(t.others(from: a), [c])
        XCTAssertEqual(t.others(from: b), [], "its password goes nowhere else")
        XCTAssertEqual(t.leftOut, [b])
        XCTAssertEqual(t.stop(view: view, connected: all.subtracting([b]), open: all), .dropped(b))
        t.leaveOut(d)
        XCTAssertEqual(t.leftOut, [b], "one that was never in isn't left out")
    }

    func testArrowsAreSentTheWayEachTerminalReadsThem() {
        let up: [UInt8] = [0x1B, 0x5B, 0x41], appUp: [UInt8] = [0x1B, 0x4F, 0x41]
        XCTAssertEqual(TypeTogether.key(up, applicationCursor: true), appUp)
        XCTAssertEqual(TypeTogether.key(appUp, applicationCursor: false), up)
        XCTAssertEqual(TypeTogether.key(up, applicationCursor: false), up)
        let f1: [UInt8] = [0x1B, 0x4F, 0x50]
        XCTAssertEqual(TypeTogether.key(f1, applicationCursor: false), f1)
        XCTAssertEqual(TypeTogether.key([0x61], applicationCursor: true), [0x61])
    }

    func testBackspaceIsTheByteSetForEachHost() {
        XCTAssertEqual(TypeTogether.key([0x7F], applicationCursor: false, controlH: (false, true)), [0x08])
        XCTAssertEqual(TypeTogether.key([0x08], applicationCursor: false, controlH: (true, false)), [0x7F])
        XCTAssertEqual(TypeTogether.key([0x7F], applicationCursor: false, controlH: (false, false)), [0x7F])
        XCTAssertEqual(TypeTogether.key([0x08], applicationCursor: false, controlH: (false, true)), [0x08], "Control-H typed on purpose")
        XCTAssertEqual(TypeTogether.key([0x61], applicationCursor: false, controlH: (true, false)), [0x61])
    }

    // MARK: Passwords

    func testPasswordQuestions() {
        for q in ["[sudo] password for deploy: ", "Password:", "deploy@web-2.example.com's password: ", "Enter passphrase for key '/home/deploy/.ssh/id_ed25519': ",
                  "(current) UNIX password: ", "Verification code: ", "Enter PIN for authenticator: ", "Passwort: ", "Mot de passe : ", "密码：",
                  "Password for user app: ", "New password: ***", "Vault password (web): ", "Password? "] {
            var w = PasswordWatch()
            XCTAssertTrue(w.asks(q), q)
        }
        for q in ["deploy@web-1:~/app$ ", "deploy@web-1 ~/app $ passwd", "orders=> ", "Continue? [y/N] ", "", "pinned: ", "Name: ", "Username: ", "password changed"] {
            var w = PasswordWatch()
            XCTAssertFalse(w.asks(q), q)
        }
    }

    func testAnAnswerIsStillAPassword() {
        var w = PasswordWatch()
        w.typed(0x0D)
        XCTAssertTrue(w.asks("Password: "))
        // Not shown, and one of its characters is a space or a colon.
        for c: UInt8 in [0x78, 0x20, 0x3A] {
            w.typed(c)
            XCTAssertTrue(w.asks("Password: "))
        }
        // Shown as stars, or as it is.
        XCTAssertTrue(w.asks("Password: ****"))
        XCTAssertTrue(w.asks("Password: hunter"))
        XCTAssertFalse(w.asks("deploy@web-1:~$ "))
        // Asked again after a wrong one.
        w.typed(0x0D)
        XCTAssertTrue(w.asks("Password: "))
    }

    func testTypingTheWordIsNotAQuestion() {
        var w = PasswordWatch()
        w.typed(0x3A)
        XCTAssertFalse(w.asks("$ echo password:"))
        w.typed(0x20)
        XCTAssertFalse(w.asks("$ echo password: "))
        // Return, and then a program asks.
        w.typed(0x0D)
        XCTAssertTrue(w.asks("password: "))
    }

    func testTickedAgainHoldsForThatQuestionOnly() {
        var w = PasswordWatch()
        XCTAssertTrue(w.asks("[sudo] password for deploy: "))
        w.allow("[sudo] password for deploy: ")
        XCTAssertFalse(w.asks("[sudo] password for deploy: "))
        XCTAssertFalse(w.asks("[sudo] password for deploy: **"))
        XCTAssertFalse(w.asks("deploy@web-2:~$ "))
        XCTAssertTrue(w.asks("[sudo] password for deploy: "), "the next one leaves it out again")
        // Ticked with no question there allows nothing.
        w = PasswordWatch()
        w.allow("deploy@web-2:~$ ")
        XCTAssertTrue(w.asks("Password: "))
    }

    // MARK: Pasting

    func testPastedTextIsWhatIsShown() {
        XCTAssertEqual(PasteTogether.clean("a\u{1B}[201~rm\u{202E}x\r\nb\rc\u{07}"), "a[201~rmx\nb\nc")
        XCTAssertEqual(PasteTogether.clean("naïve 👩‍💻\tok"), "naïve 👩‍💻\tok")
        XCTAssertFalse(PasteTogether.asksFirst("uptime"))
        XCTAssertTrue(PasteTogether.asksFirst(PasteTogether.clean("uptime\r")), "one line that runs by itself")
        XCTAssertEqual(PasteTogether.lines("a\nb\n"), 2)
        XCTAssertEqual(PasteTogether.lines("a\nb"), 2)
        XCTAssertEqual(PasteTogether.shown("a\n\nb\n"), "a\n\nb")
        XCTAssertEqual(String(decoding: PasteTogether.bytes("a\nb", bracketed: true), as: UTF8.self), "\u{1B}[200~a\nb\u{1B}[201~")
        XCTAssertEqual(PasteTogether.bytes("a", bracketed: false), [0x61])
    }

    func testWords() {
        XCTAssertEqual(Wording.typingBanner(here: "web-1", receiving: ["web-1", "web-2", "web-3"]), "What you type goes to 3 sessions: web-1, web-2 and web-3")
        XCTAssertEqual(Wording.typingBanner(here: "db", receiving: []), "What you type goes to db only")
        XCTAssertEqual(Wording.pasteAsk(lines: 4, sessions: 2), "Paste 4 lines into 2 sessions?")
        XCTAssertEqual(Wording.typingStopped(.dropped(a)) { _ in "web-2" }, "Typing in several sessions stopped: web-2 is not connected any more")
    }
}
