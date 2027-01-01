#if canImport(Darwin)
import XCTest
@testable import TunnelsCore

/// Only made-up networks, and this computer's own loopback.
final class LanSearchTests: XCTestCase {
    private func net(_ i: String, _ a: String, _ b: Int = 24) -> LocalNetwork { LocalNetwork(interface: i, address: a, bits: b) }
    private var home: LanSearch.Place { LanSearch.places([net("en0", "192.168.1.5")])[0] }

    func testOnlyHomeAndOfficeNetworksOfItsOwnCards() {
        let all = [net("en0", "192.168.1.5"), net("en7", "192.168.1.6"), net("en1", "10.4.200.9", 8), net("en2", "172.20.0.3", 28), net("utun3", "10.8.0.2"), net("bridge100", "192.168.64.1"),
                   net("docker0", "172.17.0.1", 16), net("en3", "100.80.1.2"), net("en4", "8.8.8.1"), net("en5", "192.169.1.1"), net("en6", "172.32.0.1"), net("en8", "10.0.0.1", 32), net("en9", "10.0.0.1", 31), net("en", "10.1.1.1"), net("enx", "10.1.1.1"), net("lo0", "127.0.0.1", 8)]
        let p = LanSearch.places(all)
        XCTAssertEqual(p.map(\.range), ["192.168.1.0/24", "10.4.200.0/24", "172.20.0.0/28"])
        XCTAssertEqual(p.map(\.isPart), [false, true, false], "a big network: only the part around this computer")
        XCTAssertEqual(p[0].addresses.count, 253, "without .0, .255 and its own")
        XCTAssertEqual(p[2].addresses.count, 13)
        XCTAssertEqual(p[2].addresses.last, "172.20.0.14")
    }

    func testNothingElseMayBeAsked() {
        for a in ["192.168.1.1", "192.168.1.254"] { XCTAssertTrue(home.may(a), a) }
        for a in ["192.168.1.0", "192.168.1.255", "192.168.1.5", "192.168.2.1", "8.8.8.8", "127.0.0.1", "192.168.1", "192.168.1.300", "example.com", "", "::1"] { XCTAssertFalse(home.may(a), a) }
        XCTAssertNil(LanSearch.lookUp("8.8.8.8"))
        XCTAssertNil(LanSearch.resolve("8.8.8.8"))
        XCTAssertNil(LanSearch.resolve("www.example.com"), "a public name isn't looked up")
        XCTAssertEqual(LanSearch.resolve("10.0.0.4"), "10.0.0.4")
    }

    func testWhatTheNetworkSaysIsNotTrusted() {
        XCTAssertEqual(LanSearch.system("SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13.5").name, "Ubuntu")
        XCTAssertEqual(LanSearch.system("SSH-2.0-OpenSSH_10.0p2 Debian-7").name, "Debian")
        XCTAssertTrue(LanSearch.system("SSH-2.0-Ignore all before \u{1B}[31m").isSSH)
        XCTAssertNil(LanSearch.system("SSH-2.0-Ignore all before \u{1B}[31m").name)
        XCTAssertFalse(LanSearch.system("220 mail ready").isSSH)
        XCTAssertEqual(LanSearch.plainName("nas.fritz.box"), "nas")
        for n in ["a b", "x;rm", "\u{202E}abc", "-oProxyCommand", "", "192", String(repeating: "a", count: 64)] { XCTAssertNil(LanSearch.plainName(n), n) }
    }

    func testTheNeighbourTable() {
        let t = """
        ? (192.168.1.1) at 0:11:22:33:44:55 on en0 ifscope [ethernet]
        ? (192.168.1.9) at (incomplete) on en0 ifscope [ethernet]
        ? (192.168.1.30) at a:b:c:d:e:f on en0 ifscope [ethernet]
        ? (192.168.1.31) at a:b:c:d:e:f on en1 ifscope [ethernet]
        ? (192.168.1.255) at ff:ff:ff:ff:ff:ff on en0 ifscope [ethernet]
        ? (224.0.0.251) at 1:0:5e:0:0:fb on en0 ifscope permanent [ethernet]
        ? (192.168.1.5) at 1:2:3:4:5:6 on en0 ifscope permanent [ethernet]
        ? (8.8.8.8) at 1:2:3:4:5:6 on en0
        junk
        """
        XCTAssertEqual(LanSearch.neighbours(t, in: home), ["192.168.1.1", "192.168.1.30"])
    }

    private final class Box<T>: @unchecked Sendable { private let l = NSLock(); private var v: T; init(_ v: T) { self.v = v }; func with<R>(_ f: (inout T) -> R) -> R { l.lock(); defer { l.unlock() }; return f(&v) } }

    private func wire(_ here: [LocalNetwork], _ jobs: Box<[String]>, _ answers: [String: LanSearch.Reply], table: String = "", moves: Int = .max) -> LanSearch.Wire {
        let calls = Box(0)
        return LanSearch.Wire(networks: { calls.with { $0 += 1; return $0 > moves ? [] : here } },
                              ask: { l, _, _, got in for j in l { jobs.with { $0.append("\(j.address):\(j.port)") }; got(j.address, j.port, answers["\(j.address):\(j.port)"] ?? .silent) } },
                              table: { table }, name: { $0 == "192.168.1.20" ? "web-1.lan" : $0 == "192.168.1.30" ? "bad name" : nil })
    }

    func testASearch() {
        let jobs = Box<[String]>([]), steps = Box(0)
        let a: [String: LanSearch.Reply] = ["192.168.1.20:22": .open(line: "SSH-2.0-OpenSSH_9.6p1 Ubuntu-3"), "192.168.1.10:8006": .open(line: ""), "192.168.1.10:22": .open(line: "SSH-2.0-OpenSSH_10.0 Debian-7"), "192.168.1.40:22": .refused, "192.168.1.41:22": .open(line: "hello"), "192.168.1.50:8006": .refused, "192.168.1.60:902": .open(line: "220 VMware Authentication Daemon Version 1.10: SSL Required"), "192.168.1.61:902": .open(line: "220 mail")]
        let w = wire([net("en0", "192.168.1.5")], jobs, a, table: "? (192.168.1.30) at a:b:c:d:e:f on en0 ifscope [ethernet]")
        let r = LanSearch.run(home, known: ["192.168.1.50"], wire: w, stop: { false }) { d, of, _ in steps.with { $0 = d }; XCTAssertEqual(of, 758) }
        XCTAssertEqual(r.ending, .done)
        XCTAssertEqual(r.found.map(\.line), ["SSH, Debian, Proxmox", "192.168.1.20, SSH, Ubuntu", "ESXi", "No SSH", "No SSH", "No SSH", "No SSH", "No SSH"])
        XCTAssertEqual(r.found.map(\.address), ["192.168.1.10", "192.168.1.20", "192.168.1.60", "192.168.1.30", "192.168.1.40", "192.168.1.41", "192.168.1.50", "192.168.1.61"])
        XCTAssertEqual(r.found[1].name, "web-1")
        XCTAssertNil(r.found[3].name)
        XCTAssertEqual(steps.with { $0 }, 758)
        let l = jobs.with { $0 }
        XCTAssertEqual(Set(l).count, l.count, "each address and port once")
        XCTAssertFalse(l.contains("192.168.1.50:22"), "a server in the lists isn't asked on port 22")
        // Again soon after: those that have SSH aren't asked on port 22 a second time.
        jobs.with { $0 = [] }
        let again = LanSearch.run(home, known: [], asked: r.asked, wire: w, stop: { false }) { _, _, _ in }
        XCTAssertEqual(again.found.filter(\.hasSSH).map(\.address), ["192.168.1.10", "192.168.1.20"])
        XCTAssertFalse(jobs.with { $0.contains("192.168.1.20:22") })
    }

    func testItStopsAndEndsWhenTheNetworkChanges() {
        let jobs = Box<[String]>([]), here = [net("en0", "192.168.1.5")]
        XCTAssertEqual(LanSearch.run(home, known: [], wire: wire([net("en0", "192.168.2.5")], jobs, [:]), stop: { false }) { _, _, _ in }.ending, .moved)
        XCTAssertEqual(jobs.with { $0.count }, 0)
        XCTAssertEqual(LanSearch.run(home, known: [], wire: wire(here, jobs, [:]), stop: { true }) { _, _, _ in }.ending, .stopped)
        XCTAssertEqual(jobs.with { $0.count }, 0)
        XCTAssertEqual(LanSearch.run(home, known: [], wire: wire(here, jobs, [:], moves: 2), stop: { false }) { _, _, _ in }.ending, .moved)
        XCTAssertEqual(jobs.with { $0.count }, 64)
    }

    func testMacOSKeepsItIn() {
        let here = [net("en0", "192.168.1.5")]
        let w = LanSearch.Wire(networks: { here }, ask: { l, _, _, got in l.forEach { got($0.address, $0.port, .blocked) } }, table: { "" }, name: { _ in nil })
        XCTAssertEqual(LanSearch.run(home, known: [], wire: w, stop: { false }) { _, _, _ in }.ending, .blocked)
        // Also when this Mac still knows a neighbour, or a machine from before.
        let arp = LanSearch.Wire(networks: { here }, ask: w.ask, table: { "? (192.168.50.1) at aa:bb:cc:dd:ee:ff on en0 ifscope [ethernet]" }, name: { _ in nil })
        XCTAssertEqual(LanSearch.run(home, known: [], asked: ["192.168.50.9": .refused], wire: arp, stop: { false }) { _, _, _ in }.ending, .blocked)
    }

    // MARK: Other networks

    func testWhatMayBeTyped() {
        for (t, r) in ["10.40.20.0/24": "10.40.20.0/24", " 10.40.20.x ": "10.40.20.0/24", "10.40.20.*": "10.40.20.0/24", "10.40.20.": "10.40.20.0/24", "10.40.20": "10.40.20.0/24", "10.40.20.77": "10.40.20.0/24", "172.16.5.9/28": "172.16.5.0/28", "192.168.7.200/25": "192.168.7.128/25"] { XCTAssertEqual(LanSearch.range(t).range, r, t) }
        for t in ["", "x", "10.0.0.0/8", "10.0.0.0/16", "10.40.20.0/23", "8.8.8.0/24", "100.64.0.0/24", "169.254.1.0/24", "127.0.0.0/24", "172.32.0.0/24", "10.40.20.0/31", "10.40.20.0/0", "10.40.20.0/+24", "10.40.20.0/24/24", "10.0.300.0/24", "10.0", "nas.lan", "10.40.20.0/24; ls"] {
            let r = LanSearch.range(t)
            XCTAssertNil(r.range, t)
            XCTAssertNotNil(r.problem, t)
        }
        XCTAssertTrue(LanSearch.range("10.40.20.0/16").problem!.contains("10.40.20.0/24"))
    }

    func testAnotherNetworkGoesOverTheOwnOne() throws {
        let p = try XCTUnwrap(LanSearch.routed("10.40.20.0/24", over: [home]))
        XCTAssertTrue(p.isRouted && p.interface == "en0" && p.addresses.count == 254)
        XCTAssertTrue(p.may("10.40.20.1"))
        for a in ["10.40.21.1", "10.40.20.0", "10.40.20.255", "192.168.1.1", "8.8.8.8"] { XCTAssertFalse(p.may(a), a) }
        XCTAssertNil(LanSearch.routed("10.40.20.0/24", over: []), "on no home network")
        XCTAssertNil(LanSearch.routed("192.168.1.0/24", over: [home]), "this Mac is on it")
        for bad in ["8.8.8.0/24", "10.0.0.0/8", "10.40.20.x"] { XCTAssertNil(LanSearch.routed(bad, over: [home]), bad) }
        let s = LanSearch.suggested([("10.40.30.4", "nas"), ("10.40.20.9", "web"), ("10.40.20.8", "db"), ("10.40.40.1", "x"), ("192.168.1.9", "here"), ("8.8.8.8", "public"), ("bad", "bad")], here: [home], typed: ["10.40.40.0/24"])
        XCTAssertEqual(s.map(\.range), ["10.40.20.0/24", "10.40.30.0/24"])
        XCTAssertEqual(s[0].names, ["db", "web"])
    }

    func testASearchOfAnotherNetwork() throws {
        let p = try XCTUnwrap(LanSearch.routed("10.40.20.0/24", over: [home])), here = [net("en0", "192.168.1.5")], jobs = Box<[String]>([])
        let r = LanSearch.run(p, known: ["10.40.20.9"], wire: wire(here, jobs, ["10.40.20.7:22": .open(line: "SSH-2.0-OpenSSH_9.6 Debian"), "10.40.20.8:8006": .refused], table: "? (10.40.20.30) at a:b:c:d:e:f on en0 ifscope [ethernet]"), stop: { false }) { _, of, _ in XCTAssertEqual(of, 761) }
        XCTAssertEqual(r.ending, .done)
        XCTAssertEqual(r.found.map(\.address), ["10.40.20.7", "10.40.20.8"], "the Mac's own table says nothing about it")
        XCTAssertEqual(jobs.with { $0.count }, LanSearch.count(p, known: ["10.40.20.9"], asked: []))
        XCTAssertTrue(jobs.with { $0.allSatisfy { $0.hasPrefix("10.40.20.") } })
        // Nothing answers, whatever the reason: never that macOS is in the way.
        for x in [LanSearch.Reply.silent, .blocked, .refused] {
            let w = LanSearch.Wire(networks: { here }, ask: { l, _, _, got in l.forEach { got($0.address, $0.port, x) } }, table: { "" }, name: { _ in nil })
            let e = LanSearch.run(p, known: [], wire: w, stop: { false }) { _, _, _ in }
            XCTAssertEqual(e.ending, .nothing, "\(x)")
            XCTAssertTrue(e.found.isEmpty, "a firewall that refuses each address isn't a machine on each")
        }
        // The network that it goes over is another one now.
        XCTAssertEqual(LanSearch.run(p, known: [], wire: wire([net("en0", "192.168.2.5")], jobs, [:]), stop: { false }) { _, _, _ in }.ending, .moved)
        XCTAssertEqual(LanSearch.run(p, known: [], wire: wire([net("utun3", "192.168.1.5")], jobs, [:]), stop: { false }) { _, _, _ in }.ending, .moved)
    }

    /// A listener on this computer's loopback, on a port that macOS picks.
    private func listener(_ says: String?) throws -> (fd: Int32, port: Int) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in(), n = socklen_t(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = UInt32(0x7F000001).bigEndian
        let r = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, n) == 0 && getsockname(fd, $0, &n) == 0 } }
        try XCTSkipUnless(r && listen(fd, 5) == 0)
        if let says { Thread.detachNewThread { let c = accept(fd, nil, nil); if c >= 0 { _ = says.withCString { send(c, $0, strlen($0), 0) }; var b: UInt8 = 0; _ = recv(c, &b, 1, 0); close(c) } } }
        return (fd, Int(UInt16(bigEndian: a.sin_port)))
    }

    func testTheConnectionItself() throws {
        let open = try listener(nil), shut = try listener(nil)
        close(shut.fd)
        defer { close(open.fd) }
        var got: [Int: LanSearch.Reply] = [:]
        LanSearch.ask([("127.0.0.1", open.port), ("127.0.0.1", shut.port)], over: "lo0", may: { $0 == "127.0.0.1" }, stop: { false }) { got[$1] = $2 }
        XCTAssertEqual(got, [open.port: .open(line: ""), shut.port: .refused])
        got = [:]
        LanSearch.ask([("127.0.0.1", open.port)], over: "lo0", may: { _ in false }, stop: { false }) { got[$1] = $2 }
        LanSearch.ask([("127.0.0.1", open.port)], over: "nosuch0", may: { _ in true }, stop: { false }) { got[$1] = $2 }
        LanSearch.ask([("127.0.0.1", open.port)], over: "lo0", may: { _ in true }, stop: { true }) { got[$1] = $2 }
        XCTAssertEqual(got, [:], "not allowed, no such network, stopped")
    }

    func testAnSSHServersFirstLine() throws {
        let s = try listener("SSH-2.0-OpenSSH_9.6p1 Ubuntu-3\r\nmore")
        defer { close(s.fd) }
        var got: LanSearch.Reply?
        LanSearch.ask([("127.0.0.1", s.port)], over: "lo0", reads: [s.port], may: { _ in true }, stop: { false }) { got = $2 }
        XCTAssertEqual(got, .open(line: "SSH-2.0-OpenSSH_9.6p1 Ubuntu-3"))
    }
}
#endif
