import XCTest
@testable import TunnelsCore

final class IntroductionTests: XCTestCase {
    func testOnlySomeoneNewSeesItByItself() {
        XCTAssertTrue(Introduction.opensItself(seen: false, tunnels: 0, savedServers: 0))
        XCTAssertFalse(Introduction.opensItself(seen: true, tunnels: 0, savedServers: 0))
        XCTAssertFalse(Introduction.opensItself(seen: false, tunnels: 1, savedServers: 0), "an update")
        XCTAssertFalse(Introduction.opensItself(seen: false, tunnels: 0, savedServers: 2), "an update")
    }

    func testTheStepsGoFromWelcomeToYourServersAndBack() {
        var s = Introduction.Step.welcome, seen = [s]
        XCTAssertNil(s.back)
        while let n = s.next { XCTAssertEqual(n.back, s); s = n; seen.append(n) }
        XCTAssertEqual(seen, Introduction.Step.allCases)
        XCTAssertEqual(s, .yours)
    }

    func testEveryPartSaysWhatItIsFor() {
        for s in Introduction.Step.allCases {
            XCTAssertFalse(s.title.isEmpty)
            XCTAssertTrue(s.text.hasSuffix("."))
            XCTAssertTrue(s == .yours || (2...3).contains(s.points.count), s.name)
        }
    }

    /// Return on "introduction" in ⌘K opened a login to a server of that name.
    func testAPlainWordIsNotAnAddress() {
        for t in ["introduction", "new tunnel", "keys", ""] { XCTAssertFalse(ConnectText.isAddress(t), t) }
        for t in ["sam@nas", "10.0.0.5", "nas:2222", "[::1]", "nas.local", "ssh nas"] { XCTAssertTrue(ConnectText.isAddress(t), t) }
    }
}
