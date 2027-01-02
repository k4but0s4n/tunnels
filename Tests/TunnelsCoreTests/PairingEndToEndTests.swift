import XCTest
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif
@testable import TunnelsCore

/// Keeps the identity in memory, in place of the Keychain.
final class MemoryIdentities: ReceiverIdentityStore {
    var identity: ReceiverIdentity?
    var broken = false
    struct Locked: Error {}
    func load() throws -> ReceiverIdentity? { if broken { throw Locked() }; return identity }
    func create() throws -> ReceiverIdentity {
        if broken { throw Locked() }
        identity = ReceiverIdentity(seed: Secret.random(32).bytes, publicKey: nil)
        return identity!
    }
    func remove() { identity = nil }
}

/// Both sides of a pairing: `Incoming` with the real receiver, and `Pairing`
/// with the real ssh. Needs TUNNELS_RECEIVER, like ReceiverEndToEndTests.
final class PairingEndToEndTests: XCTestCase {
    var mac: URL!, linux: URL!
    var identities = MemoryIdentities()
    var incoming: Incoming!
    var port = 0
    var program = ""

    override func setUpWithError() throws {
        guard let p = ProcessInfo.processInfo.environment["TUNNELS_RECEIVER"], !p.isEmpty else {
            throw XCTSkip("Set TUNNELS_RECEIVER to the built receiver to run this")
        }
        program = p
        let base = URL(fileURLWithPath: "/tmp/tunnels-pair-\(UUID().uuidString.prefix(8))")
        mac = base.appendingPathComponent("mac")
        linux = base.appendingPathComponent("linux")
        for d in [mac!, linux!] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        let l = try ControlLikeListener()
        port = l.port
        l.close()
        make()
        try incoming.setAddress("127.0.0.1", port: port)
    }

    override func tearDown() {
        incoming?.shutdown()
        if let mac { try? FileManager.default.removeItem(at: mac.deletingLastPathComponent()) }
    }

    func make() {
        var timing = Receiver.Timing()
        timing.waits = Backoff(steps: [0.1])
        incoming = Incoming(program: program, identities: identities, macName: "My Mac", directory: mac, timing: timing)
    }

    var isListening: Bool { if case .listening = incoming.snapshot.receiver { return true }; return false }

    func on() throws {
        try incoming.turnOn()
        waitUntil(5, "listening") { isListening }
    }

    /// Pairs on another thread, as the other computer would.
    final class Attempt {
        let lock = NSLock()
        private var _result: Result<ConnectFile.PairedMac, Error>?, _fingerprint: String?
        var result: Result<ConnectFile.PairedMac, Error>? { lock.withLock { _result } }
        var fingerprint: String? { lock.withLock { _fingerprint } }
        var problem: Pairing.Problem? { if case .failure(let e)? = result { return e as? Pairing.Problem }; return nil }
        var paired: ConnectFile.PairedMac? { try? result?.get() }
        init(_ i: Invitation, in dir: URL, name: String = "omarchy", services: [ConnectService] = [.ssh]) {
            Thread {
                let r = Result { try Pairing(directory: dir, builder: SSHCommandBuilder(appleKeychain: false))
                    .pair(with: i, name: name, services: services, mayLogIn: { _ in nil }) { f in self.lock.withLock { self._fingerprint = f } } }
                self.lock.withLock { self._result = r }
            }.start()
        }
    }

    func pair(name: String = "omarchy", port local: Int = 2223) throws -> ConnectFile.PairedMac {
        let a = Attempt(try incoming.invite(host: "127.0.0.1"), in: linux, name: name)
        waitUntil(10, "the question") { incoming.snapshot.asking != nil }
        try incoming.approve(incoming.snapshot.asking!, ports: [local])
        waitUntil(10, "paired") { a.result != nil }
        waitUntil(5, "saved") { incoming.snapshot.asking == nil }
        return try XCTUnwrap(a.result).get()
    }

    func files(_ d: URL) -> [String] {
        ((try? FileManager.default.subpathsOfDirectory(atPath: d.path)) ?? []).sorted()
    }

    /// Everything both sides have on disk.
    func everything() -> String {
        [mac!, linux!].flatMap { d in files(d).map { d.appendingPathComponent($0) } }
            .filter { !$0.path.hasSuffix(".key") }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
    }

    func connector(_ m: ConnectFile.PairedMac) throws -> Tunnel { try Pairing(directory: linux).tunnel(to: m) }

    func supervisor() -> Supervisor {
        var p = Policy()
        p.backoff = Backoff(steps: [0.2])
        p.maxPrivateLoginAttempts = 1000
        return Supervisor(policy: p, builder: SSHCommandBuilder(appleKeychain: false))
    }

    // MARK: It works

    func testPairApproveConnectAndRevoke() throws {
        try on()
        let i = try incoming.invite(host: "127.0.0.1")
        XCTAssertNotNil(incoming.snapshot.invitedUntil)
        let services = [ConnectService.ssh, ConnectService(name: "Web preview", host: "localhost", port: 3000)]
        let a = Attempt(i, in: linux, services: services)
        waitUntil(10, "the question") { incoming.snapshot.asking != nil && a.fingerprint != nil }
        let asking = incoming.snapshot.asking!
        XCTAssertEqual(asking.fingerprint, a.fingerprint, "both screens show the same key")
        XCTAssertEqual(asking.name, "omarchy")
        XCTAssertEqual(asking.services, services)
        XCTAssertNil(incoming.snapshot.invitedUntil)
        XCTAssertEqual(incoming.snapshot.computers, [], "it was let in before the answer")
        try incoming.approve(asking, name: "My VM", ports: [2223, 0])
        waitUntil(10, "paired") { a.result != nil && incoming.snapshot.computers.count == 1 }
        let paired = try XCTUnwrap(a.result).get()
        XCTAssertEqual(paired.name, "My Mac")
        XCTAssertEqual(paired.services.map(\.localPort), [2223, 0])
        let c = incoming.snapshot.computers[0]
        XCTAssertEqual(c.name, "My VM")
        XCTAssertEqual(c.services, [.init(service: .ssh, localPort: 2223)])
        XCTAssertEqual(try ConnectStore(url: mac.appendingPathComponent("connect.json")).load().incoming.computers.map(\.id), [c.id])
        let keyFile = Pairing(directory: linux).keyPath(paired.id)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: keyFile)[.posixPermissions] as? Int, 0o600)

        // The new key logs in, also after the app starts again.
        let sup = supervisor()
        defer { sup.shutdown() }
        let t = try connector(paired)
        sup.apply([t])
        waitUntil(10, "connected") { incoming.snapshot.connected == [c.id] }
        incoming.shutdown()
        make()
        XCTAssertFalse(isListening)
        try incoming.startIfOn()
        waitUntil(10, "connected again") { incoming.snapshot.connected == [c.id] }

        let at = Date()
        try incoming.revoke(c.id)
        waitUntil(1, "cut off") { if case .up = sup.info(t.id)?.state { return false }; return true }
        XCTAssertLessThan(Date().timeIntervalSince(at), 1, "a revoked computer has to be cut off within a second")
        waitUntil(5, "stopped") { if case .failed = sup.info(t.id)?.state { return true }; return false }
        XCTAssertEqual(incoming.snapshot.connected, [])
        XCTAssertEqual(try ConnectStore(url: mac.appendingPathComponent("connect.json")).load().incoming.computers, [])

        // Nothing secret was written down anywhere.
        incoming.shutdown()
        let all = everything()
        XCTAssertTrue(all.contains("omarchy") && all.contains("approved") && all.contains("revoked"))
        for (what, bytes) in [("token", i.token.bytes), ("identity", identities.identity!.seed.bytes)] {
            XCTAssertFalse(all.contains(bytes.base64EncodedString()) || all.contains(bytes.map { String(format: "%02x", $0) }.joined()), what)
        }
        XCTAssertFalse(all.contains("tunnels1-") || all.contains("PRIVATE KEY"))
    }

    /// The owner sees how a computer encrypts, and can keep out one that
    /// only does it in the classical way.
    func testPostQuantumCanBeRequired() throws {
        try on()
        let t = try connector(try pair()), sup = supervisor()
        defer { sup.shutdown() }
        sup.apply([t])
        waitUntil(10, "connected") { !incoming.snapshot.connected.isEmpty }
        let c = incoming.snapshot.computers[0]
        let good = KeyExchange(try XCTUnwrap(incoming.snapshot.exchanges?[c.id])) == .standard
        XCTAssertEqual(incoming.snapshot.encryptionNote(c) == nil, good)
        try incoming.requirePostQuantum(c.id, true)
        XCTAssertEqual(try ConnectStore(url: mac.appendingPathComponent("connect.json")).load().incoming.computers[0].postQuantum, true)
        if good {
            sleep(1)
            XCTAssertEqual(incoming.snapshot.connected, [c.id])
        } else {
            waitUntil(5, "kept out") { incoming.snapshot.connected.isEmpty && incoming.snapshot.tooWeak == [c.id] }
            waitUntil(10, "refused") { incoming.activity.contains { $0.kind == .loginRefused && $0.reason == "encryption" && $0.computer == c.name } }
            XCTAssertEqual(incoming.snapshot.connected, [])
            XCTAssertTrue(incoming.snapshot.encryptionNote(incoming.snapshot.computers[0])?.contains("kept out") == true)
        }
        try incoming.requirePostQuantum(c.id, false)
        waitUntil(10, "back") { incoming.snapshot.connected == [c.id] }
        XCTAssertNil(incoming.snapshot.computers[0].postQuantum)
        XCTAssertThrowsError(try incoming.requirePostQuantum(UUID(), true))
    }

    /// From start to end: a program on the Mac reaches a service on the
    /// other computer, and only the one that was approved.
    func testAnApprovedServiceIsReachedUntilItIsRevoked() throws {
        let service = try EchoService(greeting: "SSH-2.0-test\r\n"), other = try EchoService(greeting: "other")
        defer { service.close(); other.close() }
        let ports = try (0..<2).map { _ in let l = try ControlLikeListener(); defer { l.close() }; return l.port }
        try on()
        let a = Attempt(try incoming.invite(host: "127.0.0.1"), in: linux, services: [
            ConnectService(name: "SSH", host: "127.0.0.1", port: service.port), ConnectService(name: "Other", host: "127.0.0.1", port: other.port),
            ConnectService(name: "Nothing", host: "127.0.0.1", port: 1)])
        waitUntil(10, "the question") { incoming.snapshot.asking != nil }
        try incoming.approve(incoming.snapshot.asking!, ports: [ports[0], 0, ports[1]])
        waitUntil(10, "paired") { a.result != nil && incoming.snapshot.computers.count == 1 }
        let c = incoming.snapshot.computers[0], t = try connector(try XCTUnwrap(a.paired))
        XCTAssertEqual(t.forwards.map(\.listenPort), ports)
        let sup = supervisor()
        defer { sup.shutdown() }
        sup.apply([t])
        waitUntil(10, "the services") { incoming.snapshot.services[c.id] == [ports[0]: .available(ssh: true), ports[1]: .unreachable] }
        XCTAssertEqual(EchoService.ask(ports[0], "hello"), "SSH-2.0-test\r\nhello")
        XCTAssertEqual(EchoService.ask(ports[1], "hello"), "")

        // The connector asks for more than was approved.
        var greedy = t
        greedy.forwards[1].targetPort = other.port
        greedy.forwards[1].listenPort = try { let l = try ControlLikeListener(); defer { l.close() }; return l.port }()
        sup.apply([greedy])
        waitUntil(10, "refused") { incoming.activity.contains { $0.kind == .portRefused && $0.reason == "port-not-approved" && $0.computer == "omarchy" } }
        XCTAssertNil(EchoService.ask(greedy.forwards[1].listenPort, "hello"))
        sup.apply([t])
        waitUntil(10, "back") { EchoService.ask(ports[0], "hello") == "SSH-2.0-test\r\nhello" }

        let at = Date()
        try incoming.revoke(c.id)
        waitUntil(1, "closed") { EchoService.ask(ports[0], "hello") == nil }
        XCTAssertLessThan(Date().timeIntervalSince(at), 1)
        XCTAssertNil(incoming.snapshot.services[c.id])
        XCTAssertEqual(other.visits, 0)
    }

    func testAPortInUseIsSaid() throws {
        let taken = try ControlLikeListener()
        defer { taken.close() }
        try on()
        let t = try connector(try pair(port: taken.port)), sup = supervisor()
        defer { sup.shutdown() }
        sup.apply([t])
        waitUntil(10, "said") { incoming.activity.contains { $0.kind == .portRefused && $0.reason == "port-in-use" && $0.port == taken.port } }
    }

    /// `tunnelsd`'s side: the manager with the tunnels, and the connector.
    final class Daemon {
        let sup: Supervisor, manager: TunnelManager, connector: Connector
        init(_ dir: URL, _ sup: Supervisor) {
            self.sup = sup
            manager = TunnelManager(store: TunnelStore(url: dir.appendingPathComponent("tunnels.json")), supervisor: sup)
            connector = Connector(directory: dir, supervisor: sup)
            let m = manager, c = connector
            manager.others = { [weak c] in c?.tunnels ?? [] }
            connector.onChange = { [weak m] in m?.applyAll() }
            manager.start()
        }
        func status(_ i: Int = 0) -> ConnectStatus? {
            let all = connector.handle(ControlRequest(command: "connect-status")).connect ?? []
            return i < all.count ? all[i] : nil
        }
    }

    func free() throws -> Int { let l = try ControlLikeListener(); defer { l.close() }; return l.port }

    /// The setup of one computer reaches the other over the connection that
    /// is there, in both directions, large ones too, and into no log.
    func testTheSetupGoesOverTheConnection() throws {
        incoming.sharesSetup = true
        try on()
        let a = Attempt(try incoming.invite(host: "127.0.0.1"), in: linux, services: [.ssh])
        waitUntil(10, "the question") { incoming.snapshot.asking != nil }
        try incoming.approve(incoming.snapshot.asking!, ports: [free()])
        waitUntil(10, "paired") { a.result != nil && incoming.snapshot.computers.count == 1 }
        let c = incoming.snapshot.computers[0].id, m = try XCTUnwrap(a.paired).id, d = Daemon(linux, supervisor())
        defer { d.sup.shutdown() }
        let q = DispatchQueue(label: "test")
        var here: [Snippet] = [], there: [Snippet] = []
        func make(_ name: String, _ dir: URL, _ get: @escaping () -> [Snippet], _ set: @escaping ([Snippet]) -> Void, _ send: @escaping (UUID, [Data]) -> Bool) -> SetupSync {
            SetupSync(store: SetupStore(url: dir.appendingPathComponent("setup.json")), here: .init(name: name, system: "Mac", read: { (get().compactMap { SetupItem($0) }, []) }, put: { take in
                var l = get()
                for (k, i) in take {
                    l.removeAll { "snippet:" + $0.id.uuidString == k }
                    if case .snippet(let s)? = i?.value { l.append(s) }
                }
                set(l)
                return true
            }, look: { _, _ in false }, keys: SetupKeys { _ in nil }, portUser: { _ in nil }), send: send)
        }
        let one = make("My Mac", mac, { here }, { here = $0 }) { [incoming] in incoming!.sendSetup($1, to: $0) }
        let two = make("omarchy", linux, { there }, { there = $0 }) { d.connector.sendSetup($1, to: $0) }
        incoming.onSetupPart = { id, p in q.async { one.got(p, from: id, name: "omarchy") } }
        d.connector.onSetupPart = { id, p in q.async { two.got(p, from: id, name: "My Mac") } }
        d.connector.onSetupReady = { id in q.async { two.linked(id, name: "My Mac") } }
        d.connector.reload()
        d.sup.reconnect(m)
        // About 900 KB, far more than any buffer on the way.
        q.sync { here = (0..<60).map { Snippet(name: "S\($0)", command: "echo " + String(repeating: "x", count: 15_000)) } }
        waitUntil(15, "hello") { q.sync { one.isLinked(c) } }
        q.sync { one.turnOn(c, name: "omarchy") }
        waitUntil(15, "asked") { q.sync { two.arrivals[m]?.count == 60 } }
        q.sync { two.turnOn(m, name: "My Mac", adding: two.arrivals[m]!, asked: two.arrivals[m]!) }
        waitUntil(15, "in step") { q.sync { one.status(c) == .inStep && two.status(m) == .inStep } }
        q.sync { there[0].name = "Changed"; two.changedHere() }
        waitUntil(15, "back") { q.sync { here.contains { $0.name == "Changed" } } }
        XCTAssertFalse((d.sup.info(m)?.log ?? []).contains { $0.contains("\"setup\":\"") }, "in the log")
        XCTAssertEqual(d.sup.info(m)?.state.isUp, true)
        // It starts again: both know at once where they were.
        incoming.shutdown()
        q.sync { one.unlinked(c); two.unlinked(m) }
        try incoming.startIfOn()
        waitUntil(20, "again") { q.sync { one.status(c) == .inStep && two.status(m) == .inStep } }
    }

    /// With a computer whose Tunnels can't do it, nothing is sent at all.
    func testNoSetupWithAnOlderTunnels() throws {
        try on()
        let a = Attempt(try incoming.invite(host: "127.0.0.1"), in: linux, services: [.ssh])
        waitUntil(10, "the question") { incoming.snapshot.asking != nil }
        try incoming.approve(incoming.snapshot.asking!, ports: [free()])
        waitUntil(10, "paired") { a.result != nil }
        let d = Daemon(linux, supervisor())
        defer { d.sup.shutdown() }
        var ready = false
        d.connector.onSetupReady = { _ in ready = true }
        d.connector.reload()
        waitUntil(10, "connected") { !incoming.snapshot.connected.isEmpty }
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(ready)
    }

    func testTheServiceKeepsUpWithBothSides() throws {
        let ssh = try EchoService(greeting: "SSH-2.0-a\r\n"), web = try EchoService(greeting: "web:")
        defer { ssh.close(); web.close() }
        let ports = try (0..<3).map { _ in try free() }
        let one = ConnectService(name: "SSH", host: "127.0.0.1", port: ssh.port), two = ConnectService(name: "Web", host: "127.0.0.1", port: web.port)
        try on()
        let a = Attempt(try incoming.invite(host: "127.0.0.1"), in: linux, services: [one])
        waitUntil(10, "the question") { incoming.snapshot.asking != nil }
        try incoming.approve(incoming.snapshot.asking!, ports: [ports[0]])
        waitUntil(10, "paired") { a.result != nil && incoming.snapshot.computers.count == 1 }
        let c = incoming.snapshot.computers[0].id, m = try XCTUnwrap(a.paired).id
        var d = Daemon(linux, supervisor())
        waitUntil(10, "reached") { EchoService.ask(ports[0], "x") == "SSH-2.0-a\r\nx" }
        XCTAssertEqual(d.manager.tunnels, [], "it is not one of the person's tunnels")
        XCTAssertEqual(d.status()?.services, [.init(service: one, macPort: ports[0], answers: true)])

        // The Mac's owner picks another port: no new pairing.
        try incoming.allow(one, of: c, at: ports[1])
        waitUntil(10, "the new port") { EchoService.ask(ports[1], "x") == "SSH-2.0-a\r\nx" }
        XCTAssertNil(EchoService.ask(ports[0], "x"))

        // Offered later: nothing opens until the owner says so.
        try Pairing(directory: linux).offer([two], to: m)
        d.connector.reload()
        waitUntil(10, "the offer") { incoming.snapshot.waiting(incoming.snapshot.computers[0]) == [two] }
        waitUntil(10, "waiting") { d.status()?.services.map(\.macPort) == [ports[1], 0] }
        XCTAssertThrowsError(try incoming.allow(ConnectService(name: "X", host: "127.0.0.1", port: 1), of: c, at: ports[2]), "never offered")
        XCTAssertThrowsError(try incoming.allow(two, of: c, at: ports[1]), "taken")
        try incoming.allow(two, of: c, at: ports[2])
        waitUntil(10, "the second") { EchoService.ask(ports[2], "x") == "web:x" }

        // The service starts again: same place, nothing to do.
        d.sup.shutdown()
        waitUntil(5, "gone") { incoming.snapshot.connected.isEmpty }
        d = Daemon(linux, supervisor())
        waitUntil(10, "both again") { EchoService.ask(ports[2], "x") == "web:x" && EchoService.ask(ports[1], "x") == "SSH-2.0-a\r\nx" }

        // Taken away on the Mac, then on this computer.
        try incoming.allow(two, of: c, at: 0)
        XCTAssertNil(EchoService.ask(ports[2], "x"))
        waitUntil(10, "told") { d.status()?.services.map(\.macPort) == [ports[1], 0] }
        XCTAssertEqual(incoming.snapshot.waiting(incoming.snapshot.computers[0]), [], "asked again after a no")
        try Pairing(directory: linux).offer(dropping: ["ssh"], to: m)
        d.connector.reload()
        waitUntil(10, "withdrawn") { EchoService.ask(ports[1], "x") == nil && !incoming.snapshot.connected.isEmpty }

        // Off here: gone from the Mac, still in the list. On again: back.
        try incoming.allow(two, of: c, at: ports[2])
        waitUntil(10, "on") { EchoService.ask(ports[2], "x") == "web:x" }
        try Pairing(directory: linux).setOffered(two, false, to: m)
        d.connector.reload()
        waitUntil(10, "off") { EchoService.ask(ports[2], "x") == nil && !incoming.snapshot.connected.isEmpty }
        XCTAssertEqual(d.status()?.services, [])
        XCTAssertEqual(d.status()?.off, [two])
        XCTAssertFalse(String(decoding: try XCTUnwrap(Data(base64Encoded: String(d.connector.tunnels[0].receiverCommand!.split(separator: " ")[1]))), as: UTF8.self).contains("Web"), "told about it")
        try Pairing(directory: linux).setOffered(two, true, to: m)
        d.connector.reload()
        waitUntil(10, "on again") { EchoService.ask(ports[2], "x") == "web:x" }
        XCTAssertNil(d.status()?.off)

        // Stopped, and it stays stopped.
        XCTAssertTrue(d.connector.handle(ControlRequest(command: "connect-stop")).ok)
        waitUntil(5, "stopped") { incoming.snapshot.connected.isEmpty }
        d.sup.shutdown()
        d = Daemon(linux, supervisor())
        XCTAssertEqual(d.status()?.state, "paused")
        XCTAssertTrue(d.connector.handle(ControlRequest(command: "connect-start", name: m.uuidString)).ok)
        waitUntil(10, "started") { !incoming.snapshot.connected.isEmpty }

        // Revoked: it stops for good, and says why.
        try incoming.revoke(c)
        waitUntil(10, "refused") { d.status()?.state == "failed" }
        XCTAssertEqual(d.status()?.problem, Wording.macRefusedKey)
        try Pairing(directory: linux).forget(m)
        d.connector.reload()
        XCTAssertNil(d.status())
        d.sup.shutdown()
    }

    /// A copied key: whoever comes second is refused, and the owner hears of it.
    func testASecondComputerWithTheSameKeyIsTold() throws {
        try on()
        let m = try pair(port: try free())
        let one = Daemon(linux, supervisor())
        waitUntil(10, "connected") { !incoming.snapshot.connected.isEmpty }
        XCTAssertEqual(incoming.snapshot.twice, [])
        let two = Daemon(linux, supervisor())
        waitUntil(10, "told") { !incoming.snapshot.twice.isEmpty }
        XCTAssertEqual(incoming.snapshot.computers.first?.id, incoming.snapshot.twice.first)
        XCTAssertTrue(incoming.activity.contains { $0.reason == "already-connected" && $0.kind == .loginRefused && $0.computer == "omarchy" })
        try incoming.revoke(incoming.snapshot.twice.first!)
        XCTAssertEqual(incoming.snapshot.twice, [])
        one.sup.shutdown(); two.sup.shutdown()
        _ = m
    }

    /// Closing the dialog ends it: ssh is gone, and so is the new key.
    func testCancelWhileTheMacDecides() throws {
        try on()
        let i = try incoming.invite(host: "127.0.0.1"), c = Pairing.Cancel(), waiting = expectation(description: "waiting"), over = expectation(description: "over")
        let dir = linux!
        var said: Error?
        Thread {
            do { _ = try Pairing(directory: dir, builder: SSHCommandBuilder(appleKeychain: false)).pair(with: i, name: "a", services: [.ssh], cancel: c, mayLogIn: { _ in nil }) { _ in waiting.fulfill() } } catch { said = error }
            over.fulfill()
        }.start()
        wait(for: [waiting], timeout: 10)
        c.cancel()
        wait(for: [over], timeout: 5)
        XCTAssertEqual(said as? Pairing.Problem, .interrupted)
        XCTAssertFalse(files(linux).contains { $0.contains(".key") })
        XCTAssertThrowsError(try Pairing(directory: linux).pair(with: i, name: "a", services: [.ssh], cancel: c, mayLogIn: { _ in nil }) { _ in XCTFail("went on") })
        XCTAssertFalse(files(linux).contains { $0.contains(".key") })
    }

    /// A Mac that says more than it may.
    func testNewsFromTheMacCannotAddServices() throws {
        let mine: [ConnectFile.ApprovedService] = [.init(service: .ssh, localPort: 2223)]
        func after(_ s: String) -> [ConnectFile.ApprovedService]? { ConnectorMessage.news(s).map { Connector.merge(mine, $0) } }
        XCTAssertEqual(after(#"{"services":[{"name":"SSH","host":"127.0.0.1","port":22,"at":3000},{"name":"NAS","host":"192.168.1.9","port":445,"at":3001}]}"#),
                       [.init(service: .ssh, localPort: 3000)])
        XCTAssertEqual(after(#"{"services":[{"name":"SSH","host":"192.168.1.9","port":22,"at":3000}]}"#), [.init(service: .ssh, localPort: 0)])
        for bad in ["", "{}", "[]", #"{"services":[{"name":"SSH","host":"127.0.0.1","port":22,"at":22}]}"#,
                    #"{"services":[{"name":"SSH","host":"-oX","port":22,"at":3000}]}"#, #"{"services":[{"name":"SSH","host":"127.0.0.1","port":22,"at":70000}]}"#] {
            XCTAssertNil(after(bad), bad)
        }
    }

    // MARK: The page

    /// Until it is turned on, there is no receiver, no port, no key and no
    /// file.
    func testNothingRunsWhileItIsOff() throws {
        let dir = linux.appendingPathComponent("off"), ids = MemoryIdentities()
        let i = Incoming(program: "/nonexistent", identities: ids, macName: "Mac", directory: dir)
        try i.startIfOn()
        XCTAssertEqual(i.snapshot, Incoming.Snapshot())
        XCTAssertNil(try ids.load())
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        XCTAssertThrowsError(try i.invite(host: "10.0.2.2"))
        XCTAssertFalse(i.handle(ControlRequest(command: "connect-devices")).ok)
    }

    func testWhatThePageShowsOfAComputer() throws {
        let ssh = try EchoService(greeting: "SSH-2.0-a\r\n")
        defer { ssh.close() }
        let one = ConnectService(name: "SSH", host: "127.0.0.1", port: ssh.port), gone = ConnectService(name: "Gone", host: "127.0.0.1", port: try free())
        try on()
        let a = Attempt(try incoming.invite(host: "127.0.0.1"), in: linux, services: [one, gone])
        waitUntil(10, "the question") { incoming.snapshot.asking != nil }
        // Both sides are this computer here: the port that nobody answers on
        // must not be the one the receiver opens.
        let ports = IncomingPorts.suggest(for: [one, gone], taken: incoming.snapshot.takenPorts.union([gone.port]))
        try incoming.approve(incoming.snapshot.asking!, ports: ports)
        waitUntil(10, "paired") { a.result != nil && incoming.snapshot.computers.count == 1 }
        let d = Daemon(linux, supervisor())
        defer { d.sup.shutdown() }
        waitUntil(10, "looked at") { incoming.snapshot.list(incoming.snapshot.computers[0]).map(\.look) == [.available, .noAnswer] }
        XCTAssertTrue(incoming.snapshot.list(incoming.snapshot.computers[0])[0].isSSH)
        let r = incoming.handle(ControlRequest(command: "connect-devices"))
        XCTAssertEqual(r.connect?.first?.services.map(\.answers), [true, false])
        XCTAssertFalse(incoming.handle(ControlRequest(command: "connect-revoke")).ok, "it only looks")

        // A receiver on a service's port, or on every network unasked.
        let before = incoming.snapshot
        XCTAssertThrowsError(try incoming.setAddress("127.0.0.1", port: ports[0])) { XCTAssertEqual($0 as? Incoming.Problem, .badPorts) }
        XCTAssertThrowsError(try incoming.setAddress("0.0.0.0", port: before.port))
        XCTAssertEqual(incoming.snapshot.port, before.port)
        XCTAssertEqual(incoming.snapshot.address, "127.0.0.1")
        XCTAssertEqual(incoming.snapshot.connected, before.connected)
    }

    // MARK: It fails safely

    func testAnInvitationWorksOnceAndOnlyWhileOpen() throws {
        try on()
        let used = try incoming.invite(host: "127.0.0.1")
        let first = Attempt(used, in: linux)
        waitUntil(10, "the question") { incoming.snapshot.asking != nil }
        let second = Attempt(used, in: linux.appendingPathComponent("b"))
        waitUntil(10, "refused") { second.result != nil }
        XCTAssertEqual(second.problem, .invitationClosed)
        try incoming.refuse(incoming.snapshot.asking!)
        waitUntil(10, "refused by the owner") { first.result != nil }
        XCTAssertEqual(first.problem, .refusedByOwner)

        let cancelled = try incoming.invite(host: "127.0.0.1")
        incoming.cancelInvitation()
        let expired = try incoming.invite(host: "127.0.0.1", lasts: 1)
        waitUntil(5, "expired") { incoming.snapshot.invitedUntil == nil }
        let replaced = try incoming.invite(host: "127.0.0.1")
        _ = try incoming.invite(host: "127.0.0.1")
        for i in [cancelled, expired, replaced] {
            let a = Attempt(i, in: linux)
            waitUntil(10, "refused") { a.result != nil }
            XCTAssertEqual(a.problem, .invitationClosed)
        }
        XCTAssertEqual(incoming.snapshot.computers, [])
        // Nothing is left on the other computer: no key, no pairing.
        XCTAssertEqual(files(linux).filter { $0.hasSuffix(".key") || $0.hasSuffix(".pub") || $0.hasSuffix(".known_hosts") || $0.hasSuffix(".json") }, [])
    }

    func testASwappedReceiverNeverSeesTheToken() throws {
        try on()
        let i = try incoming.invite(host: "127.0.0.1")
        // The same place and token, but the key of another receiver: as if
        // someone else answered at the address.
        let swapped = try Invitation(host: i.host, port: i.port, hostKey: ConnectTests.key(9), token: i.token)
        let a = Attempt(swapped, in: linux)
        waitUntil(10, "refused") { a.result != nil }
        XCTAssertEqual(a.problem, .notTheReceiver)
        XCTAssertNil(incoming.snapshot.asking)
        XCTAssertNotNil(incoming.snapshot.invitedUntil, "the token was sent")
    }

    func testFiveWrongTokensCloseTheInvitation() throws {
        try on()
        let i = try incoming.invite(host: "127.0.0.1")
        for n in 1...5 {
            XCTAssertNotNil(incoming.snapshot.invitedUntil, "\(n)")
            let a = Attempt(try Invitation(host: i.host, port: i.port, hostKey: i.hostKey), in: linux)
            waitUntil(10, "refused") { a.result != nil }
            XCTAssertEqual(a.problem, .invitationClosed)
        }
        waitUntil(5, "closed") { incoming.snapshot.invitedUntil == nil }
        let right = Attempt(i, in: linux)
        waitUntil(10, "refused") { right.result != nil }
        XCTAssertEqual(right.problem, .invitationClosed)
        XCTAssertNil(incoming.snapshot.asking)
    }

    /// Each new invitation while a computer waits: the one on screen has to
    /// be the one that works.
    func testTheNewestInvitationIsTheOneThatCounts() throws {
        try on()
        for _ in 0..<10 {
            let a = Attempt(try incoming.invite(host: "127.0.0.1"), in: linux)
            waitUntil(10, "sent") { a.fingerprint != nil || incoming.snapshot.asking != nil }
            _ = try incoming.invite(host: "127.0.0.1")
            let last = try incoming.invite(host: "127.0.0.1")
            waitUntil(10, "over") { a.result != nil }
            XCTAssertNil(a.paired)
            XCTAssertNil(incoming.snapshot.asking)
            XCTAssertNotNil(incoming.snapshot.invitedUntil)
            let b = Attempt(last, in: linux)
            waitUntil(10, "the question") { incoming.snapshot.asking != nil }
            incoming.cancelInvitation()
            XCTAssertNil(incoming.snapshot.invitedUntil)
            waitUntil(10, "over") { b.result != nil }
        }
        XCTAssertEqual(incoming.snapshot.computers, [])
    }

    func testNobodyThere() throws {
        let i = try Invitation(host: "127.0.0.1", port: port, hostKey: ConnectTests.key(9))
        let a = Attempt(i, in: linux)
        waitUntil(10, "an answer") { a.result != nil }
        guard case .unreachable? = a.problem else { return XCTFail("\(String(describing: a.result))") }
    }

    func testAReceiverThatRestartsForgetsTheInvitationAndTheQuestion() throws {
        try on()
        let a = Attempt(try incoming.invite(host: "127.0.0.1"), in: linux)
        waitUntil(10, "the question") { incoming.snapshot.asking != nil }
        let asked = incoming.snapshot.asking!
        try incoming.turnOff()
        waitUntil(10, "interrupted") { a.result != nil }
        XCTAssertNotNil(a.problem)
        XCTAssertNil(incoming.snapshot.asking)
        XCTAssertThrowsError(try incoming.approve(asked, ports: [2223]))
        XCTAssertEqual(incoming.snapshot.computers, [])
    }

    func testAComputerThatLeavesAfterTheAnswerIsNotKept() throws {
        try on()
        // It can't save, so it never confirms.
        let a = Attempt(try incoming.invite(host: "127.0.0.1"), in: linux)
        waitUntil(10, "the question") { incoming.snapshot.asking != nil }
        try FileManager.default.createDirectory(at: linux.appendingPathComponent("connect.json"), withIntermediateDirectories: true)
        try incoming.approve(incoming.snapshot.asking!, ports: [2223])
        waitUntil(10, "it gave up") { a.result != nil && incoming.snapshot.asking == nil }
        XCTAssertNil(a.paired)
        XCTAssertEqual(incoming.snapshot.computers, [])
        XCTAssertEqual(files(linux).filter { $0.hasSuffix(".key") }, [])
    }

    func testApprovalsAreChecked() throws {
        try on()
        _ = try pair(port: 2223)
        let a = Attempt(try incoming.invite(host: "127.0.0.1"), in: linux.appendingPathComponent("b"))
        waitUntil(10, "the question") { incoming.snapshot.asking != nil }
        let asked = incoming.snapshot.asking!
        // The number may be the same after a restart. The key is not.
        let other = PairingRequest(id: asked.id, key: ConnectTests.key(9), fingerprint: asked.fingerprint, name: asked.name, system: asked.system, services: asked.services)
        XCTAssertThrowsError(try incoming.approve(other, ports: [2224])) { XCTAssertEqual($0 as? Incoming.Problem, .noSuchRequest) }
        XCTAssertThrowsError(try incoming.refuse(other))
        for ports in [[], [2223], [port], [22], [70000], [2224, 2225]] { XCTAssertThrowsError(try incoming.approve(asked, ports: ports), "\(ports)") }
        XCTAssertThrowsError(try incoming.approve(asked, name: "a\u{202E}b", ports: [2224]))
        try incoming.approve(asked, ports: [2224])
        XCTAssertThrowsError(try incoming.approve(asked, ports: [2224]), "twice")
        waitUntil(10, "paired") { a.paired != nil && incoming.snapshot.computers.count == 2 }
        XCTAssertNotEqual(incoming.snapshot.computers[0].key, incoming.snapshot.computers[1].key)
    }

    /// While this computer waits for the other owner, its own owner lets a
    /// third one in, on the port that is being offered.
    func testAPortThatStartsToLeadElsewhereIsNotOffered() throws {
        try on()
        let web = ConnectService(name: "Web", host: "127.0.0.1", port: 3000)
        let a = Attempt(try incoming.invite(host: "127.0.0.1"), in: linux, services: [web])
        waitUntil(10, "the question") { incoming.snapshot.asking != nil }
        let store = ConnectStore(url: linux.appendingPathComponent("connect.json"))
        try store.change { f in
            f.incoming.computers = [.init(id: UUID(), name: "zed", key: ConnectTests.key(9), fingerprint: "SHA256:x", system: "linux",
                                          pairedAt: Date(timeIntervalSince1970: 1), services: [.init(service: .ssh, localPort: 3000)])]
        }
        try incoming.approve(incoming.snapshot.asking!, ports: [2223])
        waitUntil(10, "it gave up") { a.result != nil && incoming.snapshot.asking == nil }
        XCTAssertEqual(a.problem, .leads(port: 3000, to: "zed"))
        XCTAssertEqual(try store.load().macs, [])
        XCTAssertEqual(incoming.snapshot.computers, [])
    }

    func testTheLoginLimitHoldsForPairing() throws {
        try on()
        let i = try incoming.invite(host: "127.0.0.1")
        XCTAssertThrowsError(try Pairing(directory: linux).pair(with: i, name: "a", services: [.ssh], mayLogIn: { _ in "wait" }) { _ in XCTFail("went on") }) {
            XCTAssertEqual($0 as? Pairing.Problem, .notNow("wait"))
        }
        XCTAssertNotNil(incoming.snapshot.invitedUntil, "nobody logged in")
        XCTAssertFalse(files(linux).contains { $0.contains(".key") })
    }

    func testANewIdentityLocksEveryoneOut() throws {
        try on()
        let m = try pair()
        let sup = supervisor()
        defer { sup.shutdown() }
        let t = try connector(m)
        sup.apply([t])
        waitUntil(10, "connected") { !incoming.snapshot.connected.isEmpty }
        try incoming.newIdentity()
        waitUntil(10, "refused") { sup.info(t.id)?.state == .failed(message: Wording.notThePairedReceiver) }
        XCTAssertEqual(incoming.snapshot.computers, [])
        // Pairing again takes the old one's place.
        waitUntil(5, "listening") { isListening }
        let again = try pair()
        XCTAssertNotEqual(again.hostKey, m.hostKey)
    }

    func testPairingAgainReplacesTheOldKeyOnThisComputer() throws {
        try on()
        let first = try pair(port: 2223), second = try pair(port: 2224)
        XCTAssertEqual(try ConnectStore(url: linux.appendingPathComponent("connect.json")).load().macs.map(\.id), [second.id])
        let p = Pairing(directory: linux)
        XCTAssertFalse(FileManager.default.fileExists(atPath: p.keyPath(first.id)))
        // The Mac never replaces one by itself.
        XCTAssertEqual(incoming.snapshot.computers.count, 2)
        try p.forget(second.id)
        XCTAssertEqual(files(linux), ["connect", "connect.json", "connect.json.lock"])
    }

    func testNothingStartsWhenItIsOffOrTheKeychainIsLocked() throws {
        try incoming.startIfOn()
        XCTAssertEqual(incoming.snapshot.receiver, .off)
        XCTAssertNil(identities.identity)
        XCTAssertThrowsError(try incoming.invite(host: "127.0.0.1"))
        try on()
        let before = identities.identity
        incoming.shutdown()
        make()
        identities.broken = true
        XCTAssertThrowsError(try incoming.startIfOn()) { XCTAssertEqual($0 as? Incoming.Problem, .identity) }
        XCTAssertFalse(incoming.snapshot.on)
        XCTAssertEqual(identities.identity, before, "a locked Keychain must not lead to a new identity")
    }

    func testDamagedSettingsLetNobodyIn() throws {
        try on()
        _ = try pair()
        incoming.shutdown()
        let url = mac.appendingPathComponent("connect.json")
        try AppPaths.writePrivate(Data("{\"version\":9}".utf8), to: url)
        make()
        XCTAssertEqual(incoming.snapshot.problem, Wording.connectSettings(ConnectStore.Problem.newer))
        XCTAssertThrowsError(try incoming.turnOn())
        XCTAssertEqual(incoming.snapshot.receiver, .off)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "{\"version\":9}")
        // A damaged one is set aside, and it can be turned on with nobody in it.
        try AppPaths.writePrivate(Data("{".utf8), to: url)
        make()
        XCTAssertNotNil(incoming.snapshot.problem)
        XCTAssertFalse(try ConnectStore(url: url).load().incoming.on)
        try incoming.setAddress("127.0.0.1", port: port) // the usual one may be in use on this computer
        try on()
        XCTAssertEqual(incoming.snapshot.computers, [])
    }

    func testRevokingHoldsEvenWhenItCannotBeSaved() throws {
        try on()
        let m = try pair()
        let sup = supervisor()
        defer { sup.shutdown() }
        let t = try connector(m)
        sup.apply([t])
        waitUntil(10, "connected") { !incoming.snapshot.connected.isEmpty }
        let url = mac.appendingPathComponent("connect.json")
        try FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("in the way"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try incoming.revoke(incoming.snapshot.computers[0].id)) { XCTAssertEqual($0 as? Incoming.Problem, .notSaved) }
        waitUntil(5, "cut off") { if case .failed = sup.info(t.id)?.state { return true }; return false }
        XCTAssertNotNil(incoming.snapshot.problem)
    }

    func testTheTokenIsInNoArgumentOrEnvironment() throws {
        #if os(Linux)
        try on()
        let i = try incoming.invite(host: "127.0.0.1")
        let a = Attempt(i, in: linux)
        waitUntil(10, "the question") { incoming.snapshot.asking != nil }
        let secrets = [i.token.bytes.base64EncodedString(), i.text, identities.identity!.seed.bytes.base64EncodedString()]
        var looked = 0
        for p in try FileManager.default.contentsOfDirectory(atPath: "/proc") where Int(p) != nil {
            for n in ["cmdline", "environ"] {
                guard let d = FileManager.default.contents(atPath: "/proc/\(p)/\(n)") else { continue }
                let s = String(decoding: d, as: UTF8.self)
                if s.contains("tunnels-connect-pair") || s.contains("tunnels-receiver") { looked += 1 }
                for x in secrets { XCTAssertFalse(s.contains(x), "/proc/\(p)/\(n)") }
            }
        }
        XCTAssertGreaterThanOrEqual(looked, 2, "neither program was found")
        incoming.cancelInvitation()
        waitUntil(10, "over") { a.result != nil }
        #else
        throw XCTSkip("Reads /proc")
        #endif
    }
}


/// A service on 127.0.0.1: greets, then sends back what it gets.
final class EchoService {
    let port: Int
    private let fd: Int32
    private let lock = NSLock()
    private var count = 0
    var visits: Int { lock.withLock { count } }

    init(greeting: String) throws {
        let l = try ControlLikeListener()
        fd = l.fd
        port = l.port
        listen(fd, 16)
        let fd = fd
        Thread { [weak self] in
            while true {
                let c = accept(fd, nil, nil)
                guard c >= 0 else { return }
                self?.lock.withLock { self?.count += 1 }
                Thread {
                    DemandRelay.noSigPipe(c)
                    _ = greeting.withCString { quietly(c, $0, strlen($0)) }
                    var b = [UInt8](repeating: 0, count: 4096)
                    while true {
                        let n = read(c, &b, b.count)
                        guard n > 0, quietly(c, b, n) == n else { break }
                    }
                    _ = Glibc_or_Darwin_close(c)
                }.start()
            }
        }.start()
    }
    func close() { shutdown(fd, 2); _ = Glibc_or_Darwin_close(fd) }

    /// What the service answers to `text`. Nil when nothing listens.
    static func ask(_ port: Int, _ text: String) -> String? {
        guard let fd = DemandRelay.connectLocal(port: port) else { return nil }
        defer { _ = Glibc_or_Darwin_close(fd) }
        DemandRelay.noSigPipe(fd)
        var t = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        _ = text.withCString { quietly(fd, $0, strlen($0)) }
        shutdown(fd, 1)
        var out = Data(), b = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &b, b.count)
            guard n > 0 else { return String(decoding: out, as: UTF8.self) }
            out += b[0..<n]
        }
    }
}

/// Writes without the signal that would end the tests when nobody reads.
private func quietly(_ fd: Int32, _ p: UnsafeRawPointer, _ n: Int) -> Int {
    #if os(Linux)
    return send(fd, p, n, Int32(MSG_NOSIGNAL))
    #else
    return write(fd, p, n)
    #endif
}
