import XCTest
@testable import TunnelsCore

final class LauncherTests: XCTestCase {
    /// A child that closes every inherited descriptor (as ssh does) and keeps
    /// running must not hide the end of a child started after it.
    func testLaterChildEndsWhileALongOneRuns() throws {
        let launcher = SystemLauncher()
        let closeAll = "for f in /proc/$$/fd/* /dev/fd/*; do n=${f##*/}; [ \"$n\" -gt 2 ] 2>/dev/null && eval \"exec $n>&-\"; done; exec sleep 30"
        let long = try launcher.launch(path: "/bin/bash", arguments: ["-c", closeAll], onLine: { _ in }, onExit: { _ in })
        defer { long.kill() }
        usleep(300_000)
        let e = expectation(description: "short child ended")
        var code: Int32 = -1
        let short = try launcher.launch(path: "/bin/sh", arguments: ["-c", "echo done >&2; exit 3"],
                                        onLine: { _ in }, onExit: { code = $0; e.fulfill() })
        wait(for: [e], timeout: 5)
        XCTAssertEqual(code, 3)
        XCTAssertFalse(short.isRunning)
        XCTAssertTrue(long.isRunning)
    }

    func testSignalledChildReportsTheSignal() throws {
        let e = expectation(description: "ended")
        var code: Int32 = -1
        let c = try SystemLauncher().launch(path: "/bin/sleep", arguments: ["30"], onLine: { _ in }, onExit: { code = $0; e.fulfill() })
        usleep(100_000)
        c.kill()
        wait(for: [e], timeout: 5)
        XCTAssertEqual(code, SIGKILL)
    }
}
