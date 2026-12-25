import Foundation
import XCTest
@testable import TunnelsCore

final class UpdateCheckTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testVersionFromReleaseURL() {
        XCTAssertEqual(UpdateCheck.version(fromReleaseURL: "https://github.com/k4but0s4n/tunnels/releases/tag/v1.2.0"), "1.2.0")
        XCTAssertEqual(UpdateCheck.version(fromReleaseURL: "https://github.com/a/b/releases/tag/1.10.3?x=1"), "1.10.3")
        XCTAssertNil(UpdateCheck.version(fromReleaseURL: "https://github.com/k4but0s4n/tunnels/releases"))
        XCTAssertNil(UpdateCheck.version(fromReleaseURL: "https://github.com/a/b/releases/tag/nightly"))
    }

    func testVersionFromAppcast() {
        let appcast = """
        <item>
          <sparkle:version>120</sparkle:version>
          <sparkle:shortVersionString>1.10.3</sparkle:shortVersionString>
        </item>
        """
        XCTAssertEqual(UpdateCheck.version(fromAppcast: appcast), "1.10.3")
        XCTAssertNil(UpdateCheck.version(fromAppcast: "<sparkle:shortVersionString>1.10.3"))
        XCTAssertNil(UpdateCheck.version(fromAppcast: "<sparkle:shortVersionString>latest</sparkle:shortVersionString>"))
        XCTAssertNil(UpdateCheck.version(fromAppcast: "Not Found"))
        XCTAssertEqual(UpdateCheck.appcastURL.absoluteString,
                       "https://github.com/k4but0s4n/tunnels/releases/latest/download/appcast.xml")
    }

    func testOrdering() {
        XCTAssertTrue(UpdateCheck.isNewer("1.2.0", than: "1.1.0"))
        XCTAssertTrue(UpdateCheck.isNewer("1.10.0", than: "1.9.9"))
        XCTAssertTrue(UpdateCheck.isNewer("2.0.0", than: "2.0.0-beta.2"))
        XCTAssertTrue(UpdateCheck.isNewer("2.0.0-beta.10", than: "2.0.0-beta.2"))
        XCTAssertFalse(UpdateCheck.isNewer("1.1.0", than: "1.1.0"))
        XCTAssertFalse(UpdateCheck.isNewer("1.0.9", than: "1.1.0"))
        XCTAssertFalse(UpdateCheck.isNewer("garbage", than: "1.1.0"))
    }

    func testRecordNotifiesOncePerVersion() {
        var s = UpdateState()
        XCTAssertTrue(s.due(now: now))
        XCTAssertNil(s.record(latest: "1.1.0", now: now, current: "1.1.0"))
        XCTAssertNil(s.available(current: "1.1.0"))
        XCTAssertFalse(s.due(now: now.addingTimeInterval(3600)))
        XCTAssertTrue(s.due(now: now.addingTimeInterval(UpdateCheck.interval)))

        XCTAssertEqual(s.record(latest: "1.2.0", now: now, current: "1.1.0"), "1.2.0")
        XCTAssertNil(s.record(latest: "1.2.0", now: now, current: "1.1.0"))
        XCTAssertEqual(s.available(current: "1.1.0"), "1.2.0")
        XCTAssertNil(s.available(current: "1.2.0"))   // after updating
        // Offline: keeps what it knew, and tries again next time.
        let later = now.addingTimeInterval(UpdateCheck.interval + 1)
        XCTAssertNil(s.record(latest: nil, now: later, current: "1.1.0"))
        XCTAssertEqual(s.available(current: "1.1.0"), "1.2.0")
        XCTAssertTrue(s.due(now: later))
        XCTAssertEqual(s.record(latest: "1.3.0", now: now, current: "1.1.0"), "1.3.0")
    }

    func testStateRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("update.json")
        XCTAssertEqual(UpdateState.load(from: url), UpdateState())
        let s = UpdateState(checkedAt: now, latest: "1.2.0", notified: "1.2.0")
        s.save(to: url)
        XCTAssertEqual(UpdateState.load(from: url), s)
    }

    func testPreferencesDefaultToChecking() throws {
        let p = try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8))
        XCTAssertTrue(p.checkUpdates)
    }
}
