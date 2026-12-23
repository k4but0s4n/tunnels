import XCTest
@testable import TunnelsCore

final class SSHCommandParserTests: XCTestCase {
    private func ok(_ s: String, file: StaticString = #filePath, line: UInt = #line) -> SSHCommandParser.Result? {
        switch SSHCommandParser.parse(s) {
        case .success(let r): return r
        case .failure(let e): XCTFail("\(e)", file: file, line: line); return nil
        }
    }

    func testTypicalForwardCommand() throws {
        let r = try XCTUnwrap(ok("ssh -N -o IdentitiesOnly=yes -L 9443:localhost:9443 -i ~/.ssh/id_ed25519_app deploy@192.0.2.10"))
        XCTAssertEqual(r.tunnel.host, "192.0.2.10")
        XCTAssertEqual(r.tunnel.user, "deploy")
        XCTAssertEqual(r.tunnel.port, 22)
        // ~ is expanded, as ssh would, so the key file check finds it.
        XCTAssertEqual(r.tunnel.keyPath, NSHomeDirectory() + "/.ssh/id_ed25519_app")
        XCTAssertEqual(r.tunnel.forwards.count, 1)
        let f = r.tunnel.forwards[0]
        XCTAssertEqual(f.kind, .local)
        XCTAssertEqual(f.listenPort, 9443)
        XCTAssertEqual(f.targetHost, "localhost")
        XCTAssertEqual(f.targetPort, 9443)
        XCTAssertEqual(r.tunnel.name, "192.0.2.10 9443")
        XCTAssertTrue(r.notes.isEmpty, "\(r.notes)")
    }

    func testAttachedValuesAndCombinedFlags() throws {
        let r = try XCTUnwrap(ok("/usr/bin/ssh -fNTL8080:web.internal:80 -p2222 -lroot -i'/Users/me/My Keys/id' server.example.com"))
        XCTAssertEqual(r.tunnel.host, "server.example.com")
        XCTAssertEqual(r.tunnel.port, 2222)
        XCTAssertEqual(r.tunnel.user, "root")
        XCTAssertEqual(r.tunnel.keyPath, "/Users/me/My Keys/id")
        let f = r.tunnel.forwards[0]
        XCTAssertEqual([f.kind.rawValue, f.targetHost], ["local", "web.internal"])
        XCTAssertEqual([f.listenPort, f.targetPort], [8080, 80])
        XCTAssertEqual(r.tunnel.name, "server 8080")
    }

    func testReverseSocksAndSeveralForwards() throws {
        let r = try XCTUnwrap(ok("ssh -N -R 0.0.0.0:8080:localhost:3000 -R 9000:localhost:9000 -D 1080 -L 5433:db:5432 u@h"))
        let kinds = r.tunnel.forwards.map(\.kind)
        XCTAssertEqual(kinds, [.remote, .remote, .dynamic, .local])
        XCTAssertEqual(r.tunnel.forwards[0].bindAddress, "0.0.0.0")
        XCTAssertEqual(r.tunnel.forwards[0].listenPort, 8080)
        XCTAssertEqual(r.tunnel.forwards[0].targetPort, 3000)
        XCTAssertNil(r.tunnel.forwards[1].bindAddress)
        XCTAssertEqual(r.tunnel.forwards[2].listenPort, 1080)
        XCTAssertEqual(r.tunnel.forwards[3].targetHost, "db")
    }

    func testURLDestinationJumpAndOptions() throws {
        let r = try XCTUnwrap(ok("ssh -J admin@bastion.example.net:2200 -o User=deploy -o Port=2022 -o IdentityFile=~/.ssh/k -L 1:x:2 ssh://app.internal"))
        XCTAssertEqual(r.tunnel.host, "app.internal")
        XCTAssertEqual(r.tunnel.user, "deploy")
        XCTAssertEqual(r.tunnel.port, 2022)
        XCTAssertEqual(r.tunnel.keyPath, NSHomeDirectory() + "/.ssh/k")
        XCTAssertEqual(r.tunnel.jump?.host, "bastion.example.net")
        XCTAssertEqual(r.tunnel.jump?.port, 2200)
        XCTAssertEqual(r.tunnel.jump?.user, "admin")
        XCTAssertTrue(r.notes.contains { $0.contains("jump host bastion.example.net") })

        let u = try XCTUnwrap(ok("ssh -L 1:x:2 ssh://bob@h.example:2201/"))
        XCTAssertEqual(u.tunnel.user, "bob")
        XCTAssertEqual(u.tunnel.port, 2201)
    }

    func testNotesForWhatIsLeftOut() throws {
        let r = try XCTUnwrap(ok("$ ssh -v -i a -i b -o Compression=yes -L 9443:localhost:9443 h uptime"))
        XCTAssertEqual(r.tunnel.keyPath, "a")
        XCTAssertTrue(r.notes.contains { $0.contains("more than one key") })
        XCTAssertTrue(r.notes.contains { $0.contains("remote command (uptime)") })
        XCTAssertTrue(r.notes.contains { $0.contains("-o Compression") })
        XCTAssertTrue(r.notes.contains { $0.contains("names no user") })
    }

    func testMultiLineWithBackslashes() throws {
        let r = try XCTUnwrap(ok("ssh -N \\\n  -L 9443:localhost:9443 \\\n  -i ~/.ssh/k \\\n  me@h"))
        XCTAssertEqual(r.tunnel.user, "me")
        XCTAssertEqual(r.tunnel.forwards.count, 1)
    }

    func testIPv6() throws {
        let r = try XCTUnwrap(ok("ssh -L [::1]:8080:[2001:db8::5]:80 me@2001:db8::1"))
        XCTAssertEqual(r.tunnel.host, "2001:db8::1")
        XCTAssertEqual(r.tunnel.forwards[0].targetHost, "2001:db8::5")
        XCTAssertEqual(r.tunnel.forwards[0].listenPort, 8080)
    }

    func testErrors() {
        XCTAssertEqual(SSHCommandParser.parse("scp a b").failureValue, .notSSH)
        XCTAssertEqual(SSHCommandParser.parse("ssh -L 9443:localhost:9443").failureValue, .noDestination)
        XCTAssertEqual(SSHCommandParser.parse("ssh -L 9443 h").failureValue, .badForward("9443"))
        XCTAssertEqual(SSHCommandParser.parse("ssh -i").failureValue, .missingValue("-i"))
        XCTAssertEqual(SSHCommandParser.parse("ssh 'h").failureValue, .unbalancedQuotes)
    }

    func testWebGuess() {
        XCTAssertEqual(Forward.local(9443, 9443).webScheme, .https)
        XCTAssertEqual(Forward.local(8443, to: "x", 443).webScheme, .https)
        XCTAssertEqual(Forward.local(8080, 8080).webScheme, .http)
        XCTAssertEqual(Forward.local(5433, 5432).webScheme, .none)
        XCTAssertEqual(Forward.local(15432, 5433).webScheme, .none, "a second Postgres port")
        XCTAssertEqual(Forward.socks(1080).webScheme, .none)
        XCTAssertEqual(Forward.remote(8080, 3000).webScheme, .none)
        var f = Forward.local(5433, 5432); f.web = .http
        XCTAssertEqual(f.localURL?.absoluteString, "http://localhost:5433")
        XCTAssertEqual(Forward.local(9443, 9443).localURL?.absoluteString, "https://localhost:9443")
    }

    func testEditingCheckOrWebDoesNotRestart() {
        let a = Tunnel(name: "A", host: "h", user: "u", keyPath: "k", forwards: [.local(9443, 9443)])
        var b = a
        b.name = "B"
        b.healthCheck = HealthCheck(kind: .web, port: 9443, path: "/health", https: true)
        b.forwards[0].web = .http
        XCTAssertEqual(a.configurationOnly, b.configurationOnly)
        b.forwards[0].listenPort = 9444
        XCTAssertNotEqual(a.configurationOnly, b.configurationOnly)
    }

    func testHealthCheckCodableAndOlderFiles() throws {
        var t = Tunnel(name: "A", host: "h", user: "u", keyPath: "k", forwards: [.local(9443, 9443)])
        t.healthCheck = HealthCheck(kind: .web, port: 9443, path: "health", https: true)
        t.forwards[0].web = .https
        let back = try JSONDecoder().decode(Tunnel.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back, t)
        XCTAssertEqual(back.healthCheck?.url?.absoluteString, "https://localhost:9443/health")
        let old = #"{"host":"h","user":"u","keyPath":"k","forwards":[{"kind":"local","listenPort":1,"targetPort":2}]}"#
        let o = try JSONDecoder().decode(Tunnel.self, from: Data(old.utf8))
        XCTAssertNil(o.healthCheck)
        XCTAssertNil(o.forwards[0].web)
    }
}

private extension Swift.Result {
    var failureValue: Failure? { if case .failure(let e) = self { return e }; return nil }

    /// ssh reads options after the server too, up to the remote command.
    func testOptionsAfterTheServer() throws {
        let t = try XCTUnwrap(try? SSHCommandParser.parse("ssh deploy@db -p 2222 -L 5432:localhost:5432 psql -p 1").get()).tunnel
        XCTAssertEqual(t.host, "db")
        XCTAssertEqual(t.port, 2222)
        XCTAssertEqual(t.forwards.map(\.listenPort), [5432])
        let r = try XCTUnwrap(try? SSHCommandParser.parse("ssh deploy@db -- -p 2222").get())
        XCTAssertEqual(r.tunnel.port, 22)
        XCTAssertTrue(r.notes.contains { $0.contains("-p 2222") }, "after --, it is the remote command")
    }
}
