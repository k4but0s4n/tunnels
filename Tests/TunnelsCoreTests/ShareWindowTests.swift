import XCTest
@testable import TunnelsCore

/// What the Linux window needs to share a port: the QR code, the requests
/// over the control socket, and the words around them.
final class ShareWindowTests: XCTestCase {
    /// Compared with another encoder's (the Python package qrcode 8), square
    /// by square: each row as a number in base 16.
    func testQRCode() throws {
        let q = try XCTUnwrap(QRSquares("https://share.example.net"))
        XCTAssertEqual(q.size, 25)
        let rows = (0..<q.size).map { y in String((0..<q.size).reduce(UInt64(0)) { $0 << 1 | (q.isDark($1, y) ? 1 : 0) }, radix: 16) }
        XCTAssertEqual(rows.joined(separator: " "), "1fc3e7f 1046641 174c55d 174565d 1741b5d 1057e41 1fd557f 6300 12d1ea0 9211c1 c5d903 1db8f30 b439eb a030ed 13dd5f5 a3dd12 1ecb7fc 10719 1fc5b5b 105731c 1746dfa 175503c 17442b5 1049f08 1fd5b23")
    }

    func testQRCodeGrowsWithTheTextAndGivesUp() {
        // As much as each version holds, and one more.
        let holds = [14, 26, 42, 62, 84, 106, 122, 152, 180, 213]
        for (i, n) in holds.enumerated() {
            XCTAssertEqual(QRSquares(String(repeating: "a", count: n))?.size, 21 + 4 * i)
            XCTAssertEqual(QRSquares(String(repeating: "a", count: n + 1))?.size, i == 9 ? nil : 25 + 4 * i)
        }
    }

    // MARK: The requests, for a window in another process

    private func exchange(_ method: String, _ path: String, _ status: Int = 200) -> ShareInspector.Exchange {
        .init(time: Date(timeIntervalSince1970: 1_000), method: method, path: path, requestHeaders: [.init("Cookie", "a=b")], requestBody: Data("{}".utf8), status: status)
    }

    func testTheListIsSafeAndHasNoBodies() throws {
        let i = ShareInspector()
        i.record(exchange("GET", "/a\u{1B}[2J\u{202E}"))
        let id = try XCTUnwrap(i.record(exchange("POST", "/" + String(repeating: "x", count: 5000), 404)))
        let v = i.view(port: 3000)
        XCTAssertNil(v.exchange)
        XCTAssertEqual(v.rows.map(\.status), [404, 200])
        XCTAssertEqual(v.rows[0].path.count, 301)
        XCTAssertEqual(v.rows[1].path, "/a\\u{1B}[2J\\u{202E}")
        XCTAssertEqual(ShareInspector.filter(v.rows, "4xx").map(\.id), [id])
        let one = i.view(port: 3000, of: id)
        XCTAssertTrue(one.rows.isEmpty)
        XCTAssertEqual(one.exchange?.requestBody, Data("{}".utf8))
        XCTAssertNil(i.view(port: 3000, of: 99).exchange)
        XCTAssertEqual(try JSONDecoder().decode(ShareInspector.View.self, from: JSONEncoder().encode(one)), one)
    }

    func testReadableBodies() {
        func r(_ s: String, size: Int? = nil, limit: Int = 100) -> String { ShareInspector.readable(Data(s.utf8), size: size ?? s.utf8.count, limit: limit) }
        XCTAssertTrue(r(#"{"b":"x/y","a":1}"#).contains("\n"))
        XCTAssertTrue(r(#"{"b":"x/y","a":1}"#).contains("x/y"))
        XCTAssertEqual(r("one\r\n\ttwo\u{1B}[31m\0"), "one\n\ttwo\\u{1B}[31m\\u{0}")
        XCTAssertEqual(r("abc", size: 900), "abc\n… 900 bytes in all")
        XCTAssertEqual(r("abcdef", limit: 3), "abc\n… 6 bytes in all")
        XCTAssertEqual(ShareInspector.readable(Data([0xFF, 0xFE, 0x00]), size: 3), "(3 bytes of binary data)")
    }

    func testHeadersAsTyped() {
        XCTAssertEqual(ShareInspector.headers(from: "Host: a.example:80\n\nnonsense\n: x\n X-A :  b "), [.init("Host", "a.example:80"), .init("X-A", "b")])
    }

    /// An edited request is one request, with nothing hidden behind it.
    func testAnEditedRequestCannotHoldAnother() {
        func p(_ method: String = "GET", _ path: String = "/", _ h: [ShareInspector.Header] = []) -> String? { ShareInspector.Request(method: method, path: path, headers: h, body: Data()).problem }
        XCTAssertNil(p("POST", "/a?b=%20c", [.init("X-A", "b c")]))
        XCTAssertNotNil(p("GET /x HTTP/1.1\r\n"))
        XCTAssertNotNil(p(""))
        XCTAssertNotNil(p("GET", "/a b"))
        XCTAssertNotNil(p("GET", "/a\r\nX: y"))
        XCTAssertNotNil(p("GET", "/", [.init("X-A", "b\r\nX-B: c")]))
        XCTAssertNotNil(p("GET", "/", [.init("X A", "b")]))
    }

    func testStatusIsNeverOnlyAColour() {
        XCTAssertEqual([0, 200, 302, 401, 404, 429, 503].map(ShareInspector.statusWords),
                       ["No answer", "200 OK", "302 Redirect", "401 Password needed", "404 Client error", "429 Too many tries", "503 Server error"])
    }

    func testThroughTheManager() throws {
        let fake = try FakeSSH()
        fake.setMode("ok")
        let server = EchoHTTPServer()
        defer { server.stop() }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mgr-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let base = Tunnel(name: "Cloud", host: "h.example", user: "u", keyPath: fake.makeKey(), forwards: [.local(5433, 5432)], paused: true)
        let share = Share.make(from: base, localPort: server.port, serverPort: 8000, mode: .proxy, publicURL: "https://share.example.net", name: "Demo")
        let store = TunnelStore(url: dir.appendingPathComponent("tunnels.json"))
        try store.save([base, share])
        let sup = Supervisor(builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false))
        defer { sup.shutdown() }
        let m = TunnelManager(store: store, supervisor: sup)
        XCTAssertFalse(m.handle(ControlRequest(command: "inspect", name: "Cloud")).ok, "not a share")
        XCTAssertFalse(m.handle(ControlRequest(command: "inspect", name: "Demo")).ok, "not running")
        m.start()
        waitUntil(5, "up") { sup.inspector(share.id) != nil }
        XCTAssertEqual(m.handle(ControlRequest(command: "inspect", name: "Demo")).inspector, .init(recording: true, port: server.port, rows: []))

        var again = ControlRequest(command: "replay", name: "Demo")
        XCTAssertFalse(m.handle(again).ok, "nothing to send")
        again.request = .init(method: "POST", path: "/a b", headers: [], body: Data())
        XCTAssertFalse(m.handle(again).ok)
        XCTAssertTrue(server.heads.isEmpty, "nothing odd reaches the port")
        again.request = .init(method: "POST", path: "/hook", headers: [], body: Data("hi".utf8))
        let e = try XCTUnwrap(m.handle(again).inspector?.exchange)
        XCTAssertEqual(e.status, 200)
        XCTAssertTrue(e.replayed)
        XCTAssertEqual(String(decoding: e.responseBody, as: UTF8.self), "echo: POST /hook hi")
        XCTAssertEqual(m.handle(ControlRequest(command: "inspect", name: "Demo")).inspector?.rows.map(\.id), [e.id])
        XCTAssertEqual(m.handle(ControlRequest(command: "inspect", name: "Demo", port: e.id)).inspector?.exchange, e)

        // Paused is kept with the share, and the share stays up.
        waitUntil(5, "logged in") { fake.calls.count == 1 }
        XCTAssertTrue(m.handle(ControlRequest(command: "inspect-pause", name: "Demo")).ok)
        XCTAssertEqual(m.tunnel(share.id)?.shareInspect, false)
        XCTAssertEqual(m.handle(ControlRequest(command: "inspect", name: "Demo")).inspector?.recording, false)
        XCTAssertTrue(m.handle(ControlRequest(command: "inspect-resume", name: "Demo")).ok)
        XCTAssertEqual(m.handle(ControlRequest(command: "inspect", name: "Demo")).inspector?.recording, true)
        XCTAssertTrue(m.handle(ControlRequest(command: "inspect-clear", name: "Demo")).ok)
        XCTAssertEqual(m.handle(ControlRequest(command: "inspect", name: "Demo")).inspector?.rows, [])
        XCTAssertEqual(fake.calls.count, 1, "no new login")
    }

    // MARK: Starting one

    func testARelayShareIsUsedAgain() {
        let a = Share.relayed(port: 3000, among: [], keyPath: "/k")
        XCTAssertTrue(a.isNew)
        XCTAssertEqual(a.tunnel.name, "Share :3000")
        var old = a.tunnel
        old.paused = true
        let b = Share.relayed(port: 3000, among: [old], keyPath: "/k")
        XCTAssertFalse(b.isNew)
        XCTAssertEqual(b.tunnel.id, old.id)
        XCTAssertFalse(b.tunnel.paused)
        old.name = "share :5173"
        XCTAssertEqual(Share.relayed(port: 5173, among: [old], keyPath: "/k").tunnel.name, "Share :5173 (2)")
    }

    func testTheRelayIsNotCalledLocalhost() {
        XCTAssertEqual(Wording.shortHost("localhost.run"), "localhost.run")
        XCTAssertEqual(Wording.shortHost("cloud-01.example.net"), "cloud-01")
    }

    func testAwakeIsOffUntilAskedFor() throws {
        XCTAssertFalse(try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8)).keepAwakeWhileSharing)
    }
}
