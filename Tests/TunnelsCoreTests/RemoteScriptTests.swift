import XCTest
@testable import TunnelsCore

final class RemoteScriptTests: XCTestCase {
    private func run(_ script: String, timeout: TimeInterval = 10) -> String? { RemoteScript.run("/bin/sh", [], input: script, timeout: timeout) }

    func testGivesBackWhatItPrinted() { XCTAssertEqual(run("echo one; echo 'it''s two'"), "one\nits two\n") }

    func testAFailureIsNoAnswer() {
        XCTAssertNil(run("echo half; exit 3"))
        XCTAssertNil(RemoteScript.run("/nowhere/ssh", [], input: "", timeout: 1))
    }

    /// A server that never ends, or never stops talking, doesn't hold us up.
    func testLimits() {
        let start = Date()
        XCTAssertNil(run("exec sleep 30", timeout: 0.5))
        XCTAssertNil(run("exec yes"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }

    /// Only over the connection that is open: it can't log in by itself.
    func testNeverLogsIn() throws {
        let t = Tunnel(name: "web-1", host: "web-1.example.com", user: "deploy", keyPath: "/k", forwards: [])
        let a = SSHCommandBuilder(controlDirectory: "/tmp/cm").scriptArguments(for: t, over: "/tmp/cm/abc")
        XCTAssertEqual(a.last, "sh")
        XCTAssertEqual(a.suffix(3).first, "--")
        for o in ["ControlMaster=no", "ControlPath=/tmp/cm/abc", "ProxyCommand=false"] { XCTAssertTrue(a.contains(o), o) }
        let s = RemoteScript(tunnel: t, controlPath: "/tmp/cm/none")
        XCTAssertFalse(s.isReady)
        XCTAssertNil(s.run("echo hi"))
    }
}
