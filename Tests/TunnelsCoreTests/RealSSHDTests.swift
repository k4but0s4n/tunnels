import XCTest
import Foundation
@testable import TunnelsCore
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// End to end with the real `ssh` against a real `sshd` on a high port.
/// Opt in with `TUNNELS_REAL_SSHD=1` (it writes the test server's host key
/// to your ~/.ssh/known_hosts, so run it in a throwaway container or VM;
/// see README). Skipped otherwise.
final class RealSSHDTests: XCTestCase {
    var dir: URL!
    var agent: (pid: String, sock: String)?
    let port = 22022
    var sup: Supervisor?

    override func setUpWithError() throws {
        guard ProcessInfo.processInfo.environment["TUNNELS_REAL_SSHD"] == "1" else {
            throw XCTSkip("Set TUNNELS_REAL_SSHD=1 to run against a real sshd")
        }
        dir = URL(fileURLWithPath: "/tmp/tunnels-sshd-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for k in ["host", "good", "bad", "extra1", "extra2", "extra3"] {
            try sh("ssh-keygen -q -t ed25519 -N '' -f \(dir.path)/\(k)")
        }
        try sh("cp \(dir.path)/good.pub \(dir.path)/authorized_keys")
        try """
        Port \(port)
        ListenAddress 127.0.0.1
        HostKey \(dir.path)/host
        AuthorizedKeysFile \(dir.path)/authorized_keys
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        UsePAM no
        StrictModes no
        PidFile \(dir.path)/sshd.pid
        LogLevel VERBOSE
        AllowTcpForwarding yes
        MaxAuthTries 6
        Subsystem sftp internal-sftp
        """.write(to: dir.appendingPathComponent("sshd_config"), atomically: true, encoding: .utf8)
        try startSSHD()
        // Trust the test server's host key.
        let hostPub = try String(contentsOf: dir.appendingPathComponent("host.pub"), encoding: .utf8)
        let home = NSHomeDirectory()
        try sh("mkdir -p \(home)/.ssh && chmod 700 \(home)/.ssh && ssh-keygen -R '[127.0.0.1]:\(port)' >/dev/null 2>&1; true")
        let kh = "[127.0.0.1]:\(port) " + hostPub.split(separator: " ").prefix(2).joined(separator: " ") + "\n"
        try sh("printf '%s' '\(kh)' >> \(home)/.ssh/known_hosts")
        // An agent full of other keys: ssh must still offer only the chosen one.
        let out = try sh("ssh-agent -s")
        let sock = out.components(separatedBy: "SSH_AUTH_SOCK=")[1].components(separatedBy: ";")[0]
        let pid = out.components(separatedBy: "SSH_AGENT_PID=")[1].components(separatedBy: ";")[0]
        agent = (pid, sock)
        setenv("SSH_AUTH_SOCK", sock, 1)
        try sh("ssh-add -q \(dir.path)/extra1 \(dir.path)/extra2 \(dir.path)/extra3 \(dir.path)/bad")
    }

    override func tearDown() {
        sup?.shutdown()
        if dir != nil { _ = try? stopSSHD() }
        if let a = agent { _ = try? sh("kill \(a.pid)") }
        unsetenv("SSH_AUTH_SOCK")
    }

    func startSSHD() throws {
        // sshd puts itself in the background and writes its pid file.
        try sh("/usr/sbin/sshd -f \(dir.path)/sshd_config -E \(dir.path)/sshd.log")
        waitUntil(5, "sshd listening") { !TunnelValidator.isLocalPortFree(port) }
    }

    func stopSSHD() throws {
        // Stop the listener and every per-connection sshd, which drops tunnels.
        try sh("kill $(cat \(dir.path)/sshd.pid); pkill -f '^sshd: root' ; true")
        waitUntil(5, "sshd stopped") { TunnelValidator.isLocalPortFree(port) }
    }

    /// Runs a shell command with posix_spawn and waitpid. (Foundation's
    /// Process.waitUntilExit can hang on Linux while the supervisor's own
    /// children are running.) Output goes through a file.
    @discardableResult
    func sh(_ cmd: String) throws -> String {
        let out = dir.appendingPathComponent("sh-\(UUID().uuidString).out")
        defer { try? FileManager.default.removeItem(at: out) }
        let script = "(\(cmd)) > '\(out.path)' 2>/dev/null < /dev/null"
        var pid: pid_t = 0
        let args = ["/bin/bash", "-c", script]
        var cargs = args.map { strdup($0) } + [nil]
        defer { cargs.forEach { free($0) } }
        guard posix_spawn(&pid, "/bin/bash", nil, nil, &cargs, environ) == 0 else { return "" }
        var status: Int32 = 0
        while true {
            let r = waitpid(pid, &status, 0)
            if r == pid { break }
            if r == -1 && errno == EINTR { continue }
            // Someone else reaped it: wait until it is gone.
            while kill(pid, 0) == 0 { usleep(10_000) }
            break
        }
        return (try? String(contentsOf: out, encoding: .utf8)) ?? ""
    }

    var sshdLog: String { (try? String(contentsOf: dir.appendingPathComponent("sshd.log"), encoding: .utf8)) ?? "" }

    func banner(_ port: Int) -> String? {
        let r = try? sh("exec 3<>/dev/tcp/127.0.0.1/\(port) && timeout 2 head -c 7 <&3")
        return r
    }

    func makeSupervisor() -> Supervisor {
        var p = Policy()
        p.backoff = Backoff(steps: [0.5, 1])
        p.killGrace = 0.5
        let s = Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false))
        sup = s
        return s
    }

    func tunnel(key: String, forwards: [Forward]) -> Tunnel {
        Tunnel(name: "real", host: "127.0.0.1", port: port, user: NSUserName(), keyPath: dir.appendingPathComponent(key).path, forwards: forwards)
    }

    func testLooksWithoutLoggingIn() throws {
        let c = try ServerCheck.run(host: "127.0.0.1", port: port, user: "root").get()
        XCTAssertNotNil(c.software.openSSH)
        XCTAssertEqual(c.hostKey, "ssh-ed25519")
        XCTAssertEqual(c.identity, .known)
        XCTAssertEqual(c.logins, ["publickey"])
        XCTAssertFalse(c.offers.isEmpty)
        XCTAssertEqual(ServerCheck.run(host: "127.0.0.1", port: port, user: "root", knownHosts: "/dev/null").map(\.identity), .success(.new))
        XCTAssertEqual(ServerCheck.run(host: "127.0.0.1", port: 1, user: "root"), .failure(.unreachable))
    }

    func testForwardReverseDropAndReconnect() throws {
        let s = makeSupervisor()
        // Local forward to the sshd itself, and a reverse forward back to it.
        let t = tunnel(key: "good", forwards: [.local(18080, port), .remote(18081, port)])
        s.apply([t])
        waitUntil(10, "up") { s.info(t.id)?.state.isUp == true }
        XCTAssertEqual(banner(18080), "SSH-2.0", "local forward carries traffic")
        XCTAssertEqual(banner(18081), "SSH-2.0", "reverse forward carries traffic")
        // Exactly one key was offered, despite four other keys in the agent.
        XCTAssertEqual(sshdLog.components(separatedBy: "Failed publickey").count - 1, 0, sshdLog)
        XCTAssertTrue(s.info(t.id)!.log.contains { $0.contains("Authenticated to") })

        // The server goes away: the tunnel drops and waits.
        try stopSSHD()
        waitUntil(10, "dropped") { !(s.info(t.id)?.state.isUp ?? true) }
        // Connection refused while sshd is down does not use the login budget.
        usleep(1_500_000)
        XCTAssertLessThanOrEqual(s.loginAttempts(for: ServerKey(host: "127.0.0.1", port: port)), 2)
        try startSSHD()
        waitUntil(15, "back up") { s.info(t.id)?.state.isUp == true }
        XCTAssertEqual(banner(18080), "SSH-2.0")
        s.shutdown()
        XCTAssertTrue(TunnelValidator.isLocalPortFree(18080), "quit frees the port")
    }

    func testWrongKeyStopsAfterTwoAndOffersOnlyThatKey() throws {
        let s = makeSupervisor()
        let t = tunnel(key: "bad", forwards: [.local(18082, port)])
        s.apply([t])
        waitUntil(10, "failed") { s.info(t.id)?.state.isFailed == true }
        XCTAssertEqual(s.info(t.id)?.state, .failed(message: Wording.refusedStop))
        usleep(2_000_000)
        let log = sshdLog
        // Two connections, each offering exactly one key.
        let failed = log.components(separatedBy: "Failed publickey").count - 1
        XCTAssertEqual(failed, 2, log)
        XCTAssertFalse(log.contains("extra1"))
        XCTAssertEqual(s.loginAttempts(for: ServerKey(host: "127.0.0.1", port: port)), 2)
    }

    func testAgentKeyOffersOnlyThatKey() throws {
        // The agent holds the right key and four others (extra1-3, bad).
        guard let sock = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] else { return XCTFail("no agent") }
        try sh("SSH_AUTH_SOCK='\(sock)' ssh-add -q \(dir.path)/good")
        setenv("TUNNELS_HOME", dir.appendingPathComponent("home").path, 1)
        defer { unsetenv("TUNNELS_HOME") }
        let pub = try String(contentsOf: dir.appendingPathComponent("good.pub"), encoding: .utf8)
        let s = makeSupervisor()
        var t = tunnel(key: "good", forwards: [.local(18084, port)])
        t.keyPath = ""
        t.agent = AgentKey(socket: sock, publicKey: pub)
        s.apply([t])
        waitUntil(10, "up") { s.info(t.id)?.state.isUp == true }
        XCTAssertEqual(banner(18084), "SSH-2.0")
        // No other agent key was offered: not one failed publickey.
        XCTAssertEqual(sshdLog.components(separatedBy: "Failed publickey").count - 1, 0, sshdLog)
    }

    /// The saved password of a monitored server, with the real ssh and sshd.
    /// Needs root (it makes a login with a password), as in the container.
    func testAMonitorsSavedPassword() throws {
        guard getuid() == 0 else { throw XCTSkip("Needs root, for a login with a password") }
        let user = "tunnelspw"
        try sh("useradd -m -s /bin/bash \(user); echo '\(user):right-word' | chpasswd")
        defer { _ = try? sh("userdel -r \(user)") }
        try stopSSHD()
        let config = dir.appendingPathComponent("sshd_config")
        try String(contentsOf: config, encoding: .utf8).replacingOccurrences(of: "PasswordAuthentication no", with: "PasswordAuthentication yes")
            .replacingOccurrences(of: "KbdInteractiveAuthentication no", with: "KbdInteractiveAuthentication yes").write(to: config, atomically: true, encoding: .utf8)
        try startSSHD()
        let word = dir.appendingPathComponent("word"), asked = dir.appendingPathComponent("asked"), helper = dir.appendingPathComponent("helper")
        // Stands in for Tunnels, which reads the Keychain of a Mac.
        try "#!/bin/bash\necho \"$1\" >> '\(asked.path)'\necho '\(PasswordLogin.reading)' >&2\necho '\(PasswordLogin.given)' >&2\ncat '\(word.path)'\n".write(to: helper, atomically: true, encoding: .utf8)
        try sh("chmod 755 \(helper.path)")
        func say(_ w: String) throws { try (w + "\n").write(to: word, atomically: true, encoding: .utf8) }
        func times() -> Int { ((try? String(contentsOf: asked, encoding: .utf8)) ?? "").split(separator: "\n").count }
        func count(_ s: String) -> Int { sshdLog.components(separatedBy: s).count - 1 }
        func listed(_ address: String) -> HostList.Host {
            HostList.make(tunnels: [], config: [], up: [], recents: [], saved: [SavedHost(host: address, port: port, user: user, auth: .password)]).all[0]
        }
        func monitored(_ h: HostList.Host) -> Monitored { var m = Monitored(); m.add(h); m.usePassword(h); return m }
        func connection(_ m: Monitored, _ h: HostList.Host) -> Tunnel { Monitored.connection(m.list[0], to: h, helper: helper.path) }
        let h = listed("127.0.0.1")

        // The right one: a single login.
        try say("right-word")
        var s = makeSupervisor()
        let first = connection(monitored(h), h)
        s.apply([first])
        waitUntil(15, "up") { s.info(first.id)?.state.isUp == true }
        XCTAssertEqual(times(), 1)
        XCTAssertTrue(PasswordLogin.isPrompt(try String(contentsOf: asked, encoding: .utf8).trimmingCharacters(in: .newlines)), "ssh's own words")
        XCTAssertEqual(count("Accepted password for \(user)"), 1, sshdLog)
        s.shutdown()

        // A wrong one: exactly one try in the server's log.
        try say("wrong-word")
        var m = monitored(h)
        s = makeSupervisor()
        let stopped = expectation(description: "stopped")
        s.onPasswordStop = { _, why in XCTAssertEqual(why, .refused); stopped.fulfill() }
        s.apply([connection(m, h)])
        wait(for: [stopped], timeout: 15)
        usleep(2_500_000)
        XCTAssertEqual(times(), 2)
        XCTAssertEqual(count("Failed password for \(user)"), 1, sshdLog)
        XCTAssertEqual(count("Failed keyboard-interactive"), 0, sshdLog)
        s.shutdown()

        // After a restart it isn't tried again.
        m.passwordStopped(m.list[0].id, .refused)
        let store = MonitoredStore(directory: dir.appendingPathComponent("home"))
        try store.save(m)
        let again = try XCTUnwrap(store.load())
        XCTAssertEqual(Monitored.problem(h, again.entry(h), isKnown: { _ in true }), .stopped(.refused))
        XCTAssertNil(connection(again, h).passwordLogin)

        // Another server answers there: no password goes to it.
        try say("right-word")
        try sh("ssh-keygen -q -t ed25519 -N '' -f \(dir.path)/other")
        let other = try String(contentsOf: dir.appendingPathComponent("other.pub"), encoding: .utf8).split(separator: " ").prefix(2).joined(separator: " ")
        try sh("ssh-keygen -R '[127.0.0.1]:\(port)'; echo '[127.0.0.1]:\(port) \(other)' >> \(NSHomeDirectory())/.ssh/known_hosts")
        s = makeSupervisor()
        let t = connection(monitored(h), h)
        s.apply([t])
        waitUntil(15, "failed") { s.info(t.id)?.state.isFailed == true }
        usleep(1_500_000)
        XCTAssertEqual(times(), 2, "not even asked for")
        XCTAssertEqual(count("password for \(user)"), 2, sshdLog)
        s.shutdown()

        // A public address: never.
        let far = listed("203.0.113.5"), p = connection(monitored(far), far)
        s = makeSupervisor()
        s.apply([p])
        waitUntil(5, "held") { s.info(p.id)?.lastProblem == Wording.passwordOnlyPrivate }
        XCTAssertEqual(s.loginAttempts(for: ServerKey(host: "203.0.113.5", port: port)), 0)
        XCTAssertEqual(times(), 2)
    }

    func testTestConnection() throws {
        let s = makeSupervisor()
        let e = expectation(description: "test")
        s.testConnection(tunnel(key: "good", forwards: [])) { ok, msg in
            XCTAssertTrue(ok, msg)
            e.fulfill()
        }
        wait(for: [e], timeout: 20)
    }

    func testUnknownHostKeyStops() throws {
        try sh("ssh-keygen -R '[127.0.0.1]:\(port)' >/dev/null 2>&1; true")
        let s = makeSupervisor()
        let t = tunnel(key: "good", forwards: [.local(18083, port)])
        s.apply([t])
        waitUntil(10, "failed") { s.info(t.id)?.state.isFailed == true }
        if case .failed(let m)? = s.info(t.id)?.state { XCTAssertTrue(m.contains("does not know the server's identity"), m) }
    }

    /// A port list on a server whose tunnel is up goes over the tunnel's
    /// connection: the server sees no second login and the limit is not used.
    /// Another address for the same server works when it shows the identity
    /// that was trusted, though that address itself was never trusted. Another
    /// server there is turned away before any login.
    func testAnotherWayMustBeTheSameServer() throws {
        let s = makeSupervisor()
        let server = ServerKey(host: "127.0.0.1", port: port)
        var b = WaysBook()
        b.set(ServerWays(server: server, ways: [ServerWay(name: "Other name", host: "localhost", port: port)]))
        s.setWays(b)
        let t = tunnel(key: "good", forwards: [.local(18090, port)])
        s.apply([t])
        waitUntil(10, "up") { s.info(t.id)?.state.isUp == true }
        XCTAssertEqual(s.info(t.id)?.way?.host, "localhost")
        s.shutdown()

        let other = 22023
        try sh("sed -e 's/^Port .*/Port \(other)/' -e 's#/host$#/extra1#' -e 's#sshd.pid#other.pid#' \(dir.path)/sshd_config > \(dir.path)/other_config; /usr/sbin/sshd -f \(dir.path)/other_config -E \(dir.path)/other.log")
        defer { _ = try? sh("kill $(cat \(dir.path)/other.pid)") }
        waitUntil(5, "the other sshd") { !TunnelValidator.isLocalPortFree(other) }
        let s2 = makeSupervisor()
        b.set(ServerWays(server: server, ways: [ServerWay(name: "VPN", host: "127.0.0.1", port: other), ServerWay(name: "Other name", host: "localhost", port: port)]))
        s2.setWays(b)
        s2.apply([t])
        waitUntil(10, "stopped") { s2.info(t.id)?.state.isFailed == true }
        XCTAssertTrue(s2.info(t.id)?.lastProblem?.contains("did not show the identity") == true, s2.info(t.id)?.lastProblem ?? "")
        let log = try String(contentsOf: dir.appendingPathComponent("other.log"), encoding: .utf8)
        XCTAssertFalse(log.contains("Accepted") || log.contains("Failed publickey") || log.contains("Postponed"), log)
    }

    /// "Run on several": over an open connection without a login, and one
    /// that is counted only when it was agreed to.
    func testRunningACommandOverTheOpenConnection() throws {
        let cm = "/tmp/tcm-\(UUID().uuidString.prefix(6))"
        try FileManager.default.createDirectory(atPath: cm, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let s = Supervisor(builder: SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false, controlDirectory: cm))
        sup = s
        s.watchPorts = false
        let t = tunnel(key: "good", forwards: [.local(18092, port)])
        guard case .refused = s.scriptPlan(for: t, mayLogIn: false) else { return XCTFail("it would have logged in") }
        XCTAssertEqual(s.loginAttempts(for: ServerKey(host: t.host, port: t.port)), 0)
        guard case .login(let alone, _) = s.scriptPlan(for: t, mayLogIn: true) else { return XCTFail("one login") }
        let a = ServerRun().run("echo \"it's $((1 + 1))\"; exit 4", .login(arguments: alone, environment: [:]), tunnel: t, limit: 20)
        XCTAssertEqual([a.text, a.problem], ["it's 2", nil])
        XCTAssertEqual(a.code, 4)
        XCTAssertEqual(s.loginAttempts(for: ServerKey(host: t.host, port: t.port)), 1)
        s.apply([t])
        waitUntil(10, "up") { s.openWay(for: t) == .tunnel }
        guard case .reuse(let over, _, _) = s.scriptPlan(for: t, mayLogIn: false) else { return XCTFail("over the tunnel") }
        XCTAssertEqual(ServerRun().run("echo over", .over(arguments: over), tunnel: t, limit: 20).text, "over")
        XCTAssertEqual(s.loginAttempts(for: ServerKey(host: t.host, port: t.port)), 2)
    }

    /// "Replace a key": the new one gets the old one's line, logs in alone,
    /// and only then the old one goes. Two logins, and none for the first
    /// step while the tunnel is up.
    func testReplacingAKey() throws {
        try stopSSHD()
        let conf = dir.appendingPathComponent("sshd_config"), keys = NSHomeDirectory() + "/.ssh/authorized_keys"
        try String(contentsOf: conf, encoding: .utf8).replacingOccurrences(of: "\(dir.path)/authorized_keys", with: keys).write(to: conf, atomically: true, encoding: .utf8)
        func pub(_ n: String) throws -> String { try String(contentsOf: dir.appendingPathComponent(n + ".pub"), encoding: .utf8).trimmingCharacters(in: .newlines) }
        let old = try pub("good"), new = try pub("bad"), other = try pub("extra1")
        try sh("[ ! -e \(keys) ]")
        defer { _ = try? sh("rm -f \(keys) \(keys).tunnels-old") }
        try "\(other)\nno-X11-forwarding \(old)\n".write(toFile: keys, atomically: true, encoding: .utf8)
        try startSSHD()
        let cm = "/tmp/tcm-\(UUID().uuidString.prefix(6))"
        try FileManager.default.createDirectory(atPath: cm, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let s = Supervisor(builder: SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false, controlDirectory: cm))
        sup = s
        s.watchPorts = false
        let t = tunnel(key: "good", forwards: [.local(18093, port)]), server = ServerKey(host: t.host, port: t.port)
        s.apply([t])
        waitUntil(10, "up") { s.openWay(for: t) == .tunnel }
        let a = try XCTUnwrap(KeyUses(tunnels: [t], hosts: [], identities: []).accounts(of: t.keyPath).first)
        let next = a.with(key: dir.path + "/bad")
        func way(_ p: TerminalPlan) -> KeyWork.Way {
            switch p {
            case .reuse(let a, _, _), .login(let a, _): return .go(a, [:])
            case .refused(let why): return .no(why)
            }
        }
        var both = ""
        let end = KeyWork.run(old: old, new: new, ssh: "/usr/bin/ssh", limit: 20,
                              first: { way(s.scriptPlan(for: t, mayLogIn: false, command: $0)) },
                              second: { way(s.singleLogin(for: next.tunnel, command: $0)) }, checking: {},
                              save: { both = (try? String(contentsOfFile: keys, encoding: .utf8)) ?? ""; return true })
        XCTAssertEqual(end, .replaced(old: .removed))
        XCTAssertTrue(both.contains(old) && both.contains(new))
        XCTAssertEqual(try String(contentsOfFile: keys, encoding: .utf8), "\(other)\nno-X11-forwarding \(new)\n")
        XCTAssertEqual(s.loginAttempts(for: server), 2)
        XCTAssertEqual(s.info(t.id)?.state.isUp, true)
        // The old one is out: the check with it fails and changes nothing.
        let back = KeyWork.run(old: new, new: old, ssh: "/usr/bin/ssh", limit: 20, first: { _ in way(s.singleLogin(for: next.tunnel, command: "echo '\(KeyScript.mark) has 1 1'")) },
                               second: { way(s.singleLogin(for: t, command: $0)) }, checking: {}, save: { XCTFail("saved"); return true })
        guard case .failed = back else { return XCTFail("\(back)") }
    }

    /// From one way in to another, then who can get in, and one of them out.
    func testMovingToAKeyAndTakingAnotherOff() throws {
        try stopSSHD()
        let conf = dir.appendingPathComponent("sshd_config"), keys = NSHomeDirectory() + "/.ssh/authorized_keys"
        try String(contentsOf: conf, encoding: .utf8).replacingOccurrences(of: "\(dir.path)/authorized_keys", with: keys).write(to: conf, atomically: true, encoding: .utf8)
        func pub(_ n: String) throws -> String { try String(contentsOf: dir.appendingPathComponent(n + ".pub"), encoding: .utf8).trimmingCharacters(in: .newlines) }
        try sh("[ ! -e \(keys) ]")
        defer { _ = try? sh("rm -f \(keys) \(keys).tunnels-old") }
        try (pub("good") + "\n" + pub("extra1") + "\n").write(toFile: keys, atomically: true, encoding: .utf8)
        try startSSHD()
        var b = SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false)
        let s = Supervisor(builder: b), now = tunnel(key: "good", forwards: []), next = tunnel(key: "bad", forwards: [])
        sup = s
        func way(_ p: TerminalPlan) -> KeyWork.Way {
            switch p {
            case .reuse(let a, _, _), .login(let a, _): return .go(a, [:])
            case .refused(let why): return .no(why)
            }
        }
        var saved = false
        XCTAssertEqual(KeyMove.run(publicKey: try pub("bad"), password: true, first: { way(s.singleLogin(for: now, command: $0)) }, second: { way(s.singleLogin(for: next, command: $0)) }, save: { saved = true; return true }), .moved)
        XCTAssertTrue(saved)
        let who = try KeyAccess.read(way(s.scriptPlan(for: next, mayLogIn: true, command: KeyAccess.command))).get().keys
        XCTAssertEqual(who.map(\.blob), try ["good", "extra1", "bad"].map { AgentKey(socket: "", publicKey: try pub($0)).blob })
        XCTAssertEqual(KeyTakeOff.run(gone: who[1].publicKey, mine: try pub("bad")) { way(s.singleLogin(for: next, command: $0)) }, .removed)
        XCTAssertEqual(try String(contentsOfFile: keys, encoding: .utf8).split(separator: "\n").count, 2)
        // A way in that isn't there changes nothing.
        guard case .stays = KeyTakeOff.run(gone: who[0].publicKey, mine: who[1].publicKey, login: { way(s.singleLogin(for: tunnel(key: "extra1", forwards: []), command: $0)) }) else { return XCTFail("took one off") }

        // A server that can't encrypt as asked stops its tunnel, and nothing is sent.
        try sh("echo 'KexAlgorithms curve25519-sha256' >> \(conf.path)")
        try stopSSHD()
        try startSSHD()
        b.postQuantum = { _ in true }
        let strict = Supervisor(builder: b), t = tunnel(key: "bad", forwards: [.local(18094, port)])
        defer { strict.shutdown() }
        strict.apply([t])
        waitUntil(10, "stopped") { if case .failed? = strict.info(t.id)?.state { return true }; return false }
        XCTAssertEqual(strict.info(t.id)?.lastProblem, Wording.problem(.noEncryption(here: !EncryptionRules.canHere), tunnel: t))
    }

    /// The health of a server is read over a tunnel's connection: no login.
    func testHealthOverTheOpenConnection() throws {
        let cm = "/tmp/tcm-\(UUID().uuidString.prefix(6))"
        try FileManager.default.createDirectory(atPath: cm, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let builder = SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false, controlDirectory: cm)
        let s = Supervisor(builder: builder)
        sup = s
        s.watchPorts = false
        let t = tunnel(key: "good", forwards: [.local(18091, port)])
        XCTAssertNil(s.connectionPath(for: t.id))
        s.apply([t])
        waitUntil(10, "up") { s.connectionPath(for: t.id) != nil }
        let script = RemoteScript(tunnel: t, controlPath: try XCTUnwrap(s.connectionPath(for: t.id)), builder: builder)
        let h = try XCTUnwrap(script.run(ServerHealth.script).flatMap(ServerHealth.parse))
        XCTAssertNotNil(h.disk)
        XCTAssertNotNil(h.memoryPercent)
        XCTAssertEqual(sshdLog.components(separatedBy: "Accepted publickey").count - 1, 1, "the tunnel's own login only")
        s.apply([])
        waitUntil(5, "gone") { !script.isReady }
        XCTAssertNil(script.run(ServerHealth.script))
        XCTAssertEqual(sshdLog.components(separatedBy: "Accepted publickey").count - 1, 1)
    }

    func testPortListReusesTheTunnelsLogin() throws {
        var p = Policy()
        p.backoff = Backoff(steps: [0.5, 1])
        p.killGrace = 0.5
        let cm = dir.appendingPathComponent("cm").path
        try FileManager.default.createDirectory(atPath: cm, withIntermediateDirectories: true)
        let s = Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false, controlDirectory: cm))
        sup = s
        let t = tunnel(key: "good", forwards: [.local(18085, port)])
        s.apply([t])
        waitUntil(10, "up") { s.info(t.id)?.state.isUp == true }
        let server = ServerKey(host: "127.0.0.1", port: port)
        XCTAssertEqual(s.loginAttempts(for: server), 1)
        XCTAssertEqual(sshdLog.components(separatedBy: "Accepted publickey").count - 1, 1)

        let e = expectation(description: "ports")
        s.serverPorts(t) { o, listing in
            XCTAssertTrue(o.ok, o.message)
            XCTAssertTrue(o.reused)
            // The command ran on the server (this container may have no `ss`).
            XCTAssertNotNil(listing, "\(o.lines)")
            XCTAssertTrue(o.lines.contains("@@tunnels end"), "\(o.lines)")
            e.fulfill()
        }
        wait(for: [e], timeout: 20)
        XCTAssertEqual(s.loginAttempts(for: server), 1, "no login counted")
        XCTAssertEqual(sshdLog.components(separatedBy: "Accepted publickey").count - 1, 1, "no new login on the server")
        XCTAssertEqual(banner(18085), "SSH-2.0", "the tunnel still carries traffic")

        // Paused: the shared connection is gone with it, and a port list
        // logs in again, counted.
        var paused = t
        paused.paused = true
        s.apply([paused])
        waitUntil(5, "socket gone") { !FileManager.default.fileExists(atPath: SSHCommandBuilder(controlDirectory: cm).controlPath(for: t)!) }
        let e2 = expectation(description: "ports again")
        s.serverPorts(paused) { o, _ in
            XCTAssertTrue(o.ok, o.message)
            XCTAssertFalse(o.reused)
            e2.fulfill()
        }
        wait(for: [e2], timeout: 20)
        XCTAssertEqual(s.loginAttempts(for: server), 2)
    }

    /// The built-in terminal opens over the tunnel's connection (no login),
    /// and once the tunnel is paused, each tab is a counted login, up to the
    /// limit.
    func testTerminalReusesTheTunnelsLogin() throws {
        var p = Policy()
        // The test sshd is on 127.0.0.1, which counts as this Mac's own network;
        // hold it to the public limit of 3 so the 4th login below must wait.
        p.maxPrivateLoginAttempts = 3
        p.backoff = Backoff(steps: [0.5, 1])
        p.killGrace = 0.5
        let cm = dir.appendingPathComponent("cm").path
        try FileManager.default.createDirectory(atPath: cm, withIntermediateDirectories: true)
        let s = Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false, controlDirectory: cm))
        sup = s
        let t = tunnel(key: "good", forwards: [.local(18086, port)])
        s.apply([t])
        waitUntil(10, "up") { s.info(t.id)?.state.isUp == true }
        let server = ServerKey(host: "127.0.0.1", port: port)

        guard case .reuse(let args, let via, _) = s.terminalPlan(for: t, command: "echo terminal-$((40+2))") else {
            return XCTFail("\(s.terminalPlan(for: t))")
        }
        XCTAssertTrue(via.contains(t.name), via)
        let r = try XCTUnwrap(Spawn.run("/usr/bin/ssh", args))
        XCTAssertTrue(r.stdout.contains("terminal-42"), r.stdout)
        XCTAssertEqual(s.loginAttempts(for: server), 1, "no login counted")
        XCTAssertEqual(sshdLog.components(separatedBy: "Accepted publickey").count - 1, 1, "no new login on the server")

        var paused = t
        paused.paused = true
        s.apply([paused])
        waitUntil(5, "socket gone") { !FileManager.default.fileExists(atPath: SSHCommandBuilder(controlDirectory: cm).controlPath(for: t)!) }

        // A tab that logs in itself shares its connection with the next tab.
        guard case .login(let first, let master?) = s.terminalPlan(for: paused, command: "sleep 8") else { return XCTFail() }
        let tab = Process()
        tab.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        tab.arguments = first
        tab.standardInput = FileHandle.nullDevice
        tab.standardOutput = FileHandle.nullDevice
        tab.standardError = FileHandle.nullDevice
        try tab.run()
        defer { tab.terminate() }
        waitUntil(5, "tab's shared connection") { Supervisor.isSocket(master) }
        XCTAssertEqual(s.loginAttempts(for: server), 2)
        guard case .reuse(let second, let via2, _) = s.terminalPlan(for: paused, command: "echo second-tab") else { return XCTFail() }
        XCTAssertEqual(via2, "an open tab's login")
        let r2 = try XCTUnwrap(Spawn.run("/usr/bin/ssh", second))
        XCTAssertTrue(r2.stdout.contains("second-tab"), r2.stdout)
        XCTAssertEqual(s.loginAttempts(for: server), 2, "the second tab costs no login")
        // Required from now on: that connection was made without it.
        var strict = SSHCommandBuilder(controlDirectory: cm)
        strict.postQuantum = { _ in true }
        XCTAssertNil(Supervisor(builder: strict).openWay(for: paused))
        XCTAssertEqual(sshdLog.components(separatedBy: "Accepted publickey").count - 1, 2)

        // Files go over the same connection.
        let batch = dir.appendingPathComponent("batch").path
        try "ls -la /etc\n".write(toFile: batch, atomically: true, encoding: .utf8)
        let listing = try XCTUnwrap(Spawn.run("/usr/bin/sftp", SSHCommandBuilder(controlDirectory: cm).sftpArguments(for: paused, over: master, batchFile: batch)))
        XCTAssertTrue(RemoteFiles.parseListing(listing.stdout).contains { $0.name == "passwd" }, listing.stdout)
        let files = RemoteFiles(tunnel: paused, controlPath: master, builder: SSHCommandBuilder(controlDirectory: cm))
        let mine = dir.appendingPathComponent("é [1].txt"), place = dir.appendingPathComponent("on server").path
        try FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true)
        try "one".write(to: mine, atomically: true, encoding: .utf8)
        guard case .success = files.upload(mine, to: place + "/é [1].txt", replacing: false) else { return XCTFail("a new file") }
        try "two".write(to: mine, atomically: true, encoding: .utf8)
        guard case .failure(.exists) = files.upload(mine, to: place + "/é [1].txt", replacing: false) else { return XCTFail("a file that is there") }
        XCTAssertEqual(try String(contentsOfFile: place + "/é [1].txt", encoding: .utf8), "one")
        guard case .success = files.upload(mine, to: place + "/é [1].txt", replacing: true) else { return XCTFail("replacing it") }
        XCTAssertEqual(try String(contentsOfFile: place + "/é [1].txt", encoding: .utf8), "two")
        XCTAssertEqual(try files.list(place).get().map(\.name), ["é [1].txt"])
        XCTAssertEqual(s.loginAttempts(for: server), 2)

        tab.waitUntilExit()
        waitUntil(5, "tab ended") { !Supervisor.isSocket(master) }
        guard case .login = s.terminalPlan(for: paused) else { return XCTFail() }
        guard case .refused(let why) = s.terminalPlan(for: paused) else { return XCTFail("the 4th login in 10 min must wait") }
        XCTAssertTrue(why.contains("Not connecting now"), why)
    }

    /// A server started on the server while the tunnel is up shows up by
    /// itself, found over the tunnel's connection: no login is counted.
    func testNewPortShowsUpWithoutALogin() throws {
        // The listing needs ss, netstat or lsof on the server (this machine).
        guard ["/usr/bin/ss", "/bin/ss", "/usr/sbin/ss", "/usr/bin/netstat", "/usr/sbin/lsof", "/usr/bin/lsof"]
            .contains(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw XCTSkip("No ss, netstat or lsof here to list ports")
        }
        var p = Policy()
        p.backoff = Backoff(steps: [0.5, 1])
        p.killGrace = 0.5
        p.portWatchFirst = 0.3
        p.portWatchEvery = 0.5
        let cm = dir.appendingPathComponent("cm").path
        try FileManager.default.createDirectory(atPath: cm, withIntermediateDirectories: true)
        let s = Supervisor(policy: p, builder: SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false, controlDirectory: cm))
        sup = s
        let t = tunnel(key: "good", forwards: [.local(18086, port)])
        s.apply([t])
        waitUntil(10, "up") { s.info(t.id)?.state.isUp == true }
        usleep(1_500_000) // the baseline listing
        XCTAssertEqual(s.info(t.id)?.newPorts.count, 0)
        let server = try sh("cd \(dir.path) && (python3 -m http.server 18977 --bind 127.0.0.1 >/dev/null 2>&1 & echo $!)")
        defer { _ = try? sh("kill \(server.trimmingCharacters(in: .whitespacesAndNewlines))") }
        waitUntil(10, "new port") { s.info(t.id)?.newPorts.contains { $0.port == 18977 } == true }
        let seen = s.info(t.id)?.newPorts.first { $0.port == 18977 }
        XCTAssertEqual(seen?.localOnly, true)
        XCTAssertEqual(s.loginAttempts(for: ServerKey(host: "127.0.0.1", port: port)), 1, "the watch never logs in")
        XCTAssertEqual(sshdLog.components(separatedBy: "Accepted publickey").count - 1, 1)
    }

    /// Two jump hosts before the server (all the test sshd), and a forward
    /// to a Unix socket on the server.
    func testJumpChainAndSocketForward() throws {
        let sockPath = dir.appendingPathComponent("svc.sock").path
        let script = dir.appendingPathComponent("svc.py")
        try "import socket, sys\ns = socket.socket(socket.AF_UNIX)\ns.bind(sys.argv[1])\ns.listen(1)\nc, _ = s.accept()\nc.sendall(b'SOCKOK')\nc.close()\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try sh("python3 \(script.path) \(sockPath) >/dev/null 2>&1 &")
        waitUntil(5, "socket") { FileManager.default.fileExists(atPath: sockPath) }
        let s = makeSupervisor()
        var f = Forward.local(18087, 0)
        f.targetSocket = sockPath
        var t = tunnel(key: "good", forwards: [f])
        let hop = JumpHost(host: "127.0.0.1", port: port, user: NSUserName(), keyPath: dir.appendingPathComponent("good").path)
        t.viaJumps = [hop]
        t.jump = hop
        s.apply([t])
        waitUntil(15, "up") { s.info(t.id)?.state.isUp == true }
        if s.info(t.id)?.state.isUp != true { print(s.info(t.id)?.log.joined(separator: "\n") ?? "") }
        XCTAssertEqual(banner(18087), "SOCKOK", "the socket on the server answers through two hops")
        // Three logins on the server: two hops and the tunnel itself.
        XCTAssertEqual(sshdLog.components(separatedBy: "Accepted publickey").count - 1, 3, sshdLog)
        XCTAssertEqual(sshdLog.components(separatedBy: "Failed publickey").count - 1, 0)
    }

    /// A port added to a tunnel that is up, and taken away again, over the
    /// connection that is there.
    func testForwardsComeAndGoOnTheOpenConnection() throws {
        let cm = dir.appendingPathComponent("cm").path
        try FileManager.default.createDirectory(atPath: cm, withIntermediateDirectories: true)
        let s = Supervisor(builder: SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false, controlDirectory: cm))
        sup = s
        let t = tunnel(key: "good", forwards: [.local(18087, port)])
        s.apply([t])
        waitUntil(10, "up") { s.info(t.id)?.state.isUp == true }
        waitUntil(5, "shared connection") { s.keepsConnection(t) }
        let was = s.info(t.id)?.state
        var more = t
        more.forwards.append(.local(18088, port))
        s.apply([more])
        waitUntil(5, "the new port answers") { banner(18088) == "SSH-2.0" }
        s.apply([t])
        waitUntil(5, "the new port is gone") { TunnelValidator.isLocalPortFree(18088) }
        // One that ssh was started with goes the same way.
        var other = t
        other.forwards = [.local(18089, port)]
        s.apply([other])
        waitUntil(5, "swapped") { banner(18089) == "SSH-2.0" && TunnelValidator.isLocalPortFree(18087) }
        XCTAssertEqual(s.info(t.id)?.state, was)
        XCTAssertEqual(sshdLog.components(separatedBy: "Accepted publickey").count - 1, 1, "one login")
    }
}
