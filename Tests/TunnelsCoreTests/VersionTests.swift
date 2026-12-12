import Foundation
import XCTest
@testable import TunnelsCore

final class VersionTests: XCTestCase {
    /// The VERSION file and TunnelsVersion.string must say the same thing.
    func testVersionFileMatchesCode() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = try String(contentsOf: root.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(file, TunnelsVersion.string)
    }

    /// The Omarchy plugin's manifest carries the same version.
    func testOmarchyPluginVersionMatches() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("linux/omarchy-plugin/manifest.json"))
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(manifest["version"] as? String, TunnelsVersion.string)
    }

    /// Semantic versioning: MAJOR.MINOR.PATCH, with an optional -pre-release.
    func testVersionIsSemantic() {
        let re = try! NSRegularExpression(pattern: #"^\d+\.\d+\.\d+(-[0-9A-Za-z.-]+)?$"#)
        let s = TunnelsVersion.string
        XCTAssertNotNil(re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), s)
    }
}
