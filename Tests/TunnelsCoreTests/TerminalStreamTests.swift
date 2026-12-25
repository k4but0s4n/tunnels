import XCTest
@testable import TunnelsCore

final class TerminalStreamTests: XCTestCase {
    private func events(_ s: String, cut: Int) -> (TerminalStream, [TerminalStream.Event]) {
        var t = TerminalStream()
        let b = Array(s.utf8)
        var out: [TerminalStream.Event] = []
        var i = 0
        while i < b.count {
            out += t.scan(Array(b[i..<min(i + cut, b.count)])).map(\.event)
            i += cut
        }
        return (t, out)
    }

    func testMarksAndClipboardInOrderHoweverTheyArrive() {
        let copy = Data("hello".utf8).base64EncodedString()
        let s = "\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}ls\r\n\u{1b}]133;C\u{07}\u{1b}]52;c;\(copy)\u{1b}\\x\u{1b}]133;D;2\u{07}"
        let want: [TerminalStream.Event] = [.signal(.prompt), .input, .signal(.started), .clipboard("hello"), .signal(.ended(2))]
        for cut in [1, 2, 7, 500] { XCTAssertEqual(events(s, cut: cut).1, want, "in pieces of \(cut)") }
    }

    func testReadingTheClipboardIsNeverAnswered() {
        XCTAssertEqual(events("\u{1b}]52;c;?\u{07}", cut: 100).1, [])
    }

    func testModes() {
        XCTAssertTrue(events("\u{1b}[?1049h", cut: 3).0.alternate)
        XCTAssertFalse(events("\u{1b}[?1049h\u{1b}[?1049l", cut: 3).0.alternate)
        let t = events("\u{1b}[?1;2004h", cut: 2).0
        XCTAssertTrue(t.applicationCursor && t.bracketedPaste)
        XCTAssertFalse(events("\u{1b}[?1;2004h\u{1b}c", cut: 2).0.bracketedPaste)
        // Without the question mark it is another mode.
        XCTAssertFalse(events("\u{1b}[1h", cut: 9).0.applicationCursor)
        // In a string for the terminal it is only text.
        XCTAssertFalse(events("\u{1b}P\u{1b}[?1049", cut: 99).0.alternate)
    }

    func testNothingIsPutInsideASequenceOrACharacter() {
        XCTAssertTrue(events("abc", cut: 9).0.isBetween)
        for s in ["\u{1b}", "\u{1b}[?10", "\u{1b}]52;c;aGk"] { XCTAssertFalse(events(s, cut: 9).0.isBetween, s) }
        var t = TerminalStream()
        _ = t.scan([0xE2, 0x82])
        XCTAssertFalse(t.isBetween)
        _ = t.scan([0xAC])
        XCTAssertTrue(t.isBetween)
    }

    func testAnswersOfTheTerminalAreNotTyped() {
        for r in ["\u{1b}[24;80R", "\u{1b}[?62;22c", "\u{1b}[0n", "\u{1b}[I", "\u{1b}[O", "\u{1b}[<0;3;4M", "\u{1b}[?2004;1$y", "\u{1b}]11;rgb:0/0/0\u{07}"] {
            XCTAssertTrue(TerminalStream.isReply(Array(r.utf8)), r.debugDescription)
        }
        for k in ["a", "\u{1b}", "\u{1b}[A", "\u{1b}OA", "\u{1b}[5~", "\u{1b}[1;5C", "\u{1b}[Z", "\u{1b}[1;2R", "\u{1b}x", "é", "\u{1b}["] {
            XCTAssertFalse(TerminalStream.isReply(Array(k.utf8)), k.debugDescription)
        }
    }
}
