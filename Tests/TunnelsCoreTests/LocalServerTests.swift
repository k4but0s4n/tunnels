import XCTest
@testable import TunnelsCore

final class LocalServerTests: XCTestCase {
    func testParseLsof() {
        let out = "p501\ncnode\nn127.0.0.1:3000\nn[::1]:3000\np777\ncpython3\nn*:8000\np88\ncrapportd\nn*:49152\n"
        let list = LocalServer.parseLsof(out)
        XCTAssertEqual(list.map(\.port), [3000, 8000, 49152])
        XCTAssertEqual(list.map(\.program), ["node", "python3", "rapportd"])
        XCTAssertEqual(list.map(\.pid), [501, 777, 88])
    }

    func testParsePS() {
        let out = "  501 Sun Dec 20 12:00:01 2026     node /Users/me/acme-web/node_modules/.bin/next dev\n  777 Mon Dec  7 09:05:00 2026 python3 -m http.server 8000\n"
        let m = LocalServer.parsePS(out)
        XCTAssertEqual(m[501]?.command, "node /Users/me/acme-web/node_modules/.bin/next dev")
        XCTAssertEqual(m[777]?.command, "python3 -m http.server 8000")
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute, c.second) = (2026, 12, 20, 12, 0, 1)
        XCTAssertEqual(m[501]?.started, Calendar.current.date(from: c))
        XCTAssertNotNil(m[777]?.started)
    }

    func testNamesAndDetail() {
        let now = Date(timeIntervalSince1970: 100_000)
        let next = LocalServer(port: 3000, pid: 1, program: "node", command: "node /Users/me/acme-web/node_modules/.bin/next dev",
                               directory: "/Users/me/Projects/acme-web", started: now - 240)
        XCTAssertEqual(next.name, "next dev")
        XCTAssertEqual(next.detail(now: now, home: "/Users/me"), "node · acme-web · started 4 min ago")
        let http = LocalServer(port: 8000, pid: 2, program: "python3", command: "python3 -m http.server 8000", directory: "/Users/me/Downloads")
        XCTAssertEqual(http.name, "python -m http.server")
        XCTAssertEqual(LocalServer(port: 3000, pid: 2, program: "python3", command: "python3 -c \nfrom http.server import *").name, "python3")
        XCTAssertEqual(http.detail(now: now, home: "/Users/me"), "python3 · ~/Downloads")
        XCTAssertEqual(LocalServer(port: 4000, pid: 3, program: "node", command: "node server.js --port 4000").name, "server.js")
        XCTAssertEqual(LocalServer(port: 4001, pid: 4, program: "myapp", command: "").name, "myapp")
        XCTAssertEqual(LocalServer(port: 1, pid: 5, program: "x", started: now - 7200).detail(now: now), "x · started 2 h ago")
    }

    func testFilterDropsSystemAndOwnPorts() {
        let all = [
            LocalServer(port: 8000, pid: 2, program: "python3"),
            LocalServer(port: 3000, pid: 1, program: "node"),
            LocalServer(port: 49152, pid: 3, program: "rapportd"),
            LocalServer(port: 5432, pid: 4, program: "postgres"),
            LocalServer(port: 631, pid: 5, program: "cupsd"),
            LocalServer(port: 9443, pid: 6, program: "ssh"),
            LocalServer(port: 5173, pid: 7, program: "node"),
            LocalServer(port: 7000, pid: 8, program: "ControlCe"),
        ]
        XCTAssertEqual(LocalServer.filter(all, excluding: [5173]).map(\.port), [3000, 8000])
    }

    func testRepointAnOwnShare() {
        let base = Tunnel(name: "Cloud", host: "example.net", user: "me", keyPath: "/k", forwards: [.local(1, 1)])
        var share = Share.make(from: base, localPort: 3000, serverPort: 8000, mode: .proxy, publicURL: "https://share.example.dev")
        share.paused = true
        let now = Date(timeIntervalSince1970: 1000)
        let t = Share.repointed(share, toLocalPort: 5173, lasts: 3600, now: now)
        XCTAssertEqual(t.id, share.id)
        XCTAssertEqual(t.forwards[0].listenPort, 8000, "same port on the server, so the web server settings still fit")
        XCTAssertEqual(t.forwards[0].targetPort, 5173)
        XCTAssertEqual(t.stopsAt, now + 3600)
        XCTAssertFalse(t.paused)
        XCTAssertEqual(Share.reusable([share, base, Share.make(relay: .localhostRun, localPort: 1, keyPath: "/k")]).map(\.id), [share.id])
    }

    func testHighPortsOnlyForDevServers() {
        let all = [
            LocalServer(port: 7443, pid: 1, program: "bun", command: "bun run dev"),
            LocalServer(port: 47001, pid: 2, program: "helperd", command: "/Applications/Helper.app/helperd"),
            LocalServer(port: 64001, pid: 3, program: "app_helper", command: "app_helper"),
            LocalServer(port: 58001, pid: 4, program: "python3.14", command: "python3.14 -m demo_cli.main"),
            LocalServer(port: 24678, pid: 5, program: "node", command: "node node_modules/.bin/vite"),
        ]
        XCTAssertEqual(LocalServer.filter(all).map(\.port), [7443, 24678, 58001],
                       "a helper app's high port isn't a dev server; node and python are")
    }
}
