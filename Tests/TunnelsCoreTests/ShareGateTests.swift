import XCTest
@testable import TunnelsCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

final class ShareGateTests: XCTestCase {
    func basic(_ user: String, _ pw: String) -> String {
        "Authorization: Basic " + Data("\(user):\(pw)".utf8).base64EncodedString()
    }

    func head(_ headers: [String], body: String = "") -> Data {
        Data((["POST /hook HTTP/1.1", "Host: x.lhr.life"] + headers).joined(separator: "\r\n").utf8)
            + Data("\r\n\r\n".utf8) + Data(body.utf8)
    }

    func testRightPasswordPassesWithoutTheHeader() {
        let g = ShareGate(password: "abcd-efgh-jkmn", targetPort: 1)
        guard case .pass(let out) = g.judge(head: head([basic("anyone", "abcd-efgh-jkmn"), "X-A: 1"], body: "{\"a\":1}")) else {
            return XCTFail("should pass")
        }
        let text = String(decoding: out, as: UTF8.self)
        XCTAssertFalse(text.lowercased().contains("authorization"), "the password is never passed on")
        XCTAssertTrue(text.hasPrefix("POST /hook HTTP/1.1\r\nHost: x.lhr.life\r\nX-A: 1\r\n\r\n"))
        XCTAssertTrue(text.hasSuffix("{\"a\":1}"), "body bytes that came along are kept")
        XCTAssertEqual(g.judge(head: head(["authorization: basic " + Data(":abcd-efgh-jkmn".utf8).base64EncodedString()])),
                       .pass(head([])), "any case, empty user name")
    }

    func testMissingOrWrongPasswordAsks() {
        let g = ShareGate(password: "secret-pass", targetPort: 1)
        XCTAssertEqual(g.judge(head: head([])), .askPassword)
        XCTAssertEqual(g.judge(head: head([basic("u", "secret-pas")])), .askPassword)
        XCTAssertEqual(g.judge(head: head([basic("u", "secret-pass2")])), .askPassword)
        XCTAssertEqual(g.judge(head: head(["Authorization: Bearer secret-pass"])), .askPassword)
        XCTAssertEqual(g.judge(head: Data("SSH-2.0-OpenSSH\r\n\r\n".utf8)), .notHTTP)
    }

    func testTooManyWrongPasswordsBlocksForAWhile() {
        var t = Date(timeIntervalSince1970: 1000)
        let g = ShareGate(password: "right-one", targetPort: 1, now: { t })
        g.maxFailures = 3
        for _ in 0..<3 { XCTAssertEqual(g.judge(head: head([basic("u", "wrong")])), .askPassword) }
        XCTAssertEqual(g.judge(head: head([basic("u", "right-one")])), .tooManyTries, "even the right one waits")
        XCTAssertEqual(g.judge(head: head([])), .tooManyTries)
        t += 61
        XCTAssertEqual(g.judge(head: head([basic("u", "right-one")])), .pass(head([])))
        XCTAssertEqual(g.judge(head: head([])), .askPassword, "no password at all is not a wrong try")
        XCTAssertEqual(g.judge(head: head([])), .askPassword)
    }

    func testPasswordChangesForTheNextVisitor() {
        let g = ShareGate(password: "old-password", targetPort: 1)
        g.password = "new-password"
        XCTAssertEqual(g.judge(head: head([basic("u", "old-password")])), .askPassword)
        XCTAssertEqual(g.judge(head: head([basic("u", "new-password")])), .pass(head([])))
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

    // MARK: Real sockets

    /// A one-shot HTTP server on a free port that answers with the request
    /// it got.
    final class EchoServer {
        let fd: Int32
        let port: Int
        var received: [String] = []
        let lock = NSLock()
        init() {
            let lfd = DemandRelay.listener(port: 0)!
            var addr = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(lfd, $0, &len) } }
            fd = lfd
            port = Int(UInt16(bigEndian: addr.sin_port))
            let fd = lfd
            Thread { [weak self] in
                while true {
                    let c = accept(fd, nil, nil)
                    if c < 0 { return }
                    var buf = [UInt8](repeating: 0, count: 8192)
                    let n = read(c, &buf, buf.count)
                    let req = n > 0 ? String(decoding: buf[0..<n], as: UTF8.self) : ""
                    self?.lock.lock(); self?.received.append(req); self?.lock.unlock()
                    let body = "hello"
                    let resp = "HTTP/1.1 200 OK\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n\(body)"
                    _ = resp.withCString { send(c, $0, strlen($0), DemandRelay.sendFlags) }
                    DemandRelay.closeFD(c)
                }
            }.start()
        }
        func stop() { _ = shutdown(fd, Int32(SHUT_RDWR)); DemandRelay.closeFD(fd) }
    }

    func request(_ port: Int, _ headers: [String]) -> String {
        guard let fd = DemandRelay.connectLocal(port: port) else { return "" }
        defer { DemandRelay.closeFD(fd) }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let req = (["GET / HTTP/1.1", "Host: localhost"] + headers).joined(separator: "\r\n") + "\r\n\r\n"
        _ = req.withCString { send(fd, $0, strlen($0), DemandRelay.sendFlags) }
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
        }
        return String(decoding: out, as: UTF8.self)
    }

    func testGateInFrontOfARealServer() throws {
        let server = EchoServer()
        defer { server.stop() }
        let g = ShareGate(password: "open-sesame-1", targetPort: server.port)
        try g.start()
        defer { g.stop() }
        XCTAssertNotEqual(g.port, server.port)

        let denied = request(g.port, [])
        XCTAssertTrue(denied.hasPrefix("HTTP/1.1 401 "), denied)
        server.lock.lock(); XCTAssertTrue(server.received.isEmpty, "nothing reaches the port without the password"); server.lock.unlock()

        let ok = request(g.port, [basic("guest", "open-sesame-1")])
        XCTAssertTrue(ok.hasPrefix("HTTP/1.1 200 OK"), ok)
        XCTAssertTrue(ok.hasSuffix("hello"))
        server.lock.lock(); let got = server.received; server.lock.unlock()
        XCTAssertEqual(got.count, 1)
        XCTAssertFalse(got[0].lowercased().contains("authorization"))

        g.stop()
        XCTAssertNil(DemandRelay.connectLocal(port: g.port), "stopped means closed")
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
        XCTAssertNotEqual(a.configurationOnly, b.configurationOnly, "on or off changes the forward")
        let back = try? JSONDecoder().decode(Tunnel.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(back?.sharePassword, "first-password")
    }
}
