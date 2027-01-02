import XCTest
import Foundation
@testable import TunnelsCore

/// The app's side of Tunnels Connect: the pinned identity, the messages, and
/// keeping the receiver running. A script stands in for the receiver here;
/// ReceiverEndToEndTests uses the real one.
final class ReceiverTests: XCTestCase {
    static let key = "ssh-ed25519 " + (Data([0, 0, 0, 11]) + Data("ssh-ed25519".utf8) + Data([0, 0, 0, 32]) + Data(repeating: 7, count: 32)).base64EncodedString()
    var dir: URL!
    var receiver: Receiver?

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("receiver test 100% " + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() {
        receiver?.stop(wait: true)
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: The connector

    func connector() throws -> Tunnel {
        var t = Tunnel(name: "My Mac", host: "10.0.2.2", port: 8443, user: "connect", keyPath: "/k", forwards: [])
        t.receiver = try ReceiverPin.write(id: t.id, hostKey: Self.key, in: dir)
        return t
    }

    func testPinnedConnectionReadsOnlyItsOwnFile() throws {
        let t = try connector(), pin = t.receiver!
        let b = SSHCommandBuilder(appleKeychain: false, controlDirectory: "/tmp/cm")
        let options = b.arguments(for: t)
        for o in SSHCommandBuilder.requiredOptions + ["HostKeyAlias=tunnels-connect-" + t.id.uuidString.lowercased(),
                  "GlobalKnownHostsFile=/dev/null", "UpdateHostKeys=no", "HostKeyAlgorithms=ssh-ed25519"] {
            XCTAssertTrue(options.contains(o), o)
        }
        // A space needs quotes and % is a token character for ssh.
        XCTAssertTrue(options.contains("UserKnownHostsFile=\"" + pin.knownHostsPath.replacingOccurrences(of: "%", with: "%%") + "\""))
        XCTAssertEqual(try String(contentsOfFile: pin.knownHostsPath, encoding: .utf8), pin.alias + " " + Self.key + "\n")
        let mode = try FileManager.default.attributesOfItem(atPath: pin.knownHostsPath)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        // The receiver runs no commands, so there is no connection to share.
        XCTAssertNil(b.controlPath(for: t))
        XCTAssertFalse(options.contains { $0.hasPrefix("Control") })
    }

    func testOtherTunnelsAreUnchanged() throws {
        let t = try connector()
        var plain = t
        plain.receiver = nil
        let b = SSHCommandBuilder(appleKeychain: false)
        for word in ["HostKeyAlias", "KnownHostsFile", "UpdateHostKeys", "HostKeyAlgorithms"] {
            XCTAssertFalse(b.arguments(for: plain).contains { $0.contains(word) }, word)
        }
        XCTAssertNotEqual(plain.connectionIdentity(), t.connectionIdentity())
        XCTAssertNotEqual(plain.configurationOnly, t.configurationOnly)
        // The file format stays as it is.
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        XCTAssertEqual(try e.encode(plain), try e.encode(t))
    }

    func testOnlyOneExactKeyCanBePinned() {
        let body = String(Self.key.dropFirst(12))
        for bad in ["", "ssh-ed25519", "ssh-ed25519 ", "ssh-rsa " + body, Self.key + " comment", Self.key + "\n", Self.key + "\n* " + Self.key,
                    "* " + Self.key, "@cert-authority * " + Self.key, " " + Self.key, "ssh-ed25519  " + body, "ssh-ed25519 AAAA",
                    "ssh-ed25519 " + Data(repeating: 0, count: 51).base64EncodedString()] {
            XCTAssertThrowsError(try ReceiverPin.write(id: UUID(), hostKey: bad, in: dir), bad)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
    }

    func testAnotherIdentityIsSaidInConnectsWords() throws {
        let t = try connector()
        XCTAssertEqual(Wording.problem(.hostKeyChanged, tunnel: t), Wording.notThePairedReceiver)
        XCTAssertEqual(Wording.problem(.hostKeyUnknown, tunnel: t), Wording.notThePairedReceiver)
        // It must not suggest removing the pin by hand.
        XCTAssertFalse(Wording.notThePairedReceiver.contains("ssh-keygen"))
    }

    func testConnectorWaitsAreOnlyEverLongerAndNothingIsListed() throws {
        let fake = try FakeSSH()
        fake.setMode("drop")
        var policy = Policy()
        policy.backoff = Backoff(steps: [100])
        policy.portWatchFirst = 0.05
        policy.maxPrivateLoginAttempts = 1000
        let sup = Supervisor(policy: policy, builder: SSHCommandBuilder(sshPath: fake.path, appleKeychain: false, controlDirectory: dir.path))
        defer { sup.shutdown() }
        var tunnels: [Tunnel] = []
        for _ in 0..<12 {
            var t = try connector()
            t.id = UUID()
            t.keyPath = fake.makeKey()
            tunnels.append(t)
        }
        var plain = tunnels[0]
        plain.id = UUID()
        plain.receiver = nil
        sup.apply(tunnels + [plain])
        func wait(_ t: Tunnel) -> TimeInterval? {
            guard case .waiting(let until, .retry)? = sup.info(t.id)?.state, let at = sup.info(t.id)?.events.last(where: { $0.kind == .dropped })?.date else { return nil }
            return until.timeIntervalSince(at)
        }
        waitUntil(10, "every connection dropped") { (tunnels + [plain]).allSatisfy { wait($0) != nil } }
        let waits = tunnels.compactMap(wait)
        XCTAssertTrue(waits.allSatisfy { $0 >= 100 && $0 <= 120.5 }, "\(waits)")
        XCTAssertGreaterThan(waits.max()! - waits.min()!, 1, "all came back together: \(waits)")
        XCTAssertEqual(wait(plain)!, 100, accuracy: 0.5)
        XCTAssertFalse(fake.calls.contains { $0.contains("ControlMaster=no") }, "a port list was asked for")
    }

    // MARK: Messages

    func parse(_ s: String) -> ReceiverEvent? { ReceiverEvent.parse(Data(s.utf8)) }

    func testMessagesFromTheReceiver() {
        let f = "SHA256:" + String(repeating: "a", count: 43)
        XCTAssertEqual(parse(#"{"event":"listening","version":1,"address":"127.0.0.1:8443","hostKey":"\#(Self.key)"}"#), .listening(address: "127.0.0.1:8443", hostKey: Self.key))
        XCTAssertEqual(parse(#"{"event":"connected","device":"a","session":1,"from":"fe80::1%en0"}"#), .connected(device: "a", session: 1, from: "fe80::1%en0"))
        XCTAssertEqual(parse(#"{"event":"connected","device":"a","session":1,"from":"127.0.0.1","exchange":"curve25519-sha256"}"#), .connected(device: "a", session: 1, from: "127.0.0.1", exchange: "curve25519-sha256"))
        XCTAssertNil(parse(#"{"event":"connected","device":"a","session":1,"from":"127.0.0.1","exchange":"a\u001bb"}"#))
        XCTAssertEqual(parse(#"{"event":"disconnected","device":"a","session":1,"reason":"no-answer"}"#), .disconnected(device: "a", session: 1, reason: "no-answer"))
        XCTAssertEqual(parse(#"{"event":"refused","from":"127.0.0.1","fingerprint":"\#(f)","reason":"unknown-key","skipped":3}"#), .refused(reason: "unknown-key", from: "127.0.0.1", fingerprint: f, device: nil, port: nil, skipped: 3))
        XCTAssertEqual(parse(#"{"event":"service","device":"a","session":1,"port":2223,"state":"available","speaks":"ssh"}"#), .service(device: "a", session: 1, port: 2223, state: .available(ssh: true)))
        XCTAssertEqual(parse(#"{"event":"service","device":"a","session":1,"port":2223,"state":"refused","reason":"port-in-use"}"#), .service(device: "a", session: 1, port: 2223, state: .refused(reason: "port-in-use")))
        for bad in [#""port":22,"state":"open""#, #""port":2223,"state":"owned""#, #""state":"open""#, #""port":2223,"state":"refused","reason":"A b""#] {
            XCTAssertNil(parse(#"{"event":"service","device":"a","session":1,\#(bad)}"#), bad)
        }
        for bad in ["", "hello", "[]", "{}", #"{"event":"shell"}"#,
                    #"{"event":"listening","version":2,"address":"127.0.0.1:8443","hostKey":"\#(Self.key)"}"#,
                    #"{"event":"listening","version":1,"address":"127.0.0.1:8443","hostKey":"ssh-rsa AAAA"}"#,
                    #"{"event":"connected","device":"a","session":-1,"from":"127.0.0.1"}"#,
                    #"{"event":"connected","device":"a","session":1,"from":"\u001b[31mred"}"#,
                    #"{"event":"refused","from":"127.0.0.1","reason":"Your password is needed"}"#,
                    #"{"event":"refused","from":"127.0.0.1","reason":"unknown-key","fingerprint":"<b>"}"#,
                    #"{"event":"refused","from":"127.0.0.1","reason":"unknown-key","skipped":-1}"#,
                    #"{"event":"failed","reason":"\#(String(repeating: "a", count: 50))"}"#] {
            XCTAssertNil(parse(bad), bad)
        }
    }

    func testTheIdentityIsNeverPrinted() {
        let seed = Data("0123456789abcdef0123456789ABCDEF".utf8)
        let id = ReceiverIdentity(seed: seed, publicKey: Self.key)!
        let s = ReceiverSettings(identity: id, listen: "127.0.0.1:8443", devices: [])
        var dumped = ""
        dump(s, to: &dumped)
        for text in ["\(id)", "\(s)", String(reflecting: s), String(describing: Optional(id)), dumped] {
            XCTAssertFalse(text.contains("0123") || text.contains(seed.base64EncodedString()) || text.contains("32 bytes") || text.contains("48"), text)
        }
        XCTAssertNil(ReceiverIdentity(seed: Data("short".utf8), publicKey: nil))
    }

    // MARK: Keeping it running

    /// A script in place of the receiver. It writes what it was told, its
    /// arguments and its environment to files, and then does `body`.
    func stand(_ body: String) throws -> String {
        let p = dir.appendingPathComponent("receiver.sh")
        try """
        #!/bin/bash
        d='\(dir.path)'
        echo $$ >> "$d/runs"
        echo "$#" > "$d/args"
        tr '\\0' '\\n' < /proc/self/environ > "$d/env" 2>/dev/null
        read -r start; echo "$start" > "$d/start"
        hello() { echo '{"event":"listening","version":1,"address":"127.0.0.1:8443","hostKey":"\(Self.key)"}'; }
        \(body)
        """.write(to: p, atomically: true, encoding: .utf8)
        chmod(p.path, 0o755)
        return p.path
    }
    func file(_ n: String) -> String { (try? String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8)) ?? "" }
    var runs: [Int32] { file("runs").split(separator: "\n").compactMap { Int32($0) } }

    func settings(_ devices: [String] = ["a"], key: String? = ReceiverTests.key) -> ReceiverSettings {
        ReceiverSettings(identity: ReceiverIdentity(seed: Data(repeating: 9, count: 32), publicKey: key)!, listen: "127.0.0.1:8443",
                         devices: devices.map { .init(id: $0, key: Self.key) })
    }

    func run(_ body: String, _ s: ReceiverSettings? = nil, timing: (inout Receiver.Timing) -> Void = { _ in }) throws -> Receiver {
        var t = Receiver.Timing()
        t.waits = Backoff(steps: [0.05, 0.1, 30])
        timing(&t)
        let r = Receiver(path: try stand(body), timing: t)
        receiver = r
        r.start(s ?? settings())
        return r
    }

    func isListening(_ r: Receiver) -> Bool { if case .listening = r.state { return true }; return false }
    func failure(_ r: Receiver) -> String? { if case .failed(let p) = r.state { return p }; return nil }

    func testStartsWithTheSettingsOnItsInputOnly() throws {
        let r = try run("hello; while read -r l; do echo \"$l\" >> \"$d/more\"; done")
        waitUntil(5, "listening") { isListening(r) }
        let sent = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(file("start").utf8)) as? [String: Any])
        XCTAssertEqual(sent["listen"] as? String, "127.0.0.1:8443")
        XCTAssertEqual(sent["everyNetwork"] as? Bool, false)
        XCTAssertEqual(sent["identity"] as? String, Data(repeating: 9, count: 32).base64EncodedString())
        XCTAssertEqual(file("args"), "0\n")
        XCTAssertFalse(file("env").contains("PATH=/") || file("env").contains("HOME="), file("env"))
        r.setDevices([.init(id: "b", key: Self.key)])
        waitUntil(5, "the new list") { file("more").contains("\"devices\"") && file("more").contains("\"b\"") }
        let pid = try XCTUnwrap(r.pid)
        r.stop(wait: true)
        XCTAssertEqual(r.state, .off)
        XCTAssertFalse(isAlive(pid))
        XCTAssertTrue(file("more").contains("\"stop\""))
    }

    func testStartsAgainWithGrowingWaitsAndTheNewestList() throws {
        let r = try run("hello; exit 1")
        waitUntil(5, "three runs") { runs.count == 3 }
        waitUntil(5, "the long wait") { if case .waiting(let u, let p) = r.state { return u.timeIntervalSinceNow > 10 && p.contains("without being asked") }; return false }
        r.setDevices([.init(id: "newest", key: Self.key)])
        r.start(settings(["newest"]))
        waitUntil(5, "another run") { runs.count >= 4 }
        // It counts itself before it reads the list.
        waitUntil(5, "the newest list") { file("start").contains("newest") }
        r.stop(wait: true)
        let n = runs.count
        usleep(300_000)
        XCTAssertEqual(runs.count, n, "it came back after it was turned off")
    }

    func testTriesAtOnceWhenTheNetworkIsBack() throws {
        let r = try run("echo '{\"event\":\"failed\",\"reason\":\"no-address\"}'; exit 1") { $0.waits = Backoff(steps: [60]) }
        waitUntil(5, "the long wait") { if case .waiting = r.state { return true }; return false }
        XCTAssertEqual(runs.count, 1)
        r.retryNow()
        waitUntil(5, "a second run") { runs.count == 2 }
        // One that was turned off stays off.
        r.stop(wait: true)
        r.retryNow()
        XCTAssertEqual(r.state, .off)
    }

    func testAnotherIdentityOrStrangeWordsEndIt() throws {
        for (body, word) in [("hello; sleep 100", "another identity"),
                             ("echo 'hello there'; sleep 100", "does not understand"),
                             ("hello; hello; sleep 100", "does not understand"),
                             ("head -c 100000 /dev/zero | tr '\\0' x; sleep 100", "does not understand"),
                             ("echo '{\"event\":\"failed\",\"reason\":\"bad-devices\"}'; exit 1", "with these settings")] {
            let other = word == "another identity" ? "ssh-ed25519 AAAA" : Self.key
            let r = try run(body, settings(key: other))
            waitUntil(5, word) { failure(r)?.contains(word) == true }
            r.stop(wait: true)
            XCTAssertFalse(isAlive(runs.last!), body)
        }
    }

    func testAPortInUseIsTriedAgain() throws {
        let r = try run("echo '{\"event\":\"failed\",\"reason\":\"port-in-use\"}'; exit 1")
        waitUntil(5, "a second try") { runs.count >= 2 }
        waitUntil(5, "the reason") { if case .waiting(_, let p) = r.state { return p.contains("127.0.0.1:8443") }; return false }
    }

    func testOneThatNeverAnswersOrNeverEndsIsKilled() throws {
        let r = try run("trap '' TERM; sleep 100; sleep 100") { $0.startWithin = 0.2; $0.stopWithin = 0.2; $0.waits = Backoff(steps: [0.05, 30]) }
        waitUntil(5, "a second run") { runs.count == 2 }
        waitUntil(5, "the first is gone") { !isAlive(runs[0]) }
        r.stop(wait: true)
        XCTAssertFalse(isAlive(runs[1]))
    }

    func testSessionsFollowTheList() throws {
        var seen: [ReceiverEvent] = []
        let r = try run("""
        hello
        echo '{"event":"connected","device":"a","session":1,"from":"127.0.0.1"}'
        echo '{"event":"connected","device":"nobody","session":2,"from":"127.0.0.1"}'
        read -r l
        echo '{"event":"disconnected","device":"a","session":1,"reason":"revoked"}'
        echo '{"event":"devices"}'
        read -r l
        """)
        r.onEvent = { seen.append($0) }
        waitUntil(5, "one session") { r.sessions == [1: .init(device: "a", from: "127.0.0.1")] }
        r.setDevices([])
        waitUntil(5, "no session") { r.sessions.isEmpty }
    }

    func testAListThatIsNotConfirmedEndsTheRun() throws {
        // It may still let a revoked computer in.
        let r = try run("hello; read -r l; echo '{\"event\":\"devices\"}'; exec sleep 100") { $0.confirmWithin = 0.3; $0.waits = Backoff(steps: [0.05]) }
        waitUntil(5, "listening") { isListening(r) }
        r.setDevices([.init(id: "b", key: Self.key)])
        usleep(600_000)
        XCTAssertEqual(runs.count, 1, "a confirmed list ended it")
        r.setDevices([])
        waitUntil(5, "another run") { runs.count == 2 && isListening(r) }
        XCTAssertFalse(isAlive(runs[0]))
        XCTAssertTrue(file("start").contains("\"devices\":[]"))
    }

    func testNoOtherChildHoldsTheReceiversInput() throws {
        // A shell started while the receiver runs must not keep it alive.
        let r = try run("hello; cat > /dev/null; echo ended > \"$d/ended\"")
        waitUntil(5, "listening") { isListening(r) }
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/sleep")
        other.arguments = ["30"]
        try other.run()
        defer { other.terminate() }
        r.stop(wait: true)
        XCTAssertEqual(file("ended"), "ended\n")
    }
}
