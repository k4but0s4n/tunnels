import XCTest
@testable import TunnelsCore

final class PromptPutTests: XCTestCase {
    private let c = "docker ps -a", p = "ops@box:~$ ", at = Date(timeIntervalSince1970: 1_800_000_000)

    private func act(_ line: String, _ after: String = "", _ command: String? = nil, last: PromptPut.Last? = nil, later: Double = 60) -> PromptPut.Act {
        PromptPut(command ?? c, line: line, after: after, last: last, now: at.addingTimeInterval(later)).act
    }

    func testNothingIsThere() {
        for p in [p, "ops@box:~$", "[root@box ~]# ", "❯ ", "box% ", "➜  ~ "] { XCTAssertEqual(act(p), .type, p) }
        XCTAssertEqual(act(p, String(repeating: " ", count: 50)), .type)
        XCTAssertEqual(act(p, "                 12:30:01 main"), .type, "what the shell shows at the right")
        XCTAssertEqual(act(p + "sudo "), .type)
        XCTAssertEqual(act("mysql: "), .type, "no prompt that is known: as before")
        XCTAssertEqual(act("odd: ls"), .type)
    }

    func testItIsThereAlready() {
        XCTAssertEqual(act(p + c), .there)
        XCTAssertEqual(act(p + c + "  "), .there)
        XCTAssertEqual(act(p + "sudo " + c), .there)
        XCTAssertEqual(act(p + c, "                 12:30:01"), .there)
        XCTAssertEqual(act("odd: " + c), .there, "also behind a prompt that isn't known")
        // The cursor was moved into it, to its start and one before its end.
        for i in 0..<c.count { XCTAssertEqual(act(p + c.prefix(i), String(c.dropFirst(i)) + "    "), .there, "\(i)") }
        let long = "sudo journalctl -u docker --since today | grep -i error | sort | uniq -c | sort -rn | head -n 20 && df -h /var/lib/docker"
        XCTAssertEqual(act(p + long.prefix(70), String(long.dropFirst(70)), long), .there)
        XCTAssertEqual(PromptPut(c, line: p + "sudo dock", after: "er ps -a", last: nil, now: at).before, p + "sudo ")
    }

    func testSomethingElseIsThere() {
        for t in ["vim notes", c + " | head", c + c, "x" + c] { XCTAssertEqual(act(p + t), .taken, t) }
        XCTAssertEqual(act(p, "vim notes"), .taken, "the cursor is at its start")
        XCTAssertEqual(act(p + "docker ", "ps"), .taken)
        // Another of Tunnels' own, also with a space behind it.
        let l = PromptPut.Last("df -h", at: at)
        XCTAssertEqual(act(p + "df -h", last: l), .taken)
        XCTAssertEqual(act(p + "df -h ", last: l), .taken)
        XCTAssertEqual(act(p + "sudo ", last: l), .type)
    }

    func testOneOnItsWay() {
        var l = PromptPut.Last(c, at: at)
        for s in [0, 0.1, 4.9] { XCTAssertEqual(act(p, last: l, later: s), .there); XCTAssertEqual(act("odd: ", last: l, later: s), .there) }
        XCTAssertEqual(act(p + "docker p", last: l, later: 1), .there, "half of it shows")
        XCTAssertEqual(act(p, last: .init("df -h", at: at), later: 1), .taken, "another one is on its way")
        XCTAssertEqual(act(p, last: l, later: 5), .type)
        XCTAssertEqual(act(p, last: l, later: -10), .type, "the clock was set back")
        l.touched()
        XCTAssertEqual(act(p, last: l, later: 1), .type, "cleared by the person")
    }

    /// Return after a second press, with the cursor in the middle.
    func testItsResultIsReadOnce() throws {
        var w = try XCTUnwrap(CommandWatch(c, line: PromptPut(c, line: p + "dock", after: "er ps -a", last: nil, now: at).before))
        w.pressedReturn(p + c)
        XCTAssertTrue(w.ran)
        XCTAssertEqual((0..<4).map { _ in w.ended(p, full: false) }, [false, true, false, false])
    }
}
