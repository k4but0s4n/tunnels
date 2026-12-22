import XCTest
@testable import TunnelsCore

final class PaneLayoutTests: XCTestCase {
    private let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
    private typealias Rect = PaneLayout.Rect

    /// a over c on the left, b over d on the right.
    private func four() -> PaneLayout {
        var l = PaneLayout(a)
        l.insert(b, beside: a, edge: .right)
        l.insert(c, beside: a, edge: .bottom)
        l.insert(d, beside: b, edge: .bottom)
        return l
    }

    func testDropOnEachEdge() {
        for (edge, order) in [(PaneLayout.Edge.left, [b, a]), (.right, [a, b]), (.top, [b, a]), (.bottom, [a, b])] {
            var l = PaneLayout(a)
            XCTAssertFalse(l.isSplit)
            XCTAssertTrue(l.insert(b, beside: a, edge: edge))
            XCTAssertEqual(l.sessions, order, edge.rawValue)
            XCTAssertEqual(l.focus, b, "the one just dropped has the keyboard")
            XCTAssertEqual(l.dividers(width: 210, height: 110, gap: 10).map(\.axis), [edge == .left || edge == .right ? .across : .down])
        }
    }

    func testFourAreTheMost() {
        var l = four()
        XCTAssertEqual(l.sessions, [a, c, b, d])
        XCTAssertTrue(l.isFull)
        let before = l
        XCTAssertFalse(l.insert(e, beside: a, edge: .left))
        XCTAssertEqual(l, before, "nothing changes when there is no room")
        XCTAssertTrue(l.insert(d, beside: a, edge: .left), "one that is here can still move")
        XCTAssertEqual(l.sessions, [d, a, c, b])
        XCTAssertFalse(l.insert(a, beside: a, edge: .left))
        XCTAssertFalse(l.insert(a, beside: e, edge: .left))
    }

    func testFramesFillTheViewWithGaps() {
        let f = four().frames(width: 210, height: 110, gap: 10)
        XCTAssertEqual(f, [a: Rect(x: 0, y: 0, width: 100, height: 50), c: Rect(x: 0, y: 60, width: 100, height: 50),
                           b: Rect(x: 110, y: 0, width: 100, height: 50), d: Rect(x: 110, y: 60, width: 100, height: 50)])
        XCTAssertEqual(PaneLayout(a).frames(width: 80, height: 40, gap: 10), [a: Rect(x: 0, y: 0, width: 80, height: 40)])
    }

    func testEveryDividerMovesOnItsOwn() throws {
        var l = four()
        let ds = l.dividers(width: 1010, height: 1010, gap: 10)
        XCTAssertEqual(ds.count, 3)
        // The one between c and a moves; the one between b and d stays.
        let left = try XCTUnwrap(ds.first { $0.axis == .down && $0.rect.x == 0 })
        l.drag(left.id, from: left.fraction, by: 100, width: 1010, height: 1010, gap: 10, minWidth: 100, minHeight: 100)
        var f = l.frames(width: 1010, height: 1010, gap: 10)
        XCTAssertEqual(try XCTUnwrap(f[a]).height, 600, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(f[b]).height, 500, accuracy: 0.001)
        // Never past the least size of a pane.
        l.drag(left.id, from: left.fraction, by: 5000, width: 1010, height: 1010, gap: 10, minWidth: 100, minHeight: 100)
        f = l.frames(width: 1010, height: 1010, gap: 10)
        XCTAssertEqual(try XCTUnwrap(f[c]).height, 100, accuracy: 0.001)
        l.evenOut(left.id)
        XCTAssertEqual(try XCTUnwrap(l.frames(width: 1010, height: 1010, gap: 10)[c]).height, 500, accuracy: 0.001)
        // An id that is gone does nothing.
        let same = l
        l.drag(UUID(), from: 0.5, by: 10, width: 1010, height: 1010, gap: 10, minWidth: 100, minHeight: 100)
        XCTAssertEqual(l, same)
    }

    func testADividerLeavesRoomForEveryPaneBesideIt() throws {
        // a | b | c in a row: the first divider must leave room for two.
        var l = PaneLayout(a)
        l.insert(b, beside: a, edge: .right)
        l.insert(c, beside: b, edge: .right)
        let first = try XCTUnwrap(l.dividers(width: 1020, height: 500, gap: 10).first)
        l.drag(first.id, from: first.fraction, by: 5000, width: 1020, height: 500, gap: 10, minWidth: 200, minHeight: 100)
        for (_, r) in l.frames(width: 1020, height: 500, gap: 10) { XCTAssertGreaterThanOrEqual(r.width, 199.999) }
        // In a window too small for that, nothing gets a negative size.
        l.drag(first.id, from: 0.5, by: 50, width: 200, height: 100, gap: 10, minWidth: 200, minHeight: 100)
        for (_, r) in l.frames(width: 200, height: 100, gap: 10) { XCTAssertGreaterThan(r.width, 0) }
    }

    func testTakingOneOut() {
        var l = four()
        l.focus(on: d)
        XCTAssertTrue(l.remove(d))
        XCTAssertEqual(l.sessions, [a, c, b])
        XCTAssertEqual(l.focus, b, "its neighbour takes over")
        XCTAssertEqual(l.frames(width: 210, height: 110, gap: 10)[b], Rect(x: 110, y: 0, width: 100, height: 110))
        XCTAssertFalse(l.remove(d))
        l.remove(a)
        l.remove(b)
        XCTAssertEqual(l.sessions, [c])
        XCTAssertFalse(l.remove(c), "the last one is closed, not taken out")
        XCTAssertEqual(l.focus, c)
    }

    func testAReopenedSessionKeepsItsPlace() {
        var l = four()
        l.focus(on: c)
        let before = l.frames(width: 210, height: 110, gap: 10)[c]
        l.replace(c, with: e)
        XCTAssertEqual(l.sessions, [a, e, b, d])
        XCTAssertEqual(l.focus, e)
        XCTAssertEqual(l.frames(width: 210, height: 110, gap: 10)[e], before)
        l.focus(on: c)
        XCTAssertEqual(l.focus, e, "a session that isn't here can't have the keyboard")
    }

    func testTheHalfUnderThePointer() {
        func at(_ x: Double, _ y: Double) -> PaneLayout.Edge { PaneLayout.edge(atX: x, y: y, width: 400, height: 200) }
        XCTAssertEqual(at(20, 100), .left)
        XCTAssertEqual(at(380, 100), .right)
        XCTAssertEqual(at(200, 10), .top)
        XCTAssertEqual(at(200, 190), .bottom)
        XCTAssertEqual(PaneLayout.edge(atX: 0, y: 0, width: 0, height: 0), .right)
        XCTAssertEqual(PaneLayout.half(.bottom, width: 400, height: 200), Rect(x: 0, y: 100, width: 400, height: 100))
        XCTAssertEqual(PaneLayout.half(.right, width: 400, height: 200), Rect(x: 200, y: 0, width: 200, height: 200))
    }

    func testMiniatureIsEven() throws {
        var l = PaneLayout(a)
        l.insert(b, beside: a, edge: .right)
        let edge = try XCTUnwrap(l.dividers(width: 1010, height: 500, gap: 10).first)
        l.drag(edge.id, from: 0.5, by: 300, width: 1010, height: 500, gap: 10, minWidth: 100, minHeight: 100)
        XCTAssertEqual(l.miniature(), [a: Rect(x: 0, y: 0, width: 7, height: 12), b: Rect(x: 9, y: 0, width: 7, height: 12)])
    }
}
