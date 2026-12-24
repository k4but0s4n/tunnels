import XCTest
@testable import TunnelsCore

final class UpdateNoticeTests: XCTestCase {
    func testNothingToSayWithoutAnUpdate() {
        let n = UpdateNotice(version: nil, wanted: true)
        XCTAssertFalse(n.showsLine)
        XCTAssertFalse(n.showsCard)
        XCTAssertFalse(n.notifies(allowed: true))
    }

    func testANewVersionShowsAndNotifiesOnce() {
        var n = UpdateNotice(version: "3.2.0", wanted: true, notified: "3.1.0")
        XCTAssertTrue(n.showsLine)
        XCTAssertTrue(n.showsCard)
        XCTAssertTrue(n.notifies(allowed: true))
        n.notified = "3.2.0"
        XCTAssertFalse(n.notifies(allowed: true))
        XCTAssertTrue(n.showsCard, "the card stays until it is installed or Not now")
    }

    func testBlockedNotificationsStillShowItAndAreNotUsedUp() {
        let n = UpdateNotice(version: "3.2.0", wanted: true)
        XCTAssertFalse(n.notifies(allowed: false))
        XCTAssertTrue(n.showsLine)
        XCTAssertTrue(n.showsCard)
        XCTAssertTrue(n.notifies(allowed: true), "sent once macOS allows it")
    }

    func testNotNowHidesTheCardForThatVersionOnly() {
        var n = UpdateNotice(version: "3.2.0", wanted: true, dismissed: "3.2.0")
        XCTAssertFalse(n.showsCard)
        XCTAssertFalse(n.notifies(allowed: true))
        XCTAssertTrue(n.showsLine, "the menu keeps its line")
        n.version = "3.2.1"
        XCTAssertTrue(n.showsCard)
        XCTAssertTrue(n.notifies(allowed: true))
    }

    func testSwitchedOffSaysNothing() {
        let n = UpdateNotice(version: "3.2.0", wanted: false)
        XCTAssertFalse(n.showsLine)
        XCTAssertFalse(n.showsCard)
        XCTAssertFalse(n.notifies(allowed: true))
    }
}
