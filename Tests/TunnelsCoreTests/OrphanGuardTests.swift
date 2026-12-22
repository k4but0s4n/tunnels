import XCTest
@testable import TunnelsCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The app being killed (not quit) must not leave ssh children holding ports.
final class OrphanGuardTests: XCTestCase {
    var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("orphan-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// A long `sleep` started under the given program name.
    func start(as name: String) throws -> Process {
        let copy = dir.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: copy.path) {
            let sleep = ["/bin/sleep", "/usr/bin/sleep"].first { FileManager.default.fileExists(atPath: $0) }!
            try FileManager.default.copyItem(atPath: sleep, toPath: copy.path)
            #if os(macOS)
            // A copied system binary keeps Apple's launch constraints, so
            // macOS kills it when it runs from elsewhere; sign the copy ad hoc.
            let sign = Process()
            sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            sign.arguments = ["--force", "--sign", "-", copy.path]
            sign.standardOutput = FileHandle.nullDevice
            sign.standardError = FileHandle.nullDevice
            try sign.run()
            sign.waitUntilExit()
            #endif
        }
        let p = Process()
        p.executableURL = copy
        p.arguments = ["60"]
        try p.run()
        return p
    }

    func waitUntilGone(_ p: Process, _ seconds: TimeInterval = 5) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while p.isRunning && Date() < end { usleep(20_000) }
        return !p.isRunning
    }

    func testWhenTheAppDiesItsSSHChildrenAreStoppedAndOthersAreNot() throws {
        let ssh = try start(as: "ssh")
        let other = try start(as: "not-ssh")
        defer { if other.isRunning { other.terminate() }; if ssh.isRunning { ssh.terminate() } }
        let pidFile = dir.appendingPathComponent("children.pids")
        try "\(ssh.processIdentifier)\n\(other.processIdentifier)\n".write(to: pidFile, atomically: true, encoding: .utf8)

        let guardian = try XCTUnwrap(OrphanGuard.start(pidFile: pidFile))
        usleep(200_000)
        XCTAssertTrue(guardian.isWatching, "it waits while the app is alive")
        XCTAssertTrue(ssh.isRunning)

        guardian.release()   // what the app's death looks like to the watcher
        XCTAssertTrue(guardian.waitUntilDone(timeout: 5))
        XCTAssertTrue(waitUntilGone(ssh), "the ssh child is stopped")
        XCTAssertTrue(other.isRunning, "a pid now used by another program is left alone")
        XCTAssertFalse(FileManager.default.fileExists(atPath: pidFile.path))
    }

    func testAfterACleanQuitThereIsNothingToDo() throws {
        let pidFile = dir.appendingPathComponent("children.pids")   // shutdown() removed it
        let guardian = try XCTUnwrap(OrphanGuard.start(pidFile: pidFile))
        guardian.release()
        XCTAssertTrue(guardian.waitUntilDone(timeout: 5))
    }
}
