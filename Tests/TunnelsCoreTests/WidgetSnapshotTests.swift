import XCTest
@testable import TunnelsCore

final class WidgetSnapshotTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testRichRowsSharesAndTotals() throws {
        let db = Tunnel(name: "Staging DB", host: "db", user: "u", keyPath: "/k", forwards: [.local(5433, 5432)])
        var share = Tunnel(name: "Share 3000", host: "relay", user: "u", keyPath: "/k",
                           forwards: [Forward(kind: .remote, listenPort: 80, targetHost: "localhost", targetPort: 3000)])
        share.shareRelay = "localhost.run"
        share.stopsAt = now.addingTimeInterval(72 * 60)
        var paused = Tunnel(name: "Cloud web", host: "c", user: "u", keyPath: "/k", forwards: [.local(8080, 80)])
        paused.paused = true
        var x = WidgetSnapshot.Extras()
        x.live[db.id] = (3, 1_100_000, 20_000)
        x.live[share.id] = (1, 1_300_000, 160_000)
        x.history[db.id] = [1, 2, 3]
        x.requests[share.id] = 42
        x.openTitle[db.id] = "Open psql"
        x.shells = [.init(name: "staging", tabs: 2, link: "tunnels://terminal")]
        x.events = (0..<9).map { .init(at: now, text: "e\($0)") }
        let states: [UUID: TunnelState] = [db.id: .up(since: now.addingTimeInterval(-7200)),
                                           share.id: .up(since: now), paused.id: .paused]
        let s = WidgetSnapshot.make([db, share, paused], state: { states[$0]! },
                                    shareURL: { _ in "https://4f2a9c.lhr.life" }, now: now, extras: x)
        XCTAssertEqual(s.rows.map(\.name), ["Share 3000", "Staging DB", "Cloud web"])
        let r = s.rows[1]
        XCTAssertEqual(r.detail, "localhost:5433 → localhost:5432")
        XCTAssertEqual(r.connectionsText, "3 conn")
        XCTAssertEqual(r.open?.title, "Open psql")
        XCTAssertEqual(r.open?.url, "tunnels://open-forward/Staging%20DB")
        XCTAssertEqual(r.shell?.url, "tunnels://shell/Staging%20DB")
        XCTAssertEqual(r.traffic, [1, 2, 3])
        XCTAssertNil(s.rows[2].open, "a paused tunnel has nothing to open")
        XCTAssertEqual(s.rows[0].detail, "4f2a9c.lhr.life")
        XCTAssertEqual(s.rows[0].status, "42 req · 1 h 12 min left")
        XCTAssertNil(s.rows[0].shell)
        XCTAssertEqual(s.shares.count, 1)
        XCTAssertEqual(s.shares[0].name, "localhost:3000")
        XCTAssertEqual(s.shares[0].requests, 42)
        XCTAssertEqual(s.down, 2_400_000)
        XCTAssertEqual(s.upload, 180_000)
        XCTAssertEqual(s.total, 2)
        XCTAssertEqual(s.events.count, 6)
        // Round trip, and an old file still reads.
        XCTAssertEqual(WidgetSnapshot.decode(try s.encoded()), s)
        let old = #"{"rows":[],"up":1,"paused":0,"shared":0,"failed":0,"at":"2027-01-15T08:00:00Z"}"#
        XCTAssertEqual(WidgetSnapshot.decode(Data(old.utf8))?.up, 1)
        XCTAssertEqual(WidgetSnapshot.decode(Data(old.utf8))?.history, [])
    }

    func testFormatting() {
        XCTAssertEqual(WidgetSnapshot.speed(2_400_000), "2.4 MB/s")
        XCTAssertEqual(WidgetSnapshot.speed(180_000), "180 KB/s")
        XCTAssertEqual(WidgetSnapshot.speed(12), "12 B/s")
        XCTAssertEqual(WidgetSnapshot.left(now.addingTimeInterval(72 * 60), now: now), "1 h 12 min")
        XCTAssertEqual(WidgetSnapshot.left(now.addingTimeInterval(30), now: now), "under a minute")
        XCTAssertEqual(WidgetSnapshot.normalized([]).count, 20)
        let n = WidgetSnapshot.normalized(Array(repeating: 0, count: 30) + Array(repeating: 10, count: 30))
        XCTAssertEqual(n.count, 20)
        XCTAssertEqual(n.last, 1)
        XCTAssertEqual(n.first, 0.05)
    }

    func testMinuteHistory() {
        var h = MinuteHistory(minutes: 60)
        let id = UUID()
        let base = Date(timeIntervalSince1970: 60 * 1000)
        h.add(id, 10, at: base)
        h.add(id, 30, at: base.addingTimeInterval(20))
        h.add(id, 5, at: base.addingTimeInterval(180))
        XCTAssertEqual(h.values(id, at: base.addingTimeInterval(180)), [20, 0, 0, 5])
        h.add(id, 1, at: base.addingTimeInterval(3600 * 2))
        XCTAssertEqual(h.values(id, at: base.addingTimeInterval(3600 * 2)), [1], "older than an hour is gone")
        h.forget(except: [])
        XCTAssertEqual(h.values(id, at: base), [])
    }
}
