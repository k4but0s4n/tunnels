import XCTest
import Foundation
@testable import TunnelsCore

/// The real receiver, kept running by `Receiver`, and the real ssh, started
/// by `Supervisor` exactly as for a connector. Set TUNNELS_RECEIVER to the
/// built program (`scripts/build-receiver.sh`). Skipped otherwise.
final class ReceiverEndToEndTests: XCTestCase {
    var dir: URL!
    var program = ""
    var receiver: Receiver!
    var sup: Supervisor!
    var events: [ReceiverEvent] = []
    let lock = NSLock()

    override func setUpWithError() throws {
        guard let p = ProcessInfo.processInfo.environment["TUNNELS_RECEIVER"], !p.isEmpty else {
            throw XCTSkip("Set TUNNELS_RECEIVER to the built receiver to run this")
        }
        program = p
        dir = URL(fileURLWithPath: "/tmp/tunnels-receiver-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var timing = Receiver.Timing()
        timing.waits = Backoff(steps: [0.1])
        receiver = Receiver(path: program, timing: timing)
        receiver.onEvent = { [weak self] e in self?.lock.withLock { self?.events.append(e) } }
        var policy = Policy()
        policy.backoff = Backoff(steps: [0.2])
        policy.maxPrivateLoginAttempts = 1000
        policy.portWatchFirst = 0.1
        sup = Supervisor(policy: policy, builder: SSHCommandBuilder(appleKeychain: false, controlDirectory: dir.path))
    }

    override func tearDown() {
        sup?.shutdown()
        receiver?.stop(wait: true)
        if let dir { try? FileManager.default.removeItem(at: dir) }
    }

    func seen(_ match: (ReceiverEvent) -> Bool) -> Bool { lock.withLock { events.contains(where: match) } }

    func makeKey(_ name: String) throws -> (path: String, pub: String) {
        let p = dir.appendingPathComponent(name).path
        XCTAssertEqual(Spawn.run("/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", p])?.status, 0)
        let pub = try String(contentsOfFile: p + ".pub", encoding: .utf8).split(separator: " ").prefix(2).joined(separator: " ")
        return (p, pub)
    }

    func freePort() throws -> Int { let l = try ControlLikeListener(); defer { l.close() }; return l.port }

    func start(port: Int, seed: UInt8 = 1, _ devices: [(String, String)]) throws -> String {
        receiver.start(.init(identity: ReceiverIdentity(seed: Data(repeating: seed, count: 32), publicKey: nil)!,
                             listen: "127.0.0.1:\(port)", devices: devices.map { .init(id: $0.0, key: $0.1) }))
        var key = ""
        waitUntil(5, "listening") { if case .listening(_, let k) = receiver.state { key = k; return true }; return false }
        return key
    }

    func connector(port: Int, key: String, hostKey: String) throws -> Tunnel {
        var t = Tunnel(name: "My Mac", host: "127.0.0.1", port: port, user: "connect", keyPath: key, forwards: [])
        t.receiver = try ReceiverPin.write(id: t.id, hostKey: hostKey, in: dir)
        return t
    }

    func isUp(_ t: Tunnel) -> Bool { sup.info(t.id)?.state.isUp == true }

    func testApprovedConnectsComesBackAndIsRevoked() throws {
        let port = try freePort(), k = try makeKey("good")
        let hostKey = try start(port: port, [("vm", k.pub)])
        let t = try connector(port: port, key: k.path, hostKey: hostKey)
        sup.apply([t])
        waitUntil(10, "up") { isUp(t) }
        waitUntil(5, "the session") { receiver.sessions.values.map(\.device) == ["vm"] }
        usleep(500_000) // the port list would have been asked for by now
        XCTAssertTrue(isUp(t))
        XCTAssertFalse(seen { if case .refused = $0 { return true }; return false })

        // The receiver crashes: both come back by themselves.
        let old = try XCTUnwrap(receiver.pid)
        kill(old, SIGKILL)
        waitUntil(10, "another receiver") { receiver.pid != nil && receiver.pid != old }
        waitUntil(10, "connected again") { isUp(t) && receiver.sessions.count == 1 }

        // Revoked: the session ends within a second and the key is refused.
        let at = Date()
        receiver.setDevices([])
        waitUntil(5, "cut off") { receiver.sessions.isEmpty }
        XCTAssertLessThan(Date().timeIntervalSince(at), 1)
        waitUntil(10, "stopped trying") { if case .failed = sup.info(t.id)?.state { return true }; return false }
        XCTAssertTrue(seen { if case .refused("unknown-key", _, _?, _, _, _) = $0 { return true }; return false })
    }

    func testAnUnknownKeyStopsAfterTwoTries() throws {
        let port = try freePort(), good = try makeKey("good"), bad = try makeKey("bad")
        let t = try connector(port: port, key: bad.path, hostKey: try start(port: port, [("vm", good.pub)]))
        sup.apply([t])
        waitUntil(10, "stopped") { sup.info(t.id)?.state == .failed(message: Wording.macRefusedKey) }
        XCTAssertTrue(receiver.sessions.isEmpty)
        XCTAssertEqual(sup.info(t.id)?.events.filter { $0.kind == .refused }.count, 2)
    }

    func testAReceiverWithAnotherIdentityIsRefused() throws {
        let port = try freePort(), k = try makeKey("good")
        let hostKey = try start(port: port, [("vm", k.pub)])
        let t = try connector(port: port, key: k.path, hostKey: hostKey)
        receiver.stop(wait: true)
        XCTAssertNotEqual(try start(port: port, seed: 2, [("vm", k.pub)]), hostKey)
        sup.apply([t])
        waitUntil(10, "refused") { sup.info(t.id)?.state == .failed(message: Wording.notThePairedReceiver) }
        // It never offered its key, let alone logged in.
        XCTAssertFalse(seen { if case .connected = $0 { return true }; return false })
        XCTAssertFalse(seen { if case .refused(_, _, _?, _, _, _) = $0 { return true }; return false })
    }

    func testAReceiverThatShowsAnotherIdentityThanTheSavedOneIsStopped() throws {
        let port = try freePort()
        receiver.start(.init(identity: ReceiverIdentity(seed: Data(repeating: 1, count: 32), publicKey: ReceiverTests.key)!, listen: "127.0.0.1:\(port)", devices: []))
        waitUntil(5, "stopped") { if case .failed = receiver.state { return true }; return false }
    }

    func testNewSettingsOnTheSamePortTakeOverAtOnce() throws {
        let port = try freePort(), k = try makeKey("good")
        var problems = 0
        receiver.onChange = { if case .waiting = $0 { problems += 1 } }
        for _ in 0..<5 { _ = try start(port: port, [("vm", k.pub)]) }
        XCTAssertEqual(problems, 0)
    }
}
