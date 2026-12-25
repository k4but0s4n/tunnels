#if os(Linux)
import XCTest
@testable import TunnelsCore

final class LinuxWindowTests: XCTestCase {
    func testOmarchysThemeInItsNewAndOldFolder() throws {
        let home = NSTemporaryDirectory() + "omarchy-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: home) }
        func put(_ folder: String, _ colors: String) throws {
            let dir = home + folder + "/omarchy/current/theme"
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try colors.write(toFile: dir + "/colors.toml", atomically: true, encoding: .utf8)
        }
        XCTAssertFalse(LinuxWindow.isOmarchy(home: home))
        XCTAssertNil(LinuxWindow.omarchyColors(home: home))
        try put("/.config", "old")
        XCTAssertTrue(LinuxWindow.isOmarchy(home: home))
        XCTAssertEqual(LinuxWindow.omarchyColors(home: home), "old", "before Omarchy 4")
        try put("/.local/state", "new")
        XCTAssertEqual(LinuxWindow.omarchyColors(home: home), "new", "the folder an update left behind isn't the theme in use")
    }
}
#endif
