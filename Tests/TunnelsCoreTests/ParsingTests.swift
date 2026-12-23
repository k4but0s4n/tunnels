import XCTest
@testable import TunnelsCore

final class ClassifierTests: XCTestCase {
    func c(_ s: String, auth: Bool = false) -> ExitReason {
        FailureClassifier.classify(lines: s.components(separatedBy: "\n"), authenticated: auth, exitCode: 255)
    }

    func testRefusedKey() {
        XCTAssertEqual(c("me@server: Permission denied (publickey)."), .loginRefused)
        XCTAssertEqual(c("Received disconnect from 1.2.3.4 port 22:2: Too many authentication failures"), .loginRefused)
    }

    func testHostKey() {
        XCTAssertEqual(c("""
        @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
        @    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @
        Host key verification failed.
        """), .hostKeyChanged)
        XCTAssertEqual(c("No ED25519 host key is known for server.example and you have requested strict checking.\nHost key verification failed."), .hostKeyUnknown)
    }

    func testNetwork() {
        XCTAssertFalse(c("ssh: Could not resolve hostname nope: nodename nor servname provided, or not known").reachedLogin)
        XCTAssertFalse(c("ssh: connect to host 10.0.0.1 port 22: Operation timed out").reachedLogin)
        XCTAssertFalse(c("ssh: connect to host 10.0.0.1 port 22: Connection refused").reachedLogin)
        XCTAssertEqual(c("kex_exchange_identification: read: Connection reset by peer"), .closedBeforeLogin)
        XCTAssertTrue(ExitReason.closedBeforeLogin.reachedLogin)
    }

    func testForwardFailures() {
        XCTAssertEqual(c("bind [127.0.0.1]:9443: Address already in use\nchannel_setup_fwd_listener_tcpip: cannot listen to port: 9443\nCould not request local forwarding.", auth: true), .localPortInUse(9443))
        XCTAssertEqual(c("Error: remote port forwarding failed for listen port 2222", auth: true), .remotePortBusy(2222))
    }

    func testDropAfterLogin() {
        XCTAssertEqual(c("Timeout, server server.example not responding.", auth: true), .dropped)
        XCTAssertEqual(c("Connection to server.example closed by remote host.", auth: true), .dropped)
    }

    func testAuthenticatedLine() {
        XCTAssertTrue(FailureClassifier.isAuthenticatedLine("Authenticated to server.example ([1.2.3.4]:22) using \"publickey\"."))
    }
}

final class WordingTests: XCTestCase {
    func testDescriptions() {
        XCTAssertEqual(Wording.describe(.local(9443, 9443)), "Forward local port 9443 to the server's port 9443")
        XCTAssertEqual(Wording.describe(.local(5432, to: "db.internal", 5432)), "Forward local port 5432 to db.internal port 5432, through the server")
        XCTAssertEqual(Wording.describe(.remote(2222, 22)), "Send the server's port 2222 back to \(Wording.here)'s port 22")
        XCTAssertEqual(Wording.describe(.socks(1080)), "SOCKS proxy on local port 1080, through the server")
    }

    func testStatusLines() {
        let now = Date()
        XCTAssertEqual(Wording.statusLine(.up(since: now.addingTimeInterval(-7200)), now: now), "Up for 2 h")
        XCTAssertEqual(Wording.statusLine(.waiting(until: now.addingTimeInterval(40), reason: .retry), now: now), "Reconnecting in 40 s")
        XCTAssertEqual(Wording.statusLine(.paused, now: now), "Paused")
        XCTAssertEqual(Wording.statusLine(.failed(message: Wording.refusedStop), now: now), "Failed: the server refused the key")
        XCTAssertEqual(Wording.duration(65 * 60), "1 h 5 min")
        XCTAssertEqual(Wording.duration(3 * 86400), "3 days")
    }

    func testOverall() {
        let now = Date()
        XCTAssertEqual(OverallState.from([.up(since: now), .up(since: now)]), .allUp)
        XCTAssertEqual(OverallState.from([.up(since: now), .waiting(until: now, reason: .retry)]), .reconnecting)
        XCTAssertEqual(OverallState.from([.up(since: now), .failed(message: "x")]), .failed)
        XCTAssertEqual(OverallState.from([.paused, .paused]), .allPaused)
        XCTAssertEqual(OverallState.from([]), .empty)
    }
}

final class SSHConfigTests: XCTestCase {
    var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: dir.appendingPathComponent(".ssh/conf.d"), withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testParseHostsAndResolve() {
        let home = dir.path
        try! """
        Host work-db
            HostName 10.1.2.3
            User deploy
            LocalForward 5432 localhost:5432
        """.write(to: dir.appendingPathComponent(".ssh/conf.d/work"), atomically: true, encoding: .utf8)
        let text = """
        # global
        Include conf.d/*

        Host cloud cloud-alt
          HostName=cloud.example.com
          Port 2222
          User "ubuntu"
          IdentityFile ~/.ssh/cloud_ed25519
          IdentityFile ~/.ssh/other
          RemoteForward 9000 localhost:3000
          DynamicForward 1080

        Host bastion
          HostName bastion.example.com
          User jumper
          IdentityFile %d/.ssh/jump_key

        Host internal
          HostName 10.0.0.5
          ProxyJump bastion
          IdentityFile ~/.ssh/internal

        Host *.example.com !secret.example.com
          User fallback

        Match host foo
          User matchuser

        Host *
          User everyone
          ServerAliveInterval 60
        """
        let cfg = SSHConfig.parse(text, home: home)
        XCTAssertEqual(cfg.hostAliases, ["work-db", "cloud", "cloud-alt", "bastion", "internal"])

        let r = cfg.resolve("cloud", currentUser: "me")
        XCTAssertEqual(r.hostName, "cloud.example.com")
        XCTAssertEqual(r.port, 2222)
        XCTAssertEqual(r.user, "ubuntu")
        XCTAssertEqual(r.identityFile, home + "/.ssh/cloud_ed25519")
        XCTAssertEqual(r.forwards.count, 2)
        XCTAssertEqual(r.forwards[0].kind, .remote)
        XCTAssertEqual(r.forwards[0].listenPort, 9000)
        XCTAssertEqual(r.forwards[0].targetPort, 3000)
        XCTAssertEqual(r.forwards[1].kind, .dynamic)
        XCTAssertTrue(r.notes.contains { $0.contains("only the first one") })

        let w = cfg.resolve("work-db", currentUser: "me")
        XCTAssertEqual(w.hostName, "10.1.2.3")
        XCTAssertEqual(w.user, "deploy")
        XCTAssertEqual(w.forwards.first?.listenPort, 5432)

        // First value wins; Host * gives the default.
        XCTAssertEqual(cfg.resolve("unknown", currentUser: "me").user, "everyone")
        XCTAssertEqual(cfg.resolve("a.example.com", currentUser: "me").user, "fallback")
        XCTAssertEqual(cfg.resolve("secret.example.com", currentUser: "me").user, "everyone")
        XCTAssertEqual(cfg.resolve("foo", currentUser: "me").user, "everyone", "Match blocks are skipped")

        let (t, _) = cfg.tunnel(from: "internal", currentUser: "me")
        XCTAssertEqual(t.host, "10.0.0.5")
        XCTAssertEqual(t.keyPath, home + "/.ssh/internal")
        XCTAssertEqual(t.jump, JumpHost(host: "bastion.example.com", port: 22, user: "jumper", keyPath: home + "/.ssh/jump_key"))
        XCTAssertEqual(t.sshConfigHost, "internal")
    }

    func testWildcard() {
        XCTAssertTrue(SSHConfig.wildcardMatch("*.example.com", "a.example.com"))
        XCTAssertTrue(SSHConfig.wildcardMatch("web?", "web1"))
        XCTAssertFalse(SSHConfig.wildcardMatch("web?", "web12"))
    }

    func testProxyJumpWithUserAndPort() {
        let cfg = SSHConfig.parse("Host x\n  HostName x.example\n  IdentityFile /k\n  ProxyJump ops@jump.example:2200\n", home: "/h")
        let (t, _) = cfg.tunnel(from: "x", currentUser: "me")
        XCTAssertEqual(t.jump, JumpHost(host: "jump.example", port: 2200, user: "ops", keyPath: "/k"))
    }
}

final class StoreTests: XCTestCase {
    var dir: URL!
    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testRoundTrip() throws {
        let store = TunnelStore(url: dir.appendingPathComponent("sub/tunnels.json"))
        let list = [
            Tunnel(name: "A", host: "a", user: "u", keyPath: "/k", forwards: [.local(1, 2), .remote(3, 4, bind: "0.0.0.0")], paused: true),
            Tunnel(name: "B", host: "b", port: 2200, user: "u", keyPath: "/k", forwards: [.socks(1080)],
                   jump: JumpHost(host: "j", user: "ju", keyPath: "/jk")),
        ]
        try store.save(list)
        let (loaded, warning) = store.load()
        XCTAssertNil(warning)
        XCTAssertEqual(loaded, list)
        let json = try String(contentsOf: store.url, encoding: .utf8)
        XCTAssertTrue(json.contains("\"version\" : 2"))
        XCTAssertFalse(json.lowercased().contains("passphrase"))
        let perms = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as! NSNumber
        XCTAssertEqual(perms.intValue & 0o077, 0, "only the user can read it")
    }

    func testLoadsVersion1File() throws {
        let v1 = """
        [
          {"name": "web", "host": "cloud.example", "user": "ubuntu", "identityFile": "/k/id", "type": "local",
           "localPort": 9443, "remoteHost": "localhost", "remotePort": 9443, "enabled": true},
          {"host": "home.example", "port": 2222, "user": "pi", "identityFile": "/k/pi", "type": "remote",
           "localPort": 22, "remotePort": 2201, "enabled": false},
          {"name": "socks", "host": "s", "user": "u", "identityFile": "/k", "type": "dynamic", "localPort": 1080}
        ]
        """
        let url = dir.appendingPathComponent("tunnels.json")
        try v1.write(to: url, atomically: true, encoding: .utf8)
        let (list, warning) = TunnelStore(url: url).load()
        XCTAssertNil(warning)
        XCTAssertEqual(list.count, 3)
        XCTAssertEqual(list[0].forwards, [Forward(id: list[0].forwards[0].id, kind: .local, listenPort: 9443, targetHost: "localhost", targetPort: 9443)])
        XCTAssertEqual(list[0].keyPath, "/k/id")
        XCTAssertFalse(list[0].paused)
        XCTAssertEqual(list[1].name, "home.example")
        XCTAssertEqual(list[1].port, 2222)
        XCTAssertEqual(list[1].forwards[0].kind, .remote)
        XCTAssertEqual(list[1].forwards[0].listenPort, 2201)
        XCTAssertEqual(list[1].forwards[0].targetPort, 22)
        XCTAssertTrue(list[1].paused)
        XCTAssertEqual(list[2].forwards[0].kind, .dynamic)
        // Saving upgrades it.
        try TunnelStore(url: url).save(list)
        XCTAssertEqual(try TunnelStore.decode(Data(contentsOf: url)), list)
    }

    func testMissingFieldsGetDefaults() throws {
        let json = #"{"version": 2, "tunnels": [{"host": "h", "forwards": [{"kind": "local", "listenPort": 8080, "targetPort": 80}], "futureField": 1}]}"#
        let list = try TunnelStore.decode(Data(json.utf8))
        XCTAssertEqual(list[0].name, "h")
        XCTAssertEqual(list[0].port, 22)
        XCTAssertFalse(list[0].paused)
        XCTAssertEqual(list[0].forwards[0].targetHost, "localhost")
    }

    func testBrokenFileIsSetAsideNotOverwritten() throws {
        let url = dir.appendingPathComponent("tunnels.json")
        try "{ not json".write(to: url, atomically: true, encoding: .utf8)
        let (list, warning) = TunnelStore(url: url).load()
        XCTAssertTrue(list.isEmpty)
        XCTAssertNotNil(warning)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("tunnels.unreadable-") })
    }

    func testExportLeavesTheSharePasswordOut() throws {
        var t = Tunnel(name: "S", host: "a", user: "u", keyPath: "/k", forwards: [.remote(8000, to: "localhost", 3000)])
        t.sharePassword = "abcd-efgh-jkmn"
        let url = dir.appendingPathComponent("export.json")
        try TunnelStore.export([t], to: url)
        XCTAssertFalse(try String(contentsOf: url, encoding: .utf8).contains("abcd-efgh-jkmn"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
        let back = try XCTUnwrap(TunnelStore.importTunnels(from: url).first?.sharePassword)
        XCTAssertEqual(back.count, 14, "a new password, never none")
        XCTAssertNotEqual(back, "abcd-efgh-jkmn")
    }

    func testImportRefusesAnAddressThatReadsAsAnOption() throws {
        let url = dir.appendingPathComponent("bad.json")
        for (host, user) in [("-oProxyCommand=x", "u"), ("a b", "u"), ("a", "-x")] {
            try TunnelStore.export([Tunnel(name: "A", host: host, user: user, keyPath: "/k", forwards: [.local(1, 2)])], to: url)
            XCTAssertThrowsError(try TunnelStore.importTunnels(from: url), host + user)
        }
        var t = Tunnel(name: "A", host: "a", user: "u", keyPath: "/k", forwards: [.local(1, 2)])
        XCTAssertNil(TunnelValidator.loginProblem(t))
        t.jump = JumpHost(host: "-x", user: "u", keyPath: "/k")
        XCTAssertNotNil(TunnelValidator.loginProblem(t))
    }

    func testFilesArePrivate() throws {
        let sub = dir.appendingPathComponent("new/folder")
        let url = sub.appendingPathComponent("f.json")
        try AppPaths.writePrivate(Data("{}".utf8), to: url)
        try AppPaths.writePrivate(Data("[]".utf8), to: url)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: sub.path)[.posixPermissions] as? Int, 0o700)
    }

    /// `tunnels update` and get.sh must trust the same release key.
    func testReleaseKeyIsTheSameInGetSh() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sh = try String(contentsOf: root.appendingPathComponent("linux/get.sh"), encoding: .utf8)
        XCTAssertTrue(sh.contains("\nrelease_key=\"\(UpdateCheck.releaseKey)\"\n"))
    }

    func testExportImport() throws {
        let t = Tunnel(name: "A", host: "a", user: "u", keyPath: "/k", forwards: [.local(1, 2)], paused: true)
        let url = dir.appendingPathComponent("export.json")
        try TunnelStore.export([t], to: url)
        let imported = try TunnelStore.importTunnels(from: url)
        XCTAssertEqual(imported.count, 1)
        XCTAssertNotEqual(imported[0].id, t.id)
        XCTAssertEqual(imported[0].keyPath, "/k")
        XCTAssertThrowsError(try TunnelStore.importTunnels(from: URL(fileURLWithPath: "/nonexistent")))
    }
}

final class ValidationTests: XCTestCase {
    func testPlainChecks() {
        let t = Tunnel(name: "", host: "", port: 0, user: "", keyPath: "", forwards: [])
        let msgs = TunnelValidator.validate(t, checkSystem: false).map(\.message)
        XCTAssertTrue(msgs.contains("Give the tunnel a name."))
        XCTAssertTrue(msgs.contains("Add at least one forward."))
    }

    func testDuplicatePortsAndGatewayWarning() {
        let other = Tunnel(name: "o", host: "h", user: "u", keyPath: "/k", forwards: [.local(9000, 80)])
        let t = Tunnel(name: "t", host: "h", user: "u", keyPath: "/k",
                       forwards: [.local(9000, 80), .remote(8080, 80, bind: "0.0.0.0")])
        let p = TunnelValidator.validate(t, others: [other], checkSystem: false)
        XCTAssertTrue(p.contains { $0.message.contains("already used by another tunnel") && !$0.isWarning })
        XCTAssertTrue(p.contains { $0.message == Wording.gatewayPortsWarning && $0.isWarning })
    }

    func testPortInUseAndKeyFile() throws {
        // Hold a port, then check it.
        let server = try ControlLikeListener()
        defer { server.close() }
        XCTAssertFalse(TunnelValidator.isLocalPortFree(server.port))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let key = dir.appendingPathComponent("id_test")
        try "x".write(to: key, atomically: true, encoding: .utf8)
        XCTAssertNil(TunnelValidator.keyProblem(key.path))
        XCTAssertNotNil(TunnelValidator.keyProblem(dir.appendingPathComponent("missing").path))
        try "x".write(to: dir.appendingPathComponent("id_test.pub"), atomically: true, encoding: .utf8)
        XCTAssertTrue(TunnelValidator.keyProblem(key.path + ".pub")!.contains("public half"))

        let t = Tunnel(name: "t", host: "localhost", user: "u", keyPath: key.path, forwards: [.local(server.port, 80)])
        let p = TunnelValidator.validate(t)
        XCTAssertEqual(p.count, 1)
        XCTAssertTrue(p[0].message.hasPrefix("Local port \(server.port) is already used by "), p[0].message)
        XCTAssertTrue(p[0].message.contains("pick another port, such as "), p[0].message)
        XCTAssertTrue(TunnelValidator.validate(t, portsHeldByThisTunnel: [server.port]).isEmpty)

        var bad = t
        bad.host = "no-such-host.invalid"
        bad.forwards = [.socks(1)]
        XCTAssertTrue(TunnelValidator.validate(bad).contains { $0.message.contains("could not be found") })
    }

    func testEncryptedKeyDetection() throws {
        func key(cipher: String) -> String {
            var b = Array("openssh-key-v1".utf8) + [0]
            let c = Array(cipher.utf8)
            b += [0, 0, 0, UInt8(c.count)] + c + [0, 0, 0, 0]
            return "-----BEGIN OPENSSH PRIVATE KEY-----\n" + Data(b).base64EncodedString() + "\n-----END OPENSSH PRIVATE KEY-----\n"
        }
        let dir = FileManager.default.temporaryDirectory
        let enc = dir.appendingPathComponent(UUID().uuidString)
        let plain = dir.appendingPathComponent(UUID().uuidString)
        let pem = dir.appendingPathComponent(UUID().uuidString)
        try key(cipher: "aes256-ctr").write(to: enc, atomically: true, encoding: .utf8)
        try key(cipher: "none").write(to: plain, atomically: true, encoding: .utf8)
        try "-----BEGIN RSA PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\n".write(to: pem, atomically: true, encoding: .utf8)
        XCTAssertTrue(KeyInspector.isEncrypted(path: enc.path))
        XCTAssertFalse(KeyInspector.isEncrypted(path: plain.path))
        XCTAssertTrue(KeyInspector.isEncrypted(path: pem.path))
    }
}
