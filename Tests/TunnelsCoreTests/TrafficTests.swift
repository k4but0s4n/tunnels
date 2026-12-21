import XCTest
@testable import TunnelsCore
#if canImport(Glibc)
import Glibc
#endif

final class TrafficTests: XCTestCase {
    func testParsesSSForOneProcess() {
        let text = """
        0      0      127.0.0.1:18555   127.0.0.1:60692 users:(("ssh",pid=25851,fd=5))
        \t cubic wscale:7,7 rto:204 bytes_sent:300 bytes_acked:300 bytes_received:5000 segs_out:4
        0      0      127.0.0.1:60692   127.0.0.1:18555 users:(("curl",pid=999,fd=3))
        \t cubic bytes_sent:5000 bytes_received:300
        0      0      [::1]:8081        [::1]:53422     users:(("ssh",pid=25851,fd=7))
        \t cubic bytes_acked:12 bytes_received:40
        """
        let s = Traffic.parseSS(text, pid: 25851)
        XCTAssertEqual(s, [
            Traffic.Socket(localPort: 18555, peerPort: 60692, received: 5000, sent: 300),
            Traffic.Socket(localPort: 8081, peerPort: 53422, received: 40, sent: 12),
        ])
        XCTAssertEqual(Traffic.parseSS(text, pid: 2585), [], "pid=2585 must not match pid=25851")
    }

    func testParsesNettop() {
        let text = """
        time,,state,bytes_in,bytes_out,
        10:00:01.000000,ssh.4242,,1200,900,
        10:00:01.000000,tcp4 127.0.0.1:8081<->127.0.0.1:53422,Established,5000,300,
        10:00:01.000000,tcp6 ::1.5432<->::1.60000,Established,10,20,
        10:00:01.000000,tcp4 10.0.0.2:51000<->10.0.0.9:22,Established,99,99,
        10:00:01.000000,tcp4 127.0.0.1:8081<->*.*,Listen,0,0,
        """
        XCTAssertEqual(Traffic.parseNettop(text), [
            Traffic.Socket(localPort: 8081, peerPort: 53422, received: 5000, sent: 300),
            Traffic.Socket(localPort: 5432, peerPort: 60000, received: 10, sent: 20),
            Traffic.Socket(localPort: 51000, peerPort: 22, received: 99, sent: 99),
        ])
        XCTAssertEqual(Traffic.parseNettop("garbage"), [])
    }

    func testTrailingPort() {
        XCTAssertEqual(Traffic.trailingPort("tcp4 127.0.0.1:8081"), 8081)
        XCTAssertEqual(Traffic.trailingPort("tcp6 ::1.8081"), 8081)
        XCTAssertNil(Traffic.trailingPort("*.*"))
        XCTAssertNil(Traffic.trailingPort("abc8081"))
    }

    func testMeterCountsOnlyTheTunnelsForwardsAndWorksOutSpeed() {
        let m = TrafficMeter(historyLength: 3)
        let id = UUID()
        let t0 = Date(timeIntervalSince1970: 1000)
        let first = m.add(id, sockets: [
            .init(localPort: 8080, peerPort: 50001, received: 100, sent: 1000),
            .init(localPort: 8080, peerPort: 50002, received: 0, sent: 0),
            .init(localPort: 40000, peerPort: 22, received: 9999, sent: 9999), // the login itself
        ], ports: [8080, 5432], at: t0)
        XCTAssertEqual(first.connections, 2)
        XCTAssertEqual(first.perPort, [8080: 2])
        XCTAssertEqual(first.down, 0)
        XCTAssertEqual(first.history, [])

        let second = m.add(id, sockets: [
            .init(localPort: 8080, peerPort: 50001, received: 300, sent: 5000),
            .init(localPort: 5432, peerPort: 50003, received: 100, sent: 0), // new: counts in full
        ], ports: [8080, 5432], at: t0.addingTimeInterval(2))
        XCTAssertEqual(second.connections, 2)
        XCTAssertEqual(second.perPort, [8080: 1, 5432: 1])
        XCTAssertEqual(second.down, 2000)  // 4000 bytes over 2 s
        XCTAssertEqual(second.up, 150)     // 200 + 100 over 2 s
        XCTAssertEqual(second.history, [2150])
        XCTAssertTrue(second.hasBytes)

        for i in 3...6 { _ = m.add(id, sockets: [], ports: [8080], at: t0.addingTimeInterval(Double(i) * 2)) }
        let last = m.add(id, sockets: [], ports: [8080], at: t0.addingTimeInterval(20))
        XCTAssertEqual(last.history.count, 3)
        XCTAssertEqual(last.connections, 0)

        m.forget(id)
        XCTAssertEqual(m.add(id, sockets: [], ports: [], at: t0.addingTimeInterval(30)).history, [])
    }

    func testCountersThatGoBackwardsDoNotGoNegative() {
        let m = TrafficMeter()
        let id = UUID()
        let t0 = Date()
        _ = m.add(id, sockets: [.init(localPort: 1, peerPort: 2, received: 500, sent: 500)], ports: [1], at: t0)
        let r = m.add(id, sockets: [.init(localPort: 1, peerPort: 2, received: 10, sent: 20)], ports: [1], at: t0.addingTimeInterval(1))
        XCTAssertEqual(r.up, 10)
        XCTAssertEqual(r.down, 20)
    }

    func testWording() {
        XCTAssertEqual(Wording.speed(0), "0 B/s")
        XCTAssertEqual(Wording.speed(999), "999 B/s")
        XCTAssertEqual(Wording.speed(40_000), "40 KB/s")
        XCTAssertEqual(Wording.speed(1_200_000), "1.2 MB/s")
        XCTAssertEqual(Wording.speed(25_000_000), "25 MB/s")
        XCTAssertEqual(Wording.traffic(down: 1_200_000, up: 40_000), "↓ 1.2 MB/s · ↑ 40 KB/s")
        XCTAssertEqual(Wording.connections(4), "4 connections")
        XCTAssertEqual(Wording.connections(1), "1 connection")
        XCTAssertEqual(Wording.forwardConnections(0), "idle")
        XCTAssertEqual(Wording.forwardConnections(2), "2 open")
    }

    #if os(Linux)
    /// Reads this test process's own sockets through the real `ss`.
    func testReadsRealSocketsOfThisProcess() throws {
        guard ["/usr/bin/ss", "/bin/ss", "/usr/sbin/ss", "/sbin/ss"].contains(where: FileManager.default.isExecutableFile) else {
            throw XCTSkip("ss is not installed")
        }
        let server = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        defer { close(server) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, len) } }
        XCTAssertEqual(listen(server, 4), 0)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(server, $0, &len) } }
        let port = Int(UInt16(bigEndian: addr.sin_port))

        let client = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        defer { close(client) }
        let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(client, $0, len) } }
        XCTAssertEqual(ok, 0)
        let accepted = accept(server, nil, nil)
        defer { close(accepted) }
        let payload = [UInt8](repeating: 7, count: 3000)
        XCTAssertEqual(write(accepted, payload, payload.count), 3000)
        var buf = [UInt8](repeating: 0, count: 4096)
        var got = 0
        while got < 3000 { let n = read(client, &buf, buf.count); if n <= 0 { break }; got += n }

        let sockets = try XCTUnwrap(Traffic.sockets(pid: getpid()))
        let mine = sockets.filter { $0.localPort == port }
        XCTAssertEqual(mine.count, 1, "\(sockets)")
        XCTAssertEqual(mine.first?.sent, 3000)
        let reading = TrafficMeter().add(UUID(), sockets: sockets, ports: [port], at: Date())
        XCTAssertEqual(reading.connections, 1)
        XCTAssertEqual(reading.perPort[port], 1)
    }
    #endif
}
