import XCTest
@testable import TunnelsCore

final class AppLinkTests: XCTestCase {
    func testTheLinksTheMacTakes() {
        XCTAssertEqual(AppLink("tunnels://pause/Cloud%20web")?.name, "Cloud web")
        XCTAssertEqual(AppLink("tunnels://resume/@Work")?.action, .resume)
        XCTAssertEqual(AppLink("TUNNELS://Toggle/web/")?.name, "web")
        XCTAssertEqual(AppLink("tunnels://pause-all")?.action, .pauseAll)
        XCTAssertEqual(AppLink("tunnels://panel")?.action, .open)
        XCTAssertEqual(AppLink("tunnels://quick-share")?.action, .quickShare)
        XCTAssertEqual(AppLink("tunnels://open-forward/db")?.action, .openForward)
    }

    func testAnythingElseIsRefused() {
        for bad in ["tunnels://remove/web", "tunnels://pause", "tunnels://pause/", "tunnels://pause-all/web", "https://pause/web",
                    "tunnels://pause/a%0Ab", "tunnels://pause/%ZZ", "tunnels://", "tunnels://pause/" + String(repeating: "a", count: 3_000)] {
            XCTAssertNil(AppLink(bad), bad)
        }
    }
}
