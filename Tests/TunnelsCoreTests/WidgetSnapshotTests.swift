import XCTest
@testable import TunnelsCore

final class WidgetSnapshotTests: XCTestCase {
    private func tunnel(_ name: String, share: Bool = false, stopsAt: Date? = nil) -> Tunnel {
        Tunnel(name: name, host: "h", user: "u", keyPath: "/k",
               forwards: [share ? .remote(8080, 3000) : .local(5432, 5432)],
               stopsAt: stopsAt, shareRelay: share ? "localhost.run" : nil)
    }

    func testRowsAndCountsMatchTheMockup() {
        let now = Date(timeIntervalSince1970: 100_000)
        let db = tunnel("Staging DB"), share = tunnel("Share :3000", share: true, stopsAt: now.addingTimeInterval(48 * 60))
        let web = tunnel("Cloud web"), broken = tunnel("Broken"), waiting = tunnel("Later")
        let states: [UUID: TunnelState] = [
            db.id: .up(since: now.addingTimeInterval(-12 * 60)),
            share.id: .up(since: now.addingTimeInterval(-60)),
            web.id: .paused,
            broken.id: .failed(message: "The server refused the key."),
            waiting.id: .offline,
        ]
        let s = WidgetSnapshot.make([web, db, waiting, share, broken], state: { states[$0]! },
                                    shareURL: { _ in "https://abc.lhr.life" }, now: now)
        XCTAssertEqual(s.rows.map(\.name), ["Broken", "Share :3000", "Staging DB", "Later", "Cloud web"])
        XCTAssertEqual(s.rows[1].status, "48 min left")
        XCTAssertEqual(s.rows[1].action, "Copy link")
        XCTAssertEqual(s.rows[1].link, "tunnels://copy-link/Share%20:3000")
        XCTAssertEqual(s.rows[2].status, "Up · 12 min")
        XCTAssertEqual(s.rows[2].action, "Pause")
        XCTAssertEqual(s.rows[2].link, "tunnels://pause/Staging%20DB")
        XCTAssertEqual(s.rows[4].action, "Resume")
        XCTAssertEqual(s.rows[0].action, "Reconnect")
        XCTAssertNil(s.rows[3].action)
        XCTAssertEqual(s.rows[3].status, "Waiting for the network")
        XCTAssertEqual([s.up, s.shared, s.paused, s.failed], [1, 1, 1, 1])
        XCTAssertEqual(s.headline.label, "! failed")
        XCTAssertEqual(s.detail, "✓ 2 up · ❙❙ 1 paused · ↗ 1 shared")
    }

    func testSmallWidgetLineWithoutProblems() {
        let a = tunnel("a"), b = tunnel("b"), c = tunnel("c"), p = tunnel("p"), sh = tunnel("s", share: true)
        let now = Date()
        let st: [UUID: TunnelState] = [a.id: .up(since: now), b.id: .up(since: now), c.id: .up(since: now),
                                       p.id: .paused, sh.id: .up(since: now)]
        let s = WidgetSnapshot.make([a, b, c, p, sh], state: { st[$0]! }, shareURL: { _ in nil }, now: now)
        XCTAssertEqual(s.headline.count, 4)
        XCTAssertEqual(s.headline.label, "✓ up")
        XCTAssertEqual(s.detail, "❙❙ 1 paused · ↗ 1 shared")
        // A share whose address isn't known yet offers Pause, not Copy link.
        XCTAssertEqual(s.rows.first { $0.name == "s" }?.action, "Pause")
        XCTAssertEqual(WidgetSnapshot.make([], state: { _ in .paused }, shareURL: { _ in nil }).detail, "No tunnels yet")
    }

    func testEveryMarkHasASymbolAndTheFileRoundTrips() throws {
        for m in [WidgetSnapshot.Mark.up, .shared, .paused, .failed, .waiting] { XCTAssertFalse(m.symbol.isEmpty) }
        let t = tunnel("x/y?z")
        let s = WidgetSnapshot.make([t], state: { _ in .paused }, shareURL: { _ in nil }, now: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(s.rows[0].link, "tunnels://resume/x%2Fy%3Fz")
        XCTAssertEqual(WidgetSnapshot.decode(try s.encoded()), s)
        XCTAssertNil(WidgetSnapshot.decode(Data("{}".utf8)))
    }
}
