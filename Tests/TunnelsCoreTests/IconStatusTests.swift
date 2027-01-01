import XCTest
@testable import TunnelsCore

final class IconStatusTests: XCTestCase {
    func testRedWinsThenGreenThenYellow() {
        let up = TunnelState.up(since: Date())
        let failed = TunnelState.failed(message: "x")
        let waiting = TunnelState.waiting(until: Date(), reason: .retry)
        XCTAssertEqual(IconStatus.from([]), .none)
        XCTAssertEqual(IconStatus.from([up, .paused]), .up)
        XCTAssertEqual(IconStatus.from([up, failed]), .needsYou)
        XCTAssertEqual(IconStatus.from([.paused, failed]), .needsYou)
        XCTAssertEqual(IconStatus.from([up, waiting]), .up, "one tunnel up is enough for green")
        XCTAssertEqual(IconStatus.from([.standby(.onDemand)]), .up, "ready on demand counts as up")
        XCTAssertEqual(IconStatus.from([.paused, .standby(.network)]), .paused)
        XCTAssertEqual(IconStatus.from([.paused, .connecting]), .reconnecting)
        XCTAssertEqual(IconStatus.from([.paused]), .paused)
        // Networks count too.
        XCTAssertEqual(IconStatus.from([], networks: ["off"]), .paused)
        XCTAssertEqual(IconStatus.from([.paused], networks: ["off", "up"]), .up)
        XCTAssertEqual(IconStatus.from([.paused], networks: ["waiting"]), .reconnecting)
        XCTAssertEqual(IconStatus.from([up], networks: ["connecting"]), .up)
        XCTAssertEqual(IconStatus.from([up], networks: ["up", "failed"]), .needsYou)
    }
}
