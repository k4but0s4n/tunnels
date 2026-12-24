import XCTest
@testable import TunnelsCore

final class ServerSaysTests: XCTestCase {
    private func osc52(_ text: String, _ target: String = "c") -> [UInt8] {
        Array((target + ";" + Data(text.utf8).base64EncodedString()).utf8)
    }

    func testReadingTheClipboardIsNeverAnswered() {
        for q in ["c;?", ";?", "p;?", "cs0;?"] { XCTAssertNil(ServerSays.clipboard(Array(q.utf8)), q) }
    }

    func testCopyingFromAServer() {
        XCTAssertEqual(ServerSays.clipboard(osc52("two\n\tlines é")), "two\n\tlines é")
        XCTAssertEqual(ServerSays.clipboard(osc52("x", "")), "x")
        XCTAssertEqual(ServerSays.clipboard(osc52("one\r\ntwo")), "one\r\ntwo")
    }

    func testCopiedTextLosesItsControlCharacters() {
        XCTAssertEqual(ServerSays.clipboard(osc52("a\u{1b}[201~b\u{0}\u{7}\u{9b}c")), "a[201~bc")
        XCTAssertNil(ServerSays.clipboard(osc52("\u{1b}")))
        XCTAssertEqual(ServerSays.clipboard(osc52("rm \u{202e}x\u{200b}y\u{2066}\u{feff}\u{e0041}")), "rm xy")
        XCTAssertEqual(ServerSays.clipboard(osc52("👩‍💻")), "👩‍💻")
    }

    func testBrokenOrHugeCopiesDoNothing() {
        for bad in ["", "c", "c;", "c;%%%"] { XCTAssertNil(ServerSays.clipboard(Array(bad.utf8)), bad) }
        XCTAssertNil(ServerSays.clipboard(Array("c;/w==".utf8)), "not text")
        XCTAssertNotNil(ServerSays.clipboard(osc52(String(repeating: "a", count: ServerSays.clipboardLimit))))
        XCTAssertNil(ServerSays.clipboard(osc52(String(repeating: "a", count: ServerSays.clipboardLimit + 1))))
    }

    func testOnlyWebLinksOpen() {
        XCTAssertEqual(ServerSays.link("https://example.com/a?b=c")?.absoluteString, "https://example.com/a?b=c")
        XCTAssertNotNil(ServerSays.link("HTTP://localhost:3000"))
        for bad in ["file:///Applications/Calculator.app", "/etc/hosts", "~/.ssh/config", "ssh://host", "tunnels://resume?name=x",
                    "vscode://file/x", "javascript:alert(1)", "https:", "https:///x", "example.com", ""] {
            XCTAssertNil(ServerSays.link(bad), bad)
        }
    }

    func testReleaseNotesStayOnThisProjectsPages() {
        let good = URL(string: "https://github.com/k4but0s4n/tunnels/releases/tag/v3.2.0")!
        XCTAssertEqual(UpdateCheck.notesPage(good), good)
        XCTAssertEqual(UpdateCheck.notesPage(nil), UpdateCheck.latestURL)
        for bad in ["http://github.com/k4but0s4n/tunnels/releases", "https://github.com/other/tunnels/", "https://github.com.example.com/k4but0s4n/tunnels/x",
                    "https://x@github.com/k4but0s4n/tunnels/x", "https://github.com/k4but0s4n/tunnels/../../other", "file:///k4but0s4n/tunnels/"] {
            XCTAssertEqual(UpdateCheck.notesPage(URL(string: bad)), UpdateCheck.latestURL, bad)
        }
    }
}
