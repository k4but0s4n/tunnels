import XCTest
@testable import TunnelsCore

final class WebAppsTests: XCTestCase {
    private func hex(_ s: String) -> [UInt8] { stride(from: 0, to: s.count, by: 2).map { i in UInt8(s.dropFirst(i).prefix(2), radix: 16)! } }
    /// A server's first message, with these extensions.
    private func says(_ ext: [UInt8]) -> [UInt8] {
        var body: [UInt8] = [3, 3]
        body += [UInt8](repeating: 7, count: 32)
        body += [0, 0x13, 1, 0, 0, UInt8(ext.count)] as [UInt8]
        body += ext
        let m: [UInt8] = [2, 0, 0, UInt8(body.count)] + body
        return [0x16, 3, 3, 0, UInt8(m.count)] + m
    }

    func testReadsTheAnswer() {
        func one(_ d: [UInt8]) -> WebEncryption? { if case .success(let e)? = WebLook.answer(d) { return e }; return nil }
        let pq = says(hex("002b00020304" + "0033000211ec"))
        XCTAssertEqual(one(pq), .tls(group: 0x11EC))
        XCTAssertTrue(one(pq)!.isPostQuantum)
        XCTAssertEqual(one(says(hex("00330002001d" + "002b00020304")))?.method, "X25519")
        XCTAssertEqual(one(says(hex("ff01000100"))), .old)
        XCTAssertEqual(one([0x15, 3, 3, 0, 2, 2, 40]), .old)
        XCTAssertEqual(one(Array("HTTP/1.1 400 Bad Request".utf8)), WebEncryption.none)
        XCTAssertEqual(WebLook.answer(Array("SSH-2.0-x".utf8)), .failure(.notWeb))
        // Any part of it waits for the rest, and nothing a server sends stops the program.
        for n in 0..<pq.count { XCTAssertNil(WebLook.answer(Array(pq.prefix(n))), "\(n)") }
        for i in pq.indices { for v: UInt8 in [0, 1, 127, 255] { var d = pq; d[i] = v; _ = WebLook.answer(d) } }
    }

    func testAddresses() {
        func at(_ s: String) -> String? { WebApp(address: s).map { "\($0.name)|\($0.id)" } }
        XCTAssertEqual(at("192.0.2.30:5601"), "Kibana|192.0.2.30:5601")
        XCTAssertEqual(at("https://Kibana.example.com/app/home"), "Kibana.example.com|kibana.example.com:443")
        XCTAssertEqual(at("http://nas.example.com:8080"), "nas.example.com|nas.example.com:8080")
        for bad in ["", "ssh://x", "https://me@x.example.com", "a b", "https://"] { XCTAssertNil(at(bad), bad) }
    }

    func testThoseWithoutATunnel() {
        let t = Tunnel(name: "Metrics", host: "m.example.com", user: "ops", keyPath: "~/.ssh/a", forwards: [.local(3000, 3000), .local(5601, to: "192.0.2.30", 5601), .local(5432, 5432)])
        var book = ServerCheckBook()
        let apps = [WebApp(name: "Kibana", host: "192.0.2.30", port: 5601), WebApp(name: "Files", host: "files", port: 443), WebApp(name: "Wiki", host: "nas", port: 8080), WebApp(name: "Grafana", host: "M.example.com", port: 3000)]
        book.web["nas:8080"] = WebCheck(found: .none)
        XCTAssertEqual(WebApp.withoutTunnel(apps, tunnels: [t], book).map(\.name), ["Wiki", "Files"])
        XCTAssertEqual(WebApp.withoutTunnel(apps, tunnels: [], book).map(\.name), ["Wiki", "Kibana", "Files", "Grafana"])
        XCTAssertEqual(Wording.webEncryption(book.web["nas:8080"]).title, "Not encrypted")
        XCTAssertEqual(Wording.webEncryption(nil).title, "Not checked")
        XCTAssertEqual(try JSONDecoder().decode(ServerCheckBook.self, from: JSONEncoder().encode(book)), book)
    }

    func testWhichServerToGoThrough() {
        func way(_ h: String, _ l: [String]) -> String? { WebApp(name: "", host: h, port: 1).way(among: l) { $0 } }
        XCTAssertEqual(way("192.0.2.30", ["a", "192.0.2.7", "192.0.2.30"]), "192.0.2.30")
        XCTAssertEqual(way("192.0.2.30", ["a", "198.51.100.30", "192.0.2.7"]), "192.0.2.7")
        XCTAssertEqual(way("nas", ["a", "192.0.2.7"]), "a")
        XCTAssertNil(way("nas", []))
    }

    /// Against real servers, when they are there: "post-quantum=127.0.0.1:1 classical=…"
    func testRealServers() throws {
        guard let list = ProcessInfo.processInfo.environment["TUNNELS_WEB_TEST"] else { throw XCTSkip("no servers given") }
        for s in list.split(separator: " ") {
            let p = s.split(separator: "="), a = WebApp(address: String(p[1]))!
            guard case .success(let e) = WebLook.run(host: a.host, port: a.port) else { XCTFail("\(s)"); continue }
            XCTAssertEqual(e.isPostQuantum ? "post-quantum" : e == .none ? "http" : e == .old ? "old" : "classical", String(p[0]), e.method)
        }
    }
}
