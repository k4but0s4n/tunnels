import XCTest
@testable import TunnelsCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A small HTTP/1.1 server on a free port: answers every request on a
/// connection with "echo: METHOD PATH BODY" and remembers the heads it got.
final class EchoHTTPServer {
    let fd: Int32
    let port: Int
    private let lock = NSLock()
    private var _heads: [HTTPHead] = []
    var heads: [HTTPHead] { lock.lock(); defer { lock.unlock() }; return _heads }
    var status = 200

    init() {
        let lfd = DemandRelay.listener(port: 0)!
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(lfd, $0, &len) } }
        fd = lfd
        port = Int(UInt16(bigEndian: addr.sin_port))
        Thread { [weak self] in
            while true {
                let c = accept(lfd, nil, nil)
                if c < 0 { return }
                Thread { [weak self] in self?.serve(c) }.start()
            }
        }.start()
    }

    private func serve(_ c: Int32) {
        defer { DemandRelay.closeFD(c) }
        let r = SocketReader(c)
        while let d = r.readHead(), let h = HTTPHead.parse(d) {
            lock.lock(); _heads.append(h); let st = status; lock.unlock()
            var body = Data()
            if case .length(let n)? = h.requestFraming {
                while body.count < n, let more = r.readSome(max: n - body.count) { body.append(more) }
            }
            let text = Data("echo: \(h.method) \(h.target) ".utf8) + body
            let resp = "HTTP/1.1 \(st) X\r\nContent-Type: text/plain\r\nSet-Cookie: s=1\r\nContent-Length: \(text.count)\r\n\r\n"
            guard Wire.write(c, Data(resp.utf8) + text) else { return }
        }
    }

    func stop() { _ = shutdown(fd, Int32(SHUT_RDWR)); DemandRelay.closeFD(fd) }
}

/// One client connection to the gate, request by request.
final class Client {
    let fd: Int32
    let reader: SocketReader
    init?(_ port: Int) {
        guard let fd = DemandRelay.connectLocal(port: port) else { return nil }
        DemandRelay.noSigPipe(fd) // writing after the gate hangs up must fail, not end the tests
        self.fd = fd
        reader = SocketReader(fd)
        reader.setTimeout(5)
    }
    deinit { DemandRelay.closeFD(fd) }

    /// Sends one request and reads one response: (status, headers, body).
    func send(_ method: String, _ path: String, _ headers: [String] = [], body: String = "") -> (Int, HTTPHead?, String) {
        var hs = ["Host: localhost"] + headers
        if !body.isEmpty { hs.append("Content-Length: \(body.utf8.count)") }
        let req = ([method + " " + path + " HTTP/1.1"] + hs).joined(separator: "\r\n") + "\r\n\r\n" + body
        guard Wire.write(fd, Data(req.utf8)), let d = reader.readHead(), let h = HTTPHead.parse(d) else { return (0, nil, "") }
        var out = Data()
        if case .length(let n) = h.responseFraming(method: method) {
            while out.count < n, let more = reader.readSome(max: n - out.count) { out.append(more) }
        }
        return (h.status, h, String(decoding: out, as: UTF8.self))
    }
}

final class ShareGateTests: XCTestCase {
    func basic(_ user: String, _ pw: String) -> String {
        "Authorization: Basic " + Data("\(user):\(pw)".utf8).base64EncodedString()
    }

    // MARK: Rules

    func testPasswordCheck() {
        let g = ShareGate(password: "secret-pass", targetPort: 1)
        XCTAssertEqual(g.check("secret-pass"), .ok)
        XCTAssertEqual(g.check(nil), .ask)
        XCTAssertEqual(g.check("secret-pas"), .ask)
        XCTAssertEqual(ShareGate(password: nil, targetPort: 1).check(nil), .ok)
        let h = HTTPHead.parse(Data("GET / HTTP/1.1\r\n\(basic("anyone", "a:b c"))".utf8))!
        XCTAssertEqual(ShareGate.password(in: h), "a:b c", "any user name; the password may hold a colon")
        let bearer = HTTPHead.parse(Data("GET / HTTP/1.1\r\nAuthorization: Bearer x".utf8))!
        XCTAssertNil(ShareGate.password(in: bearer))
    }

    func testTooManyWrongPasswordsBlocksForAWhile() {
        var t = Date(timeIntervalSince1970: 1000)
        let g = ShareGate(password: "right-one", targetPort: 1, now: { t })
        g.maxFailures = 3
        for _ in 0..<3 { XCTAssertEqual(g.check("wrong"), .ask) }
        XCTAssertEqual(g.check("right-one"), .tooMany, "even the right one waits")
        XCTAssertEqual(g.check(nil), .tooMany)
        t += 61
        XCTAssertEqual(g.check("right-one"), .ok)
        for _ in 0..<5 { XCTAssertEqual(g.check(nil), .ask, "no password at all is not a wrong try") }
    }

    func testGuessesDontLockOutSomeoneWhoIsAlreadyIn() {
        let g = ShareGate(password: "right-one", targetPort: 1)
        g.maxFailures = 3
        XCTAssertEqual(g.check("right-one", visitor: "friend"), .ok)
        for _ in 0..<3 { XCTAssertEqual(g.check("wrong", visitor: "stranger"), .ask) }
        XCTAssertEqual(g.check("right-one", visitor: "friend"), .ok)
        XCTAssertEqual(g.check("right-one", visitor: "stranger"), .tooMany, "no more guesses, right or wrong")
        XCTAssertEqual(g.check("wrong", visitor: "friend"), .tooMany)
        XCTAssertEqual(g.check("right-one", visitor: "friend"), .tooMany, "one wrong guess ends it")
        let head = HTTPHead.parse(Data("GET / HTTP/1.1\r\nUser-Agent: x".utf8))!
        XCTAssertNil(ShareGate.visitor(head), "nobody in front says who it is")
    }

    func testAmbiguousLengths() {
        func bad(_ h: String) -> Bool { HTTPHead.parse(Data("POST / HTTP/1.1\r\n\(h)".utf8))!.hasAmbiguousLength }
        for h in ["Content-Length: 5\r\nContent-Length: 6", "Content-Length: 5\r\nTransfer-Encoding: chunked", "Content-Length: +5",
                  "Content-Length: 5, 5", "Content-Length: -1", "Transfer-Encoding: identity", "Transfer-Encoding: chunked, gzip",
                  "Transfer-Encoding: chunked\r\nTransfer-Encoding: chunked", "X: a\nContent-Length: 5"] {
            XCTAssertTrue(bad(h), h)
        }
        for h in ["Host: x", "Content-Length: 0", "Content-Length: 5\r\nContent-Length: 5", "Transfer-Encoding: Chunked",
                  "Transfer-Encoding: gzip, chunked"] {
            XCTAssertFalse(bad(h), h)
        }
    }

    func testLimitsOnTheRealGate() throws {
        let server = EchoHTTPServer()
        defer { server.stop() }
        let g = ShareGate(password: nil, targetPort: server.port)
        g.maxConnections = 1
        g.headTimeout = 0.6
        try g.start()
        defer { g.stop() }
        // One byte at a time doesn't keep the connection past the limit.
        let slow = try XCTUnwrap(Client(g.port))
        Wire.write(slow.fd, Data("G".utf8))
        usleep(100_000)
        let extra = try XCTUnwrap(Client(g.port))
        XCTAssertEqual(extra.reader.readHead().flatMap(HTTPHead.parse)?.status, 503)
        let start = Date()
        for _ in 0..<5 { usleep(200_000); Wire.write(slow.fd, Data("E".utf8)) }
        XCTAssertNil(slow.reader.readHead())
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        var last = 0
        waitUntil(3, "free again") { last = Client(g.port)?.send("GET", "/").0 ?? 0; return last == 200 }
        // The gate takes a moment to see that the one before has left, and is
        // still full until then.
        var odd = 503
        waitUntil(3, "free once more") {
            odd = Client(g.port)?.send("POST", "/", ["Content-Length: 1", "Transfer-Encoding: chunked"]).0 ?? 503
            return odd != 503
        }
        XCTAssertEqual(odd, 400)
        XCTAssertEqual(server.heads.map(\.target), ["/"], "never reached the port")
    }

    func testPasswordChangesForTheNextRequest() {
        let g = ShareGate(password: "old-password", targetPort: 1)
        g.password = "new-password"
        XCTAssertEqual(g.check("old-password"), .ask)
        XCTAssertEqual(g.check("new-password"), .ok)
        g.password = nil
        XCTAssertEqual(g.check(nil), .ok)
    }

    func testSameAndNewPassword() {
        XCTAssertTrue(ShareGate.same("abc", "abc"))
        XCTAssertFalse(ShareGate.same("abc", "abd"))
        XCTAssertFalse(ShareGate.same("abc", "abcd"))
        XCTAssertFalse(ShareGate.same("", "a"))
        let p = ShareGate.newPassword()
        XCTAssertEqual(p.count, 14)
        XCTAssertEqual(p.split(separator: "-").count, 3)
        XCTAssertTrue(p.allSatisfy { "abcdefghjkmnpqrstuvwxyz23456789-".contains($0) })
        XCTAssertNotEqual(ShareGate.newPassword(), ShareGate.newPassword())
    }

    func testResponses() {
        let ask = String(decoding: ShareGate.askPasswordResponse, as: UTF8.self)
        XCTAssertTrue(ask.hasPrefix("HTTP/1.1 401 "))
        XCTAssertTrue(ask.contains("WWW-Authenticate: Basic realm=\"Tunnels share\""))
        let body = ask.components(separatedBy: "\r\n\r\n")[1]
        XCTAssertTrue(ask.contains("Content-Length: \(body.utf8.count)\r\n"))
        XCTAssertTrue(String(decoding: ShareGate.tooManyResponse, as: UTF8.self).hasPrefix("HTTP/1.1 429 "))
    }

    // MARK: HTTP

    func testHeadAndFraming() {
        let h = HTTPHead.parse(Data("POST /hook?a=1 HTTP/1.1\r\nHost: x\r\nContent-Length: 12\r\nConnection: keep-alive, Upgrade".utf8))!
        XCTAssertEqual([h.method, h.target], ["POST", "/hook?a=1"])
        XCTAssertEqual(h.requestFraming, .length(12))
        XCTAssertTrue(h.connectionHas("upgrade"))
        XCTAssertNil(HTTPHead.parse(Data("SSH-2.0-OpenSSH_9".utf8)))
        XCTAssertNil(HTTPHead.parse(Data("GET / HTTP/1.1\r\nno colon here".utf8)))
        let chunked = HTTPHead.parse(Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked".utf8))!
        XCTAssertEqual(chunked.status, 200)
        XCTAssertEqual(chunked.responseFraming(method: "GET"), .chunked)
        XCTAssertEqual(chunked.responseFraming(method: "HEAD"), HTTPHead.Framing.none)
        XCTAssertEqual(HTTPHead.parse(Data("HTTP/1.1 200 OK".utf8))!.responseFraming(method: "GET"), .untilClose)
        XCTAssertEqual(HTTPHead.parse(Data("HTTP/1.1 304 Not Modified\r\nContent-Length: 50".utf8))!.responseFraming(method: "GET"), HTTPHead.Framing.none)
        XCTAssertNil(HTTPHead.parse(Data("POST / HTTP/1.1\r\nContent-Length: -1".utf8))!.requestFraming)
        // An empty POST (Content-Length: 0) is HTTP with no body, not "not HTTP".
        XCTAssertEqual(HTTPHead.parse(Data("POST /hook HTTP/1.1\r\nContent-Length: 0".utf8))!.requestFraming,
                       HTTPHead.Framing.none)
    }

    func testCopyChunkedBodyKeepsItDecoded() throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, Sock.stream, 0, &fds), 0)
        var out: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, Sock.stream, 0, &out), 0)
        defer { (fds + out).forEach { DemandRelay.closeFD($0) } }
        let wire = "5\r\nhello\r\n7;x=1\r\n, world\r\n0\r\nX-T: 1\r\n\r\nNEXT"
        Wire.write(fds[1], Data(wire.utf8))
        let r = SocketReader(fds[0])
        let got = try XCTUnwrap(Wire.copyBody(.chunked, from: r, to: out[0], keep: 8))
        XCTAssertEqual(String(decoding: got.kept, as: UTF8.self), "hello, w")
        XCTAssertEqual(got.size, 12)
        XCTAssertEqual(String(decoding: r.takeBuffer(), as: UTF8.self), "NEXT", "the next request stays")
        var buf = [UInt8](repeating: 0, count: 200)
        let n = read(out[1], &buf, buf.count)
        XCTAssertEqual(String(decoding: buf[0..<n], as: UTF8.self), String(wire.dropLast(4)), "passed on as it came")
    }

    // MARK: Real sockets

    func testPasswordOnEveryRequestOfAConnection() throws {
        let server = EchoHTTPServer()
        defer { server.stop() }
        let g = ShareGate(password: "open-sesame-1", targetPort: server.port)
        try g.start()
        defer { g.stop() }

        let c = try XCTUnwrap(Client(g.port))
        let (s1, _, b1) = c.send("POST", "/hook", [basic("guest", "open-sesame-1")], body: "{\"a\":1}")
        XCTAssertEqual(s1, 200)
        XCTAssertEqual(b1, "echo: POST /hook {\"a\":1}")
        // Same connection, no password: refused, and the port never sees it.
        let (s2, h2, _) = c.send("GET", "/admin")
        XCTAssertEqual(s2, 401)
        XCTAssertEqual(h2?.value("www-authenticate"), "Basic realm=\"Tunnels share\", charset=\"UTF-8\"")
        XCTAssertEqual(server.heads.map(\.target), ["/hook"])
        XCTAssertNil(server.heads[0].value("authorization"), "the password is never passed on")

        let c2 = try XCTUnwrap(Client(g.port))
        XCTAssertEqual(c2.send("GET", "/a", [basic("", "open-sesame-1")]).0, 200)
        XCTAssertEqual(c2.send("GET", "/b", [basic("", "open-sesame-1")]).0, 200, "kept alive")
        XCTAssertEqual(server.heads.map(\.target), ["/hook", "/a", "/b"])

        g.stop()
        XCTAssertNil(DemandRelay.connectLocal(port: g.port), "stopped means closed")
    }

    func testInspectorRecordsAndReplays() throws {
        let server = EchoHTTPServer()
        defer { server.stop() }
        let g = ShareGate(password: nil, targetPort: server.port)
        try g.start()
        defer { g.stop() }
        let c = try XCTUnwrap(Client(g.port))
        XCTAssertEqual(c.send("POST", "/api/webhooks/stripe", ["Stripe-Signature: t=1797785,v1=abcdef", "Cookie: a=b"], body: "{\"id\":\"evt_1\"}").0, 200)
        server.status = 500
        XCTAssertEqual(c.send("GET", "/favicon.ico").0, 500)
        waitUntil(2, "recorded") { g.inspector.exchanges.count == 2 }

        let list = g.inspector.exchanges
        XCTAssertEqual(list.map(\.path), ["/favicon.ico", "/api/webhooks/stripe"], "newest first")
        let hook = list[1]
        XCTAssertEqual(hook.method, "POST")
        XCTAssertEqual(hook.status, 200)
        XCTAssertEqual(String(decoding: hook.requestBody, as: UTF8.self), "{\"id\":\"evt_1\"}")
        XCTAssertEqual(String(decoding: hook.responseBody, as: UTF8.self), "echo: POST /api/webhooks/stripe {\"id\":\"evt_1\"}")
        let sig = hook.requestHeaders.first { $0.name == "Stripe-Signature" }!
        XCTAssertEqual(sig.masked, "t=1797785…•••••••")
        XCTAssertEqual(hook.requestHeaders.first { $0.name == "Cookie" }!.masked, "•••••••")
        XCTAssertEqual(hook.responseHeaders.first { $0.name == "Set-Cookie" }!.masked, "•••••••")
        XCTAssertEqual(ShareInspector.filter(list, "stripe").count, 1)
        XCTAssertEqual(ShareInspector.filter(list, "5xx").map(\.path), ["/favicon.ico"])
        XCTAssertEqual(ShareInspector.filter(list, "post").count, 1)

        server.status = 200
        let done = expectation(description: "replayed")
        var edited = ShareInspector.Request(hook)
        edited.body = Data("{\"id\":\"evt_2\"}".utf8)
        g.inspector.send(edited, toPort: server.port) { e in
            XCTAssertEqual(e?.status, 200)
            XCTAssertEqual(e.map { String(decoding: $0.responseBody, as: UTF8.self) }, "echo: POST /api/webhooks/stripe {\"id\":\"evt_2\"}")
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(g.inspector.exchanges.first?.replayed, true)
        XCTAssertEqual(server.heads.last?.value("content-length"), "14")

        g.inspector.paused = true
        XCTAssertEqual(c.send("GET", "/quiet").0, 200)
        usleep(100_000)
        XCTAssertEqual(g.inspector.exchanges.count, 3, "paused: requests go through, nothing is recorded")
        g.inspector.clear()
        XCTAssertTrue(g.inspector.exchanges.isEmpty)
    }

    func testRefusedRequestsAreListedToo() throws {
        let server = EchoHTTPServer()
        defer { server.stop() }
        let g = ShareGate(password: "pw-pw-pw-pw", targetPort: server.port)
        try g.start()
        defer { g.stop() }
        XCTAssertEqual(try XCTUnwrap(Client(g.port)).send("GET", "/").0, 401)
        waitUntil(2, "recorded") { g.inspector.exchanges.count == 1 }
        XCTAssertEqual(g.inspector.exchanges[0].status, 401)
        XCTAssertTrue(g.inspector.exchanges[0].refused)
    }

    func testNotHTTPPassesThroughWithoutAPassword() throws {
        // A raw TCP echo behind the gate.
        let lfd = DemandRelay.listener(port: 0)!
        var addr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(lfd, $0, &len) } }
        let port = Int(UInt16(bigEndian: addr.sin_port))
        defer { DemandRelay.closeFD(lfd) }
        Thread {
            let c = accept(lfd, nil, nil)
            guard c >= 0 else { return }
            var buf = [UInt8](repeating: 0, count: 100)
            let n = read(c, &buf, buf.count)
            if n > 0 { Wire.write(c, Data(buf[0..<n])) }
            DemandRelay.closeFD(c)
        }.start()
        let g = ShareGate(password: nil, targetPort: port)
        try g.start()
        defer { g.stop() }
        let fd = try XCTUnwrap(DemandRelay.connectLocal(port: g.port))
        defer { DemandRelay.closeFD(fd) }
        Wire.write(fd, Data("PING\r\n\r\n".utf8))
        let r = SocketReader(fd)
        r.setTimeout(5)
        XCTAssertEqual(r.readSome(max: 100).map { String(decoding: $0, as: UTF8.self) }, "PING\r\n\r\n")
    }

    func testListingForTheCommandLine() {
        let t = Date(timeIntervalSince1970: 3600)
        let list = [
            ShareInspector.Exchange(id: 2, time: t + 5, method: "GET", path: "/", requestHeaders: [], requestBody: Data(), status: 401, refused: true),
            ShareInspector.Exchange(id: 1, time: t, method: "POST", path: "/hook", requestHeaders: [], requestBody: Data(), status: 500, duration: 0.212),
        ]
        XCTAssertEqual(ShareInspector.listing(list, timeZone: TimeZone(identifier: "UTC")!),
                       "01:00:00  POST    500    212 ms  /hook\n01:00:05  GET     401      0 ms  /  (no or wrong password)")
    }

    func testListingIsSafeToPrint() {
        let e = ShareInspector.Exchange(time: Date(), method: "G\u{1B}[2J", path: "/\u{1B}]52;c;eA==\u{7}\u{202E}" + String(repeating: "a", count: 500),
                                        requestHeaders: [], requestBody: Data(), status: 401, refused: true)
        let s = ShareInspector.listing([e])
        XCTAssertFalse(SafeText.hasInvisible(s), s)
        XCTAssertTrue(s.contains("/\\u{1B}]52;c;eA==\\u{7}\\u{202E}aaa"), s)
        XCTAssertLessThan(s.count, 420)
    }

    func testCurlAndWire() {
        let req = ShareInspector.Request(method: "post", path: "/hook", headers: [.init("Host", "x.lhr.life"), .init("Content-Type", "application/json"),
                                                                              .init("Content-Length", "99"), .init("Connection", "keep-alive")],
                                         body: Data("{\"a\":\"it's\"}".utf8))
        XCTAssertEqual(req.curl(port: 3000),
                       #"curl -i -X POST http://localhost:3000/hook -H 'Content-Type: application/json' --data-binary '{"a":"it'\''s"}'"#)
        let wire = String(decoding: req.wire(port: 3000), as: UTF8.self)
        XCTAssertTrue(wire.hasPrefix("POST /hook HTTP/1.1\r\nHost: x.lhr.life\r\nContent-Type: application/json\r\n"))
        XCTAssertTrue(wire.contains("Content-Length: 12\r\n"))
        XCTAssertTrue(wire.contains("Connection: close\r\n"))
        XCTAssertFalse(wire.contains("99"))
    }

    func testValidation() {
        var t = Share.make(relay: .localhostRun, localPort: 3000, keyPath: "/k")
        t.sharePassword = "abcd-efgh-jkmn"
        XCTAssertTrue(TunnelValidator.validate(t, checkSystem: false).isEmpty)
        t.sharePassword = ""
        XCTAssertTrue(TunnelValidator.validate(t, checkSystem: false).contains { !$0.isWarning && $0.message.contains("Type a password") })
        t.sharePassword = "short"
        XCTAssertTrue(TunnelValidator.validate(t, checkSystem: false).contains { $0.isWarning && $0.message.contains("8 characters") })
        t.sharePassword = "abcd-efgh-jkmn"
        t.forwards[0].targetHost = "192.168.1.5"
        XCTAssertTrue(TunnelValidator.validate(t, checkSystem: false).contains { $0.message.contains("localhost") })
    }

    func testChangingThePasswordDoesNotRestart() {
        var a = Share.make(relay: .localhostRun, localPort: 3000, keyPath: "/k")
        a.sharePassword = "first-password"
        var b = a
        b.sharePassword = "second-password"
        XCTAssertEqual(a.configurationOnly, b.configurationOnly)
        b.sharePassword = nil
        XCTAssertEqual(a.configurationOnly, b.configurationOnly, "on or off too: the gate is there either way")
        XCTAssertTrue(a.isShare)
        XCTAssertFalse(Tunnel(name: "x", host: "h", user: "u", keyPath: "/k", forwards: [.remote(80, 3000)]).isShare)
        let back = try? JSONDecoder().decode(Tunnel.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(back?.sharePassword, "first-password")
    }

    func testTurningInspectionOffNeitherRestartsNorIsLost() {
        let a = Share.make(relay: .localhostRun, localPort: 3000, keyPath: "/k")
        var b = a
        b.shareInspect = false
        XCTAssertEqual(a.configurationOnly, b.configurationOnly, "the inspector is the gate's, not ssh's")
        let back = try? JSONDecoder().decode(Tunnel.self, from: JSONEncoder().encode(b))
        XCTAssertEqual(back?.shareInspect, false)
        XCTAssertNil(try? JSONDecoder().decode(Tunnel.self, from: JSONEncoder().encode(a)).shareInspect, "on unless turned off")
        var edited = b
        edited.shareInspect = nil
        XCTAssertEqual(edited.keepingHiddenFields(of: b).shareInspect, false)
    }

    func testAPausedInspectorRecordsNothing() {
        let i = ShareInspector()
        i.paused = true
        _ = i.record(.init(time: Date(), method: "GET", path: "/", requestHeaders: [], requestBody: Data(),
                           status: 200, responseHeaders: [], responseBody: Data(), duration: 0.01))
        XCTAssertTrue(i.exchanges.isEmpty)
    }
}
