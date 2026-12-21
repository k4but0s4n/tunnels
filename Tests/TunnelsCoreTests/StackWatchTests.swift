import XCTest
@testable import TunnelsCore

final class StackWatchTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func listing(_ ports: [ServerPorts.Port], docker: Bool = false) -> ServerPorts.Listing {
        ServerPorts.Listing(ports: ports, docker: docker, complete: true)
    }

    func cloud(forwards: [Forward] = [.local(5432, 5432)]) -> Tunnel {
        Tunnel(name: "Cloud", host: "cloud.example", user: "me", keyPath: "/k", forwards: forwards)
    }

    // MARK: New ports

    func testFirstListingIsTheBaseline() {
        var w = PortWatch()
        let t = cloud()
        w.update(listing([.init(port: 22, addresses: ["0.0.0.0"]), .init(port: 8080, addresses: ["127.0.0.1"])]), tunnel: t, now: t0)
        XCTAssertEqual(w.fresh, [])
        w.update(listing([.init(port: 22, addresses: ["0.0.0.0"]), .init(port: 8080, addresses: ["127.0.0.1"]),
                          .init(port: 3000, addresses: ["127.0.0.1"], process: "node")]), tunnel: t, now: t0 + 30)
        XCTAssertEqual(w.fresh, [SeenPort(port: 3000, process: "node", since: t0 + 30, localOnly: true)])
        // Still there 30 s later: the same entry, first seen time kept.
        w.update(listing([.init(port: 3000, addresses: ["127.0.0.1"], process: "node"), .init(port: 8080, addresses: ["127.0.0.1"])]),
                 tunnel: t, now: t0 + 60)
        XCTAssertEqual(w.fresh.map(\.since), [t0 + 30])
    }

    func testForwardedSSHAndIgnoredPortsAreNotOffered() {
        var w = PortWatch()
        var t = cloud()
        t.ignoredPorts = [9090]
        w.update(listing([]), tunnel: t, now: t0)
        w.update(listing([.init(port: 22, addresses: ["0.0.0.0"]), .init(port: 5432, addresses: ["127.0.0.1"], process: "postgres"),
                          .init(port: 9090, addresses: ["127.0.0.1"]), .init(port: 3000, addresses: ["127.0.0.1"])]), tunnel: t, now: t0)
        XCTAssertEqual(w.fresh.map(\.port), [3000])
        // Forwarding it (or ignoring it) takes it off at once.
        t.forwards.append(.local(3000, 3000))
        w.refilter(t)
        XCTAssertEqual(w.fresh, [])
    }

    func testAPortThatComesBackIsNewAgain() {
        var w = PortWatch()
        let t = cloud(forwards: [])
        w.update(listing([.init(port: 4000, addresses: ["127.0.0.1"])]), tunnel: t, now: t0)
        w.update(listing([]), tunnel: t, now: t0 + 30)
        w.update(listing([.init(port: 4000, addresses: ["127.0.0.1"])]), tunnel: t, now: t0 + 60)
        XCTAssertEqual(w.fresh.map(\.port), [4000])
    }

    func testIncompleteListingChangesNothing() {
        var w = PortWatch()
        w.update(ServerPorts.Listing(ports: [], docker: false, complete: false), tunnel: cloud(), now: t0)
        XCTAssertNil(w.baseline)
    }

    func testNewPortWording() {
        let p = SeenPort(port: 3000, process: "node", since: t0, localOnly: true)
        XCTAssertEqual(Wording.newPortTitle(p, tunnel: cloud()), "New on Cloud: 3000")
        XCTAssertEqual(Wording.newPortDetail(p, now: t0 + 20), "node · seen 20 s ago")
        let open = SeenPort(port: 80, container: "web", since: t0, localOnly: false)
        XCTAssertEqual(Wording.newPortDetail(open, now: t0 + 5), "web (Docker) · seen 5 s ago · open on the server's network")
    }

    // MARK: Docker by name

    func testForwardFollowsItsContainer() {
        var f = Forward.local(8081, 32768)
        f.container = "api"
        let t = cloud(forwards: [f, .local(5432, 5432)])
        let now = listing([.init(port: 32771, addresses: ["0.0.0.0"], container: "api")], docker: true)
        let m = DockerFollow.moves(t, listing: now)
        XCTAssertEqual(m, [f.id: 32771])
        let moved = DockerFollow.apply(m, to: t)
        XCTAssertEqual(moved.forwards[0].targetPort, 32771)
        XCTAssertEqual(moved.forwards[0].listenPort, 8081, "the local port stays")
        XCTAssertEqual(moved.forwards[1], t.forwards[1])
    }

    func testNoMoveWhenUnclear() {
        var f = Forward.local(8081, 32768)
        f.container = "api"
        let t = cloud(forwards: [f])
        // Still on its port, gone, two ports, or Docker didn't answer.
        XCTAssertEqual(DockerFollow.moves(t, listing: listing([.init(port: 32768, addresses: [], container: "api")], docker: true)), [:])
        XCTAssertEqual(DockerFollow.moves(t, listing: listing([], docker: true)), [:])
        XCTAssertEqual(DockerFollow.moves(t, listing: listing([.init(port: 1, addresses: [], container: "api"),
                                                               .init(port: 2, addresses: [], container: "api")], docker: true)), [:])
        XCTAssertEqual(DockerFollow.moves(t, listing: listing([.init(port: 9, addresses: [], container: "api")], docker: false)), [:])
    }

    func testWatchFieldsDoNotRestartTheTunnel() {
        var a = cloud()
        var b = a
        b.ignoredPorts = [3000]
        b.forwards[0].service = "postgres"
        b.forwards[0].container = "db"
        b.forwards[0].openPath = "/x"
        XCTAssertEqual(a.configurationOnly, b.configurationOnly)
        a.forwards[0].targetPort = 5433
        XCTAssertNotEqual(a.configurationOnly, b.configurationOnly)
    }

    func testOldFilesStillLoad() throws {
        let json = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","kind":"local","listenPort":1,"targetHost":"localhost","targetPort":2}"#
        let f = try JSONDecoder().decode(Forward.self, from: Data(json.utf8))
        XCTAssertNil(f.service); XCTAssertNil(f.container); XCTAssertNil(f.openPath)
        var g = f
        g.container = "api"
        let back = try JSONDecoder().decode(Forward.self, from: JSONEncoder().encode(g))
        XCTAssertEqual(back.container, "api")
    }

    // MARK: Open with

    func testServiceFromProgramContainerOrPort() {
        func svc(_ f: Forward) -> OpenWith.Service { OpenWith.service(of: f) }
        var f = Forward.local(15432, 15432)
        XCTAssertEqual(svc(f), .web)
        f.service = "postgres"
        XCTAssertEqual(svc(f), .postgres)
        XCTAssertEqual(svc(.local(5432, 5432)), .postgres)
        XCTAssertEqual(svc(.local(16379, 6379)), .redis)
        var c = Forward.local(9000, 9000)
        c.container = "mysql-main"
        XCTAssertEqual(svc(c), .mysql)
        XCTAssertEqual(svc(.local(27017, 27017)), .mongodb)
        XCTAssertEqual(svc(.local(2222, 22)), .other)
    }

    func testDefaultsMatchTheSettingsTable() {
        XCTAssertEqual(OpenWith.defaultApp(for: .postgres), .tablePlus)
        XCTAssertEqual(OpenWith.defaultApp(for: .mysql), .tablePlus)
        XCTAssertEqual(OpenWith.defaultApp(for: .redis), .redisCLI)
        XCTAssertEqual(OpenWith.defaultApp(for: .mongodb), .mongosh)
        XCTAssertEqual(OpenWith.defaultApp(for: .web), .browser)
        XCTAssertEqual(OpenWith.defaultApp(for: .other), .copyAddress)
        for s in OpenWith.Service.allCases { XCTAssertTrue(OpenWith.choices(for: s).contains(.copyAddress)) }
    }

    func testRulesComeFirst() {
        var s = OpenWith.Settings()
        let pg = Forward.local(5432, 5432)
        XCTAssertEqual(OpenWith.app(for: pg, settings: s), .tablePlus)
        s.apps[.postgres] = .psql
        XCTAssertEqual(OpenWith.app(for: pg, settings: s), .psql)
        s.rules = [OpenWith.Rule(port: 5432, app: .postico)]
        XCTAssertEqual(OpenWith.app(for: pg, settings: s), .postico)
        var ch = Forward.local(8123, 8123)
        ch.service = "ClickHouse"
        s.rules.append(OpenWith.Rule(process: " clickhouse ", app: .copyAddress))
        XCTAssertEqual(OpenWith.app(for: ch, settings: s), .copyAddress)
        XCTAssertEqual(s.rules[1].foundBy, "clickhouse")
    }

    func testURLsAndCommandsUseOnlyTheLocalPort() {
        let pg = Forward.local(15432, 5432)
        XCTAssertEqual(OpenWith.url(for: pg, app: .tablePlus)?.absoluteString, "postgresql://localhost:15432")
        XCTAssertEqual(OpenWith.command(for: pg, app: .psql), "psql -h localhost -p 15432")
        XCTAssertEqual(OpenWith.command(for: .local(6380, 6379), app: .redisCLI), "redis-cli -p 6380")
        XCTAssertEqual(OpenWith.command(for: .local(3307, 3306), app: .mysqlCLI), "mysql -h 127.0.0.1 -P 3307")
        XCTAssertEqual(OpenWith.command(for: .local(27018, 27017), app: .mongosh), "mongosh --port 27018")
        XCTAssertNil(OpenWith.command(for: pg, app: .tablePlus))
        XCTAssertNil(OpenWith.url(for: .local(2222, 22), app: .tablePlus))
    }

    func testBrowserOpensTheSavedPath() {
        var g = Forward.local(3001, 3000)
        g.openPath = "d/home"
        XCTAssertEqual(OpenWith.url(for: g, app: .browser)?.absoluteString, "http://localhost:3001/d/home")
        XCTAssertEqual(OpenWith.buttonTitle(for: g, app: .browser), "Open /d/home")
        XCTAssertEqual(OpenWith.buttonTitle(for: .local(3001, 3000), app: .browser), "Browser")
        XCTAssertEqual(OpenWith.buttonTitle(for: .local(5432, 5432), app: .tablePlus), "TablePlus")
        // A path can never change the host.
        for bad in ["//evil.example/", "/a@evil.example", "/a b", "\\\\x"] {
            XCTAssertEqual(Forward.cleanPath(bad), "", bad)
        }
        XCTAssertEqual(Forward.cleanPath("/"), "")
    }

    func testSettingsRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("ow-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        var s = OpenWith.Settings()
        s.apps[.redis] = .tablePlus
        s.rules = [OpenWith.Rule(process: "clickhouse", app: .copyAddress)]
        try s.save(to: url)
        XCTAssertEqual(OpenWith.Settings.load(from: url), s)
        XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("\"redis\""))
        XCTAssertEqual(OpenWith.Settings.load(from: url.appendingPathExtension("missing")), OpenWith.Settings())
    }
}
