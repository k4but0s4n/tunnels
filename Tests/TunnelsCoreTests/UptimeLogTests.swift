import Foundation
import XCTest
@testable import TunnelsCore

final class UptimeLogTests: XCTestCase {
    let id = UUID()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testSummaryCountsUpAndDrops() {
        var log = UptimeLog()
        log.record(id, .up(since: now), at: now.addingTimeInterval(-3600))
        log.record(id, .up(since: now), at: now.addingTimeInterval(-3000))          // same kind: no new mark
        log.record(id, .waiting(until: now, reason: .retry), at: now.addingTimeInterval(-1800))
        log.record(id, .up(since: now), at: now.addingTimeInterval(-1200))
        XCTAssertEqual(log.marks[id]?.count, 3)
        let s = log.summary(id, now: now)
        XCTAssertEqual(s.percentUp, 83)
        XCTAssertEqual(s.drops, 1)
        XCTAssertEqual(s.longestDown, 600)
        XCTAssertEqual(s.text, "83% up · 1 drop · longest 10 min")
        // The 10-minute drop is shorter than a 30-minute slice, and still shows.
        XCTAssertTrue(log.segments(id, now: now, count: 48).contains("down"))
    }

    func testConnectingAfterAStartIsNotDown() {
        var log = UptimeLog()
        log.record(id, .connecting, at: now.addingTimeInterval(-60))
        XCTAssertNil(log.marks[id])
        log.record(id, .up(since: now), at: now.addingTimeInterval(-50))
        log.record(id, .connecting, at: now.addingTimeInterval(-40))
        XCTAssertEqual(log.marks[id]?.last?.kind, "down")
    }

    func testSegmentsAndGap() {
        var log = UptimeLog()
        XCTAssertEqual(log.summary(id, now: now).text, "No history yet")
        log.record(id, .paused, at: now.addingTimeInterval(-7200))
        log.markGap(at: now.addingTimeInterval(-3600))
        let seg = log.segments(id, now: now, count: 24)
        XCTAssertEqual(seg.count, 24)
        XCTAssertEqual(seg.first, "unknown")
        XCTAssertEqual(seg[22], "paused")
        XCTAssertEqual(seg[23], "unknown")
    }

    func testSaveLoadAndForget() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("uptime-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var log = UptimeLog()
        log.record(id, .up(since: now), at: now)
        log.record(UUID(), .up(since: now), at: now)
        log.forget(except: [id])
        log.save(to: url)
        XCTAssertFalse(log.dirty)
        let back = UptimeLog.load(from: url)
        XCTAssertEqual(back.marks.count, 1)
        XCTAssertEqual(back.marks[id]?.first?.kind, "up")
    }

    func testPreferencesDefaultOnAndRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("prefs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(Preferences.load(from: url), Preferences())
        var p = Preferences()
        p.notifyBack = false
        try p.save(to: url)
        XCTAssertEqual(Preferences.load(from: url).notifyBack, false)
        XCTAssertEqual(Preferences.load(from: url).notifyStops, true)
        try Data("{}".utf8).write(to: url)
        XCTAssertEqual(Preferences.load(from: url), Preferences())
    }
}
