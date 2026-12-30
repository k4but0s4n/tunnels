import XCTest
@testable import TunnelsCore

final class WaysTests: XCTestCase {
    var fake: FakeSSH!
    var sup: Supervisor!

    override func setUpWithError() throws { fake = try FakeSSH() }
    override func tearDown() { sup?.shutdown(); sup = nil }

    private func start(_ tweak: (inout Policy) -> Void = { _ in }) {
        var p = Policy()
        p.backoff = Backoff(steps: [0.2, 0.4])
        p.killGrace = 0.5
        p.waySettle = 0.1
        p.wayPause = 0.05
        tweak(&p)
        sup = Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false))
    }

    private let home = ServerWay(name: "At home", host: "192.168.1.20", when: .wifi(["Home"]))
    private let vpn = ServerWay(name: "VPN", host: "100.64.0.7", when: .vpn)
    private lazy var hop = ServerWay(name: "Through bastion", host: "media-1.lan", jumps: [JumpHost(host: "bastion.example.com", user: "me", keyPath: fake.makeKey())])

    private func tunnel(_ port: Int = 8123, host: String = "192.168.1.20") -> Tunnel {
        Tunnel(name: "Home Assistant", host: host, user: "me", keyPath: fake.makeKey(), forwards: [.local(port, port)])
    }
    private func book(_ w: [ServerWay], server: String = "192.168.1.20") -> WaysBook {
        var b = WaysBook()
        b.set(ServerWays(server: ServerKey(host: server, port: 22), ways: w))
        return b
    }
    private func hosts() -> [String] { fake.calls.compactMap { $0.split(separator: " ").last.map(String.init) } }

    /// At home, then away: it moves to the VPN by itself, with one login, and
    /// its port on this computer stays.
    func testLeavingHome() {
        start()
        sup.setWays(book([home, vpn, hop]))
        sup.setNetworkName("Home")
        let t = tunnel()
        sup.apply([t])
        waitUntil { sup.info(t.id)?.state.isUp == true }
        XCTAssertEqual(sup.info(t.id)?.way?.name, "At home")
        XCTAssertEqual(hosts(), ["192.168.1.20"])
        sup.setVPN(on: [vpn.id])
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(hosts().count, 1, "a way that works stays")
        sup.setNetworkName(nil)
        waitUntil { sup.info(t.id)?.way?.name == "VPN" && sup.info(t.id)?.state.isUp == true }
        XCTAssertEqual(hosts(), ["192.168.1.20", "100.64.0.7"])
        XCTAssertTrue(fake.calls.allSatisfy { $0.contains("-L 8123:localhost:8123") })
        let said = sup.info(t.id)!.events.compactMap(\.detail)
        XCTAssertTrue(said.contains("Up at home"), "\(said)")
        XCTAssertTrue(said.contains("Left Wi-Fi “Home”"), "\(said)")
        XCTAssertTrue(said.contains { $0.hasPrefix("Back over the VPN after ") && $0.hasSuffix(", 1 login") }, "\(said)")
        // Home again: the VPN still works, so nothing is cut and nothing logs in.
        sup.setNetworkName("Home")
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(hosts().count, 2)
    }

    /// Wi-Fi off, then back without it (a cable): the Wi-Fi's name went away
    /// while offline, and the way for it is left all the same.
    func testBackOnAnotherNetwork() {
        start()
        sup.setWays(book([home, vpn]))
        sup.setNetworkName("Home")
        let t = tunnel()
        sup.apply([t])
        waitUntil { sup.info(t.id)?.state.isUp == true }
        sup.setNetwork(online: false)
        sup.setNetworkName(nil)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(sup.info(t.id)?.state, .offline)
        XCTAssertEqual(hosts(), ["192.168.1.20"])
        sup.setVPN(on: [vpn.id])
        sup.setNetwork(online: true)
        waitUntil { sup.info(t.id)?.way?.name == "VPN" && sup.info(t.id)?.state.isUp == true }
        XCTAssertEqual(hosts(), ["192.168.1.20", "100.64.0.7"])
    }

    /// Every way must show the one identity, looked up under the server's own
    /// name. Checking is never off.
    func testEveryWayIsTheSameServer() {
        start()
        let t = tunnel()
        sup.setWays(book([vpn]))
        sup.setVPN(on: [vpn.id])
        sup.apply([t])
        waitUntil { sup.info(t.id)?.state.isUp == true }
        XCTAssertTrue(fake.calls[0].contains("-o HostKeyAlias=192.168.1.20 "))
        XCTAssertTrue(fake.calls[0].contains("-o StrictHostKeyChecking=yes"))
        var odd = Tunnel(name: "x", host: "srv.example.com", port: 2222, user: "me", keyPath: "/k", forwards: [])
        odd = odd.going(ServerWay(name: "VPN", host: "100.64.0.9", port: 22))
        let a = SSHCommandBuilder().arguments(for: odd), i = SSHCommandBuilder().interactiveArguments(for: odd, reuse: nil)
        for x in [a, i] { XCTAssertTrue(x.contains("HostKeyAlias=[srv.example.com]:2222")) }
        XCTAssertFalse(SSHCommandBuilder().arguments(for: t).contains { $0.hasPrefix("HostKeyAlias") })
    }

    func testAnotherIdentityStopsIt() {
        start()
        fake.setMode("hostkey", for: "192.168.1.20")
        fake.setMode("hostkey", for: "100.64.0.7")
        sup.setWays(book([vpn, hop]))
        sup.setVPN(on: [vpn.id])
        let t = tunnel()
        sup.apply([t])
        waitUntil { sup.info(t.id)?.state.isFailed == true }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(hosts(), ["100.64.0.7"], "it didn't try the next way")
        XCTAssertTrue(sup.info(t.id)!.lastProblem!.contains("did not show the identity you trusted for 192.168.1.20"))
    }

    /// Nothing answers at one address: the next way, without a login counted
    /// for the first.
    func testTheNextWayWhenOneIsDead() {
        start()
        fake.setMode("unreachable", for: "100.64.0.7")
        sup.setWays(book([vpn, hop]))
        sup.setVPN(on: [vpn.id])
        let t = tunnel()
        sup.apply([t])
        waitUntil { sup.info(t.id)?.state.isUp == true }
        XCTAssertEqual(hosts(), ["100.64.0.7", "media-1.lan"])
        XCTAssertEqual(sup.loginAttempts(for: ServerKey(host: "192.168.1.20", port: 22)), 1)
        XCTAssertEqual(sup.info(t.id)?.way?.kind, .jump)
    }

    /// The network settles while the next way is about to be tried: that one
    /// still comes next, and the dead one isn't dialled again.
    func testANetworkThatSettlesDoesNotStartOver() {
        start { $0.waySettle = 0.3; $0.wayPause = 0.8 }
        fake.setMode("unreachable", for: "100.64.0.7")
        sup.setWays(book([vpn, hop]))
        sup.setVPN(on: [vpn.id])
        let t = tunnel()
        sup.apply([t])
        waitUntil { sup.info(t.id)?.state.isUp == true }
        XCTAssertEqual(hosts(), ["100.64.0.7", "media-1.lan"])
    }

    /// A refused key counts for the server and stops it: no other door.
    func testARefusedKeyStopsThemAll() {
        start()
        fake.setMode("refuse")
        sup.setWays(book([vpn, hop]))
        sup.setVPN(on: [vpn.id])
        let t = tunnel()
        sup.apply([t])
        waitUntil { sup.info(t.id)?.state.isFailed == true }
        Thread.sleep(forTimeInterval: 0.4)
        XCTAssertEqual(hosts(), ["100.64.0.7", "100.64.0.7"])
    }

    /// Three ways are not three times the logins.
    func testOneLimit() {
        start()
        let b = book([home, vpn, hop])
        sup.setWays(b)
        let s = ServerKey(host: "192.168.1.20", port: 22), other = ServerKey(host: "100.64.0.7", port: 22)
        XCTAssertEqual(sup.loginLimit(for: s), 3, "one way comes from outside, so the strict limit counts")
        XCTAssertNil(sup.reserveConnection(to: [s]))
        XCTAssertNil(sup.reserveConnection(to: [other]))
        XCTAssertNil(sup.reserveConnection(to: [other, s]), "one server, one login")
        XCTAssertEqual(sup.loginAttempts(for: s), 3)
        XCTAssertNotNil(sup.reserveConnection(to: [other]))
        XCTAssertNotNil(sup.reserveConnection(to: [s]))
        // Taking the ways away gives nothing back.
        sup.setWays(WaysBook())
        XCTAssertEqual(sup.loginAttempts(for: s), 3)
        // All at home: the home limit.
        sup.setWays(book([home, vpn]))
        XCTAssertEqual(sup.loginLimit(for: s), 10)
    }

    func testAttemptsFollowTheServer() {
        var l = LoginLimiter()
        let now = Date(), s = ServerKey(host: "srv.example.com", port: 22), a = ServerKey(host: "203.0.113.9", port: 22)
        l.record([a], at: now)
        l.record([a], at: now)
        l.record([s], at: now)
        l.share([ServerWays(server: s, ways: [ServerWay(name: "A", host: "203.0.113.9")])])
        XCTAssertEqual(l.count(for: s, now: now), 3)
        XCTAssertFalse(l.allows([a], now: now))
        // What is behind a jump host, or here, is not known to be the same.
        let j = ServerWays(server: s, ways: [ServerWay(name: "A", host: "10.0.0.5", jumps: [JumpHost(host: "b", user: "u", keyPath: "k")]), ServerWay(name: "B", host: "localhost", port: 2222)])
        XCTAssertEqual(j.addresses, [])
    }

    func testNoWayFits() {
        start()
        sup.setWays(book([home, vpn]))
        let t = tunnel()
        sup.apply([t])
        waitUntil { sup.info(t.id)?.state == .standby(.network) }
        XCTAssertEqual(fake.calls, [])
        if case .refused(let why) = sup.terminalPlan(for: t) { XCTAssertTrue(why.contains("None of the ways")) } else { XCTFail("it would log in") }
        sup.setNetworkName("Home")
        waitUntil { sup.info(t.id)?.state.isUp == true }
    }

    /// A terminal takes the same way, and goes over what is open.
    func testATerminalTakesTheWay() {
        start()
        sup.setWays(book([vpn, hop]))
        sup.setVPN(on: [vpn.id])
        guard case .login(let a, _) = sup.terminalPlan(for: tunnel()) else { return XCTFail("no login") }
        XCTAssertEqual(a.last, "100.64.0.7")
        XCTAssertTrue(a.contains("HostKeyAlias=192.168.1.20"))
        XCTAssertEqual(sup.loginAttempts(for: ServerKey(host: "192.168.1.20", port: 22)), 1)
    }

    /// Saving the ways of a tunnel that is up doesn't cut it.
    func testAddingAWayCutsNothing() {
        start()
        let t = tunnel(host: "media-1.example.com")
        sup.apply([t])
        waitUntil { sup.info(t.id)?.state.isUp == true }
        let first = ServerWays.first(for: t)
        sup.setWays(book([first, vpn], server: "media-1.example.com"))
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertEqual(fake.calls.count, 1)
        XCTAssertEqual(sup.info(t.id)?.state.isUp, true)
    }

    func testTheSamePrivateAddressBehindTwoJumps() {
        let w = ServerWays(server: ServerKey(host: "10.0.0.5", port: 22), ways: [ServerWay(name: "A", host: "10.0.0.5", jumps: [JumpHost(host: "one", user: "u", keyPath: "k")])])
        var a = Tunnel(name: "a", host: "10.0.0.5", user: "u", keyPath: "k", forwards: [])
        a.jump = JumpHost(host: "one", user: "u", keyPath: "k")
        var b = a
        b.jump?.host = "two"
        XCTAssertTrue(w.isFor(a))
        XCTAssertFalse(w.isFor(b))
    }

    /// An address can't be read as an option, whoever wrote the file.
    func testBadWaysAreNeverUsed() throws {
        for host in ["-oProxyCommand=id", "a b", "", "a\u{202E}b", "a\nb"] {
            XCTAssertNotNil(ServerWay(name: "x", host: host).problem, host)
            XCTAssertEqual(book([ServerWay(name: "x", host: host)]).usable, [])
        }
        XCTAssertNotNil(ServerWay(name: "x", host: "h", port: 0).problem)
        XCTAssertNotNil(ServerWay(name: "x", host: "h", jumps: [JumpHost(host: "-x", user: "u", keyPath: "k")]).problem)
        XCTAssertNotNil(ServerWay(name: "x", host: "h", jumps: [JumpHost(host: "j", user: "-x", keyPath: "k")]).problem)
        XCTAssertNotNil(ServerWay(name: "", host: "h").problem)
        XCTAssertNotNil(ServerWays(server: ServerKey(host: "h", port: 22), ways: [home, home]).problem)
        // A condition this version doesn't know is never met.
        let new = try JSONDecoder().decode(ServerWay.self, from: Data(#"{"name":"x","host":"h","when":"moon"}"#.utf8))
        XCTAssertFalse(new.fits(wifi: "Home", vpnOn: [new.id]))
    }

    func testTheFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ways-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let s = WaysStore(url: dir.appendingPathComponent("ways.json"))
        XCTAssertEqual(s.load(), WaysBook())
        var b = book([home, vpn, hop])
        b.worked[hop.id] = Date(timeIntervalSince1970: 1_800_000_000)
        try s.save(b)
        XCTAssertEqual(s.load(), b)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: s.url.path)[.posixPermissions] as? Int, 0o600)
        try Data("{".utf8).write(to: s.url)
        XCTAssertNil(s.load(), "not taken for an empty one, which would be written over")
        b.remove(ServerKey(host: "192.168.1.20", port: 22))
        XCTAssertEqual(b, WaysBook())
    }

    func testWords() {
        XCTAssertEqual(Wording.byWay(home), "at home")
        XCTAssertEqual(Wording.byWay(vpn), "over the VPN")
        XCTAssertEqual(Wording.byWay(hop), "through bastion")
        XCTAssertEqual(Wording.wayWhen(home, isLast: false), "Only on Wi-Fi “Home”")
        XCTAssertEqual(Wording.wayWhen(hop, isLast: true), "Everywhere else")
        XCTAssertEqual(Wording.wayAddress(vpn), "100.64.0.7, port 22")
        XCTAssertEqual(Wording.wayAddress(hop), "bastion.example.com → media-1.lan")
        XCTAssertEqual(Wording.waysLimit(3), "Three ways are not three times the logins: they share this server’s limit. A refused key stops them all.")
    }

    func testTheRoute() {
        XCTAssertTrue(VPNRoute.isVPN("utun4"))
        XCTAssertFalse(VPNRoute.isVPN("en0"))
        XCTAssertNotNil(VPNRoute.interface(to: "127.0.0.1"))
        XCTAssertFalse(VPNRoute.isVPN(VPNRoute.interface(to: "127.0.0.1") ?? ""))
        XCTAssertNil(VPNRoute.interface(to: "no-such-name.invalid"))
    }
}
