import XCTest
@testable import TunnelsCore

/// A session that stopped over a server's host key leads to the identity
/// check, for the server that this computer can ask.
final class IdentityStopTests: XCTestCase {
    private let unknown = ["No ED25519 host key is known for omarchy and you have requested strict checking.", "Host key verification failed."]
    private let changed = ["@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @", "Host key verification failed."]
    private var direct: Tunnel { Tunnel(name: "omarchy", host: "omarchy", user: "me", keyPath: "~/.ssh/id_ed25519", forwards: []) }

    func testANewServerIsChecked() {
        XCTAssertEqual(IdentityStop.find(lines: unknown, server: direct), IdentityStop(changed: false, server: ServerKey(host: "omarchy", port: 22)))
    }

    func testAChangedKeyIsNotTakenForANewServer() {
        XCTAssertEqual(IdentityStop.find(lines: changed, server: direct)?.changed, true)
    }

    func testOtherFailuresAreNotAboutIdentity() {
        XCTAssertNil(IdentityStop.find(lines: ["me@omarchy: Permission denied (publickey)."], server: direct))
        XCTAssertNil(IdentityStop.find(lines: ["ssh: connect to host omarchy port 22: Connection refused"], server: direct))
    }

    func testBehindAJumpHostOnlyTheJumpHostCanBeAsked() {
        var t = direct
        t.jump = JumpHost(host: "bastion", port: 2222, user: "me", keyPath: "~/.ssh/id_ed25519")
        XCTAssertEqual(IdentityStop.find(lines: unknown, server: t, known: { _, _ in false })?.server, ServerKey(host: "bastion", port: 2222))
        XCTAssertEqual(IdentityStop.find(lines: unknown, server: t, known: { h, _ in h == "bastion" }), IdentityStop(changed: false, server: nil))
    }
}
