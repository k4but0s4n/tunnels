#if os(Linux)
import Foundation
import XCTest
@testable import TunnelsCore

final class ThemeIconTests: XCTestCase {
    private let id = LinuxWindow.appID
    private var root = ""

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "themeicon-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: root + "/system/applications", withIntermediateDirectories: true)
        try "[Desktop Entry]\nName=Tunnels\nIcon=\(id)\n".write(toFile: root + "/system/applications/\(id).desktop", atomically: true, encoding: .utf8)
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: root) }

    private func entry() throws -> String { try String(contentsOfFile: root + "/home/applications/\(id).desktop", encoding: .utf8) }
    private func icons() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: root + "/home/icons/hicolor/scalable/apps") }

    func testTheIconFollowsTheTheme() throws {
        LinuxWindow.themeIcon(color: "#A9B1D6", dataHome: root + "/home", dataDirs: [root + "/system"])
        XCTAssertTrue(try entry().contains("Icon=\(id)-theme-a9b1d6\n"))
        XCTAssertTrue(try entry().contains("TryExec=tunnels-app"))
        LinuxWindow.themeIcon(color: "#222222", dataHome: root + "/home", dataDirs: [root + "/system"])
        XCTAssertTrue(try entry().contains("Icon=\(id)-theme-222222\n"))
        XCTAssertEqual(try icons(), ["\(id)-theme-222222.svg"])
        XCTAssertEqual(try entry().components(separatedBy: "TryExec=").count, 2)
    }

    func testNothingIsWrittenWithoutAColourOrAnEntry() {
        LinuxWindow.themeIcon(color: "red\"/>", dataHome: root + "/home", dataDirs: [root + "/system"])
        LinuxWindow.themeIcon(color: "#222222", dataHome: root + "/home", dataDirs: [root + "/none"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root + "/home"))
    }
}
#endif
