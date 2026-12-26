import XCTest
@testable import TunnelsCore

/// Keys held by an ssh agent, against a real `ssh-agent` on a temporary
/// socket, and the diagnostics report.
final class AgentTests: XCTestCase {
    var dir: URL!
    var agentPID: String?
    var socket: String { dir.appendingPathComponent("agent.sock").path }

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: "/tmp/tunnels-agent-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Keep the written identity files out of the real Application Support.
        setenv("TUNNELS_HOME", dir.appendingPathComponent("home").path, 1)
    }

    override func tearDown() {
        if let p = agentPID { _ = shell("kill \(p)") }
        unsetenv("TUNNELS_HOME")
        try? FileManager.default.removeItem(at: dir)
    }

    @discardableResult
    func shell(_ cmd: String) -> String {
        let out = dir.appendingPathComponent("out-\(UUID().uuidString)")
        var pid: pid_t = 0
        let args = ["/bin/bash", "-c", "(\(cmd)) > '\(out.path)' 2>&1 < /dev/null"]
        var cargs = args.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        guard posix_spawn(&pid, "/bin/bash", nil, nil, &cargs, environ) == 0 else { return "" }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        defer { try? FileManager.default.removeItem(at: out) }
        return (try? String(contentsOf: out, encoding: .utf8)) ?? ""
    }

    /// Starts an agent holding `keys` (made here), returns their public lines.
    func startAgent(holding keys: [String]) throws -> [String: String] {
        var pubs: [String: String] = [:]
        for k in keys {
            shell("ssh-keygen -q -t ed25519 -N '' -C '\(k) key' -f '\(dir.appendingPathComponent(k).path)'")
            pubs[k] = try String(contentsOf: dir.appendingPathComponent(k + ".pub"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let out = shell("ssh-agent -s -a '\(socket)'")
        agentPID = out.components(separatedBy: "SSH_AGENT_PID=").dropFirst().first?.components(separatedBy: ";").first
        XCTAssertNotNil(agentPID, out)
        for k in keys {
            shell("SSH_AUTH_SOCK='\(socket)' ssh-add -q '\(dir.appendingPathComponent(k).path)'")
        }
        return pubs
    }

    func testListsKeysAndChecksTheChosenOne() throws {
        let pubs = try startAgent(holding: ["one", "two"])
        guard case .success(let keys) = AgentList.keys(socket: socket) else { return XCTFail("agent not read") }
        XCTAssertEqual(Set(keys.map(\.publicKey)), Set(pubs.values))
        XCTAssertEqual(Set(keys.map(\.comment)), ["one key", "two key"])

        let chosen = AgentKey(socket: socket, publicKey: pubs["two"]!)
        XCTAssertNil(AgentList.check(chosen), "a held key passes")

        // A key the agent doesn't hold stops the start before any login.
        shell("ssh-keygen -q -t ed25519 -N '' -C 'gone' -f '\(dir.appendingPathComponent("gone").path)'")
        let gone = try String(contentsOf: dir.appendingPathComponent("gone.pub"), encoding: .utf8)
        let missing = AgentKey(socket: socket, publicKey: gone)
        XCTAssertTrue(AgentList.check(missing)?.contains("doesn't offer the key") == true)
    }

    func testFailuresInPlainWords() throws {
        guard case .failure(.noSocket) = AgentList.keys(socket: dir.appendingPathComponent("none.sock").path) else {
            return XCTFail("missing socket")
        }
        _ = try startAgent(holding: [])
        guard case .failure(.empty) = AgentList.keys(socket: socket) else { return XCTFail("empty agent") }
        XCTAssertEqual(AgentList.Failure.notRunning(name: "1Password").description.contains("Open 1Password"), true)
    }

    func testCommandOffersOnlyTheAgentKey() throws {
        let pub = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDrNAfGUg3r7q/F3i4ERA38OqmcL8wmTmKdXB2znDunE deploy"
        let sock = "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
        let t = Tunnel(name: "t", host: "h", user: "u", keyPath: "/should/not/be/used",
                       forwards: [.local(9443, 9443)], agent: AgentKey(socket: sock, publicKey: pub))
        let a = SSHCommandBuilder(appleKeychain: true).arguments(for: t)
        XCTAssertEqual(a.filter { $0 == "-i" }.count, 1)
        let i = a[a.firstIndex(of: "-i")! + 1]
        XCTAssertEqual(i, t.agent!.identityFile.path)
        XCTAssertFalse(a.contains("/should/not/be/used"))
        XCTAssertTrue(a.contains("IdentitiesOnly=yes"))
        XCTAssertTrue(a.contains("IdentityAgent=\"" + NSHomeDirectory() + "/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock\""), "\(a)")
        XCTAssertFalse(a.contains("UseKeychain=yes"), "the macOS Keychain is for key files only")
        XCTAssertEqual(t.agent!.agentName, "1Password")
        XCTAssertEqual(t.agent!.label, "deploy (ED25519)")

        XCTAssertNil(t.agent!.writeIdentityFile())
        XCTAssertEqual(try String(contentsOf: t.agent!.identityFile, encoding: .utf8), pub + "\n")
        // The JSON keeps the public key only, and older files still load.
        let back = try JSONDecoder().decode(Tunnel.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back.agent, t.agent)
        XCTAssertNotEqual(t.configurationOnly, { var x = t; x.agent = nil; return x.configurationOnly }(), "changing the key restarts")
    }

    func testSSHConfigIdentityAgentAndPastedCommand() throws {
        let pubPath = dir.appendingPathComponent("deploy.pub").path
        try "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDrNAfGUg3r7q/F3i4ERA38OqmcL8wmTmKdXB2znDunE deploy\n"
            .write(toFile: pubPath, atomically: true, encoding: .utf8)
        let config = SSHConfig.parse("""
        Host app
          HostName app.example.net
          User deploy
          IdentityAgent "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
          IdentityFile \(pubPath)
          IdentitiesOnly yes
        """, home: "/Users/me")
        let (t, notes) = config.tunnel(from: "app", currentUser: "me")
        XCTAssertEqual(t.agent?.socket, "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock")
        XCTAssertEqual(t.agent?.comment, "deploy")
        XCTAssertEqual(t.keyPath, "")
        XCTAssertTrue(notes.isEmpty, "\(notes)")

        let r = SSHCommandParser.parse("ssh -N -o IdentityAgent=~/.1password/agent.sock -i \(pubPath) -L 9443:localhost:9443 me@h")
        guard case .success(let p) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(p.tunnel.agent?.socket, "~/.1password/agent.sock")
        XCTAssertEqual(p.tunnel.agent?.comment, "deploy")
        XCTAssertEqual(p.tunnel.keyPath, "")
    }

    func testDiagnosticsHideWhatIdentifiesYou() {
        var t = Tunnel(name: "App control", host: "cloud-01.example.net", user: "deploy",
                       keyPath: "/Users/me/.ssh/id_ed25519_app", forwards: [.local(9443, 9443)])
        t.healthCheck = HealthCheck(kind: .web, port: 9443, https: true)
        let info = RuntimeInfo(state: .failed(message: "The server refused the key for deploy@cloud-01.example.net."),
                               lastProblem: nil,
                               log: ["debug1: Connecting to cloud-01.example.net [192.0.2.10] port 22.",
                                     "debug1: Offering public key: /Users/me/.ssh/id_ed25519_app ED25519 SHA256:8SiEK+CyPspT0fvD9ZttMb6GaH0OHPQfhlm3nZYG6Dc explicit",
                                     "Authenticated to cloud-01.example.net at 12:34:56"],
                               events: [TunnelEvent(kind: .dropped, detail: "cloud-01.example.net went away")], pid: nil)
        let env = Diagnostics.Environment(appVersion: "0.11.0", macOS: "Version 26.1", ssh: "OpenSSH_9.9p2", architecture: "arm64")
        let snap = Diagnostics.TunnelSnapshot(tunnel: t, info: info, service: "answers", loginsUsed: 2, loginLimit: 3)

        let hidden = Diagnostics.report([snap], environment: env, home: "/Users/me")
        for secret in ["App control", "cloud-01", "deploy", "192.0.2", "id_ed25519_app", "/Users/me", "8SiEK"] {
            XCTAssertFalse(hidden.contains(secret), "leaked \(secret):\n\(hidden)")
        }
        XCTAssertTrue(hidden.contains("server-1"))
        XCTAssertTrue(hidden.contains("12:34:56"), "times are not taken for IPv6 addresses")
        XCTAssertTrue(hidden.contains("0.11.0") && hidden.contains("OpenSSH_9.9p2"))
        XCTAssertTrue(hidden.contains("2 of 3"))

        let shown = Diagnostics.report([snap], environment: env, showNames: true, home: "/Users/me")
        XCTAssertTrue(shown.contains("cloud-01.example.net"))
        XCTAssertFalse(shown.contains("8SiEK"), "fingerprints stay hidden")
        XCTAssertFalse(shown.contains("/Users/me"))
    }
}

#if os(Linux)
final class RunningAgentTests: XCTestCase {
    func testASocketThatIsNotThereGivesWayToTheAgentThatRuns() {
        var set: [String] = []
        let env = ["XDG_RUNTIME_DIR": "/run/u", "SSH_AUTH_SOCK": "/gone"]
        XCTAssertTrue(LocalAgent.useRunningAgent(environment: env, home: "/h", isSocket: { $0 == "/run/u/openssh_agent" }, set: { set.append($0) }))
        XCTAssertEqual(set, ["/run/u/openssh_agent"])
    }

    func testASocketThatIsThereIsLeftAlone() {
        var set: [String] = []
        XCTAssertTrue(LocalAgent.useRunningAgent(environment: ["SSH_AUTH_SOCK": "/mine"], home: "/h", isSocket: { _ in true }, set: { set.append($0) }))
        XCTAssertFalse(LocalAgent.useRunningAgent(environment: [:], home: "/h", isSocket: { _ in false }, set: { set.append($0) }))
        XCTAssertEqual(set, [])
    }
}
#endif

final class LockedKeyTests: XCTestCase {
    /// A jump host's locked key is reported behind the host's name, and is
    /// still the key to unlock.
    func testNamesTheLockedKeyOfTheTunnelAndOfAJumpHost() {
        var t = Tunnel(name: "web", host: "web.example.com", port: 22, user: "me", keyPath: "/k/one", forwards: [])
        XCTAssertEqual(Wording.lockedKey(of: t, said: Wording.keyNeedsAgent("/k/one")), "/k/one")
        XCTAssertNil(Wording.lockedKey(of: t, said: "Connection refused"))
        t.jump = JumpHost(host: "gate", user: "me", keyPath: "/k/two")
        XCTAssertEqual(Wording.lockedKey(of: t, said: "Jump host gate: " + Wording.keyNeedsAgent("/k/two")), "/k/two")
    }
}
