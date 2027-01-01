import XCTest
@testable import TunnelsCore

final class SavedHostTests: XCTestCase {
    let b = SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false)

    func opts(_ a: [String]) -> [String] { a.indices.filter { a[$0] == "-o" }.map { a[$0 + 1] } }

    func keyHost() -> SavedHost {
        SavedHost(label: "pi", host: "pi.local", port: 2222, user: "deploy", group: "Home lab", tags: ["arm"],
                  identity: "/Users/me/.ssh/pi")
    }

    func testKeyHostKeepsTheUsualRules() {
        let h = keyHost()
        let a = b.interactiveArguments(for: h.server, reuse: nil, saved: h)
        let o = opts(a)
        for req in ["IdentitiesOnly=yes", "BatchMode=yes", "StrictHostKeyChecking=yes", "PasswordAuthentication=no",
                    "PreferredAuthentications=publickey", "ServerAliveInterval=30"] {
            XCTAssertTrue(o.contains(req), req)
        }
        XCTAssertEqual(a.filter { $0 == "-i" }.count, 1)
        XCTAssertEqual(a[a.firstIndex(of: "-i")! + 1], "/Users/me/.ssh/pi")
        XCTAssertEqual(Array(a.suffix(2)), ["--", "pi.local"])
        XCTAssertFalse(o.contains("ForwardAgent=yes"))
    }

    func testPasswordHostGetsOneTryAndNoKey() {
        var h = keyHost()
        h.auth = .password
        h.identity = ""
        let a = b.interactiveArguments(for: h.server, reuse: nil, saved: h)
        let o = opts(a)
        XCTAssertFalse(a.contains("-i"))
        XCTAssertTrue(o.contains("BatchMode=no"))
        XCTAssertFalse(o.contains("BatchMode=yes"))
        XCTAssertTrue(o.contains("PasswordAuthentication=yes"))
        XCTAssertFalse(o.contains("PasswordAuthentication=no"))
        XCTAssertTrue(o.contains("NumberOfPasswordPrompts=1"))
        XCTAssertTrue(o.contains("PubkeyAuthentication=no"))
        XCTAssertTrue(o.contains("StrictHostKeyChecking=yes"))
        XCTAssertTrue(o.contains("ConnectionAttempts=1"))
    }

    func testTunnelsNeverUsePasswords() {
        // Tunnels go through `arguments(for:)`, which has no saved host.
        var h = keyHost()
        h.auth = .password
        let o = opts(b.arguments(for: h.server, mode: .test))
        XCTAssertTrue(o.contains("PasswordAuthentication=no"))
        XCTAssertTrue(o.contains("BatchMode=yes"))
    }

    func testOptions() {
        var h = keyHost()
        h.agentForwarding = true
        h.keepAlive = 60
        h.proxy = .socks5(host: "127.0.0.1", port: 1080)
        h.environment = [.init(name: "EDITOR", value: "vim"), .init(name: "BAD NAME", value: "x")]
        let o = opts(b.interactiveArguments(for: h.server, reuse: nil, saved: h))
        XCTAssertTrue(o.contains("ForwardAgent=yes"))
        XCTAssertTrue(o.contains("ServerAliveInterval=60"))
        XCTAssertFalse(o.contains("ServerAliveInterval=30"))
        XCTAssertTrue(o.contains("ProxyCommand=nc -X 5 -x 127.0.0.1:1080 %h %p"))
        XCTAssertTrue(o.contains { $0.hasPrefix("SetEnv=EDITOR=") })
        XCTAssertFalse(o.contains { $0.contains("BAD NAME") })
    }

    func testProxyNotUsedOverASharedConnection() {
        var h = keyHost()
        h.proxy = .http(host: "proxy", port: 3128)
        let o = opts(b.interactiveArguments(for: h.server, reuse: "/tmp/cp", saved: h))
        XCTAssertTrue(o.contains("ProxyCommand=false"))
        XCTAssertFalse(o.contains { $0.hasPrefix("ProxyCommand=nc") })
    }

    func testJumpsBecomeTheChain() {
        var h = keyHost()
        h.jumps = [JumpHost(host: "a", user: "u", keyPath: "/k1"), JumpHost(host: "b", user: "u", keyPath: "/k2")]
        XCTAssertEqual(h.server.jumpChain.map(\.host), ["a", "b"])
        XCTAssertEqual(h.server.servers.count, 3)
    }

    func testProblems() {
        var h = keyHost()
        XCTAssertNil(h.problem)
        h.host = ""
        XCTAssertNotNil(h.problem)
        h = keyHost(); h.identity = ""
        XCTAssertEqual(h.problem, "Pick the key to log in with.")
        h.auth = .password
        XCTAssertNil(h.problem)
        h.proxy = .command("nc %h %p"); h.jumps = [JumpHost(host: "j", user: "u", keyPath: "/k")]
        XCTAssertEqual(h.problem, "Use a jump host or a proxy, not both.")
        h = keyHost(); h.environment = [.init(name: "1X", value: "")]
        XCTAssertNotNil(h.problem)
        h = keyHost(); h.keepAlive = 1
        XCTAssertNotNil(h.problem)
    }

    func testPasteAnSSHCommand() {
        let h = SavedHost.from(command: "ssh -p 2222 -i /Users/me/.ssh/pi deploy@pi.local")
        XCTAssertEqual(h?.host, "pi.local")
        XCTAssertEqual(h?.port, 2222)
        XCTAssertEqual(h?.user, "deploy")
        XCTAssertEqual(h?.identity, "/Users/me/.ssh/pi")
        XCTAssertEqual(h?.auth, .key)
        let q = SavedHost.from(command: "root@10.0.0.5")
        XCTAssertEqual(q?.user, "root")
        XCTAssertEqual(q?.host, "10.0.0.5")
    }

    func testAskpass() {
        var h = keyHost()
        XCTAssertTrue(SSHCommandBuilder.askpassEnvironment(for: h, helper: "/x").isEmpty)
        h.auth = .password
        let env = SSHCommandBuilder.askpassEnvironment(for: h, helper: "/x")
        XCTAssertEqual(env["SSH_ASKPASS"], "/x")
        XCTAssertEqual(env["SSH_ASKPASS_REQUIRE"], "force")
        XCTAssertEqual(env[SSHCommandBuilder.askpassAccountVariable], h.id.uuidString)
        XCTAssertTrue(SSHCommandBuilder.isPasswordPrompt("deploy@pi.local's password: "))
        XCTAssertTrue(SSHCommandBuilder.isPasswordPrompt("Password:"))
        XCTAssertFalse(SSHCommandBuilder.isPasswordPrompt("Enter passphrase for key '/k':"))
        XCTAssertFalse(SSHCommandBuilder.isPasswordPrompt("Are you sure you want to continue connecting (yes/no)?"))
        XCTAssertFalse(SSHCommandBuilder.isPasswordPrompt("Verification code:"))
    }

    func testStoreRoundTripAndHostList() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = SavedHostStore(url: dir.appendingPathComponent("hosts.json"))
        var h = keyHost()
        h.proxy = .command("cloudflared access ssh --hostname %h")
        try store.upsert(h)
        h.label = "Raspberry"
        try store.upsert(h)
        XCTAssertEqual(store.load(), [h])
        let t = Tunnel(name: "pi db", host: "pi.local", port: 2222, user: "deploy", keyPath: "/k", forwards: [], group: "Home lab")
        let list = HostList.make(tunnels: [t], config: [], up: [t.id], recents: [], saved: store.load())
        XCTAssertEqual(list.all.count, 1, "the saved host stands for the same server")
        XCTAssertEqual(list.all.first?.name, "Raspberry")
        XCTAssertEqual(list.all.first?.tunnelUp, "pi db")
        XCTAssertEqual(list.sections.first?.title, "Home lab")
        XCTAssertEqual(list.search("arm").count, 1)
        try store.remove(h.id)
        XCTAssertEqual(store.load(), [])
    }

    func testOldFileReads() throws {
        let json = #"[{"host":"h","user":"u"}]"#
        let hosts = try JSONDecoder().decode([SavedHost].self, from: Data(json.utf8))
        XCTAssertEqual(hosts.first?.auth, .key)
        XCTAssertEqual(hosts.first?.keepAlive, 30)
        XCTAssertEqual(hosts.first?.reattachMode, .off)
    }
}

final class SSHKeysTests: XCTestCase {
    let pub = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIK3mZr8b0bW2y1n5u6PZb6t1yJ8m0kR4j3cN2s7x9QwA work@macbook"

    func testInstallCommandKeepsTheOtherKeysAndAddsThisOneOnce() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("install-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: home) }
        try FileManager.default.createDirectory(atPath: home + "/.ssh", withIntermediateDirectories: true)
        let file = home + "/.ssh/authorized_keys"
        try "ssh-rsa OLD someone".write(toFile: file, atomically: true, encoding: .utf8) // no newline at its end
        let c = try XCTUnwrap(SSHKeys.installCommand(publicKey: pub.replacingOccurrences(of: "work@macbook", with: "it's $(mine)")))
        for _ in 1...2 { XCTAssertEqual(Spawn.run("/bin/sh", ["-c", c], environment: ["HOME": home])?.status, 0) }
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8),
                       "ssh-rsa OLD someone\n" + pub.replacingOccurrences(of: "work@macbook", with: "it's $(mine)") + "\n")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int, 0o600)
        XCTAssertNil(SSHKeys.installCommand(publicKey: "not a key"))
        XCTAssertNil(SSHKeys.installCommand(publicKey: pub + "\nrm -rf ~"))
        XCTAssertNil(SSHKeys.installCommand(publicKey: "ssh-ed25519 AAAA'; rm -rf ~; echo '"))
    }

    func testTheCommandToRunByHandAddsTheKeyOnALineOfItsOwn() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("by-hand-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: home) }
        try FileManager.default.createDirectory(atPath: home + "/.ssh", withIntermediateDirectories: true)
        let file = home + "/.ssh/authorized_keys"
        try "ssh-rsa OLD someone".write(toFile: file, atomically: true, encoding: .utf8) // no newline at its end
        let key = pub.replacingOccurrences(of: "work@macbook", with: "it's $(mine)")
        let c = try XCTUnwrap(SSHKeys.manualInstallCommand(publicKey: key))
        XCTAssertEqual(Spawn.run("/bin/sh", ["-c", c], environment: ["HOME": home])?.status, 0)
        XCTAssertEqual(try String(contentsOfFile: file, encoding: .utf8), "ssh-rsa OLD someone\n" + key + "\n")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file)[.posixPermissions] as? Int, 0o600)
        XCTAssertNil(SSHKeys.manualInstallCommand(publicKey: pub + "\nrm -rf ~"))
    }

    func testATunnelsKeyIsAddedWithItsPasswordOnlyWithNoJumpHostBetween() throws {
        var t = SavedHost(label: "Desk", host: "vm.example.internal", user: "me", identity: "/k/id").server
        let h = try XCTUnwrap(SavedHost.passwordLogin(for: t))
        XCTAssertEqual(h.auth, .password)
        XCTAssertNotEqual(h.id, t.id, "its password is kept apart from anything saved")
        XCTAssertNil(h.problem)
        t.jump = JumpHost(host: "bastion", port: 22, user: "me", keyPath: "/k/id")
        XCTAssertNil(SavedHost.passwordLogin(for: t), "a jump host could be handed the server's password")
    }

    func testCopyingAKeyInNeedsBothHalvesAndReplacesNothing() throws {
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("copy-\(UUID().uuidString)").path
        defer { try? fm.removeItem(atPath: root) }
        let from = root + "/usb", to = root + "/home/.ssh"
        try fm.createDirectory(atPath: from, withIntermediateDirectories: true)
        fm.createFile(atPath: from + "/work", contents: Data("PRIVATE".utf8), attributes: [.posixPermissions: 0o644])
        XCTAssertThrowsError(try SSHKeys.copyIn(from + "/work", to: to)) { XCTAssertTrue("\($0)".contains("Both halves"), "\($0)") }
        try "hello".write(toFile: from + "/work.pub", atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try SSHKeys.copyIn(from + "/work", to: to))
        XCTAssertFalse(fm.fileExists(atPath: to + "/work"))
        try pub.write(toFile: from + "/work.pub", atomically: true, encoding: .utf8)
        XCTAssertEqual(try SSHKeys.copyIn(from + "/work.pub", to: to), to + "/work", "either half can be picked")
        XCTAssertEqual(try fm.attributesOfItem(atPath: to + "/work")[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(SSHKeys.list(in: to).map(\.name), ["work"])
        XCTAssertThrowsError(try SSHKeys.copyIn(from + "/work", to: to), "one of that name is there")
        XCTAssertEqual(try SSHKeys.copyIn(to + "/work", to: to), to + "/work", "already in its place")
    }

    func testTheTerminalAsksForThePassphraseNotTunnels() {
        func c(_ sk: Bool, _ pass: Bool, _ unlock: Bool) -> String {
            SSHKeys.generateCommand(name: "k", comment: "it's me", securityKey: sk, passphrase: pass, unlock: unlock, in: "/h/a b")
        }
        XCTAssertEqual(c(false, true, true), "ssh-keygen -t ed25519 -f \(shellQuote("/h/a b/k")) -C \(shellQuote("it's me")) && ssh-add \(shellQuote("/h/a b/k"))")
        XCTAssertFalse(c(false, true, false).contains("-N"), "without -N ssh-keygen asks")
        XCTAssertTrue(c(true, false, true).hasSuffix("-N ''"), "nothing to unlock without a passphrase")
        XCTAssertTrue(c(true, false, true).contains("ed25519-sk"))
    }

    func testUsedByIsShort() {
        func u(_ l: (String, String)...) -> String { SSHKeys.usedBy(l.map { SSHKeys.Use(name: $0.0, kind: $0.1) }) }
        XCTAssertEqual(u(), "Nothing yet")
        XCTAssertEqual(u(("Metrics", "tunnel")), "Metrics")
        XCTAssertEqual(u(("a", "tunnel"), ("b", "tunnel and terminal"), ("c", "terminal, via x"), ("ops", "identity")), "2 tunnels, 2 hosts, 1 identity")
    }

    func testAgentsOfThisComputerAreListedOnce() {
        let there: Set<String> = ["/run/me/gcr/ssh", "/run/me/keyring/ssh", "/h/.1password/agent.sock", "/tmp/mine"]
        func names(_ sock: String?) -> [String] {
            LocalAgent.found(environment: ["XDG_RUNTIME_DIR": "/run/me"].merging(sock.map { ["SSH_AUTH_SOCK": $0] } ?? [:]) { $1 }, home: "/h") { there.contains($0) }
                .map { $0.name + ($0.isDefault ? "*" : "") }
        }
        XCTAssertEqual(names(nil), ["GNOME Keyring", "1Password"])
        XCTAssertEqual(names("/run/me/keyring/ssh"), ["GNOME Keyring*", "1Password"])
        XCTAssertEqual(names("/tmp/mine"), ["OpenSSH agent*", "GNOME Keyring", "1Password"])
        XCTAssertEqual(names("/tmp/gone"), ["GNOME Keyring", "1Password"], "nothing answers there")
    }

    func testListAndUses() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try "PRIVATE".write(toFile: dir + "/work_ed25519", atomically: true, encoding: .utf8)
        try (pub + "\n").write(toFile: dir + "/work_ed25519.pub", atomically: true, encoding: .utf8)
        try pub.write(toFile: dir + "/orphan.pub", atomically: true, encoding: .utf8)
        let keys = SSHKeys.list(in: dir)
        XCTAssertEqual(keys.map(\.name), ["work_ed25519"])
        XCTAssertEqual(keys.first?.shortType, "ed25519")
        XCTAssertEqual(SSHKeys.nameProblem("work_ed25519", in: dir), "There is already a key called work_ed25519.")
        XCTAssertNotNil(SSHKeys.nameProblem("a b", in: dir))
        XCTAssertNil(SSHKeys.nameProblem("new_key", in: dir))

        let path = dir + "/work_ed25519"
        let t = Tunnel(name: "staging", host: "db", user: "deploy", keyPath: path, forwards: [],
                       jump: JumpHost(host: "bastion", user: "u", keyPath: path))
        let work = SavedIdentity(name: "Work", user: "deploy", identity: path)
        var h1 = SavedHost(label: "staging", host: "db", user: "x", identity: path)
        h1.identityID = nil
        var h2 = SavedHost(label: "prod-web", host: "web-1", user: "x", jumps: [JumpHost(host: "bastion", user: "u", keyPath: path)])
        h2.identityID = work.id
        let uses = SSHKeys.uses(of: path, tunnels: [t], hosts: [h1, h2], identities: [work])
        XCTAssertEqual(uses.map(\.name), ["staging", "prod-web", "bastion", "Work"])
        XCTAssertEqual(uses.first?.kind, "tunnel and terminal")
        XCTAssertEqual(uses[1].kind, "terminal, via bastion")
        XCTAssertEqual(uses[2].kind, "jump host")
    }

    func testIdentityResolves() {
        let id = SavedIdentity(name: "cloud root", user: "root", auth: .password)
        var h = SavedHost(host: "cloud-01", user: "me", identity: "/k")
        h.identityID = id.id
        let r = h.resolved([id])
        XCTAssertEqual(r.user, "root")
        XCTAssertEqual(r.auth, .password)
        XCTAssertEqual(r.keychainAccount, id.id.uuidString)
        XCTAssertEqual(h.resolved([]).identityID, nil, "a deleted identity leaves the host's own login")
        XCTAssertEqual(id.summary, "root · " + Wording.passwordKept)
    }

    func testKnownHostsParsing() {
        let file = """
        # my servers
        db.staging.example.net ssh-ed25519 AAAA1 a comment
        [pi.local]:2222,10.0.0.5 ecdsa-sha2-nistp256 AAAA2

        |1|abc=|def= ssh-rsa AAAA3
        @revoked old.example ssh-rsa AAAA4
        broken
        """
        let out = """
        256 SHA256:7mQ2abcdefghijklmnopqrstuvwxyzkP0c 2 (ED25519)
        256 SHA256:Lx9aabcdefghijklmnopqrstuvwxyz3vQe 3 (ECDSA)
        3072 SHA256:hashhashhashhashhashhashhashhash 5 (RSA)
        3072 SHA256:gonegonegonegonegonegonegonegone 6 (RSA)
        garbage
        """
        let e = KnownHostEntry.parse(file, fingerprints: out)
        XCTAssertEqual(e.map(\.line), [2, 3, 5, 6])
        XCTAssertEqual(e[0].host, "db.staging.example.net", "not the line's comment")
        XCTAssertEqual(e[0].type, "ed25519")
        XCTAssertEqual(e[0].shortFingerprint, "SHA256:7mQ2…kP0c")
        XCTAssertTrue(e[1].matches(host: "pi.local", port: 2222))
        XCTAssertFalse(e[1].matches(host: "pi.local", port: 22))
        XCTAssertEqual(e[2].host, "hashed")
        XCTAssertEqual(e.map(\.canForget), [true, true, false, false])
        XCTAssertEqual(e[3].mark, .revoked)

        func k(_ host: String, _ type: String, _ line: Int) -> KnownHostEntry { KnownHostEntry(host: host, type: type, fingerprint: "SHA256:\(line)", line: line) }
        let g = KnownServer.group([k("web", "rsa", 1), k("hashed", "rsa", 2), k("web", "ed25519", 3), k("hashed", "rsa", 4)])
        XCTAssertEqual(g.map { $0.keys.map(\.line) }, [[3, 1], [2], [4]], "one server, its best key first")
    }

    /// With the real ssh-keygen: hashed names of servers Tunnels knows come
    /// back, and forgetting one leaves the others.
    func testKnownServersFromTheRealFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("known-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func keygen(_ a: String...) throws { XCTAssertEqual(Spawn.run("/usr/bin/ssh-keygen", a)?.status, 0) }
        var keys: [String] = []
        for i in 0..<3 {
            try keygen("-q", "-t", "ed25519", "-N", "", "-f", dir + "/k\(i)")
            keys.append(try String(contentsOfFile: dir + "/k\(i).pub", encoding: .utf8).split(separator: " ").prefix(2).joined(separator: " "))
        }
        let file = dir + "/known_hosts"
        try "[db.example]:2222 \(keys[0])\nsecret.example \(keys[1])\n".write(toFile: file, atomically: true, encoding: .utf8)
        try keygen("-H", "-f", file)
        let plain = try String(contentsOfFile: file, encoding: .utf8) + "@cert-authority *.corp \(keys[2])\nweb.example \(keys[2]) web's note\n"
        try plain.write(toFile: file, atomically: true, encoding: .utf8)
        let e = HostKeys.entries(file: file, servers: [ServerKey(host: "db.example", port: 2222), ServerKey(host: "db.example", port: 22)])
        XCTAssertEqual(e.map(\.host), ["[db.example]:2222", "hashed", "*.corp", "web.example"])
        XCTAssertTrue(e.allSatisfy { $0.fingerprint.hasPrefix("SHA256:") })
        XCTAssertFalse(HostKeys.forget(e[1], file: file))
        XCTAssertFalse(HostKeys.forget(e[2], file: file))
        XCTAssertTrue(HostKeys.forget(e[0], file: file))
        XCTAssertEqual(HostKeys.entries(file: file).map(\.host), ["hashed", "*.corp", "web.example"])
    }
}
