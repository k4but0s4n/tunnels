import XCTest
@testable import TunnelsCore
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

final class ForwardEditorTests: XCTestCase {
    let b = SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false)

    func tunnel(_ forwards: [Forward] = [.local(8081, 8080)]) -> Tunnel {
        Tunnel(name: "Cloud", host: "10.0.2.20", user: "me", keyPath: "/k", forwards: forwards)
    }

    // MARK: Sockets

    func testSocketForward() {
        var f = Forward.local(2375, 0)
        f.targetSocket = "/var/run/docker.sock"
        XCTAssertEqual(SSHCommandBuilder.forwardArgument(f), ["-L", "2375:/var/run/docker.sock"])
        XCTAssertEqual(Wording.describe(f), "Forward local port 2375 to the socket /var/run/docker.sock on the server")
        var pg = Forward.local(5433, 0)
        pg.targetSocket = "/var/run/postgresql/.s.PGSQL.5432"
        XCTAssertEqual(OpenWith.service(of: pg), .postgres)
        XCTAssertEqual(OpenWith.service(of: f), .other)
    }

    func testSocketPathRules() {
        XCTAssertTrue(Forward.isValidSocketPath("/var/run/docker.sock"))
        for bad in ["var/run/x.sock", "/tmp/a:b", "/tmp/a b", "/" + String(repeating: "x", count: 110)] {
            XCTAssertFalse(Forward.isValidSocketPath(bad), bad)
        }
        var f = Forward.local(2375, 0)
        f.targetSocket = "/tmp/a b"
        let p = TunnelValidator.validate(tunnel([f]), checkSystem: false)
        XCTAssertTrue(p.contains { !$0.isWarning && $0.message.contains("socket") }, "\(p)")
    }

    // MARK: Names

    func testLocalNameRules() {
        XCTAssertTrue(Forward.isValidLocalName("grafana"))
        XCTAssertTrue(Forward.isValidLocalName("api-2"))
        for bad in ["", "Grafana", "-a", "a-", "a.b", "a_b", String(repeating: "a", count: 64)] {
            XCTAssertFalse(Forward.isValidLocalName(bad), bad)
        }
        var f = Forward.local(8081, 8080)
        f.localName = "grafana"
        var other = tunnel([f])
        other.id = UUID()
        let p = TunnelValidator.validate(tunnel([f]), others: [other], checkSystem: false)
        XCTAssertTrue(p.contains { $0.message.contains("already used") }, "\(p)")
        // Naming or labelling doesn't restart the tunnel; a socket does.
        var a = tunnel(), c = a
        c.forwards[0].localName = "grafana"
        c.forwards[0].label = "Grafana"
        XCTAssertEqual(a.configurationOnly, c.configurationOnly)
        a.forwards[0].targetSocket = "/x.sock"
        XCTAssertNotEqual(a.configurationOnly, c.configurationOnly)
    }

    func testHostHeaderToName() {
        XCTAssertEqual(LocalNames.name(fromHost: "grafana.localhost"), "grafana")
        XCTAssertEqual(LocalNames.name(fromHost: "Grafana.LOCALHOST:8081"), "grafana")
        XCTAssertEqual(LocalNames.name(fromHost: "grafana.localhost."), "grafana")
        XCTAssertNil(LocalNames.name(fromHost: "localhost"))
        XCTAssertNil(LocalNames.name(fromHost: "a.b.localhost"))
        XCTAssertNil(LocalNames.name(fromHost: "grafana.example.com"))
    }

    func testRoutesSkipPausedAndDuplicates() {
        var f = Forward.local(8081, 8080); f.localName = "grafana"
        var g = Forward.local(9000, 9000); g.localName = "grafana"
        var t1 = tunnel([f]); t1.id = UUID()
        var t2 = tunnel([g]); t2.id = UUID()
        XCTAssertEqual(LocalNames.routes(for: [t1, t2]), ["grafana": 8081])
        t1.paused = true
        XCTAssertEqual(LocalNames.routes(for: [t1, t2]), ["grafana": 9000])
    }

    func testRouterPassesTheRequestByName() throws {
        // A tiny server standing in for what's behind the forward.
        let backend = DemandRelay.listener(port: 0)!
        var addr = sockaddr_in(); var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(backend, $0, &len) } }
        let backendPort = Int(UInt16(bigEndian: addr.sin_port))
        let got = expectation(description: "backend got the request")
        Thread {
            let c = accept(backend, nil, nil)
            let r = SocketReader(c)
            let head = r.readHead().flatMap(HTTPHead.parse)
            XCTAssertEqual(head?.value("Host"), "grafana.localhost")
            XCTAssertEqual(head?.target, "/d/home")
            Wire.write(c, Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".utf8))
            DemandRelay.closeFD(c)
            got.fulfill()
        }.start()
        defer { DemandRelay.closeFD(backend) }

        let names = LocalNames()
        names.update(["grafana": backendPort], port: 0)
        defer { names.stop() }
        let port = try XCTUnwrap(names.servingPort)
        var f = Forward.local(backendPort, 3000); f.localName = "grafana"; f.openPath = "/d/home"
        // The port is any free one, and one ending in 443 would be taken for https.
        f.web = .http
        XCTAssertEqual(names.url(for: f)?.absoluteString, "http://grafana.localhost:\(port)/d/home")

        let reply = try ask(port: port, "GET /d/home HTTP/1.1\r\nHost: grafana.localhost\r\n\r\n")
        XCTAssertTrue(reply.hasPrefix("HTTP/1.1 200 OK"), reply)
        XCTAssertTrue(reply.hasSuffix("ok"))
        wait(for: [got], timeout: 5)

        let missing = try ask(port: port, "GET / HTTP/1.1\r\nHost: nope.localhost\r\n\r\n")
        XCTAssertTrue(missing.hasPrefix("HTTP/1.1 404"), missing)

        // No names left: it stops listening.
        names.update([:])
        XCTAssertFalse(names.isServing)
        XCTAssertEqual(names.url(for: f)?.absoluteString, "http://grafana.localhost:\(backendPort)/d/home",
                       "without the router, the name with its port")
    }

    func ask(port: Int, _ request: String) throws -> String {
        let fd = try XCTUnwrap(DemandRelay.connectLocal(port: port))
        defer { DemandRelay.closeFD(fd) }
        Wire.write(fd, Data(request.utf8))
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        while true {
            let n = read(fd, &buf, buf.count)
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
        }
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: Jump chains

    func testChainNestsProxyCommandsWithEscapedTokens() {
        var t = tunnel()
        t.viaJumps = [JumpHost(host: "bastion.acme.dev", user: "ops", keyPath: "/k1")]
        t.jump = JumpHost(host: "10.0.2.14", user: "me", keyPath: "/k2")
        XCTAssertEqual(t.jumpChain.map(\.host), ["bastion.acme.dev", "10.0.2.14"])
        XCTAssertEqual(t.servers.map(\.host), ["10.0.2.20", "bastion.acme.dev", "10.0.2.14"], "each hop counts")
        let pc = b.proxyCommand(chain: t.jumpChain)
        // The last hop's own -W gets the main ssh's tokens…
        XCTAssertTrue(pc.hasSuffix(" -W '[%h]:%p' -- 10.0.2.14"), pc)
        // …and the first hop's are doubled, so they reach the middle ssh.
        XCTAssertTrue(pc.contains("-W '\\''[%%h]:%%p'\\'' -- bastion.acme.dev"), pc)
        XCTAssertTrue(pc.contains("-i /k1") && pc.contains("-i /k2"), "one key per hop")
        XCTAssertEqual(pc.components(separatedBy: "IdentitiesOnly=yes").count - 1, 2)
        let args = b.arguments(for: t)
        XCTAssertEqual(args.filter { $0.hasPrefix("ProxyCommand=") }.count, 1)
        XCTAssertEqual(Wording.describe(t).components(separatedBy: ":").first, "me@10.0.2.20 via bastion.acme.dev → 10.0.2.14")
        // ssh puts "exec" in front by itself; a second one breaks the shell.
        XCTAssertFalse(pc.hasPrefix("exec "))
        XCTAssertFalse(pc.contains("ProxyCommand=exec"))
        // One hop: the same command as before.
        XCTAssertEqual(b.proxyCommand(chain: [t.jump!]), b.proxyCommand(for: t.jump!))
    }

    func testChainDropsWithoutTheLastJumpAndIsMasked() throws {
        var t = tunnel()
        t.viaJumps = [JumpHost(host: "bastion.acme.dev", user: "ops", keyPath: "/k1")]
        let data = try JSONEncoder().encode(t)
        XCTAssertNil(try JSONDecoder().decode(Tunnel.self, from: data).viaJumps, "no hops without the jump they lead to")
        t.jump = JumpHost(host: "10.0.2.14", user: "me", keyPath: "/k2")
        t.viaJumps![0].host = ""
        XCTAssertTrue(TunnelValidator.validate(t, checkSystem: false).contains { $0.message.contains("each jump host") })
        t.viaJumps![0].host = "bastion.acme.dev"
        let m = Diagnostics.Masker([t], showNames: false, home: "/home/me")
        let line = m("via bastion.acme.dev → 10.0.2.14 as ops")
        XCTAssertFalse(line.contains("bastion") || line.contains("10.0.2.14") || line.contains("ops"), line)
    }

    // MARK: Containers

    func testContainerImage() {
        let l = ServerPorts.parse(["@@tunnels begin", "@@tunnels D api\t0.0.0.0:8080->8080/tcp\tacme/api:latest",
                                   "@@tunnels D old\t0.0.0.0:9000->9000/tcp", "@@tunnels end"])
        XCTAssertEqual(l.ports.first { $0.port == 8080 }?.image, "acme/api:latest")
        XCTAssertNil(l.ports.first { $0.port == 9000 }?.image, "older listings had no image")
        XCTAssertEqual(l.ports.first { $0.port == 9000 }?.container, "old")
        XCTAssertEqual(Wording.followsContainer("api"),
                       "Follows “api” by name: when the container restarts or changes its port, the forward moves with it.")
    }
}

final class EditorKeepsHiddenFieldsTests: XCTestCase {
    func testWhatTheEditorDoesNotShowIsKept() {
        var old = Tunnel(name: "S", host: "h", user: "u", keyPath: "/k", forwards: [.remote(8080, 3000)])
        old.forwards[0].publicURL = "https://x.example"
        old.stopsAt = Date(timeIntervalSince1970: 5)
        old.sharePassword = "pw"
        old.project = "/p"
        old.ignoredPorts = [3000]
        old.jump = JumpHost(host: "j2", user: "u", keyPath: "/k")
        old.viaJumps = [JumpHost(host: "j1", user: "u", keyPath: "/k")]
        var edited = old
        edited.forwards[0].publicURL = nil
        edited.stopsAt = nil; edited.sharePassword = nil; edited.project = nil; edited.ignoredPorts = nil; edited.viaJumps = nil
        edited.name = "New name"
        let t = edited.keepingHiddenFields(of: old)
        XCTAssertEqual(t.name, "New name")
        XCTAssertEqual(t.forwards[0].publicURL, "https://x.example")
        XCTAssertEqual(t.stopsAt, old.stopsAt)
        XCTAssertEqual(t.sharePassword, "pw")
        XCTAssertEqual(t.project, "/p")
        XCTAssertEqual(t.ignoredPorts, [3000])
        XCTAssertEqual(t.viaJumps?.map(\.host), ["j1"])
        // The jump host removed in the editor: its hops go too.
        edited.jump = nil
        XCTAssertNil(edited.keepingHiddenFields(of: old).viaJumps)
    }
}

final class JumpChainParserTests: XCTestCase {
    func testDashJKeepsEveryHop() throws {
        guard case .success(let r) = SSHCommandParser.parse("ssh -J ops@bastion.acme.dev,10.0.2.14:2222 -L 3000:localhost:3000 -i ~/.ssh/k me@cloud") else {
            return XCTFail("did not parse")
        }
        XCTAssertEqual(r.tunnel.jumpChain.map(\.host), ["bastion.acme.dev", "10.0.2.14"])
        XCTAssertEqual(r.tunnel.jump?.port, 2222)
        XCTAssertEqual(r.tunnel.viaJumps?.first?.user, "ops")
        XCTAssertEqual(r.notes.filter { $0.hasPrefix("Choose the key for the jump host") }.count, 2)
    }
}
