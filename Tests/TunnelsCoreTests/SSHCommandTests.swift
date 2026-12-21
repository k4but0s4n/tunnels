import XCTest
@testable import TunnelsCore

final class SSHCommandTests: XCTestCase {
    let b = SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false)

    func tunnel(_ f: [Forward], jump: JumpHost? = nil) -> Tunnel {
        Tunnel(name: "t", host: "server.example", port: 2222, user: "me", keyPath: "/Users/me/.ssh/id_ed25519", forwards: f, jump: jump)
    }

    func optionValues(_ a: [String]) -> [String] {
        a.indices.filter { a[$0] == "-o" }.map { a[$0 + 1] }
    }

    func assertSafe(_ a: [String], file: StaticString = #filePath, line: UInt = #line) {
        let opts = optionValues(a)
        for req in SSHCommandBuilder.requiredOptions {
            XCTAssertTrue(opts.contains(req), "missing \(req)", file: file, line: line)
        }
        XCTAssertTrue(opts.contains("IdentitiesOnly=yes"), file: file, line: line)
        XCTAssertEqual(a.filter { $0 == "-i" }.count, 1, "exactly one key", file: file, line: line)
        XCTAssertFalse(opts.contains { $0.lowercased().hasPrefix("identityfile") }, file: file, line: line)
        XCTAssertFalse(opts.contains { $0.lowercased().hasPrefix("stricthostkeychecking=no") }, file: file, line: line)
        // No config file may add keys.
        let f = a.firstIndex(of: "-F")
        XCTAssertNotNil(f, file: file, line: line)
        XCTAssertEqual(a[f! + 1], "none", file: file, line: line)
    }

    func testLocalForward() {
        let a = b.arguments(for: tunnel([.local(9443, 9443)]))
        assertSafe(a)
        XCTAssertEqual(a.first, "-N")
        XCTAssertTrue(a.contains("-L"))
        XCTAssertEqual(a[a.firstIndex(of: "-L")! + 1], "9443:localhost:9443")
        XCTAssertEqual(a[a.firstIndex(of: "-i")! + 1], "/Users/me/.ssh/id_ed25519")
        XCTAssertEqual(a[a.firstIndex(of: "-p")! + 1], "2222")
        XCTAssertEqual(a[a.firstIndex(of: "-l")! + 1], "me")
        XCTAssertEqual(Array(a.suffix(2)), ["--", "server.example"])
    }

    func testReverseForwardDefaultsToLoopback() {
        let a = b.arguments(for: tunnel([.remote(2222, 22)]))
        assertSafe(a)
        XCTAssertEqual(a[a.firstIndex(of: "-R")! + 1], "2222:localhost:22")
        let a2 = b.arguments(for: tunnel([.remote(2222, 22, bind: "localhost")]))
        XCTAssertEqual(a2[a2.firstIndex(of: "-R")! + 1], "2222:localhost:22")
    }

    func testReverseForwardWithBindAddress() {
        let f = Forward.remote(8080, to: "192.168.1.5", 80, bind: "0.0.0.0")
        XCTAssertTrue(f.needsGatewayPorts)
        let a = b.arguments(for: tunnel([f]))
        XCTAssertEqual(a[a.firstIndex(of: "-R")! + 1], "0.0.0.0:8080:192.168.1.5:80")
    }

    func testSocks() {
        let a = b.arguments(for: tunnel([.socks(1080)]))
        assertSafe(a)
        XCTAssertEqual(a[a.firstIndex(of: "-D")! + 1], "1080")
    }

    func testSeveralForwardsOneConnection() {
        let a = b.arguments(for: tunnel([.local(9443, 9443), .remote(2222, 22), .socks(1080), .local(5432, to: "db.internal", 5432)]))
        assertSafe(a)
        XCTAssertEqual(a.filter { $0 == "-L" }.count, 2)
        XCTAssertEqual(a.filter { $0 == "-R" }.count, 1)
        XCTAssertEqual(a.filter { $0 == "-D" }.count, 1)
        XCTAssertTrue(a.contains("5432:db.internal:5432"))
    }

    func testIPv6TargetIsBracketed() {
        let a = b.arguments(for: tunnel([.local(8080, to: "::1", 80)]))
        XCTAssertTrue(a.contains("8080:[::1]:80"))
    }

    func testTestModeRunsTrueWithoutForwards() {
        let a = b.arguments(for: tunnel([.local(9443, 9443)]), mode: .test)
        assertSafe(a)
        XCTAssertFalse(a.contains("-N"))
        XCTAssertFalse(a.contains("-L"))
        XCTAssertEqual(Array(a.suffix(3)), ["--", "server.example", "true"])
        XCTAssertTrue(optionValues(a).contains("BatchMode=yes"))
    }

    func testJumpHostHasItsOwnSingleKeyAndSameRules() {
        let j = JumpHost(host: "bastion.example", port: 22, user: "jump", keyPath: "/k/jump key")
        let a = b.arguments(for: tunnel([.local(1, 2)], jump: j))
        assertSafe(a)
        let pc = optionValues(a).first { $0.hasPrefix("ProxyCommand=") }!
        XCTAssertTrue(pc.contains("-F none"))
        XCTAssertTrue(pc.contains("IdentitiesOnly=yes"))
        XCTAssertTrue(pc.contains("BatchMode=yes"))
        XCTAssertTrue(pc.contains("StrictHostKeyChecking=yes"))
        XCTAssertEqual(pc.components(separatedBy: " -i ").count, 2, "one key for the jump")
        XCTAssertTrue(pc.contains("'/k/jump key'"))
        XCTAssertTrue(pc.contains("-W '[%h]:%p'"))
        XCTAssertTrue(pc.hasSuffix("bastion.example"))
    }

    func testAppleKeychainOption() {
        let mac = SSHCommandBuilder(appleKeychain: true)
        let a = mac.arguments(for: tunnel([.local(1, 2)]))
        XCTAssertTrue(optionValues(a).contains("UseKeychain=yes"))
        XCTAssertEqual(a.filter { $0 == "-i" }.count, 1)
    }

    func testCommandLineIsQuotedForTerminal() {
        var t = tunnel([.local(9443, 9443)])
        t.keyPath = "/Users/me/my keys/id"
        let line = b.commandLine(for: t)
        XCTAssertTrue(line.hasPrefix("/usr/bin/ssh -N -F none -o IdentitiesOnly=yes"))
        XCTAssertTrue(line.contains("-i '/Users/me/my keys/id'"))
        XCTAssertEqual(shellQuote("it's"), "'it'\\''s'")
        XCTAssertEqual(shellQuote("plain-word"), "plain-word")
    }

    // MARK: One login, reused

    func testTunnelSharesItsConnectionWhenAFolderIsSet() {
        let shared = SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false, controlDirectory: "/tmp/cm")
        let t = Tunnel(name: "db", host: "example.com", user: "me", keyPath: "/k", forwards: [.local(5432, 5432)])
        let cp = shared.controlPath(for: t)!
        XCTAssertTrue(cp.hasPrefix("/tmp/cm/"))
        XCTAssertEqual(cp.count, "/tmp/cm/".count + 12)
        let a = shared.arguments(for: t)
        XCTAssertTrue(a.joined(separator: " ").contains("-o ControlMaster=yes -o ControlPath=\(cp) -o ControlPersist=no"), "\(a)")
        // Without a folder, nothing is shared (and the tests above stay exact).
        XCTAssertFalse(b.arguments(for: t).contains { $0.hasPrefix("Control") })
        XCTAssertNil(b.controlPath(for: t))
    }

    func testCommandOverTheConnectionCannotLogIn() {
        let shared = SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false, controlDirectory: "/tmp/cm")
        var t = Tunnel(name: "db", host: "example.com", user: "me", keyPath: "/k", forwards: [.local(5432, 5432)])
        t.jump = JumpHost(host: "bastion", user: "me", keyPath: "/j")
        let a = shared.arguments(for: t, mode: .run("ss -ltn"), overConnection: true)
        let line = a.joined(separator: " ")
        XCTAssertTrue(line.contains("-o ControlMaster=no -o ControlPath=\(shared.controlPath(for: t)!) -o ProxyCommand=false"), line)
        // Only the failing ProxyCommand: no jump that could log in instead.
        XCTAssertEqual(a.filter { $0.hasPrefix("ProxyCommand=") }, ["ProxyCommand=false"])
        XCTAssertFalse(a.contains("-L"), "no forwards on a command")
        XCTAssertEqual(a.last, "ss -ltn")
        // The anti-ban options are all still there.
        for o in SSHCommandBuilder.requiredOptions { XCTAssertTrue(a.contains(o), o) }
        // A plain test still logs in on its own.
        XCTAssertFalse(shared.arguments(for: t, mode: .test).contains { $0.hasPrefix("Control") })
    }

    func testRelayShareHasNoSharedConnection() {
        let shared = SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false, controlDirectory: "/tmp/cm")
        var t = Tunnel(name: "s", host: "localhost.run", user: "tunnels", keyPath: "/k", forwards: [.remote(80, 3000)])
        t.shareRelay = "localhost.run"
        XCTAssertNil(shared.controlPath(for: t))
        XCTAssertFalse(shared.arguments(for: t).contains { $0.hasPrefix("Control") })
    }

    func testControlPathEscapesPercent() {
        XCTAssertEqual(SSHCommandBuilder.controlPathOption("/tmp/a%b"), "ControlPath=/tmp/a%%b")
        XCTAssertEqual(SSHCommandBuilder.controlPathOption("/tmp/a b"), "ControlPath=\"/tmp/a b\"")
    }

    func testPrivateControlFolder() throws {
        let base = "/tmp/tunnels-cmtest-\(UUID().uuidString.prefix(6))"
        defer { try? FileManager.default.removeItem(atPath: base) }
        XCTAssertEqual(AppPaths.privateDirectory(base), base)
        let mode = try FileManager.default.attributesOfItem(atPath: base)[.posixPermissions] as! Int
        XCTAssertEqual(mode & 0o777, 0o700)
        XCTAssertNil(AppPaths.privateDirectory("/tmp/" + String(repeating: "x", count: 80)), "too long for a socket")
        let link = base + "-link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: base)
        defer { try? FileManager.default.removeItem(atPath: link) }
        XCTAssertNil(AppPaths.privateDirectory(link), "never a link")
    }

    func testUnusedConnectionIsRecognised() {
        XCTAssertTrue(Supervisor.connectionUnused(["kex_exchange_identification: Connection closed by remote host",
                                                   "Connection closed by UNKNOWN port 65535"]))
        XCTAssertFalse(Supervisor.connectionUnused(["bash: ss: command not found"]))
    }
}
