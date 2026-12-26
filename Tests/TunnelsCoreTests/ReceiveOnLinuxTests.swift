import XCTest
import Foundation
@testable import TunnelsCore

/// The receiving side as the Linux service has it: the identity in a file,
/// and the commands over the control socket.
final class ReceiveOnLinuxTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-receive-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func mode(_ path: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]) as? NSNumber)?.intValue ?? -1 }
    private let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI" + String(repeating: "A", count: 43)

    // MARK: The identity's file

    func testTheIdentityIsKeptForItsUserAlone() throws {
        let s = FileIdentityStore(directory: dir)
        XCTAssertNil(try s.load())
        let a = try s.create()
        XCTAssertEqual(try s.load(), a)
        XCTAssertEqual(mode(s.url.path), 0o600)
        XCTAssertEqual(mode(s.url.deletingLastPathComponent().path), 0o700)
        let b = try s.create()
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(try FileIdentityStore(directory: dir).load(), b)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: s.url.deletingLastPathComponent().path), ["receiver.key"])
        try s.remove()
        XCTAssertNil(try s.load())
    }

    func testAnIdentityThatIsNotPrivateOrDamagedIsAnErrorAndNeverReplaced() throws {
        let s = FileIdentityStore(directory: dir), path = s.url.path
        _ = try s.create()
        let good = try Data(contentsOf: s.url)
        for m in [0o640, 0o604, 0o660] {
            try FileManager.default.setAttributes([.posixPermissions: m], ofItemAtPath: path)
            XCTAssertThrowsError(try s.load()) { XCTAssertEqual($0 as? FileIdentityStore.Problem, .notPrivate) }
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        for bad in ["", "AAAA\n", String(repeating: "A", count: 400)] {
            let f = try FileHandle(forWritingTo: s.url)
            try f.truncate(atOffset: 0)
            try f.write(contentsOf: Data(bad.utf8))
            try f.close()
            XCTAssertThrowsError(try s.load()) { XCTAssertEqual($0 as? FileIdentityStore.Problem, .damaged) }
        }
        // A link to a file that is fine is not fine.
        let other = dir.appendingPathComponent("other")
        try good.write(to: other)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: other.path)
        try FileManager.default.removeItem(at: s.url)
        try FileManager.default.createSymbolicLink(at: s.url, withDestinationURL: other)
        XCTAssertThrowsError(try s.load())

        let i = Incoming(program: "/nonexistent", identities: s, macName: "here", directory: dir)
        let r = i.handle(ControlRequest(command: "incoming-on"))
        XCTAssertFalse(r.ok)
        XCTAssertEqual(r.message, Wording.incoming(.identity))
    }

    // MARK: Both directions in one file

    func testReceivingLeavesTheConnectionsOutAlone() throws {
        let store = ConnectStore(url: dir.appendingPathComponent("connect.json"))
        let i = Incoming(program: "/nonexistent", identities: MemoryIdentities(), macName: "here", directory: dir)
        // Another program, such as `tunnels connect pair`, writes meanwhile.
        let out = ConnectFile.PairedMac(id: UUID(), name: "there", host: "192.0.2.1", port: 8443, hostKey: key, pairedAt: Date(timeIntervalSince1970: 1), services: [])
        try store.change { $0.macs.append(out) }
        try i.setAddress("127.0.0.1", port: 9000)
        var f = try store.load()
        XCTAssertEqual(f.macs, [out])
        XCTAssertEqual(f.incoming.port, 9000)
        try store.change { $0.macs = [] }
        try i.setAddress("127.0.0.1", port: 9001)
        f = try store.load()
        XCTAssertEqual(f.macs, [], "one that was forgotten does not come back")
    }

    /// What another computer lets this one use is not this one's to pass on.
    func testServicesDoNotRunOnIntoEachOther() throws {
        let store = ConnectStore(url: dir.appendingPathComponent("connect.json"))
        let web = ConnectService(name: "Web", host: "127.0.0.1", port: 3000), there = ConnectService(name: "SSH", host: "127.0.0.1", port: 22)
        let id = UUID(), used = UUID()
        try store.change { f in
            f.macs = [.init(id: id, name: "studio", host: "192.0.2.1", port: 8443, hostKey: key, pairedAt: Date(timeIntervalSince1970: 1), services: [.init(service: web, localPort: 0)])]
            f.incoming.computers = [.init(id: used, name: "attic", key: key, fingerprint: "SHA256:x", system: "linux", pairedAt: Date(timeIntervalSince1970: 1), services: [.init(service: there, localPort: 2223)])]
        }
        let p = Pairing(directory: dir)
        for host in ["127.0.0.1", "localhost", "LOCALHOST.", "127.1", "0.0.0.0", "0x7f.1", "::1", "::", "::ffff:127.0.0.1"] {
            let loop = ConnectService(name: "Loop", host: host, port: 2223)
            XCTAssertThrowsError(try p.setOffered(loop, true, to: id)) { XCTAssertEqual($0 as? Pairing.Problem, .leads(port: 2223, to: "attic")) }
            XCTAssertThrowsError(try p.offer([web, loop], to: id))
        }
        XCTAssertEqual(try store.load().macs[0].services.map(\.service), [web])
        // Port 2223 of another machine is another one.
        try p.setOffered(ConnectService(name: "Far", host: "192.0.2.9", port: 2223), true, to: id)

        // And the other way round: no port opens where others go.
        let i = Incoming(program: "/nonexistent", identities: MemoryIdentities(), macName: "here", directory: dir)
        XCTAssertThrowsError(try i.allow(there, of: used, at: 3000)) { XCTAssertEqual($0 as? Incoming.Problem, .badPorts) }
        try p.setOffered(web, false, to: id)
        XCTAssertThrowsError(try i.allow(there, of: used, at: 3000), "off is not gone")
        try p.dropOff(web, to: id)
        try i.allow(there, of: used, at: 3000)
        XCTAssertEqual(i.snapshot.leads(web), "attic")
    }

    /// Another program changed the list since this one looked at it.
    func testAServiceThatWasTurnedOffDoesNotComeBack() throws {
        let store = ConnectStore(url: dir.appendingPathComponent("connect.json")), p = Pairing(directory: dir), id = UUID()
        let web = ConnectService(name: "Web", host: "127.0.0.1", port: 3000), far = ConnectService(name: "Far", host: "192.0.2.9", port: 80)
        try store.change { $0.macs = [.init(id: id, name: "studio", host: "192.0.2.1", port: 8443, hostKey: key, pairedAt: Date(timeIntervalSince1970: 1),
                                            services: [.init(service: .ssh, localPort: 2223), .init(service: web, localPort: 3001)])] }
        try p.setOffered(web, false, to: id)
        try p.offer([far], to: id)
        var m = try store.load().macs[0]
        XCTAssertEqual(m.services, [.init(service: .ssh, localPort: 2223), .init(service: far, localPort: 0)])
        XCTAssertEqual(m.off, [web])
        XCTAssertThrowsError(try p.offer([ConnectService(name: "far", host: "127.0.0.1", port: 81)], to: id)) { XCTAssertEqual($0 as? Pairing.Problem, .nameTaken("far")) }
        try p.offer(dropping: ["WEB", "far"], to: id)
        m = try store.load().macs[0]
        XCTAssertEqual(m.services.map(\.service), [.ssh])
        XCTAssertNil(m.off)
        let many = (0..<ConnectService.most).map { ConnectService(name: "S\($0)", host: "127.0.0.1", port: 4000 + $0) }
        XCTAssertThrowsError(try p.offer(many, to: id)) { XCTAssertEqual($0 as? Pairing.Problem, .tooMany) }
        XCTAssertEqual(try store.load().macs[0], m)
    }

    func testWhatIsThisComputer() {
        func local(_ h: String) -> Bool { ConnectService(name: "a", host: h, port: 1).isLocal }
        for h in ["127.0.0.2", "a.localhost", "0", "::ffff:0.0.0.0"] { XCTAssertTrue(local(h), h) }
        for h in ["192.0.2.1", "10.1", "localhost.example.com", "127.example.com", "::2", "fe80::1", "::ffff:10.0.0.1", "studio"] { XCTAssertFalse(local(h), h) }
    }

    /// Every login counts, the one that a pairing makes too.
    func testPairingIsCountedWithTheOtherLogins() throws {
        let c = Connector(directory: dir, supervisor: Supervisor())
        func ask(_ host: String) -> ControlResponse {
            c.handle(ControlRequest(command: "connect-login", tunnel: Tunnel(name: "", host: host, port: 8443, user: "pair", keyPath: "", forwards: [])))
        }
        for (host, limit) in [("203.0.113.5", 3), ("192.168.1.5", 10)] {
            for n in 0..<limit { XCTAssertTrue(ask(host).ok, "\(host) \(n)") }
            let r = ask(host)
            XCTAssertFalse(r.ok)
            XCTAssertTrue(r.message?.contains("\(limit) logins") == true, r.message ?? "")
        }
        XCTAssertFalse(c.handle(ControlRequest(command: "connect-login")).ok)
    }

    /// The person compares a fingerprint, and the key is what gets in.
    func testAReceiverThatNamesAnotherFingerprint() throws {
        let program = dir.appendingPathComponent("receiver").path
        try """
        #!/bin/sh
        read -r a
        echo '{"event":"listening","version":1,"address":"127.0.0.1:8443","hostKey":"\(key)"}'
        while read -r l; do case $l in *nvite*)
        echo '{"event":"invited"}'
        echo '{"event":"pairing","request":1,"key":"\(key)","fingerprint":"SHA256:\(String(repeating: "A", count: 43))","name":"n","system":"linux","services":[]}' ;;
        esac; done
        """.write(toFile: program, atomically: true, encoding: .utf8)
        chmod(program, 0o700)
        let i = Incoming(program: program, identities: MemoryIdentities(), macName: "here", directory: dir)
        defer { i.shutdown() }
        try i.turnOn()
        waitUntil(5, "listening") { if case .listening = i.snapshot.receiver { return true }; return false }
        _ = try i.invite(host: "192.0.2.7")
        waitUntil(5, "a word about it") { i.snapshot.problem == Wording.wrongFingerprint }
        XCTAssertNil(i.snapshot.asking)
    }

    /// It gets the identity: never one that another user can change.
    func testOnlyAReceiverThatIsOurs() throws {
        let bin = dir.appendingPathComponent("bin"), p = bin.appendingPathComponent("tunnels-receiver").path
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try "x".write(toFile: p, atomically: true, encoding: .utf8)
        chmod(bin.path, 0o755)
        chmod(p, 0o644)
        XCTAssertFalse(Receiver.isOurs(p), "not a program")
        chmod(p, 0o755)
        XCTAssertTrue(Receiver.isOurs(p))
        chmod(p, 0o757)
        XCTAssertFalse(Receiver.isOurs(p))
        chmod(p, 0o755)
        chmod(bin.path, 0o777)
        XCTAssertFalse(Receiver.isOurs(p))
    }

    func testTheEndOfAKeyComesFromTheOtherScreen() {
        let f = "SHA256:" + String((0..<43).map { Character(UnicodeScalar(UInt8(65 + $0 % 26))) }), k = HostKeys.withoutEnd(f)
        XCTAssertEqual(k.end, String(f.suffix(4)))
        XCTAssertTrue(k.shown.hasSuffix("KLM? ???"), k.shown)
        XCTAssertEqual(k.shown.count, HostKeys.grouped(f).count)
    }

    // MARK: The commands

    func testCommands() throws {
        let i = Incoming(program: "/nonexistent", identities: MemoryIdentities(), macName: "here", directory: dir)
        func send(_ c: String, _ change: Incoming.Change? = nil) throws -> ControlResponse {
            var r = ControlRequest(command: "incoming-" + c)
            r.incoming = change
            // As it goes over the socket.
            let sent = try JSONDecoder().decode(ControlRequest.self, from: JSONEncoder().encode(r))
            return try JSONDecoder().decode(ControlResponse.self, from: JSONEncoder().encode(i.handle(sent)))
        }
        XCTAssertEqual(try send("status").incoming?.now, i.snapshot)
        XCTAssertFalse(try send("status").incoming!.now.on, "off until it is turned on")
        XCTAssertFalse(try send("nonsense").ok)

        // Every network takes a second yes.
        XCTAssertFalse(try send("address", .init(address: "0.0.0.0", port: 8443)).ok)
        XCTAssertFalse(try send("address", .init(address: "example.com", port: 8443)).ok)
        XCTAssertFalse(try send("address", .init(port: 8443)).ok)
        XCTAssertEqual(i.snapshot.address, "127.0.0.1")
        XCTAssertTrue(try send("address", .init(address: "192.0.2.7", port: 8444)).ok)
        XCTAssertEqual(try send("status").incoming?.now.address, "192.0.2.7")

        // Without a receiver nothing is invited, and what needs a name gets no guess.
        let r = try send("invite", .init(address: "192.0.2.7"))
        XCTAssertFalse(r.ok)
        XCTAssertNil(r.invitation)
        XCTAssertFalse(try send("invite", .init(address: "-oProxyCommand=x")).ok)
        for c in ["approve", "refuse", "revoke", "allow", "rename", "invite", "address"] { XCTAssertFalse(try send(c).ok, c) }
        XCTAssertFalse(try send("revoke", .init(id: UUID())).ok)

        XCTAssertTrue(try send("on").ok)
        XCTAssertEqual(try send("activity").incoming?.activity?.contains { $0.kind == .turnedOn }, true)
        XCTAssertNil(try send("status").incoming?.activity)
        XCTAssertTrue(try send("off").ok)
        XCTAssertFalse(i.snapshot.on)
        XCTAssertFalse(i.handle(ControlRequest(command: "connect-devices")).ok)
    }

    func testAReportSurvivesTheSocket() throws {
        var s = Incoming.Snapshot()
        let id = UUID()
        s.receiver = .waiting(until: Date(timeIntervalSince1970: 5), problem: "x")
        s.connected = [id]
        s.services = [id: [2223: .available(ssh: true), 5433: .refused(reason: "port-in-use")]]
        s.offers = [id: [.ssh]]
        s.asking = PairingRequest(id: 7, key: key, fingerprint: "SHA256:x", name: "n", system: "linux", services: [.ssh])
        let r = Incoming.Report(now: s, suggested: [2223])
        XCTAssertEqual(try JSONDecoder().decode(Incoming.Report.self, from: JSONEncoder().encode(r)), r)
    }

    /// Whoever drives an AI agent must approve by hand.
    func testAgentsCannotReachIt() throws {
        let mcp = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/tunnels-cli/MCP.swift")
        let s = try String(contentsOf: mcp, encoding: .utf8)
        XCTAssertFalse(s.contains("incoming-"))
        XCTAssertFalse(s.contains("connect-"))
    }

    // MARK: Networks and firewalls

    func testTheRangeOfANetwork() {
        XCTAssertEqual(LocalNetwork(interface: "a", address: "192.168.1.20", bits: 24).range, "192.168.1.0/24")
        XCTAssertEqual(LocalNetwork(interface: "a", address: "10.20.30.40", bits: 8).range, "10.0.0.0/8")
        XCTAssertEqual(LocalNetwork(interface: "a", address: "172.16.77.5", bits: 20).range, "172.16.64.0/20")
        XCTAssertEqual(LocalNetwork(interface: "a", address: "100.64.0.9", bits: 32).range, "100.64.0.9/32")
        XCTAssertEqual(LocalNetwork(interface: "a", address: "1.2.3.4", bits: 0).range, "0.0.0.0/0")
        for n in LocalNetwork.list() { XCTAssertTrue((1...32).contains(n.bits), "\(n)") }
    }

    func testAFirewallIsOnlyNamedWhenItIsOn() throws {
        XCTAssertNil(Firewall.on(root: dir.path))
        let ufw = dir.appendingPathComponent("etc/ufw")
        try FileManager.default.createDirectory(at: ufw, withIntermediateDirectories: true)
        let conf = ufw.appendingPathComponent("ufw.conf")
        try Data("# ENABLED=yes\nENABLED=no\n".utf8).write(to: conf)
        XCTAssertNil(Firewall.on(root: dir.path))
        try Data("# comment\nENABLED=yes\nLOGLEVEL=low\n".utf8).write(to: conf)
        XCTAssertEqual(Firewall.on(root: dir.path), .ufw)
        XCTAssertEqual(Firewall.ufw.command(from: "192.168.1.0/24", port: 8443), "sudo ufw allow proto tcp from 192.168.1.0/24 to any port 8443")
        try FileManager.default.removeItem(at: conf)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("run/firewalld"), withIntermediateDirectories: true)
        XCTAssertEqual(Firewall.on(root: dir.path), .firewalld)
    }
}
