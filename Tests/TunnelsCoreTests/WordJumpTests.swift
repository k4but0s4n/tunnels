import XCTest
@testable import TunnelsCore

final class WordJumpTests: XCTestCase {
    /// "|" is the cursor.
    private func line(_ s: String) -> WordJump.Line {
        WordJump.Line(text: s.replacingOccurrences(of: "|", with: ""), at: s.distance(from: s.startIndex, to: s.firstIndex(of: "|")!))
    }

    func testTheKeys() {
        XCTAssertEqual(WordJump.isBack([0x1b, 0x62]), true)
        XCTAssertEqual(WordJump.isBack([0x1b, 0x66]), false)
        XCTAssertEqual(["\u{1b}[1;3D", "\u{1b}[1;3C", "\u{1b}[1;5D"].map { WordJump.isBack($0.utf8) }, [true, false, nil])
        XCTAssertEqual(WordJump.isBack(WordJump.keys(back: true)), true)
        XCTAssertNil(WordJump.isBack([0x62]))
        XCTAssertNil(WordJump.isBack([0x1b, 0x5b, 0x44]))
    }

    func testStepsToAWord() {
        let back = [("Router# show interface status|", 6), ("Router# show interface |status", 10), ("Router# show| run", 4), ("Router# |show run", 0),
                    ("root@ap:/tmp# cat /etc/config|", 6), ("root@ap:/tmp# |", 0), ("|", 0), ("show run|", 3)]
        for (s, n) in back { XCTAssertEqual(WordJump.steps(in: line(s), back: true), n, s) }
        let on = [("Router# |show interface", 4), ("Router# show| interface", 10), ("Router# show interface|   ", 0), ("Router# sh|ow", 2)]
        for (s, n) in on { XCTAssertEqual(WordJump.steps(in: line(s), back: false), n, s) }
    }

    func testSeveralPresses() {
        let l = line("ap# a bc|")
        let two = WordJump.arrows([true, true], from: l, application: false)
        XCTAssertEqual(two.keys, Array("\u{1b}[D\u{1b}[D\u{1b}[D\u{1b}[D".utf8))
        XCTAssertEqual(two.line.at, 4)
        XCTAssertEqual(WordJump.arrows([true, false], from: l, application: true).keys, Array("\u{1b}OD\u{1b}OD\u{1b}OC\u{1b}OC".utf8))
    }

    func testWhatTheServerDid() {
        let l = line("ap# show run|  ")
        XCTAssertEqual(WordJump.answer([true], before: l, after: line("ap# show run|")), .ignored)
        XCTAssertEqual(WordJump.answer([true], before: l, after: line("ap# show |run")), .leave)
        XCTAssertEqual(WordJump.answer([true, false], before: l, after: line("ap# show runbf|")), .typed(2))
        XCTAssertEqual(WordJump.answer([true], before: line("ap# sh|ow"), after: line("ap# shb|ow")), .typed(1))
        XCTAssertEqual(WordJump.answer([true], before: l, after: line("ap# show run^[b|")), .leave, "no line editor at all")
    }
}
