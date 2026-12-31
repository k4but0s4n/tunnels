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
        XCTAssertTrue(try ask("remove", .init(id: id)).vpn!.isEmpty)
    }
}
