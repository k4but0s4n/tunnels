import XCTest
@testable import TunnelsCore

final class SessionSignalTests: XCTestCase {
    private func signals(_ s: String, piece: Int = .max) -> [SessionSignal] {
        var scan = SignalScanner(), out: [SessionSignal] = []
        var rest = Array(s.utf8)[...]
        while !rest.isEmpty {
            out += scan.scan(rest.prefix(piece)).map(\.signal)
            rest = rest.dropFirst(piece)
        }
        return out
    }

    func testFindsTheMarksHoweverTheyAreCut() {
        let s = "\u{1B}]133;A\u{7}$ \u{1B}]133;B\u{7}ls\r\n\u{1B}]133;C\u{1B}\\a b\r\n\u{1B}]133;D;2;aid=1\u{7}"
        for n in [1, 2, 3, 7, .max] { XCTAssertEqual(signals(s, piece: n), [.prompt, .started, .ended(2)], "\(n)") }
        XCTAssertEqual(signals("\u{1B}]133;D\u{7}\u{1B}]133;D;-9\u{7}\u{1B}]133;D;99999999999999999999\u{7}"),
                       [.ended(nil), .ended(nil), .ended(nil)])
        XCTAssertEqual(signals("\u{1B}]133;A;k=s\u{7}\u{1B}]133;P\u{7}\u{1B}]133\u{7}"), [])
    }

    func testWhereASignalEnds() {
        var scan = SignalScanner()
        XCTAssertEqual(scan.scan(Array("ab\u{1B}]133;A\u{7}cd\u{7}".utf8)).map(\.end), [10, 13])
    }

    func testWhatAsksForThePerson() {
        XCTAssertEqual(signals("\u{7}"), [.attention])
        XCTAssertEqual(signals("\u{1B}]9;done\u{7}"), [.attention])
        XCTAssertEqual(signals("\u{1B}]777;notify;a;b\u{7}"), [.attention])
        XCTAssertEqual(signals("\u{1B}]99;i=1;hi\u{1B}\\"), [.attention])
        // A progress bar, a title that ends in a bell, a bell inside a picture.
        XCTAssertEqual(signals("\u{1B}]9;4;1;50\u{7}\u{1B}]0;title\u{7}\u{1B}]777;precmd\u{7}\u{1B}Pq\u{7}\u{7}\u{1B}\\"), [])
    }

    func testNothingTheServerWritesIsKeptOrGrows() {
        var scan = SignalScanner()
        XCTAssertTrue(scan.scan(Array("\u{1B}]133;C".utf8) + [UInt8](repeating: 0x41, count: 1_000_000)).isEmpty)
        XCTAssertTrue(scan.scan([0x07]).isEmpty)
        // And it recovers.
        XCTAssertEqual(scan.scan(Array("\u{1B}]133;C\u{7}".utf8)).map(\.signal), [.started])
        XCTAssertEqual(signals("\u{1B}]133;\u{1B}]133;A\u{7}"), [.prompt])
        for _ in 0..<200 {
            var s = SignalScanner()
            _ = s.scan((0..<500).map { _ in [0x1B, 0x5D, 0x07, 0x3B, 0x31, 0x33, 0x39, 0x50, .random(in: 0...255)].randomElement()! })
        }
    }

    // MARK: when to tell

    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private func run(_ w: inout SessionWatch, from: TimeInterval, for s: TimeInterval, code: Int? = 0,
                     watching: Bool = false, _ set: SessionWatch.Settings = .init()) -> SessionWatch.Notice? {
        XCTAssertNil(w.take(.started, at: t0 + from, watching: watching, settings: set))
        return w.take(.ended(code), at: t0 + from + s, watching: watching, settings: set)
    }

    func testALongCommandInASessionNobodyLooksAt() {
        var w = SessionWatch()
        XCTAssertNil(run(&w, from: 0, for: 29))
        XCTAssertNil(w.mark)
        XCTAssertEqual(run(&w, from: 100, for: 31), .done(seconds: 31, failed: false))
        XCTAssertEqual(w.mark, .done)
        w.seen()
        XCTAssertNil(w.mark)
        XCTAssertNil(run(&w, from: 1_000, for: 500, watching: true))
        XCTAssertNil(w.mark)
        XCTAssertNil(run(&w, from: 2_000, for: 500, .init(commands: false)))
        XCTAssertEqual(run(&w, from: 3_000, for: 40, code: 1), .done(seconds: 40, failed: true))
    }

    func testAnEndWithoutAStartIsNothing() {
        var w = SessionWatch()
        XCTAssertNil(w.take(.ended(0), at: t0, watching: false, settings: .init()))
        XCTAssertNil(w.take(.started, at: t0, watching: false, settings: .init()))
        w.ended()
        XCTAssertNil(w.take(.prompt, at: t0 + 900, watching: false, settings: .init()))
        XCTAssertNil(w.mark)
    }

    func testAServerCannotFloodThePerson() {
        var w = SessionWatch(), sent = 0
        for i in 0..<1_000 where w.take(.attention, at: t0 + Double(i) / 10, watching: false, settings: .init()) != nil { sent += 1 }
        XCTAssertEqual(sent, 2) // 100 s
        // Fake ends can't beat the clock here either.
        for i in 0..<1_000 { XCTAssertNil(run(&w, from: 200 + Double(i) / 10, for: 0.05)) }
        XCTAssertNil(w.take(.attention, at: t0 + 9_000, watching: false, settings: .init(attention: false)))
        XCTAssertEqual(SessionWatch.Settings(longerThan: 0).longerThan, 10)
        XCTAssertEqual(SessionWatch.Settings(longerThan: .nan).longerThan, 30)
    }

    func testANotificationHasNoWordsFromTheServer() {
        XCTAssertEqual(Wording.session(.done(seconds: 252, failed: false), host: "web-1").title, "web-1: command finished")
        XCTAssertEqual(Wording.session(.done(seconds: 252, failed: false), host: "web-1").body, "It took 4 min 12 s.")
        XCTAssertEqual(Wording.session(.done(seconds: 60, failed: true), host: "web-1").body, "It failed after 1 min.")
        XCTAssertEqual(Wording.session(.needsYou, host: "a\nb\u{202E}").title, "a\\u{A}b\\u{202E} needs you")
        XCTAssertEqual([0.84, 18.2, 3_600, 3_900, -1, .infinity].map(Wording.took), ["0.8 s", "18 s", "1 h", "1 h 5 min", "0 s", "0 s"])
    }

    // MARK: the commands

    func testCommandsToJumpBetween() {
        var log = CommandLog<Int>()
        log.take(.started, line: 0, at: t0) // no prompt before it: not ours
        XCTAssertTrue(log.commands.isEmpty)
        for i in 0..<3 {
            log.take(.prompt, line: i * 10, at: t0)
            log.take(.prompt, line: i * 10 + 1, at: t0) // Enter on an empty line
            log.take(.started, line: i * 10 + 2, at: t0)
            log.take(.ended(i), line: i * 10 + 5, at: t0 + 3)
            log.take(.ended(9), line: 0, at: t0 + 99)
        }
        log.take(.prompt, line: 30, at: t0)
        XCTAssertEqual(log.ran.map(\.prompt), [1, 11, 21])
        XCTAssertEqual(log.ran.map(\.failed), [false, true, true])
        XCTAssertEqual(log.ran[0].seconds, 3)
        let last = log.neighbour(of: nil, up: true)
        XCTAssertEqual(last?.prompt, 21)
        XCTAssertEqual(log.neighbour(of: last?.id, up: true)?.prompt, 11)
        XCTAssertNil(log.neighbour(of: last?.id, up: false))
        XCTAssertNil(log.neighbour(of: log.ran[0].id, up: true))
        log.keep { $0 > 5 }
        XCTAssertEqual(log.ran.count, 2)
        for i in 0..<5_000 { log.take(.prompt, line: i, at: t0); log.take(.started, line: i, at: t0) }
        XCTAssertEqual(log.commands.count, 2_000)
    }

    func testCopiedOutputHasNothingHidden() {
        XCTAssertEqual(ServerSays.copied("a  \r\n  b\u{1B}[31m\u{202E}\tc\u{0}\n\n \n"), "a\n  b[31m\tc")
        XCTAssertEqual(ServerSays.copiedCommand("make \\\n  test\n"), "make \\   test")
        XCTAssertFalse(ServerSays.copiedCommand("ls\nrm -rf x\r\n").contains("\n"))
    }

    func testSidebarWidth() {
        XCTAssertEqual(SidebarWidth.fitted(10, window: 1_400), 200)
        XCTAssertEqual(SidebarWidth.fitted(900, window: 1_400), 460)
        XCTAssertEqual(SidebarWidth.fitted(400, window: 1_000), 280)
        XCTAssertEqual(SidebarWidth.fitted(400, window: 700), 236)
        XCTAssertEqual(SidebarWidth.fitted(.nan, window: 1_400), 236)
        XCTAssertEqual(SidebarWidth.fitted(0, window: 1_400), 236)
    }
}
