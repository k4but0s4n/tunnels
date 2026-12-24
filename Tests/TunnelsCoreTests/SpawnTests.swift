import Foundation
import XCTest
@testable import TunnelsCore

final class SpawnTests: XCTestCase {
    /// Process.waitUntilExit runs the main run loop. Inside a SwiftUI update
    /// that aborts the app, so the app's code waits with Spawn.run only.
    func testTheAppNeverWaitsWithProcess() throws {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/TunnelsApp")
        let files = try FileManager.default.contentsOfDirectory(at: app, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 10)
        for f in files {
            XCTAssertFalse(try String(contentsOf: f, encoding: .utf8).contains("waitUntilExit"), f.lastPathComponent)
        }
    }

    func testAProcessNameIsFoundWithoutItsFolder() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["20"]
        XCTAssertNoThrow(try p.run())
        defer { p.terminate() }
        XCTAssertEqual(Supervisor.processName(p.processIdentifier), "sleep")
        XCTAssertNil(Supervisor.processName(Int32.max))
    }
}
