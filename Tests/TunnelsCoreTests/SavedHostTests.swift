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
