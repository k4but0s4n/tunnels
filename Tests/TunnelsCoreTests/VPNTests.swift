import XCTest
import Foundation
@testable import TunnelsCore
#if canImport(Glibc)
import Glibc
#endif

/// Networks behind an OpenVPN server: what of a profile is taken over, and
/// keeping the connection. A script stands in for tunnels-network here; its
/// own tests are in network/.
final class VPNTests: XCTestCase {
    var dir: URL!
    var networks: VPNNetworks?

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("vpn test " + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    override func tearDown() {
        networks?.shutdown()
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: The profile

    static func pem(_ kind: String) -> String { "-----BEGIN \(kind)-----\nQUJD\n-----END \(kind)-----" }
    static let parts = """
    <ca>
    \(pem("CERTIFICATE"))
    </ca>
    <cert>
    Certificate: read by people
    \(pem("CERTIFICATE"))
    </cert>
    <key>
    \(pem("PRIVATE KEY"))
    </key>
    """
    /// As OPNsense's Client Export writes it (File Only).
    static let opnsense = """
    dev tun
    persist-tun
    persist-key
    client
    resolv-retry infinite
    remote fw.example.com 1194 udp
    lport 0
    verify-x509-name "C=IT, CN=fw \\"home\\"" subject
    remote-cert-tls server
    auth-user-pass
    \(parts)
    <tls-crypt>
    #
    # 2048 bit OpenVPN static key
    #
    \(pem("OpenVPN Static key V1"))
    </tls-crypt>

    """

    func testTakesOverWhatItKnows() throws {
        let p = try VPNProfile("\u{FEFF}" + Self.opnsense.replacingOccurrences(of: "\n", with: "\r\n"))
        XCTAssertEqual(p.remotes, [.init(host: "fw.example.com", port: 1194, tcp: false)])
        XCTAssertEqual(p.server, "fw.example.com:1194, UDP")
        XCTAssertTrue(p.asksPassword)
        XCTAssertNil(p.codePrompt)
        XCTAssertTrue(p.text.contains(#"verify-x509-name "C=IT, CN=fw \"home\"" "subject""#), p.text)
        XCTAssertTrue(p.text.contains("<tls-crypt>\n-----BEGIN OpenVPN Static key V1"))
        for gone in ["read by people", "persist", "lport", "resolv", "#"] { XCTAssertFalse(p.text.contains(gone), gone) }
        // What is saved reads back as the same.
        XCTAssertEqual(try VPNProfile(p.text), p)
    }

    func testRefusesWhatRunsProgramsOrIsMissing() {
        func problem(_ line: String, _ base: String = Self.opnsense, file: StaticString = #filePath, at: UInt = #line) -> VPNProfile.Problem? {
            var out: VPNProfile.Problem?
            XCTAssertThrowsError(try VPNProfile(line + "\n" + base), file: file, line: at) { out = $0 as? VPNProfile.Problem }
            return out
        }
        for o in ["up", "down", "route-up", "tls-verify", "plugin", "ipchange", "route-pre-down", "dns-updown", "iproute"] {
            XCTAssertEqual(problem(o + " /tmp/x"), .runsPrograms(o))
            XCTAssertEqual(problem("  \"\(o)\" '/tmp/x'"), .runsPrograms(o))
        }
        for (l, what) in [("dev tap0", "dev tap"), ("config other.ovpn", "config"), ("management-external-key", "management-external-key"), ("http-proxy 10.0.0.1 80", "http-proxy"),
                          ("secret static.key", "secret"), ("askpass /etc/x", "askpass"), ("cd /tmp", "cd"), ("--up /tmp/x", "--up"), ("comp-lzo", "comp-lzo"), ("comp-lzo adaptive", "comp-lzo adaptive"), ("compress lz4-v2", "compress lz4-v2"), ("proto sctp", "proto sctp"), ("no-such-thing 1", "no-such-thing")] {
            XCTAssertEqual(problem(l), .unsupported(what), l)
        }
        XCTAssertEqual(problem("tls-auth ta.key 1"), .file("tls-auth"))
        XCTAssertEqual(problem("remote -x 1"), .badLine(1))
        XCTAssertEqual(problem("remote a.example 99999"), .badLine(1))
        XCTAssertEqual(problem("cipher \"open"), .badLine(1))
        XCTAssertEqual(problem("cipher a\u{1B}b"), .badLine(1))
        XCTAssertEqual(problem("cipher a b"), .badLine(1))
        XCTAssertEqual(problem("", "hello"), .unsupported("hello"))
        XCTAssertEqual(problem("", "\n# nothing\n"), .notAProfile)
        XCTAssertEqual(problem("", "client\nremote a.example\nca ca.crt\n"), .file("ca"))
        XCTAssertEqual(problem("", "client\nremote a.example\nauth-user-pass\n"), .noAuthority)
        XCTAssertEqual(problem("", "remote a.example\n<ca>\n\(Self.pem("CERTIFICATE"))\n</ca>\n"), .file("key"))
        XCTAssertEqual(problem("", "remote a.example\n<ca>\nx\n"), .badLine(3))
        XCTAssertEqual(problem("", Self.opnsense.replacingOccurrences(of: "PRIVATE KEY", with: "ENCRYPTED PRIVATE KEY")), .lockedKey)
        XCTAssertEqual(problem("<up>\n/tmp/x\n</up>"), .unsupported("<up>"))
        XCTAssertEqual(problem("", String(repeating: "# long\n", count: 100_000)), .tooLong)
        // Hidden in a part: a tag there would begin another option.
        XCTAssertEqual(problem("", Self.opnsense.replacingOccurrences(of: "QUJD", with: "QUJD\n<up>")), .unsupported("<ca>"))
        for p: VPNProfile.Problem in [.notAProfile, .tooLong, .runsPrograms("up"), .file("ca"), .unsupported("x"), .lockedKey, .noAuthority, .badLine(3)] {
            XCTAssertFalse(Wording.vpn(p).isEmpty)
        }
    }

    func testOtherWaysToTheServer() throws {
        let p = try VPNProfile("client\nremote a.example\nremote b.example 443 tcp\n<connection>\nremote 192.0.2.1\nport 1195\nproto tcp-client\n</connection>\nport 1200\nproto udp4\ntls-auth ta.key 1\n" + Self.parts
            + "\n<tls-auth>\n\(Self.pem("OpenVPN Static key V1"))\n</tls-auth>\n")
        XCTAssertEqual(p.remotes, [.init(host: "a.example", port: 1200, tcp: false), .init(host: "b.example", port: 443, tcp: true), .init(host: "192.0.2.1", port: 1195, tcp: true)])
        XCTAssertFalse(p.asksPassword)
        XCTAssertTrue(p.text.contains("key-direction \"1\""))
        // A client's certificate must not do for the firewall's.
        XCTAssertTrue(p.text.contains("remote-cert-tls \"server\""))
    }

    /// As Check Point Harmony SASE gives it: a password only, and older options.
    func testAProfileWithoutAKeyAndWithOlderOptions() throws {
        let p = try VPNProfile("""
        #route-nopull
        client
        dev tun
        proto udp
        port 1195
        cipher AES-256-GCM
        remote-cert-tls server
        remote "192.0.2.7"
        resolv-retry infinite
        nobind
        tun-mtu 1500
        tun-mtu-extra 32
        mssfix 1450
        persist-key
        persist-tun
        auth-user-pass
        comp-lzo no
        verb 3
        <ca>
        \(Self.pem("CERTIFICATE"))
        \(Self.pem("CERTIFICATE"))

        </ca>
        """)
        XCTAssertEqual(p.server, "192.0.2.7:1195, UDP")
        XCTAssertTrue(p.asksPassword)
        XCTAssertTrue(p.text.contains("tun-mtu-extra \"32\"\nmssfix \"1450\"\ncomp-lzo \"no\"\n"), p.text)
        XCTAssertEqual(p.text.components(separatedBy: "BEGIN CERTIFICATE").count, 3)
        XCTAssertEqual(try VPNProfile(p.text), p)
        XCTAssertTrue(try VPNProfile("ncp-ciphers AES-256-GCM\nmanagement /tmp/x unix\n" + Self.opnsense).text.contains("data-ciphers \"AES-256-GCM\""))
    }

    func testTheLoginGoesInAndNowhereElse() throws {
        let p = try VPNProfile(Self.opnsense)
        func text(_ p: VPNProfile, _ user: String, _ pw: String, _ code: String? = nil) -> String? {
            p.forOpenVPN(.init(user: user, password: Secret(Data(pw.utf8)), code: code.map { Secret(Data($0.utf8)) })).map { String(decoding: $0.bytes, as: UTF8.self) }
        }
        XCTAssertNil(p.forOpenVPN(nil))
        XCTAssertTrue(text(p, "gian", "p w\"é")!.hasSuffix("\n<auth-user-pass>\ngian\np w\"é\n</auth-user-pass>\n"))
        XCTAssertFalse(text(p, "gian", "x")!.contains("\nauth-user-pass\n"))
        for bad in ["", "a\nb", "a\rb", "</auth-user-pass>", String(repeating: "x", count: 513)] { XCTAssertNil(text(p, "gian", bad), bad); XCTAssertNil(text(p, bad, "x"), bad) }
        let c = try VPNProfile("static-challenge \"Your code\" 1\n" + Self.opnsense)
        XCTAssertEqual(c.codePrompt, "Your code")
        XCTAssertEqual(try VPNProfile(c.text), c)
        XCTAssertNil(text(c, "gian", "pw"))
        let sent = text(c, "gian", "pw", "123456")!
        XCTAssertTrue(sent.contains("\ngian\nSCRV1:cHc=:MTIzNDU2\n"))
        XCTAssertFalse(sent.contains("static-challenge"))
        XCTAssertEqual("\(p.forOpenVPN(.init(user: "u", password: Secret(Data("p".utf8))))!)", "hidden")
    }

    // MARK: The list and the connection

    /// Writes down what it gets and then says what `answer` holds.
    func make(_ answer: String, timing: VPNClient.Timing = .init()) throws -> VPNNetworks {
        let p = dir.appendingPathComponent("helper").path
        try """
        #!/bin/sh
        cd "$(dirname "$0")"
        if [ "$1" = guard ]; then
            while read -r l; do printf '%s\\n' "$l" >> guarded; [ -f says ] && cat says; done
            echo gone >> guarded; exit
        fi
        read -r l; printf '%s\\n' "$l" >> got; echo run >> runs
        id=$(printf '%s' "$l" | sed -n 's/.*"id":"\\([^"]*\\)".*/\\1/p')
        \(answer)
        while read -r l; do printf '%s\\n' "$l" >> got; done
        """.write(toFile: p, atomically: true, encoding: .utf8)
        chmod(p, 0o700)
        let n = VPNNetworks(programs: .init(network: p, openvpn: "/bin/sh"), profiles: FileVPNProfileStore(directory: dir), directory: dir, timing: timing)
        networks = n
        return n
    }
    func got(_ file: String = "got") -> String { (try? String(contentsOf: dir.appendingPathComponent(file), encoding: .utf8)) ?? "" }
    func until(_ what: String, file: StaticString = #filePath, line: UInt = #line, _ yes: () -> Bool) {
        let limit = Date().addingTimeInterval(8)
        while !yes() { if Date() > limit { return XCTFail("never: " + what, file: file, line: line) }; usleep(10_000) }
    }
    static let up = #"echo '{"event":"state","state":"connecting"}'; echo '{"event":"state","state":"up","exchange":"X25519MLKEM768"}'; echo "{\"event\":\"service\",\"id\":\"$id\",\"state\":\"answers\"}""#
    let elastic = ConnectService(name: "Elasticsearch", host: "192.168.1.20", port: 9200)

    func testTrafficOverTime() {
        let start = Date(timeIntervalSince1970: 1000), at = { (s: Double) in start.addingTimeInterval(s) }
        var f = VPNFlow(since: start)
        // 1 MB/s for 10 seconds, a minute of nothing, then 2 MB/s for 2.
        for i in 1...5 { f.add(down: UInt64(i) * 2_000_000, up: UInt64(i) * 200_000, at: at(Double(i) * 2)) }
        f.add(down: 14_000_000, up: 1_000_000, at: at(72))
        var p = f.points(.minutes, at: at(74))
        XCTAssertEqual(p.count, 150)
        XCTAssertEqual(p.last?.down ?? 0, 2_000_000, accuracy: 1)
        XCTAssertEqual(p[p.count - 2], .init())
        XCTAssertEqual(p.reduce(0) { $0 + $1.down * 2 }, 14_000_000, accuracy: 1)
        XCTAssertEqual(p.reduce(0) { $0 + $1.up * 2 }, 1_000_000, accuracy: 1)
        XCTAssertEqual(f.top.down, 2_000_000, accuracy: 1)
        XCTAssertEqual(VPNFlow.scale(p), 2_000_000)
        // Five minutes later it has left that graph, and is in the others.
        XCTAssertEqual(f.points(.minutes, at: at(400)), Array(repeating: .init(), count: 150))
        XCTAssertEqual(f.points(.hour, at: at(400)).reduce(0) { $0 + $1.down * 30 }, 14_000_000, accuracy: 1)
        // Two days on, all of it is still in at most 150 steps.
        p = f.points(.all, at: at(172_800))
        XCTAssertTrue((75...150).contains(p.count))
        let width = 172_800 / Double(p.count)
        XCTAssertEqual(p.reduce(0) { $0 + $1.down * width }, 14_000_000, accuracy: 14_000_000 * 0.02)
        // A count that goes back, or a clock that does, changes nothing.
        let was = f
        f.add(down: 1, up: 1, at: at(80))
        f.add(down: 20_000_000, up: 2_000_000, at: at(60))
        XCTAssertEqual(f, was)
        XCTAssertEqual(f.points(.all, at: start).count, 1)
        XCTAssertEqual(VPNFlow.scale([]), 2000)
        // With steady traffic no step is empty, at either end.
        var steady = VPNFlow(since: start)
        for i in 1...400 { steady.add(down: UInt64(i) * 2000, up: 0, at: start + Double(i) * 2) }
        for late in [0.0, 0.7, 1.9] { XCTAssertEqual(steady.points(.minutes, at: start + 800 + late).map(\.down), Array(repeating: 1000, count: 150)) }
        XCTAssertEqual(VPNFlow.scale([.init(down: 900_000, up: 5)]), 1_000_000)
        XCTAssertEqual(VPNFlow.scale([.init(down: 5, up: 130_000)]), 200_000)
    }

    func testWhatIsCounted() {
        var r = VPNNetworks.Report(id: UUID(), name: "Office", server: "", asksPassword: false, state: "up", needsLogin: false, services: [])
        XCTAssertEqual(Wording.vpnTrafficLine(r), "No traffic: turn on Whole network, or add a service.")
        r.whole = true
        XCTAssertEqual(Wording.vpnTrafficLine(r), "Your traffic: 0 KB received, 0 KB sent")
        r.whole = false
        r.traffic = .init(down: 5_200_000, up: 20_000)
        r.services = [.init(id: UUID(), service: .init(name: "Wiki", host: "10.40.20.5", port: 80), localPort: 8080, web: nil, page: nil, answer: nil)]
        XCTAssertEqual(Wording.vpnTrafficLine(r), "Your traffic: 5.2 MB received, 20 KB sent")
    }

    func testItsOwnTraffic() throws {
        let n = try make(Self.up + #"; echo '{"event":"traffic","down":48200000,"up":3100000}'; sleep 1; echo '{"event":"traffic","down":50200000,"up":3100000}'"#)
        let id = try n.add(name: "Home", profile: Self.opnsense)
        try n.connect(id, user: "gian", password: Secret(Data("geheim".utf8)))
        until("counted") { n.reports[0].traffic?.down == 50_200_000 }
        let t = try XCTUnwrap(n.reports[0].traffic)
        XCTAssertEqual(t.up, 3_100_000)
        XCTAssertEqual(t.upRate, 0)
        XCTAssertTrue((500_000...2_100_000).contains(t.downRate), "\(t.downRate)")
        // Off, there is nothing to say of it.
        try n.disconnect(id)
        XCTAssertNil(n.reports[0].traffic)
        XCTAssertTrue(n.flows.isEmpty)
        var w = VPNNetworks.Traffic(down: 48_200_000, up: 3_100_000)
        XCTAssertEqual(Wording.vpnTraffic(w), "48.2 MB received, 3.1 MB sent")
        w = VPNNetworks.Traffic(down: 1_250_000_000, up: 900).after(VPNNetworks.Traffic(down: 1_247_200_000, up: 900), seconds: 2)
        XCTAssertEqual(Wording.vpnTraffic(w), "1.2 GB received, 1 KB sent · now 1.4 MB/s down, 0 KB/s up")
        // A count that went back, as after a restart, gives no speed.
        XCTAssertEqual(VPNNetworks.Traffic(down: 5, up: 5).after(w, seconds: 2).downRate, 0)
    }

    func testConnectsAndTurnsAServiceOff() throws {
        let n = try make(Self.up)
        let id = try n.add(name: "Home", profile: Self.opnsense)
        let s = try n.addService(elastic, to: id)
        XCTAssertGreaterThanOrEqual(s.localPort, 1024)
        XCTAssertEqual(n.reports[0].state, "off")
        XCTAssertThrowsError(try n.connect(id)) { XCTAssertEqual($0 as? VPNNetworks.Problem, .needsLogin) }
        try n.connect(id, user: "gian", password: Secret(Data("geheim".utf8)))
        until("up") { n.reports[0].services[0].answer == "answers" }
        let r = n.reports[0]
        XCTAssertEqual(r.state, "up")
        XCTAssertEqual(r.user, "gian")
        XCTAssertEqual(Wording.vpnExchange(r.exchange), "X25519MLKEM768, post-quantum")
        XCTAssertEqual(Wording.servicePath(r.exchange, network: "Office", web: .http), "Post-quantum up to Office. Inside that network it is plain HTTP.")
        XCTAssertEqual(Wording.servicePath("X25519", network: "Office", web: .https), "Encrypted, not post-quantum, up to Office. Inside that network it is HTTPS.")
        XCTAssertNil(Wording.servicePath(nil, network: "Office", web: .http))
        XCTAssertTrue(got().contains("geheim"))
        try n.removeService(s.id, from: id)
        until("told") { self.got().contains(#"{"services":[]}"#) }
        try n.disconnect(id)
        XCTAssertEqual(n.reports[0].state, "off")

        // The password is in no file of ours, and the key only in a private one.
        let list = got("networks.json")
        XCTAssertTrue(list.contains("Home"))
        for secret in ["geheim", "BEGIN", "QUJD"] { XCTAssertFalse(list.contains(secret)) }
        let kept = dir.appendingPathComponent("networks/\(id.uuidString.lowercased()).ovpn")
        XCTAssertFalse(try String(contentsOf: kept, encoding: .utf8).contains("geheim"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: kept.path)[.posixPermissions] as? Int, 0o600)
        try n.remove(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertTrue(n.reports.isEmpty)
    }

    func testARefusedLoginIsNotTriedAgain() throws {
        var t = VPNClient.Timing()
        t.waits = Backoff(steps: [0.05])
        let n = try make(#"echo '{"event":"failed","reason":"sign-in"}'; exit 1"#, timing: t)
        let id = try n.add(name: "Home", profile: Self.opnsense)
        try n.connect(id, user: "gian", password: Secret(Data("x".utf8)))
        until("failed") { n.reports[0].state == "failed" }
        XCTAssertTrue(n.reports[0].needsLogin)
        XCTAssertTrue(n.reports[0].problem!.contains("did not accept the sign-in"))
        n.retryNow()
        usleep(300_000)
        XCTAssertEqual(got("runs"), "run\n")
    }

    func testALostConnectionComesBack() throws {
        var t = VPNClient.Timing()
        t.waits = Backoff(steps: [0.05])
        let n = try make("if [ $(wc -l < runs) -lt 3 ]; then echo '{\"event\":\"failed\",\"reason\":\"unreachable\"}'; exit 1; fi; " + Self.up, timing: t)
        let id = try n.add(name: "Home", profile: Self.opnsense)
        try n.connect(id, user: "gian", password: Secret(Data("x".utf8)))
        until("up") { n.reports[0].state == "up" }
        XCTAssertEqual(got("runs"), "run\nrun\nrun\n")
    }

    func testStartsAgainOnlyWithoutAPassword() throws {
        let n = try make(Self.up)
        let a = try n.add(name: "Key only", profile: Self.opnsense.replacingOccurrences(of: "auth-user-pass\n", with: ""))
        let b = try n.add(name: "Password", profile: Self.opnsense)
        try n.connect(a)
        try n.connect(b, user: "u", password: Secret(Data("p".utf8)))
        until("both up") { n.reports.allSatisfy { $0.state == "up" } }
        n.shutdown()
        let again = try make(Self.up)
        again.start()
        until("up") { again.reports[0].state == "up" }
        XCTAssertEqual(again.reports[1].state, "off")
        XCTAssertTrue(again.reports[1].needsLogin)
    }

    func testNamesPortsAndADamagedList() throws {
        let n = try make(Self.up)
        let id = try n.add(name: "Home", profile: Self.opnsense)
        func problem(_ body: () throws -> Void) -> VPNNetworks.Problem? { do { try body(); return nil } catch { return error as? VPNNetworks.Problem } }
        XCTAssertEqual(problem { _ = try n.add(name: "home", profile: Self.opnsense) }, .nameTaken)
        XCTAssertEqual(problem { _ = try n.add(name: "a\nb", profile: Self.opnsense) }, .badName)
        let held = try ControlLikeListener()
        defer { held.close() }
        XCTAssertEqual(problem { try n.addService(self.elastic, to: id, localPort: held.port) }, .portTaken(held.port))
        n.otherPorts = { [19200] }
        XCTAssertEqual(problem { try n.addService(self.elastic, to: id, localPort: 19200) }, .portTaken(19200))
        XCTAssertEqual(problem { try n.addService(self.elastic, to: id, localPort: 80) }, .badService)
        // This computer is not a service of that network.
        for h in ["127.0.0.1", "localhost", "a b", "::1", ""] { XCTAssertEqual(problem { try n.addService(.init(name: "x", host: h, port: 1), to: id) }, .badService, h) }
        try n.addService(elastic, to: id)
        XCTAssertEqual(problem { try n.addService(self.elastic, to: id) }, .nameTaken)
        XCTAssertEqual(problem { try n.connect(UUID()) }, .notFound)

        try Data("{\"version\":9}".utf8).write(to: dir.appendingPathComponent("networks.json"))
        let newer = try make(Self.up)
        XCTAssertNotNil(newer.problem)
        XCTAssertEqual(problem { _ = try newer.add(name: "x", profile: Self.opnsense) }, .unreadable)
        XCTAssertEqual(got("networks.json"), "{\"version\":9}")
    }

    func testAddressesAsAPersonWritesThem() {
        func a(_ s: String) -> String? { VPNAddress(s).map { "\($0.web.rawValue) \($0.host) \($0.port)" } }
        XCTAssertEqual(a("http://10.40.20.42:3000"), "http 10.40.20.42 3000")
        XCTAssertEqual(a(" HTTPS://kibana.lan/app/home?x=1:2 "), "https kibana.lan 443")
        func page(_ s: String) -> String? { VPNAddress(s)?.page }
        XCTAssertEqual(page("http://10.40.1.24:8080/admin/"), "/admin/")
        XCTAssertEqual(page("https://kibana.lan/app/home?x=1:2#a%20b"), "/app/home?x=1:2#a%20b")
        XCTAssertEqual(page("http://nas.lan?q=é a"), "/?q=%C3%A9%20a")
        XCTAssertNil(page("http://nas.lan/"))
        XCTAssertNil(VPNAddress("http://nas.lan/" + String(repeating: "a", count: 2048)))
        XCTAssertEqual(a("http://nas.lan"), "http nas.lan 80")
        XCTAssertEqual(a("192.168.1.20:22"), "none 192.168.1.20 22")
        for bad in ["", "192.168.1.20", "10.0.0.1:", "10.0.0.1:0", "10.0.0.1:70000", "10.0.0.1:3,000", "http://", "http://user@10.0.0.1:1", "ftp://10.0.0.1:21", "a b:1", "[::1]:80", "10.0.0.1:+80"] { XCTAssertNil(a(bad), bad) }
        XCTAssertEqual(VPNAddress.text("10.40.20.42", 3000, .http), "http://10.40.20.42:3000")
        XCTAssertEqual(VPNAddress.text("10.40.20.42", 3000, WebScheme.none), "10.40.20.42:3000")
    }

    func testAServiceIsEdited() throws {
        let n = try make(Self.up)
        let id = try n.add(name: "Home", profile: Self.opnsense)
        let s = try n.addService(elastic, to: id, localPort: 19200, web: .https)
        XCTAssertEqual(n.reports[0].services[0].here, "https://127.0.0.1:19200")
        try n.connect(id, user: "gian", password: Secret(Data("x".utf8)))
        until("answers") { n.reports[0].services[0].answer == "answers" }
        try n.addService(.init(name: "SSH", host: "192.168.1.20", port: 22), to: id, localPort: 19222)
        XCTAssertEqual(n.reports[0].services[0].answer, "answers")
        try n.editService(s.id, on: id, to: .init(name: "Grafana", host: "10.40.20.42", port: 3000), web: .http)
        let r = n.reports[0].services[0]
        XCTAssertEqual([r.service.name, r.here, r.there], ["Grafana", "http://127.0.0.1:19200", "http://10.40.20.42:3000"])
        XCTAssertEqual(r.id, s.id)
        try n.editService(s.id, on: id, to: .init(name: "Grafana", host: "10.40.20.42", port: 3000), web: .http, page: "/admin/")
        XCTAssertEqual([n.reports[0].services[0].here, n.reports[0].services[0].there], ["http://127.0.0.1:19200/admin/", "http://10.40.20.42:3000/admin/"])
        // What the old address answered says nothing of the new one.
        XCTAssertNil(r.answer)
        until("told") { self.got().contains("10.40.20.42") }
        func problem(_ name: String, _ port: Int?) -> VPNNetworks.Problem? {
            do { try n.editService(s.id, on: id, to: .init(name: name, host: "10.40.20.42", port: 3000), localPort: port); return nil } catch { return error as? VPNNetworks.Problem }
        }
        XCTAssertEqual(problem("ssh", nil), .nameTaken)
        XCTAssertEqual(problem("Grafana", 19222), .portTaken(19222))
        XCTAssertEqual(problem("Grafana", 80), .badService)
        XCTAssertNil(problem("Grafana", 19201))
        // Nobody said how it opens, so the port does; and what was said counts.
        XCTAssertEqual(n.reports[0].services.map(\.web), [.http, WebScheme.none])
        try n.editService(s.id, on: id, to: .init(name: "Grafana", host: "10.40.20.42", port: 3000), web: WebScheme.none)
        XCTAssertEqual(n.reports[0].services[0].here, "127.0.0.1:19201")
        XCTAssertThrowsError(try n.editService(UUID(), on: id, to: elastic))
        // It is all there after a new start, and a list of before is read too.
        XCTAssertEqual(try make(Self.up).reports[0].services[0].localPort, 19201)
    }

    func testKeepsAPasswordOnlyWhenAsked() throws {
        let n = try make(Self.up)
        let id = try n.add(name: "Home", profile: Self.opnsense)
        let file = dir.appendingPathComponent("networks/\(id.uuidString.lowercased()).password").path
        func pw(_ s: String) -> Secret { Secret(Data(s.utf8)) }
        try n.connect(id, user: "gian", password: pw("geheim"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        try n.connect(id, user: "gian", password: pw("geheim"), keep: true)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int, 0o600)
        XCTAssertFalse(got("networks.json").contains("geheim"))
        try n.disconnect(id)
        XCTAssertFalse(n.reports[0].needsLogin)
        XCTAssertTrue(n.reports[0].keepsPassword)
        try n.connect(id)
        until("up") { n.reports[0].state == "up" }
        // Another user's password isn't this one.
        XCTAssertThrowsError(try n.connect(id, user: "other")) { XCTAssertEqual($0 as? VPNNetworks.Problem, .needsLogin) }
        n.shutdown()
        let again = try make(Self.up)
        again.start()
        until("up again") { again.reports[0].state == "up" }
        try again.forgetPassword(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        XCTAssertThrowsError(try again.connect(id))
        try again.connect(id, user: "gian", password: pw("x"), keep: true)
        try again.connect(id, user: "gian", password: pw("x"), keep: false)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
        try again.connect(id, user: "gian", password: pw("x"), keep: true)
        try again.remove(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file))
    }

    func testForgetsAPasswordThatIsRefused() throws {
        let n = try make(#"echo '{"event":"failed","reason":"sign-in"}'; exit 1"#)
        let id = try n.add(name: "Home", profile: Self.opnsense)
        try n.connect(id, user: "gian", password: Secret(Data("x".utf8)), keep: true)
        until("forgotten") { !n.reports[0].keepsPassword }
        XCTAssertTrue(n.reports[0].needsLogin)
        XCTAssertThrowsError(try n.connect(id))
        // With a code it was more likely the code.
        let c = try n.add(name: "Codes", profile: "static-challenge \"Code\" 1\n" + Self.opnsense)
        try n.connect(c, user: "gian", password: Secret(Data("x".utf8)), code: Secret(Data("1".utf8)), keep: true)
        until("failed") { n.reports[1].state == "failed" }
        usleep(100_000)
        XCTAssertTrue(n.reports[1].keepsPassword)
        XCTAssertTrue(n.reports[1].needsLogin)
        XCTAssertThrowsError(try n.connect(c)) { XCTAssertEqual($0 as? VPNNetworks.Problem, .needsCode) }
        try n.connect(c, code: Secret(Data("2".utf8)))
    }

    static let print = (0..<32).map { String(format: "%02X", $0 * 7 % 256) }.joined(separator: ":")

    func testAServerWithoutAProfile() throws {
        XCTAssertEqual(try VPNServer("vpn.example.com").remote, .init(host: "vpn.example.com", port: 1194, tcp: false))
        XCTAssertEqual(try VPNServer("vpn.example.com:443", tcp: true).remote, .init(host: "vpn.example.com", port: 443, tcp: true))
        XCTAssertEqual(try VPNServer("[2001:db8::1]:1195").remote.port, 1195)
        XCTAssertEqual(try VPNServer("2001:db8::1").remote.host, "2001:db8::1")
        for bad in ["", "a b", "x:0", "x:y", "http://x", "[::1", "-x"] { XCTAssertThrowsError(try VPNServer(bad), bad) }

        var s = try VPNServer("vpn.example.com")
        XCTAssertTrue(s.needsLook)
        XCTAssertEqual(try s.profile().fingerprint, VPNServer.nobody)
        s.fingerprint = Self.print
        XCTAssertFalse(s.needsLook)
        XCTAssertEqual(try s.profile().fingerprint, Self.print)
        XCTAssertFalse(try s.profile().text.contains("<ca>"))
        XCTAssertEqual(try VPNProfile(s.profile().text), try s.profile())
        s.fingerprint = nil
        s.asksPassword = false
        XCTAssertThrowsError(try s.profile()) { XCTAssertEqual($0 as? VPNServer.Problem, .noCertificate) }
        s.identity = try VPNServer.identity([Data(Self.pem("PRIVATE KEY").utf8), Data(("text\n" + Self.pem("CERTIFICATE")).utf8)])
        s.authority = try VPNServer.certificates(Data([0x30, 0x82, 1, 2, 3]))
        s.tlsKey = try VPNServer.tlsKey(Data(("# comment\n" + Self.pem("OpenVPN Static key V1")).utf8))
        s.tlsUse = .auth
        s.digest = "SHA256"
        let p = try s.profile()
        XCTAssertNil(p.fingerprint)
        for part in ["key-direction \"1\"\nauth \"SHA256\"", "remote-cert-tls \"server\"", "<tls-auth>\n-----BEGIN OpenVPN", "<key>\n-----BEGIN PRIVATE", "<ca>\n-----BEGIN CERTIFICATE-----\nMIIBAgM=\n"] { XCTAssertTrue(p.text.contains(part), part + "\n" + p.text) }
        s.oldCompression = true
        XCTAssertTrue(try s.profile().text.contains("comp-lzo \"no\"\n"))
        s.digest = "none"
        XCTAssertThrowsError(try s.profile())
        let encrypted = Data((Self.pem("ENCRYPTED PRIVATE KEY") + "\n" + Self.pem("CERTIFICATE")).utf8)
        XCTAssertThrowsError(try VPNServer.identity([encrypted])) { XCTAssertEqual($0 as? VPNServer.Problem, .lockedKey) }
        XCTAssertThrowsError(try VPNServer.tlsKey(encrypted))
        XCTAssertThrowsError(try VPNServer.certificates(Data("hello".utf8)))
    }

    func testAsksWhoTheServerIs() throws {
        let line = #"echo '{"event":"log","line":"TLS Error: --tls-verify/--peer-fingerprint certificate hash verification failed. (got certificate fingerprint: "# + Self.print.lowercased() + #")"}'"#
        let n = try make(line)
        XCTAssertEqual(try n.look(VPNServer("vpn.example.com").profile()), Self.print)
        let id = try n.add(name: "Office", profile: { var s = try VPNServer("vpn.example.com"); s.fingerprint = VPNServer.nobody; return try s.profile().text }())
        XCTAssertEqual(try n.look(id), Self.print)
        try n.trust(id, Self.print)
        XCTAssertEqual(n.reports[0].fingerprint, Self.print)
        XCTAssertThrowsError(try n.trust(id, "00"))
        let silent = try make(#"echo '{"event":"failed","reason":"unreachable"}'; exit 1"#)
        XCTAssertThrowsError(try silent.look(VPNServer("vpn.example.com").profile())) { XCTAssertTrue(Wording.vpn($0).contains("does not answer"), "\($0)") }
    }

    func testANetworkIsEdited() throws {
        let n = try make(Self.up)
        let id = try n.add(name: "Home", profile: Self.opnsense)
        try n.addService(elastic, to: id)
        try n.connect(id, user: "gian", password: Secret(Data("x".utf8)), keep: true)
        until("up") { n.reports[0].state == "up" }
        try n.edit(id, name: "House", server: .init(host: "fw2.example.com", port: 443, tcp: true))
        until("up there") { self.got().contains("remote fw2.example.com 443 tcp-client") && n.reports[0].state == "up" }
        XCTAssertEqual(n.reports[0].name, "House")
        XCTAssertEqual(n.reports[0].server, "fw2.example.com:443, TCP")
        XCTAssertEqual(n.reports[0].services.count, 1)
        try n.forgetPassword(id)
        try n.edit(id, name: "House", profile: Self.opnsense)
        XCTAssertEqual(n.reports[0].server, "fw.example.com:1194, UDP")
        XCTAssertEqual(n.reports[0].state, "off")
        XCTAssertThrowsError(try n.edit(id, name: "House", profile: "hello"))
        XCTAssertThrowsError(try n.edit(id, name: "House", server: .init(host: "a b", port: 1, tcp: false)))
        XCTAssertEqual(n.reports[0].server, "fw.example.com:1194, UDP")
    }

    func testOpensAP12() throws {
        let openssl = "/usr/bin/openssl"
        guard FileManager.default.isExecutableFile(atPath: openssl) else { throw XCTSkip("no openssl") }
        func run(_ a: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: openssl)
            p.arguments = a
            p.currentDirectoryURL = dir
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            XCTAssertEqual(p.terminationStatus, 0, a[0])
        }
        try run(["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", "ca.key", "-out", "ca.pem", "-subj", "/CN=ca", "-days", "2"])
        try run(["req", "-newkey", "rsa:2048", "-nodes", "-keyout", "me.key", "-out", "me.csr", "-subj", "/CN=me"])
        try run(["x509", "-req", "-in", "me.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-set_serial", "2", "-out", "me.pem", "-days", "2"])
        try run(["pkcs12", "-export", "-in", "me.pem", "-inkey", "me.key", "-certfile", "ca.pem", "-out", "me.p12", "-passout", "pass:ge heim"])
        let d = try Data(contentsOf: dir.appendingPathComponent("me.p12"))
        XCTAssertTrue(VPNServer.isP12(d))
        let i = try VPNServer.openP12(d, passphrase: Secret(Data("ge heim".utf8)))
        XCTAssertEqual(i.certificate, try VPNServer.certificates(Data(contentsOf: dir.appendingPathComponent("me.pem"))))
        XCTAssertEqual(i.authority, try VPNServer.certificates(Data(contentsOf: dir.appendingPathComponent("ca.pem"))))
        XCTAssertTrue(i.key.hasPrefix("-----BEGIN PRIVATE KEY-----"))
        XCTAssertThrowsError(try VPNServer.openP12(d, passphrase: Secret(Data("x".utf8)))) { XCTAssertEqual($0 as? VPNServer.Problem, .lockedFile) }
    }

    /// A stand-in that says what it reaches, once it is asked to.
    static let whole = up.replacingOccurrences(of: #""exchange":"X25519MLKEM768""#, with: #""exchange":"X25519MLKEM768","networks":["10.40.1.0/24","10.40.20.0/24","10.88.0.0/24"],"servers":["10.40.20.1"]"#)
        + #"; on() { case "$1" in *'"socket":"\/var'*) echo '{"event":"whole","state":"on","networks":["10.40.20.0/24","10.88.0.0/24"],"left":[{"network":"10.40.1.0/24","why":"here"}]}';; esac; }; on "$l"; while read -r l; do printf '%s\n' "$l" >> got; on "$l"; done"#

    func testTheWholeNetworkOnlyOnceAllowed() throws {
        let n = try make(Self.whole)
        let id = try n.add(name: "Home", profile: Self.opnsense, file: "home.ovpn")
        XCTAssertThrowsError(try n.setWhole(true, id)) { XCTAssertEqual($0 as? VPNNetworks.Problem, .needsDevice) }
        n.device = { "/var/run/x.sock" }
        XCTAssertThrowsError(try n.setWhole(true, id)) { XCTAssertEqual($0 as? VPNNetworks.Problem, .notConnected("Home")) }
        XCTAssertFalse(n.reports[0].whole)
        XCTAssertEqual(Wording.vpnWhole(n.reports[0]).text, "Connect Home to use it.")
        try n.connect(id, user: "gian", password: Secret(Data("x".utf8)), keep: true)
        until("learned") { n.reports[0].sent != nil }
        XCTAssertEqual(Wording.vpnWhole(n.reports[0]).text, "Off. Only the services you add can be reached.")
        XCTAssertFalse(got().contains("socket"))
        try n.setWhole(true, id)
        until("joined") { n.reports[0].joined != nil }
        let r = n.reports[0], say = Wording.vpnWhole(r)
        XCTAssertEqual([r.sent ?? [], r.sentDNS ?? [], r.through], [["10.40.1.0/24", "10.40.20.0/24"], ["10.40.20.1"], ["10.40.20.0/24"]])
        XCTAssertEqual(r.inside, "10.88.0.0/24")
        XCTAssertEqual(r.file, "home.ovpn")
        XCTAssertEqual(say.text, "10.40.20.0/24 goes through the tunnel. All other traffic goes straight to the internet. 10.40.1.0/24 is reached directly, because \(Self.here) is on that network.")
        XCTAssertFalse(say.wrong)
        XCTAssertEqual(Wording.vpnLine(r, now: Date()), "Connected · split tunnel")
        XCTAssertEqual(Wording.vpnWholeShort(r), "Split tunnel, 1 network")
        XCTAssertTrue(try JSONDecoder().decode([String: [VPNNetwork]].self, from: Data(#"{"networks":\#(networksIn(got("networks.json")))}"#.utf8))["networks"]![0].whole == true)
        try n.setWhole(false, id)
        until("told") { self.got().contains(#"{"whole":{"socket":""}}"#) }
        XCTAssertNil(n.reports[0].joined)
        XCTAssertFalse(n.reports[0].whole)

        // It goes with the connection, and comes with it only when asked.
        try n.setWhole(true, id)
        try n.disconnect(id)
        XCTAssertFalse(n.reports[0].whole)
        try n.connect(id)
        until("up") { n.reports[0].state == "up" }
        XCTAssertFalse(n.reports[0].whole)
        try n.disconnect(id)
        var by = VPNRouting()
        by.byItself = true
        try n.route(id, by)
        try n.connect(id)
        XCTAssertTrue(n.reports[0].whole)
        // Turned off by hand, it stays off while the network stays on.
        try n.setWhole(false, id)
        try n.edit(id, name: "Home", server: .init(host: "fw3.example.com", port: 1194, tcp: false))
        until("up again") { n.reports[0].state == "up" }
        XCTAssertFalse(n.reports[0].whole)
        // A new version of the app finds the old part of the system.
        try n.setWhole(true, id)
        n.device = { nil }
        XCTAssertTrue(n.reports[0].needsDevice)
        XCTAssertTrue(Wording.vpnWhole(n.reports[0]).wrong)
    }
    #if os(macOS)
    static let here = "this Mac"
    #else
    static let here = "this computer"
    #endif

    func testTheListOfNetworks() {
        func text(_ r: VPNRouting, _ sent: [String]?) -> [String] { r.list(from: sent).map { $0.network + ($0.sent ? " server" : " own") } }
        let sent = ["10.40.20.0/24", "10.40.1.0/24"]
        var r = VPNRouting()
        r.networks = ["10.40.30.0/24", "10.40.1.0/24"]
        XCTAssertEqual(text(r, sent), ["10.40.20.0/24 server", "10.40.1.0/24 server", "10.40.30.0/24 own"])
        XCTAssertEqual(text(r, nil), ["10.40.30.0/24 own", "10.40.1.0/24 own"])
        // The person's own goes, and the server's are still followed.
        var s = r
        s.leaveOut("10.40.30.0/24", from: sent)
        XCTAssertTrue(s.sent)
        XCTAssertEqual(text(s, sent), ["10.40.20.0/24 server", "10.40.1.0/24 server"])
        // One of the server's goes, and the others stay.
        r.leaveOut("10.40.1.0/24", from: sent)
        XCTAssertFalse(r.sent)
        XCTAssertEqual(r.networks, ["10.40.20.0/24", "10.40.30.0/24"])
        XCTAssertEqual(text(r, sent), ["10.40.20.0/24 server", "10.40.30.0/24 own"])
        r.followServer(sent)
        XCTAssertTrue(r.sent)
        XCTAssertEqual(r.networks, ["10.40.30.0/24"])
        XCTAssertEqual(text(r, sent), ["10.40.20.0/24 server", "10.40.1.0/24 server", "10.40.30.0/24 own"])
    }

    func testSplitAndFullTunnels() throws {
        let n = try make(Self.whole)
        n.device = { "/var/run/x.sock" }
        let pw = Secret(Data("x".utf8))
        let a = try n.add(name: "A", profile: Self.opnsense), b = try n.add(name: "B", profile: Self.opnsense, routing: { var r = VPNRouting(); r.full = true; return r }())
        for i in [a, b] { try n.connect(i, user: "u", password: pw, keep: true) }
        var r = VPNRouting()
        r.networks = ["10.40.30.7/24", " 10.40.30.0/24 ", "9.9.9.9"]
        r.dns = .custom
        r.servers = ["10.40.20.1, 10.40.20.2"]
        r.domains = ["*.Home.lan."]
        try n.route(a, r)
        XCTAssertEqual(n.reports[0].routing.networks, ["10.40.30.0/24", "9.9.9.9/32"])
        XCTAssertEqual(n.reports[0].routing.servers, ["10.40.20.1", "10.40.20.2"])
        XCTAssertEqual(n.reports[0].routing.domains, ["home.lan"])
        try n.setWhole(true, a)
        until("split") { self.got().contains(#""own":["10.40.30.0\/24","9.9.9.9\/32"]"#) && self.got().contains(#""domains":["home.lan"]"#) }
        // All traffic can go to only one; the other split one stays.
        try n.setWhole(true, b)
        XCTAssertEqual(n.reports.map(\.whole), [true, true])
        until("full") { self.got().contains(#""full":true"#) }
        XCTAssertEqual(Wording.vpnWholeShort(n.reports[1]), "Full tunnel")
        r.full = true
        try n.route(a, r)
        XCTAssertEqual(n.reports.map(\.whole), [true, false])
        try n.setWhole(true, b)
        XCTAssertEqual(n.reports.map(\.whole), [false, true])

        func problem(_ change: (inout VPNRouting) -> Void) -> VPNRouting.Problem? {
            var r = VPNRouting()
            change(&r)
            do { try n.route(a, r); return nil } catch { XCTAssertFalse(Wording.vpn(error).isEmpty); return error as? VPNRouting.Problem }
        }
        for bad in ["", "10.0.0.0/0", "0.0.0.0/1", "127.0.0.1", "169.254.1.0/24", "224.0.0.0/4", "10.0.0/8", "10.0.0.256", "10.0.0.0/33", "10.0.0.0/", "fd00::/8", "home", "010.0.0.0001"] { XCTAssertEqual(problem { $0.networks = [bad] }, .badNetwork(bad), bad) }
        XCTAssertEqual(problem { $0.networks = (0..<60).map { "10.1.\($0).0/24" } }, .tooManyNetworks)
        for bad in [[], ["10.0.0.1/24"], ["dns.example.com"], ["10.0.0.1,10.0.0.2,10.0.0.3,10.0.0.4,10.0.0.5"]] { XCTAssertEqual(problem { $0.dns = .custom; $0.servers = bad }, .badAddress) }
        for bad in ["a b!", "-x.lan", "a..b"] { XCTAssertNotNil(problem { $0.dns = .server; $0.domains = [bad] }, bad) }
        XCTAssertEqual(VPNRouting.network("10.40.20.7/24"), "10.40.20.0/24")
        XCTAssertEqual(VPNRouting.network("70.0.0.0/3"), "64.0.0.0/3")
        // 169.254.0.0/16 is in it.
        XCTAssertNil(VPNRouting.network("128.0.0.0/2"))
    }

    /// What the guard was told last.
    func guarded() -> [String: Any] {
        let l = got("guarded").split(separator: "\n").last.map(String.init) ?? ""
        return ((try? JSONSerialization.jsonObject(with: Data(l.utf8))) as? [String: Any]) ?? ["line": l]
    }
    func says(_ s: String) throws { try (s + "\n").write(to: dir.appendingPathComponent("says"), atomically: true, encoding: .utf8) }

    func testNothingLeavesOutsideAFullTunnel() throws {
        // It is lost once, when it is told to.
        var timing = VPNClient.Timing()
        timing.waits = Backoff(steps: [0.3])
        timing.pause = 0.6
        let up = Self.whole.replacingOccurrences(of: #""state":"up","#, with: #""state":"up","server":"192.0.2.7","#)
        let n = try make("[ -f away ] && { echo '{\"event\":\"failed\",\"reason\":\"unreachable\"}'; exit; }; " + up.replacingOccurrences(of: "while read -r l; do", with: "while read -r l; do [ -f away ] && exit;"), timing: timing)
        n.device = { "/var/run/x.sock" }
        try says(#"{"event":"guard","state":"on"}"# + "\n" + #"{"event":"hosts","hosts":{"fw.example.com":["192.0.2.9"]}}"#)
        var full = VPNRouting()
        full.full = true
        XCTAssertTrue(full.block)
        let id = try n.add(name: "Home", profile: Self.opnsense, routing: full), pw = Secret(Data("x".utf8))
        try n.connect(id, user: "u", password: pw, keep: true)
        until("up") { n.reports[0].state == "up" }
        XCTAssertFalse(n.reports[0].blocks)
        XCTAssertThrowsError(try n.pause(true, id)) { XCTAssertEqual($0 as? VPNNetworks.Problem, .notWaiting) }
        try n.setWhole(true, id)
        until("kept") { n.reports[0].guardState == "on" }
        XCTAssertEqual(guarded()["up"] as? Bool, true)
        XCTAssertEqual(guarded()["server"] as? String, "192.0.2.7")
        XCTAssertEqual(guarded()["networks"] as? [String], ["10.40.1.0/24", "10.40.20.0/24", "10.88.0.0/24"])
        XCTAssertEqual((guarded()["remotes"] as? [[String: Any]])?.first?["host"] as? String, n.reports[0].server.split(separator: ":").first.map(String.init))
        XCTAssertTrue(Wording.vpnWhole(n.reports[0]).text.hasPrefix("All traffic goes through the tunnel. Anything else is blocked, except devices near you."))
        XCTAssertNil(Wording.vpnNote(n.reports[0]))
        XCTAssertThrowsError(try n.pause(true, id))

        // Lost, it stays so, and openvpn is told where the server is.
        FileManager.default.createFile(atPath: dir.appendingPathComponent("away").path, contents: nil)
        try n.check(id)
        _ = try n.addService(elastic, to: id)
        until("waits") { n.reports[0].waits && self.guarded()["up"] as? Bool == false }
        XCTAssertEqual(Wording.vpnNote(n.reports[0]), .waits)
        XCTAssertEqual(Wording.vpnLine(n.reports[0], now: Date()), "Your internet waits for it")
        until("told where") { self.got().split(separator: "\n").last?.contains(#""hosts":{"fw.example.com":["192.0.2.9"]}"#) == true }
        try n.pause(true, id)
        XCTAssertEqual(Wording.vpnNote(n.reports[0]), .paused)
        until("paused") { self.guarded()["off"] as? Bool == true }
        until("names are asked again") { self.got().split(separator: "\n").last?.contains("hosts") == false }
        until("back by itself") { n.reports[0].waits && self.guarded()["off"] as? Bool == false }
        try n.pause(true, id)
        try n.pause(false, id)
        XCTAssertTrue(n.reports[0].waits)
        try n.pause(true, id)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("away"))
        until("back") { n.reports[0].state == "up" && n.reports[0].joined != nil }
        XCTAssertNil(n.reports[0].pausedUntil)
        XCTAssertTrue(n.reports[0].blocks)
        XCTAssertFalse(got("guarded").contains("gone"))

        // Without the block there is no guard; and none after the end.
        full.block = false
        try n.route(id, full)
        until("gone") { self.got("guarded").hasSuffix("gone\n") }
        XCTAssertFalse(n.reports[0].blocks)
        full.block = true
        try n.route(id, full)
        until("again") { n.reports[0].guardState == "on" }
        try n.disconnect(id)
        until("gone too") { self.got("guarded").hasSuffix("gone\n") }
        XCTAssertFalse(n.reports[0].blocks)
    }

    func testAsksAboutTheSameAddresses() throws {
        let n = try make(Self.whole)
        n.device = { "/var/run/x.sock" }
        let here = VPNPlace(network: "10.40.1.0/24", router: "a:b:c:1:2:3")
        try says(#"{"event":"guard","state":"on","claims":[{"network":"10.40.20.0/25","why":"route"}],"asks":[{"network":"10.40.1.0/24","router":"a:b:c:1:2:3"},{"network":"10.40.1.0/25"}]}"#)
        let id = try n.add(name: "Home", profile: Self.opnsense)
        try n.connect(id, user: "u", password: Secret(Data("x".utf8)), keep: true)
        try n.setWhole(true, id)
        until("asked") { n.reports[0].asks != nil }
        // Also what was left out because this computer seems to be there.
        XCTAssertEqual(guarded()["networks"] as? [String], ["10.40.20.0/24", "10.88.0.0/24", "10.40.1.0/24"])
        XCTAssertEqual(Wording.vpnNote(n.reports[0]), .asks(here))
        XCTAssertFalse(Wording.vpnWhole(n.reports[0]).text.contains("reached directly"))
        XCTAssertThrowsError(try n.answer(.init(network: "10.9.0.0/24", router: "1"), here: true, id)) { XCTAssertEqual($0 as? VPNNetworks.Problem, .notAsked) }
        XCTAssertThrowsError(try n.answer(.init(network: "10.40.1.0/25"), here: true, id)) { XCTAssertEqual($0 as? VPNNetworks.Problem, .noRouter) }
        try says(#"{"event":"guard","state":"on","claims":[{"network":"10.40.20.0/25","why":"route"}],"away":[{"network":"10.40.1.0/24","router":"a:b:c:1:2:3"}]}"#)
        try n.answer(here, here: false, id)
        until("away") { n.reports[0].away == [here] }
        XCTAssertEqual((guarded()["away"] as? [[String: String]]), [["network": here.network, "router": here.router!]])
        XCTAssertTrue(Wording.vpnWhole(n.reports[0]).text.contains("10.40.1.0/24 is blocked because you are not at Home now."))
        XCTAssertEqual(Wording.vpnNote(n.reports[0]), .claims)
        XCTAssertNotNil(n.reports[0].claimedAt)
        // It can be changed, and is kept.
        try n.answer(here, here: true, id)
        until("home") { (self.guarded()["home"] as? [Any])?.count == 1 && (self.guarded()["away"] as? [Any])?.isEmpty == true }
        XCTAssertTrue(got("networks.json").contains(here.router!))
    }

    func testClaimsInWords() {
        func say(_ n: String, _ why: String = "route") -> String { Wording.vpnClaim(.init(network: n, why: why)) }
        XCTAssertEqual(say("0.0.0.0/1"), "Half of the internet")
        XCTAssertEqual(say("0.0.0.0/2"), "A quarter of the internet")
        XCTAssertEqual(say("8.0.0.0/7"), "A large part of the internet")
        XCTAssertEqual(say("203.0.113.0/24"), "Public addresses")
        XCTAssertEqual(say("10.40.20.0/25"), "Private addresses")
        XCTAssertEqual(say("203.0.113.0/24", "local"), "Public addresses, claimed as local")
        XCTAssertTrue(VPNRouting.overlap("10.0.0.0/8", "10.40.1.0/24"))
        XCTAssertFalse(VPNRouting.overlap("10.40.0.0/24", "10.40.1.0/24"))
        // A list from before this has it on.
        let old = #"{"full":true,"sent":true,"networks":[],"near":true,"byItself":false,"dns":"usual","servers":[],"domains":[]}"#
        XCTAssertEqual(try? JSONDecoder().decode(VPNRouting.self, from: Data(old.utf8)).block, true)
    }

    func testWhatIsSaidOfIt() throws {
        XCTAssertEqual(Wording.menuLine(tunnels: "3 of 4 up", networks: ["up", "off", "up"]), "2 networks on · 3 of 4 tunnels up")
        XCTAssertEqual(Wording.menuLine(tunnels: "2 of 2 up", networks: []), "2 of 2 tunnels up")
        XCTAssertEqual(Wording.menuLine(tunnels: "", networks: ["off"]), "No network on")
        XCTAssertEqual(Wording.menuLine(tunnels: "", networks: []), "No tunnels yet")
        let n = try make(Self.up)
        _ = try n.add(name: "Home", profile: Self.opnsense)
        var r = n.reports[0]
        (r.state, r.whole, r.joined, r.inside) = ("up", true, ["10.88.3.64/26"], "10.88.3.64/26")
        XCTAssertEqual(Wording.vpnWhole(r).text, "Only 10.88.3.64/26 goes through the tunnel, because the server sent no other network.")
        XCTAssertTrue(Wording.vpnWhole(r).wrong)
        XCTAssertEqual(Wording.vpnWholeShort(r), "Needs a look in the window")
        r.routing.networks = ["10.40.1.0/24", "10.40.20.0/24", "9.9.9.9/32"]
        (r.joined, r.dns, r.dnsServers, r.routing.dns) = (["10.88.3.64/26", "10.40.1.0/24", "10.40.20.0/24", "9.9.9.9/32", "10.9.9.1/32"], "on", ["10.9.9.1"], .custom)
        XCTAssertEqual(Wording.vpnWhole(r).text, "10.40.1.0/24, 10.40.20.0/24 and 9.9.9.9 go through the tunnel. All other traffic goes straight to the internet. Names are asked at 10.9.9.1.")
        r.silentDNS = ["10.9.9.2"]
        XCTAssertTrue(Wording.vpnWhole(r).text.hasSuffix("Names are asked at 10.9.9.1. 10.9.9.2 doesn't answer, so it is left out for now."))
        XCTAssertFalse(Wording.vpnWhole(r).wrong)
        (r.silentDNS, r.hereDNS) = (nil, ["10.40.1.2"])
        XCTAssertTrue(Wording.vpnWhole(r).text.hasSuffix("Names are asked at 10.9.9.1. 10.40.1.2 is on the network that \(Self.here) is on, so it is left out."))
        r.dns = "here"
        XCTAssertTrue(Wording.vpnWhole(r).text.hasSuffix("10.40.1.2 is on the network that \(Self.here) is on, so \(Self.here) keeps its own DNS here."))
        XCTAssertFalse(Wording.vpnWhole(r).wrong)
        r.hereDNS = nil
        (r.dns, r.routing.servers) = ("no-answer", ["10.9.9.1"])
        XCTAssertTrue(Wording.vpnWhole(r).text.hasSuffix("10.9.9.1 doesn't answer through the tunnel, so \(Self.here) keeps its own DNS for now. The firewall there has to let UDP port 53 through, and the DNS server has to answer 10.88.3.64/26."))
        r.dns = "only-tcp"
        XCTAssertTrue(Wording.vpnWhole(r).text.hasSuffix("10.9.9.1 answers only over TCP, so \(Self.here) keeps its own DNS for now. The firewall there has to let UDP port 53 through too."))
        (r.dns, r.routing.full, r.joined) = (nil, true, ["0.0.0.0/0"])
        XCTAssertEqual(Wording.vpnWhole(r).text, "All traffic of \(Self.here) goes through Home.")
        XCTAssertTrue(Wording.vpnAllow(r).hasPrefix("All traffic"))
        (r.joined, r.wholeFailed) = (nil, true)
        XCTAssertTrue(Wording.vpnWhole(r).wrong)
        // It may be any OpenVPN server.
        for p: VPNProfile.Problem in [.notAProfile, .file("ca"), .noAuthority] { XCTAssertFalse(Wording.vpn(p).contains("OPNsense") || Wording.vpn(p).contains("firewall")) }
    }

    func testThePartsOfAProfileAreChanged() throws {
        let p = try VPNProfile(Self.opnsense)
        XCTAssertEqual(p.parts, .init(remote: p.remotes[0], asksPassword: true, certificate: true, authority: true, tlsKey: true, oldCompression: false))
        var e = VPNProfile.Edit()
        XCTAssertEqual(try p.with(e), p)
        e.certificate = false
        XCTAssertFalse(try p.with(e).text.contains("<key>"))
        XCTAssertThrowsError(try { e.asksPassword = false; return try p.with(e) }()) { XCTAssertEqual($0 as? VPNServer.Problem, .noCertificate) }
        e = .init()
        e.asksPassword = false
        e.identity = .init(certificate: Self.pem("CERTIFICATE").replacingOccurrences(of: "QUJD", with: "TkVX"), key: Self.pem("PRIVATE KEY").replacingOccurrences(of: "QUJD", with: "S0VZ"), authority: nil)
        e.authority = Self.pem("CERTIFICATE").replacingOccurrences(of: "QUJD", with: "Q0E=")
        e.tlsKey = Self.pem("OpenVPN Static key V1")
        (e.tlsUse, e.digest, e.oldCompression) = (.auth, "SHA256", true)
        let q = try p.with(e)
        for part in ["TkVX", "S0VZ", "Q0E=", "<tls-auth>", "key-direction \"1\"", "auth \"SHA256\"", "comp-lzo \"no\"", "verify-x509-name"] { XCTAssertTrue(q.text.contains(part), part) }
        for gone in ["QUJD\n-----END CERT", "<tls-crypt>", "auth-user-pass"] { XCTAssertFalse(q.text.contains(gone), gone) }
        e = .init()
        e.tlsKey = ""
        XCTAssertFalse(try q.with(e).text.contains("key-direction"))
        XCTAssertFalse(try q.with(e).parts.tlsKey)
        // A server that was known by its certificate is now known by its CA.
        var s = try VPNServer("vpn.example.com")
        s.fingerprint = Self.print
        e = .init()
        e.authority = Self.pem("CERTIFICATE")
        let r = try s.profile().with(e)
        XCTAssertNil(r.fingerprint)
        XCTAssertTrue(r.text.contains("remote-cert-tls"))

        // And through the list, which connects again only when it has to.
        let n = try make(Self.up)
        let id = try n.add(name: "Home", profile: Self.opnsense)
        try n.connect(id, user: "gian", password: Secret(Data("x".utf8)), keep: true)
        until("up") { n.reports[0].state == "up" }
        var routing = VPNRouting()
        routing.near = false
        try n.edit(id, name: "Home", parts: .init(), routing: routing)
        XCTAssertEqual(got("runs"), "run\n")
        XCTAssertEqual(n.reports[0].routing, routing)
        e.oldCompression = true
        try n.edit(id, name: "Home", parts: e)
        until("again") { self.got("runs") == "run\nrun\n" && n.reports[0].state == "up" }
        XCTAssertTrue(try n.parts(id).oldCompression)
        XCTAssertEqual(n.reports[0].routing, routing)
    }
    private func networksIn(_ s: String) -> String {
        let o = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
        return String(decoding: (try? JSONSerialization.data(withJSONObject: o?["networks"] ?? [])) ?? Data(), as: UTF8.self)
    }

    #if os(macOS)
    func testTheInstallerKeepsOutWhatWasSwapped() throws {
        let app = dir.appendingPathComponent("it's the app").path
        try "#!/bin/sh\n".write(toFile: app, atomically: true, encoding: .utf8)
        chmod(app, 0o755)
        let root = dir.appendingPathComponent("root").path
        try FileManager.default.createDirectory(atPath: root + "/Library/LaunchDaemons", withIntermediateDirectories: true)
        let d = VPNDevice(bundleID: "io.example.test", source: app, uid: getuid(), root: root)
        // Everything but launchd, which takes only root's.
        func run(_ s: String) throws -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", s.split(separator: "\n").filter { !$0.hasPrefix("launchctl") }.joined(separator: "\n")]
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }
        XCTAssertFalse(d.isInstalled)
        let script = try d.installScript()
        try "#!/bin/sh\necho other\n".write(toFile: app, atomically: true, encoding: .utf8)
        XCTAssertNotEqual(try run(script), 0)
        XCTAssertFalse(d.isInstalled)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root + "/Library/PrivilegedHelperTools"), [])
        chmod(app, 0o755)
        XCTAssertEqual(try run(d.installScript()), 0)
        XCTAssertTrue(d.isInstalled)
        // Another user's is not this one's.
        XCTAssertFalse(VPNDevice(bundleID: "io.example.test", source: app, uid: getuid() + 1, root: root).isInstalled)
        XCTAssertEqual(try run(d.removeScript), 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.program) || FileManager.default.fileExists(atPath: d.plist))
    }

    /// With a real launchd and a real device. Only where sudo asks nothing, as
    /// on GitHub's Macs: TUNNELS_REAL_DEVICE is the path of tunnels-device.
    func testARealDevice() throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["TUNNELS_REAL_DEVICE"] else { throw XCTSkip("only with TUNNELS_REAL_DEVICE") }
        let d = VPNDevice(bundleID: "io.github.k4but0s4n.tunnels.trial", source: source)
        func run(_ path: String, _ args: [String], _ more: [String: String] = [:], in at: String? = nil) throws -> Int32 {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = args
            p.environment = env.merging(more) { $1 }
            if let at { p.currentDirectoryURL = URL(fileURLWithPath: at) }
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        }
        defer { _ = try? run("/usr/bin/sudo", ["-n", "/bin/sh", "-c", d.removeScript]) }
        XCTAssertEqual(try run("/usr/bin/sudo", ["-n", "/bin/sh", "-c", d.installScript()]), 0)
        XCTAssertTrue(d.isInstalled)
        let network = URL(fileURLWithPath: #filePath).appendingPathComponent("../../../network").standardizedFileURL.path
        XCTAssertEqual(try run("/usr/bin/env", ["go", "test", "-count=1", "-v", "-run", "WholeNetwork", "."], ["TUNNELS_DEVICE_SOCKET": d.socket, "TUNNELS_DEVICE_NAME": d.program, "CGO_ENABLED": "0"], in: network), 0)
        XCTAssertEqual(try run("/usr/bin/sudo", ["-n", "/bin/sh", "-c", d.removeScript]), 0)
        XCTAssertFalse(d.isInstalled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.program))
    }
    #endif

    func testOverTheControlSocket() throws {
        let n = try make(Self.up)
        func ask(_ c: String, _ change: VPNNetworks.Change) throws -> ControlResponse {
            var r = ControlRequest(command: "vpn-" + c)
            r.vpn = change
            XCTAssertTrue(VPNNetworks.commands.contains(r.command))
            let e = try JSONEncoder().encode(n.handle(JSONDecoder().decode(ControlRequest.self, from: JSONEncoder().encode(r))))
            return try JSONDecoder().decode(ControlResponse.self, from: e)
        }
        let id = try ask("add", .init(name: "Home", profile: Self.opnsense)).vpn![0].id
        XCTAssertEqual(try ask("add-service", .init(id: id, service: elastic)).vpn![0].services[0].service, elastic)
        let no = try ask("connect", .init(id: id, user: "gian"))
        XCTAssertFalse(no.ok)
        XCTAssertEqual(no.message, Wording.vpn(VPNNetworks.Problem.needsLogin))
        XCTAssertTrue(try ask("connect", .init(id: id, user: "gian", password: "x")).ok)
        until("up") { n.reports[0].state == "up" }
        var r = VPNRouting()
        r.full = true
        XCTAssertTrue(try ask("route", .init(id: id, routing: r)).vpn![0].routing.full)
        XCTAssertFalse(try ask("whole", .init(id: id, whole: true)).ok)
        XCTAssertTrue(try ask("remove", .init(id: id)).vpn!.isEmpty)
    }
}
