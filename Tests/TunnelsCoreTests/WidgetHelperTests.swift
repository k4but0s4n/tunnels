import XCTest
@testable import TunnelsCore

final class WidgetHelperTests: XCTestCase {
    private let app = "/Applications/Tunnels.app"

    func testRestartsOncePerBuild() {
        XCTAssertTrue(WidgetHelper.needsRestart(build: "195", last: nil), "the first build that does this")
        XCTAssertTrue(WidgetHelper.needsRestart(build: "195", last: "194"))
        XCTAssertTrue(WidgetHelper.needsRestart(build: "194", last: "195"), "going back a version too")
        XCTAssertFalse(WidgetHelper.needsRestart(build: "195", last: "195"))
        XCTAssertFalse(WidgetHelper.needsRestart(build: "", last: nil))
    }

    func testPicksOnlyThisAppsHelper() {
        let helper = WidgetHelper.program(inApp: app)
        XCTAssertEqual(helper, "/Applications/Tunnels.app/Contents/PlugIns/TunnelsWidgets.appex/Contents/MacOS/TunnelsWidgets")
        let all: [WidgetHelper.Process] = [
            .init(pid: 10, user: 501, path: helper),
            .init(pid: 11, user: 501, path: app + "/Contents/MacOS/Tunnels"),
            .init(pid: 12, user: 501, path: app + "/Contents/Helpers/tunnels"),
            .init(pid: 13, user: 502, path: helper),
            .init(pid: 14, user: 501, path: WidgetHelper.program(inApp: "/Users/me/build/Tunnels.app")),
            .init(pid: 0, user: 501, path: helper),
        ]
        XCTAssertEqual(WidgetHelper.helpers(all, app: app, user: 501), [10])
    }
}
