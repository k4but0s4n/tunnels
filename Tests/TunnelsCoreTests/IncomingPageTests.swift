import XCTest
@testable import TunnelsCore

// On a Mac, `bind` inside a test case is a method of NSObject.
private func bindSocket(_ fd: Int32, _ address: UnsafePointer<sockaddr>, _ size: socklen_t) -> Int32 { bind(fd, address, size) }

final class IncomingPageTests: XCTestCase {
    private let web = ConnectService(name: "Web", host: "127.0.0.1", port: 3000), db = ConnectService(name: "DB", host: "127.0.0.1", port: 5432)

    private func computer(_ services: [ConnectFile.ApprovedService], refused: [ConnectService]? = nil) -> ConnectFile.PairedComputer {
        .init(id: UUID(), name: "vm", key: "k", fingerprint: "SHA256:x", system: "linux", pairedAt: Date(), services: services, refused: refused)
    }

    func testEachServiceSaysHowItIs() {
        let c = computer([.init(service: .ssh, localPort: 2223), .init(service: web, localPort: 3000)], refused: [db])
        var s = Incoming.Snapshot()
        s.computers = [c]
        XCTAssertEqual(s.list(c).map(\.look), [.notConnected, .notConnected, .off])
        XCTAssertEqual(s.list(c).map(\.canAllow), [true, true, false], "what isn't offered now can't be allowed")
        XCTAssertEqual(s.countLine, "0 of 1")
        XCTAssertEqual([Wording.connected(networks: 0, computers: 0), Wording.connected(networks: 1, computers: 0), Wording.connected(networks: 1, computers: 1)], ["", "1 connected", "2 connected"])
        s.connected = [c.id]
        XCTAssertEqual(s.list(c).map(\.look), [.checking, .checking], "no longer offered: not shown")
        let new = ConnectService(name: "New", host: "192.168.1.9", port: 80)
        s.offers[c.id] = [.ssh, web, db, new]
        s.services[c.id] = [2223: .available(ssh: false), 3000: .unreachable]
        XCTAssertEqual(s.list(c).map(\.look), [.available, .noAnswer, .asks, .off])
        XCTAssertEqual(s.list(c).map(\.service), [.ssh, web, new, db])
        XCTAssertEqual(s.list(c).map(\.localPort), [2223, 3000, nil, nil])
        XCTAssertFalse(s.list(c)[0].isSSH, "something else answers on port 22")
        s.services[c.id] = [2223: .refused(reason: "port-in-use"), 3000: .available(ssh: true)]
        XCTAssertEqual(s.list(c).prefix(2).map(\.look), [.refused("port-in-use"), .available])
        XCTAssertEqual(s.list(c).prefix(2).map(\.isSSH), [true, true])
    }

    func testHowAComputerEncrypts() {
        var c = computer([]), s = Incoming.Snapshot()
        s.computers = [c]
        s.exchanges = [c.id: "curve25519-sha256"]
        XCTAssertNil(s.encryptionNote(c), "not connected")
        s.connected = [c.id]
        XCTAssertTrue(s.encryptionNote(c)?.hasPrefix("vm connects with standard encryption.") == true)
        XCTAssertEqual(s.encryptionLine(c), "Standard, X25519")
        s.exchanges = [c.id: "mlkem768x25519-sha256"]
        XCTAssertNil(s.encryptionNote(c))
        XCTAssertEqual(s.encryptionLine(c), "Post-quantum, ML-KEM-768 with X25519")
        (s.connected, s.tooWeak) = ([], [c.id])
        XCTAssertNil(s.encryptionNote(c), "no longer required")
        c.postQuantum = true
        XCTAssertTrue(s.encryptionNote(c)?.hasPrefix("vm was kept out") == true)
    }

    func testPortsToPropose() {
        let free: (Int) -> Bool = { $0 != 2223 && $0 != 3000 }
        XCTAssertEqual(IncomingPorts.suggest(for: [.ssh, .ssh, web, db, .init(name: "a", host: "127.0.0.1", port: 80), .init(name: "b", host: "127.0.0.1", port: 65535),
                                                   .init(name: "c", host: "::1", port: 65535)], taken: [5432], isFree: free),
                       [2224, 2225, 3001, 5433, 8080, 65535, 1024])
        XCTAssertEqual(IncomingPorts.suggest(for: web, taken: [], isFree: { _ in false }), 0)
        for address in ["127.0.0.1", "0.0.0.0"] {
            let fd = socket(AF_INET, 1, 0)
            defer { close(fd) }
            var a = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET)
            inet_pton(AF_INET, address, &a.sin_addr)
            withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in
                XCTAssertEqual(bindSocket(fd, p, size), 0)
                XCTAssertEqual(listen(fd, 1), 0)
                getsockname(fd, p, &size)
            } }
            XCTAssertFalse(IncomingPorts.isFree(Int(UInt16(bigEndian: a.sin_port))), address)
        }
    }

    func testTheSameInvitationForAnotherAddress() throws {
        let key = "ssh-ed25519 " + (Data([0, 0, 0, 11]) + Data("ssh-ed25519".utf8) + Data([0, 0, 0, 32]) + Data(repeating: 7, count: 32)).base64EncodedString()
        let i = try Invitation(host: "10.0.2.2", port: 8443, hostKey: key), j = try i.at(host: "192.168.1.20", port: 9000)
        XCTAssertEqual(try Invitation(text: j.text), j)
        XCTAssertEqual(j.token.bytes, i.token.bytes)
        XCTAssertEqual(j.host, "192.168.1.20")
        XCTAssertThrowsError(try i.at(host: "-oProxyCommand=x", port: 8443))
        XCTAssertThrowsError(try i.at(host: "a", port: 0))
    }

    /// The words never hold what a stranger sent as it came.
    func testActivityInWords() {
        var a = ConnectActivity(date: Date(), kind: .loginRefused, reason: "unknown-key", fingerprint: "SHA256:x", from: "127.0.0.1")
        a.count = 3
        XCTAssertEqual(Wording.activity(a).title, "Login refused 3 times")
        XCTAssertEqual(Wording.activity(a).detail, "A key \(Wording.here) doesn't know, from 127.0.0.1")
        let p = ConnectActivity(date: Date(), kind: .portRefused, computer: "vm\u{1b}[2J", reason: "port-not-approved", port: 8080)
        XCTAssertFalse(Wording.activity(p).title.contains("\u{1b}"))
        XCTAssertTrue(Wording.activity(p).title.hasSuffix("asked for port 8080"))
        let s = ConnectActivity(date: Date(), kind: .serviceAllowed, computer: "vm", port: 3000, service: "Web")
        XCTAssertEqual(Wording.activity(s).title, "You allowed Web on vm")
        XCTAssertEqual(Wording.activity(s).detail, "On 127.0.0.1:3000")
    }

    func testNetworksLeaveOutThisComputerItself() {
        for n in LocalNetwork.list() {
            XCTAssertTrue(ConnectService.isIP(n.address), n.address)
            XCTAssertFalse(n.address.hasPrefix("127."))
        }
    }
}
