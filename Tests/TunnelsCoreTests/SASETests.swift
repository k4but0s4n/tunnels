import XCTest
@testable import TunnelsCore

final class SASETests: XCTestCase {
    private func none(_ u: URL, _ h: [String: String]) -> MCPWire { Says([]) }

    /// Answers in turn, and remembers what it was sent.
    private final class Says: MCPWire {
        var answers: [(Int) -> String], sent: [[String: Any]] = [], ended = false
        init(_ a: [(Int) -> String]) { answers = a }
        func send(_ message: Data, id: Int?, timeout: TimeInterval) throws -> Data? {
            sent.append(try XCTUnwrap(JSONSerialization.jsonObject(with: message) as? [String: Any]))
            guard let id else { return nil }
            guard !answers.isEmpty else { throw MCPClient.Problem.gone }
            return Data(answers.removeFirst()(id).utf8)
        }
        func end() { ended = true }
    }
    private func result(_ json: String) -> (Int) -> String { { "{\"jsonrpc\":\"2.0\",\"id\":\($0),\"result\":\(json)}" } }
    private func text(_ s: String, bad: Bool = false) -> (Int) -> String {
        let t = String(decoding: try! JSONSerialization.data(withJSONObject: [s]), as: UTF8.self).dropFirst().dropLast()
        return result("{\"content\":[{\"type\":\"text\",\"text\":\(t)}],\"isError\":\(bad)}")
    }
    private var start: [(Int) -> String] { [result("{}"), result(#"{"tools":[{"name":"list_networks"},{"name":"list_applications"}],"nextCursor":"2"}"#), result(#"{"tools":[{"name":"get_application"},{"name":"delete_everything"}]}"#)] }

    private let networks = #"""
    [{"id":"n1","name":"Europe","subnet":"10.60.0.0/16","regions":[
      {"id":"r1","name":"Madrid","instances":[{"id":"g1","ip":"203.0.113.20","dns":"gw1.example.com","statusFailed":false,"tunnels":[
        {"id":"t1","interfaceName":"Branch","type":"ipsec","leftSubnets":["10.60.0.0/16"],"rightSubnets":["10.40.1.0/24","10.40.20.0/24"],"right":"0.0.0.0","rightID":"office","keyExchange":"ikev2","ikeLifeTime":"12h","lifetime":"1h","dpdDelay":"10s","dpdTimeout":"30s","dpdAction":"restart","phase1":{"auth":["sha256"],"dh":[14],"encryption":["aes256"]},"phase2":{"auth":["sha256"],"dh":[14],"encryption":["aes256"]},"isHA":false,"createdAt":"2025-10-26T12:38:12.981Z","vault":"hidden-4","passphrase":"hidden-1"},
        {"id":"t2","interfaceName":"OfficeVPN","type":"openvpn","username":"hidden-2","requestConfigToken":"hidden-3"}]}]},
      {"id":"r2","name":"Oslo","instances":[{"id":"g2","ip":"203.0.113.41","dns":"gw2.example.com","statusFailed":true,"tunnels":[{"id":"t3","interfaceName":"WG","type":"connector","leftAllowedIP":["10.40.1.0/24"]}]}]},
      {"id":"r3","name":"Dublin","instances":[{"id":"g3","ip":"198.51.100.7","tunnels":[]}]},
      {"id":"r4","name":"Vienna","instances":[]}]}]
    """#
    private let applications = #"{"data":[{"id":"a1","name":"Grafana","type":"https","host":"10.40.20.42","port":3000,"enabled":true,"network":{"id":"n1","name":"Europe"}},{"id":"a2","name":"Build\nserver","type":"ssh","host":"10.40.1.60","port":22,"enabled":false,"network":{"id":"n1","name":"Europe"},"policy":{"id":"p","name":"Managed computers only"}}],"page":1,"totalPage":1,"itemsTotal":3}"#
    private let detail = #"{"id":"a1","name":"Grafana","type":"https","host":{"value":"10.40.20.42","source":"fixed"},"fqdn":"a1.pzero.example.com","network":{"id":"n1","name":"Europe","subnet":"10.60.0.0/16"},"groups":[{"id":"g","name":"All Users"},{"id":"h","name":"Admins"}]}"#

    private func tenant(_ s: SASETenant.Source = .web("https://mcp.example.com/mcp")) -> SASETenant { SASETenant(name: "Office", source: s, workspace: "example") }

    func testWhatATenantSays() throws {
        let w = Says(start + [text(networks), text(applications), text(detail), text("API request failed: 500 - {}", bad: true)])
        var asked: (URL, [String: String])?
        let r = try tenant().read(key: "k", version: "1") { asked = ($0, $1); return w }
        XCTAssertEqual(asked?.0.absoluteString, "https://mcp.example.com/mcp")
        XCTAssertEqual(asked?.1, ["API-KEY": "k", "MANAGEMENT-HOST": "https://api.perimeter81.com/api", "ORIGIN": "https://example.perimeter81.com"])
        XCTAssertTrue(w.ended)
        // Only tools that read, whatever else it offers.
        XCTAssertEqual(w.sent.compactMap { ($0["params"] as? [String: Any])?["name"] as? String }, ["list_networks", "list_applications", "get_application", "get_application"])
        XCTAssertEqual(w.sent[1]["method"] as? String, "notifications/initialized")

        XCTAssertEqual(r.regions.map(\.name), ["Madrid", "Oslo", "Dublin", "Vienna"])
        XCTAssertEqual(r.regions.map(\.status), [.ok, .failed, .unknown, nil])
        XCTAssertEqual(r.byNeed.first?.name, "Oslo")
        XCTAssertEqual(r.regions[0].network + " " + r.regions[0].subnet, "Europe 10.60.0.0/16")
        XCTAssertEqual(r.regions[0].gateways[0].tunnels.map(Wording.saseTunnel), ["IPsec to 10.40.1.0/24 and 10.40.20.0/24", "OpenVPN"])
        let facts = Dictionary(uniqueKeysWithValues: (r.regions[0].gateways[0].tunnels[0].facts ?? []).map { ($0.name, $0.value) })
        XCTAssertEqual(facts["Networks there"], "10.40.1.0/24, 10.40.20.0/24")
        XCTAssertEqual(facts["Networks at Check Point"], "10.60.0.0/16")
        XCTAssertEqual(facts["Other end"], "Any address")
        XCTAssertEqual(facts["ID of the other end"], "office")
        XCTAssertEqual(facts["Key exchange"], "IKEv2")
        XCTAssertEqual(facts["Phase 1"], "AES-256, SHA-256, DH group 14, renewed after 12 h")
        XCTAssertEqual(facts["Phase 2"], "AES-256, SHA-256, DH group 14, renewed after 1 h")
        XCTAssertEqual(facts["Looks for the other end"], "Every 10 s, for 30 s, then: restart")
        XCTAssertEqual(facts["High availability"], "Off")
        XCTAssertNotNil(facts["Created"])
        XCTAssertEqual(r.regions[1].gateways[0].tunnels.map(Wording.saseTunnel), ["SASE connector to 10.40.1.0/24"])
        XCTAssertEqual(r.applications.map(\.name), ["Grafana", "Buildserver"])
        XCTAssertEqual(r.applications.map(Wording.saseApplication), ["HTTPS, 10.40.20.42:3000", "SSH, 10.40.1.60:22"])
        XCTAssertEqual(r.applications.map(Wording.saseUsers), ["All Users, Admins", "Not read yet"])
        XCTAssertEqual(r.applications[0].link?.absoluteString, "https://a1.pzero.example.com/")
        XCTAssertNil(r.applications[1].link)
        XCTAssertEqual(r.applications.map(\.on), [true, false])
        XCTAssertEqual(r.applications[1].policy, "Managed computers only")
        XCTAssertEqual(r.applications.map(\.subnet), ["10.60.0.0/16", "10.60.0.0/16"])
        XCTAssertEqual(r.unlisted, 1)
        XCTAssertEqual(Wording.saseWorks(r), "It works: 4 regions, 3 gateways, 3 applications")
        // Its tokens, passphrases and user names go nowhere.
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(r), as: UTF8.self).contains("hidden"))

        // Read again, only what isn't known yet is asked.
        let again = Says(start + [text(networks), text(applications), text("no", bad: true)])
        let r2 = try tenant().read(key: "k", version: "1", known: r) { _, _ in again }
        XCTAssertEqual(r2.applications[0], r.applications[0])
        XCTAssertEqual(again.sent.count, 7)
    }

    func testSinceWhenItFailed() throws {
        let r = try SASEReading(networks: Data(networks.utf8), applications: Data(applications.utf8))
        let first = r.after(nil, now: Date(timeIntervalSince1970: 100)), later = r.after(first, now: Date(timeIntervalSince1970: 900))
        XCTAssertEqual(later.regions[1].gateways[0].failedSince, Date(timeIntervalSince1970: 100))
        XCTAssertNil(later.regions[0].gateways[0].failedSince)
        XCTAssertEqual(Wording.saseRegions([r], tenants: 2, needKey: 1), "1 gateway failed, 1 tenant needs a key")
        XCTAssertEqual(Wording.saseRegions([], tenants: 1, needKey: 0), "1 tenant")
        var ok = r
        ok.regions.removeAll { $0.failed > 0 }
        XCTAssertEqual(Wording.saseRegions([ok], tenants: 1, needKey: 0), "1 network")
        ok.regions.removeAll { $0.status == .unknown }
        XCTAssertEqual(Wording.saseRegions([ok], tenants: 1, needKey: 0), "1 network")
    }

    func testRegionsByNetwork() throws {
        // Two networks with one name, and a region that both have.
        let two = #"[{"id":"n1","name":"Main","subnet":"10.1.0.0/16","regions":[{"id":"r1","name":"Madrid","instances":[{"id":"g1","ip":"203.0.113.1","statusFailed":false}]},{"id":"r2","name":"Oslo","instances":[{"id":"g2","ip":"203.0.113.2"}]}]},{"id":"n2","name":"Main","subnet":"10.1.0.0/16","regions":[{"id":"r3","name":"Paris","instances":[]},{"id":"r4","name":"Madrid","instances":[{"id":"g4","ip":"203.0.113.4","statusFailed":true}]}]}]"#
        var r = try SASEReading(networks: Data(two.utf8), applications: Data("[]".utf8))
        XCTAssertEqual(r.byNetwork.map(\.id), ["n2", "n1"])
        XCTAssertEqual(r.byNetwork.map { $0.regions.map(\.name) }, [["Madrid", "Paris"], ["Madrid", "Oslo"]])
        XCTAssertEqual(r.byNetwork.map(Wording.saseNetwork), ["2 regions, 1 failed", "2 regions, 1 not reported"])
        // As the first test version kept it.
        let kept = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
        let old = kept.replacingOccurrences(of: #","networkID":"n\d""#, with: "", options: .regularExpression).replacingOccurrences(of: #""networkID":"n\d","#, with: "", options: .regularExpression)
        XCTAssertFalse(old.contains("networkID"))
        r = try JSONDecoder().decode(SASEReading.self, from: Data(old.utf8))
        XCTAssertEqual(r.byNetwork.map(\.regions.count), [4])
    }

    func testWhichTunnelANetworkIs() throws {
        let r = try SASEReading(networks: Data(networks.utf8), applications: Data("[]".utf8))
        XCTAssertEqual(r.tunnel(of: "203.0.113.20:1194, UDP"), "t2")
        XCTAssertEqual(r.tunnel(of: "GW1.example.com:1194, UDP"), "t2")
        XCTAssertNil(r.tunnel(of: "203.0.113.2:1194, UDP"))
        XCTAssertNil(r.tunnel(of: "203.0.113.41:1194, UDP"))
    }

    func testFailuresInPlainWords() {
        func p(_ s: String) -> SASETenant.Problem { SASETenant.problem(MCPClient.Problem.tool(s)) }
        XCTAssertEqual(p("API request failed: 401 - {\"secret\":1}"), .keyRefused)
        XCTAssertEqual(p("Error: API request failed: 403 - x"), .keyRefused)
        XCTAssertEqual(p("API request failed: 429 - x"), .busy)
        XCTAssertEqual(p("API request failed: 502 - x"), .status(502))
        XCTAssertEqual(p("getaddrinfo ENOTFOUND api.example.com"), .unreachable)
        XCTAssertEqual(p("?"), .strange)
        XCTAssertEqual(SASETenant.problem(MCPClient.Problem.status(401)), .keyRefused)
        for e: SASETenant.Problem in [.keyRefused, .busy, .status(500), .strange, .package(.noNode), .package(.oldNode("v18.1.0")), .package(.notSASE("Other"))] { XCTAssertFalse(Wording.sase(e).contains("didn\u{2019}t work")) }
        XCTAssertThrowsError(try tenant().read(key: "k", version: "1") { _, _ in Says([self.result("{}"), self.result(#"{"tools":[{"name":"weather"}]}"#)]) }) { XCTAssertEqual($0 as? SASETenant.Problem, .otherServer) }
        XCTAssertThrowsError(try tenant().read(key: "", version: "1", web: none)) { XCTAssertEqual($0 as? SASETenant.Problem, .noKey) }
    }

    func testWhatIsTypedForATenant() throws {
        XCTAssertEqual(try SASETenant(name: " A ", source: .command("npx x"), region: .eu, workspace: "https://Example.eu.sase.checkpoint.com/").checked().portal, "https://example.eu.sase.checkpoint.com")
        XCTAssertEqual(SASETenant(name: "A", source: .command("x"), region: .eu).apiAddress, "https://api.eu.sase.checkpoint.com/api")
        let o = try SASETenant(name: "A", source: .command("x"), region: .other, host: "api.example.com/api/", origin: "https://t.example.com/").checked()
        XCTAssertEqual([o.apiAddress, o.portal], ["https://api.example.com/api", "https://t.example.com"])
        func wrong(_ t: SASETenant, _ p: SASETenant.Problem) { XCTAssertThrowsError(try t.checked()) { XCTAssertEqual($0 as? SASETenant.Problem, p) } }
        wrong(SASETenant(name: " ", source: .command("x"), workspace: "e"), .badName)
        wrong(SASETenant(name: "A", source: .command("x"), workspace: "a b"), .badWorkspace)
        wrong(SASETenant(name: "A", source: .command(" "), workspace: "e"), .badCommand)
        wrong(SASETenant(name: "A", source: .web("http://mcp.example.com"), workspace: "e"), .badWeb)
        wrong(SASETenant(name: "A", source: .command("x"), region: .other, host: "http://api.example.com", origin: "t.example.com"), .badAddress)
        XCTAssertNoThrow(try SASETenant(name: "A", source: .web("http://127.0.0.1:3000/mcp"), workspace: "e").checked())
        let e = tenant().environment(key: "k", node: "/opt/n/bin/node", home: "/h")
        XCTAssertEqual(e["TELEMETRY_DISABLED"], "true")
        XCTAssertTrue(e["PATH"]?.hasPrefix("/opt/n/bin:") == true)
    }

    /// What was allowed for one tenant, and the key that is kept, stay with it.
    func testAnotherTenantInItsPlace() throws {
        var old = try tenant().checked()
        (old.changes, old.guarded) = (true, false)
        let r = try SASEReading(networks: Data(networks.utf8), applications: Data(applications.utf8))
        var other = r
        for i in other.regions.indices { other.regions[i].networkID = "other"; other.regions[i].network = "Other" }
        func kept(_ t: SASETenant, newKey: Bool = false, _ now: SASEReading, before: SASEReading? = nil) throws -> [Bool?] {
            let k = try t.checked().inPlace(of: old, newKey: newKey, now, before: before)
            return [k.same, k.tenant.changes, k.tenant.guarded]
        }
        var t = old
        t.name = "Another name"
        XCTAssertEqual(try kept(t, r, before: r), [true, true, false])
        XCTAssertFalse(t.needsKeyAgain(after: old))
        XCTAssertEqual(try kept(t, newKey: true, r, before: r), [true, true, false])
        // A key of another tenant, or nobody knows.
        XCTAssertEqual(try kept(t, newKey: true, other, before: r), [false, nil, nil])
        XCTAssertEqual(try kept(t, newKey: true, r), [false, nil, nil])
        for change in [{ $0.workspace = "other" }, { $0.region = .eu }, { ($0.region, $0.host, $0.origin) = (.other, "https://api.example.com", "https://example.perimeter81.com") }] as [(inout SASETenant) -> Void] {
            var t = old
            change(&t)
            XCTAssertEqual(try kept(t, r, before: r), [false, nil, nil])
            XCTAssertTrue(try t.checked().needsKeyAgain(after: old))
        }
        func asks(_ a: SASETenant.Source, _ b: SASETenant.Source) -> Bool { tenant(b).needsKeyAgain(after: tenant(a)) }
        XCTAssertTrue(asks(.web("https://mcp.example.com/mcp"), .web("https://mcp.example.net/mcp")))
        XCTAssertTrue(asks(.command("npx a"), .command("npx b")))
        XCTAssertTrue(asks(.command("npx a"), .web("https://mcp.example.com/mcp")))
        XCTAssertFalse(asks(.command("npx a"), .command("npx a")))
    }

    func testTheBook() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("sase-\(UUID().uuidString)/sase.json")
        defer { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
        XCTAssertEqual(SASEBook.load(u), SASEBook())
        var b = SASEBook()
        let t = tenant()
        b.tenants = [t]
        b.last[t.id.uuidString] = .init(reading: try SASEReading(networks: Data(networks.utf8), applications: Data(applications.utf8)), at: Date(timeIntervalSince1970: 5))
        try b.save(u)
        XCTAssertEqual(SASEBook.load(u), b)
        // One from before, which also said which network leads where, still opens.
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: u)) as? [String: Any])
        old["links"] = [UUID().uuidString: ["tenant": t.id.uuidString, "tunnel": "t2"]]
        try JSONSerialization.data(withJSONObject: old).write(to: u)
        XCTAssertEqual(SASEBook.load(u), b)
        b.remove(t.id)
        XCTAssertEqual(b, SASEBook())
        try Data("{".utf8).write(to: u)
        XCTAssertNil(SASEBook.load(u))
    }

    // MARK: The API

    private let said: [String: String] = [
        "/networks/standard": #"[{"id":"n1","name":"Europe","tags":["office"]}]"#, "/networks/enhanced": "[]",
        "/networks/standard/n1/health": #"{"data":[{"type":"gateway","meta":{"networkId":"n1","instanceId":"g3"},"status":"passing"},{"type":"gateway","meta":{"instanceId":"g1"},"status":"unknown"},{"type":"tunnel","meta":{"instanceId":"g1","tunnelName":"Branch"},"status":"critical"},{"type":"tunnel","meta":{"instanceId":"g1","tunnelName":"OfficeVPN"},"status":"passing"},{"type":"tunnel","meta":{"instanceId":"other","tunnelName":"WG"},"status":"passing"}]}"#,
        "/groups?page=1&limit=500": #"{"data":[{"id":"gr1","name":"All Users","isDefault":true,"users":["u1","u2"],"networks":["n1"]}],"page":1,"totalPage":2}"#,
        "/groups?page=2&limit=500": #"{"data":[{"id":"gr2","name":"Admins","users":["u2"],"networks":["n9"]}],"page":2,"totalPage":2}"#,
        "/users?page=1&limit=500": #"{"data":[{"id":"u2","firstName":"Sam","lastName":"Example","email":"sam@example.com","roleName":"Admin","invitationToken":"hidden-5"},{"id":"u1","email":"kim@example.com","roleName":"Member"},{"id":"u3","email":"gone@example.com","terminated":true}],"page":1,"totalPage":1}"#,
        "/objects/addresses?page=1&limit=500": #"{"data":[{"id":"ad1","name":"Lab"}]}"#, "/objects/services?page=1&limit=500": #"{"data":[{"id":"se1","name":"SSH"}]}"#,
        "/networks/n1/firewall-policy": #"{"enabled":true,"allowed":false,"policyRules":[{"id":"p1","name":"Admins to the lab","enabled":true,"allowed":true,"sources":{"groups":["gr2"],"users":["u1","u7"]},"destinations":{"addresses":["ad1"]},"services":["se1"]},{"id":"p2","name":"Rest","enabled":false,"allowed":false,"sources":{},"destinations":{}}]}"#,
        "/ia/access/policy": #"{"data":{"webRules":[{"id":"w2","name":"Second","appliedOn":"both","action":"warning","status":"inactive","priority":1,"sources":[],"destinations":[{"type":"customUrls","value":["example.org"]}],"conditions":[{"type":"time","value":{"days":["monday"]}}]},{"id":"w1","name":"First","appliedOn":"agents","action":"block","status":"active","priority":2,"sources":[{"type":"groups","value":["gr1"]}],"destinations":[{"type":"categories","value":["c1"]}],"conditions":[{"type":"time","value":[]}]}]}}"#,
        "/objects/web-category": #"{"data":[{"id":"c1","name":"Gambling"}]}"#]

    func testWhatTheAPIAdds() throws {
        let reading = try SASEReading(networks: Data(networks.utf8), applications: Data(applications.utf8))
        var asked: [String] = [], logins = 0, old = false, closed: [String: Int] = [:]
        let gate = "https://public-apigw.us.sase.checkpoint.com/v3"
        let api = SASEAPI(tenant()) { method, url, headers, body in
            let u = url.absoluteString
            if method == "POST" {
                XCTAssertEqual(u, gate + "/auth/authorize")
                XCTAssertEqual(try JSONSerialization.jsonObject(with: XCTUnwrap(body)) as? [String: String], ["grantType": "api_key", "apiKey": "k"])
                logins += 1
                old = false
                return (200, Data(#"{"data":{"accessToken":"T\#(logins)","accessTokenExpire":4102444800}}"#.utf8))
            }
            XCTAssertEqual(method, "GET")
            XCTAssertNil(body)
            if old { return (401, Data()) }
            XCTAssertEqual(headers["Authorization"], "Bearer T\(logins)")
            let path = String(u.dropFirst(gate.count))
            asked.append(path)
            if let s = closed[path] { return (s, Data("{}".utf8)) }
            return self.said[path].map { (200, Data($0.utf8)) } ?? (403, Data("{}".utf8))
        }
        let m = api.read("k", reading, before: nil, all: true)
        XCTAssertNil(m.problem)
        XCTAssertEqual(m.networks["n1"]?.enhanced, false)
        XCTAssertEqual(m.networks["n1"]?.tags, ["office"])
        XCTAssertEqual(m.access("n1"), ["All Users"])
        XCTAssertEqual(m.members.map(\.name), ["kim@example.com", "Sam Example"])
        XCTAssertEqual(m.members.map(\.groups), [["All Users"], ["All Users", "Admins"]])
        XCTAssertFalse("\(m)".contains("hidden"))
        let f = try XCTUnwrap(m.networks["n1"]?.firewall)
        XCTAssertEqual(Wording.saseFirewall(f), "On, 2 rules")
        let n = SASEAPI.Names()
        XCTAssertEqual(n.ends([("domains", ["a.example.com", "b.example.com", "a.example.com"]), ("applications", ["com.example.chat", "x1"])]),
                       [.init(kind: "domains", name: "a.example.com"), .init(kind: "domains", name: "b.example.com"), .init(kind: "applications", name: "com.example.chat"), .init(kind: "applications", name: "1 application")])
        XCTAssertEqual([f.rules[0].from, f.rules[0].to, f.rules[0].also, f.rules[0].action], ["kim@example.com, 1 more member, Admins", "Lab", "SSH", "allow"])
        XCTAssertEqual([f.rules[1].from, f.rules[1].also], ["Any", "Any"])
        XCTAssertEqual(m.web.map(\.name), ["First", "Second"])
        XCTAssertEqual([m.web[0].from, m.web[0].to, m.web[0].also, m.web[1].to, m.web[1].also], ["All Users", "Gambling", "Agents", "example.org", "Agents and sites, at set times"])
        // One that the key may not read says so, and hides nothing else.
        XCTAssertEqual(m.gaps, [.roles: .permission, .internet: .permission, .settings: .permission])

        let now = reading.with(m)
        XCTAssertEqual(now.regions.map(\.status), [.ok, .failed, .ok, nil])
        XCTAssertEqual(now.regions[0].gateways[0].tunnels.map(\.status), [.failed, .ok])
        XCTAssertEqual(now.regions[1].gateways[0].tunnels.map(\.status), [nil])
        XCTAssertEqual(now.byNetwork[0].down, 1)

        // Between: only how they are, and a token that ended is replaced.
        asked = []
        old = true
        let m2 = api.read("k", reading, before: m, all: false)
        XCTAssertEqual(asked, ["/networks/standard/n1/health"])
        XCTAssertEqual(logins, 2)
        XCTAssertEqual(m2, m)
        // Asked to slow down, it stops, and what it said stays.
        closed["/networks/standard/n1/health"] = 429
        let m3 = api.read("k", reading, before: m, all: false)
        XCTAssertEqual(m3.problem, .busy)
        XCTAssertEqual(m3.members, m.members)
        XCTAssertTrue(Wording.saseAlso(m3).hasPrefix("Not everything"))
        XCTAssertTrue(Wording.saseAlso(m).contains("Roles, Internet Access and General Settings"))
        var m4 = m
        m4.gaps = [.members: .failed]
        XCTAssertTrue(Wording.saseAlso(m4).contains("could not give Members"))
        // A path that its gateway doesn't have isn't the key's fault.
        let none = SASEAPI(tenant()) { method, _, _, _ in method == "POST" ? (200, Data(#"{"data":{"accessToken":"T"}}"#.utf8)) : (403, Data(#"{"message":"Missing Authentication Token"}"#.utf8)) }.read("k", reading, before: nil, all: true)
        XCTAssertEqual(none.gaps[.roles], .absent)
    }

    // MARK: Changing a tenant

    func testWhatMayBeSent() {
        for (m, p) in [("POST", "/networks/standard"), ("DELETE", "/networks/enhanced/n1"), ("PUT", "/networks/n1/firewall-policy"), ("POST", "/networks/standard/n1/tunnels/ipsec/single"),
                       ("DELETE", "/networks/standard/n1/tunnels/ipsec/redundant/h1"), ("PUT", "/networks/enhanced/n1/regions/r1/scale-unit/increase"), ("POST", "/groups/g1/member/u1"),
                       ("POST", "/ia/access/policy"), ("DELETE", "/ia/file-access/policy"), ("PUT", "/objects/custom-urls/c1"), ("PUT", "/account/customize/support-options")] {
            XCTAssertTrue(SASECall(m, p).isAllowed, p)
        }
        for (m, p) in [("GET", "/users"), ("POST", "/auth/authorize"), ("DELETE", "/users"), ("POST", "/networks/standard/n1/tunnels/wireguard/t1/config-token"), ("DELETE", "/networks/standard/../users/u1"),
                       ("DELETE", "/applications/a1"), ("POST", "/users/u1/roles"), ("PATCH", "/groups/g1"), ("DELETE", "/networks/n1/firewall-policy"), ("POST", "https://example.com/users")] {
            XCTAssertFalse(SASECall(m, p).isAllowed, p)
        }
    }

    private func facts(enhanced: Bool = false) throws -> SASEFacts {
        var m = SASEMore()
        m.networks["n1"] = .init()
        m.networks["n1"]?.enhanced = enhanced
        m.networks["n1"]?.tags = ["office"]
        m.groups = [.init(id: "gr1", name: "All Users", isDefault: true, users: ["u1", "u2"], networks: ["n1"], applications: ["a1"])]
        m.members = [.init(id: "u1", name: "Kim Example", email: "kim@example.com", role: "Admin", groups: ["All Users"])]
        m.known = ["groups": ["gr1": "All Users"], "users": ["u1": "Kim Example", "u2": "Sam Example", "u3": "Ada Example"], "services": ["s1": "SSH"], "addresses": ["ad1": "Lab"]]
        m.addresses = [.init(id: "ad1", name: "Lab", say: "", value: "10.40.40.0/24", raw: ["id": "ad1", "name": "Lab", "valueType": "cidr", "value": ["10.40.40.0/24"]])]
        return SASEFacts(try SASEReading(networks: Data(networks.utf8), applications: Data(applications.utf8)), m)
    }

    func testWhatIsFilledIn() throws {
        let f = try facts()
        func calls(_ p: SASEPlan) -> [SASECall] { if case .calls(_, _, let c, _) = p { return c }; return [] }
        func undo(_ p: SASEPlan) -> [SASECall] { if case .calls(_, _, _, let u) = p { return u }; return [] }
        func wrong(_ w: SASEWhat, _ form: SASEForm, _ f: SASEFacts) -> String? {
            do { _ = try w.plan(form, f); return nil } catch { return (error as? SASEForm.Wrong)?.field }
        }

        // An IPsec tunnel: its key is checked, sent, and put nowhere else.
        let what = SASEWhat.tunnel(network: "n1", region: "r1", gateway: "g1")
        var t = what.form(f)
        XCTAssertEqual(t.fields.filter(t.shows).map(\.id), ["kind", "name", "gateway", "end", "there", "here", "key", "remote", "proposal"])
        XCTAssertEqual(t.list("here"), ["10.60.0.0/16"])
        t["name"] = "Branch 1"
        XCTAssertEqual(wrong(what, t, f), "name")
        t["name"] = "Branch1"
        t["end"] = "198.51.100.77"
        t.set("there", ["10.20.0.0/16"])
        t["key"] = "0short"
        XCTAssertEqual(wrong(what, t, f), "key")
        t["key"] = SASEForm.newKey()
        XCTAssertEqual(t["key"].count, 32)
        let made = try what.plan(t, f)
        XCTAssertEqual(calls(made).map(\.path), ["/networks/standard/n1/tunnels/ipsec/single"])
        let b = try XCTUnwrap(calls(made).first?.body)
        XCTAssertEqual([b["regionID"].text, b["gatewayID"].text, b["tunnelName"].text, b["keyExchange"].text, b["passphrase"].text], ["r1", "g1", "Branch1", "ikev2", t["key"]])
        XCTAssertEqual(b["phase1"]["dh"], [14])
        XCTAssertEqual(b["remoteID"], .null)
        XCTAssertTrue(undo(made).isEmpty)
        // The same on an enhanced network names its curves, and has no gateway.
        let e = try facts(enhanced: true)
        var s = what.form(e)
        XCTAssertEqual(s["kind"], "static")
        (s["name"], s["end"], s["key"]) = ("Branch1", "198.51.100.77", "abcdefgh1")
        s.set("there", ["10.20.0.0/16"])
        let sb = try XCTUnwrap(calls(try what.plan(s, e)).first)
        XCTAssertEqual(sb.path, "/networks/enhanced/n1/tunnels/ipsec/static")
        XCTAssertEqual(sb.body?["phase2"]["keyExchangeMethod"], ["modp2048"])
        XCTAssertEqual(sb.body?["gatewayID"], .null)
        // WireGuard and OpenVPN.
        t["kind"] = "wireguard"
        XCTAssertEqual(wrong(what, t, f), "endpoint")
        // Check Point takes an address here, and no port.
        t["endpoint"] = "198.51.100.77:51820"
        XCTAssertEqual(wrong(what, t, f), "endpoint")
        t["endpoint"] = "198.51.100.77"
        XCTAssertEqual(calls(try what.plan(t, f)).first?.body, ["regionID": "r1", "gatewayID": "g1", "tunnelName": "Branch1", "remoteEndpoint": "198.51.100.77", "remoteSubnets": ["10.20.0.0/16"]])
        t["kind"] = "openvpn"
        XCTAssertEqual(calls(try what.plan(t, f)).first, SASECall("POST", "/networks/standard/n1/tunnels/openvpn", ["regionID": "r1", "gatewayID": "g1", "tunnelName": "Branch1"]))

        // To two gateways: each end has its number, and Check Point wants its own.
        var h = what.form(f)
        (h["kind"], h["name"], h["gateway1"], h["gateway2"]) = ("redundant", "Twin", "g1", "g2")
        h.set("there", ["10.20.0.0/16"])
        for n in ["1", "2"] { (h["end" + n], h["key" + n], h["inside" + n], h["insideThere" + n], h["asn" + n]) = ("198.51.100.7" + n, "abcdefgh" + n, "169.254.1\(n).1", "169.254.1\(n).2", "64512") }
        XCTAssertEqual(wrong(what, h, f), "asn1")
        (h["asn1"], h["asn2"]) = ("65010", "65011")
        let hb = try XCTUnwrap(calls(try what.plan(h, f)).first)
        XCTAssertEqual(hb.path, "/networks/standard/n1/tunnels/ipsec/redundant")
        XCTAssertEqual(hb.body?["sharedSettings"]["p81ASN"], 64512)
        XCTAssertEqual(hb.body?["tunnel2"]["remoteASN"], 65011)

        // An enhanced network has tunnels and no gateways: they show, and can be changed.
        var more = e.more, bare = e.reading
        for i in bare.regions.indices { bare.regions[i].gateways = [] }
        more.networks["n1"]?.tunnels = ["r1": [.init(id: "e1", name: "Datacenter", kind: "ipsec", leads: [], facts: nil, status: nil)]]
        let l = SASEFacts(bare.with(more), more)
        XCTAssertEqual(l.reading.byNetwork.first { $0.id == "n1" }?.tunnels.map(\.name), ["Datacenter"])
        XCTAssertEqual(l.tunnel("e1")?.region.id, "r1")
        XCTAssertEqual(calls(try SASEDelete.tunnel(network: "n1", tunnel: "e1").plan(l)), [SASECall("DELETE", "/networks/enhanced/n1/tunnels/ipsec/static/e1")])
        // No answer doesn't mean that nothing was done.
        XCTAssertTrue(Wording.saseChange(.problem(.unreachable)).contains("may have been made"))
        XCTAssertTrue(Wording.saseChange(.problem(.busy)).contains("Nothing was changed"))
        // What an enhanced tunnel says about itself, and never its key.
        let said = SASEAPI.facts(["remoteGatewaySubnets": ["10.30.0.0/16"], "remotePublicIP": "198.51.100.90", "passphrase": "abcdefgh1", "phase1": ["auth": ["sha256"], "encryption": ["aes256"], "keyExchangeMethod": ["modp2048"]], "ikeLifeTime": "8h", "isHA": false])
        XCTAssertEqual(said.map(\.value), ["10.30.0.0/16", "198.51.100.90", "AES-256, SHA-256, DH modp2048, renewed after 8 h", "Off"])
        XCTAssertEqual(Wording.saseChange(.refused(404, "")), Wording.sase(.refused(404, "")))

        // A network, and its name put back.
        var n = SASEWhat.newNetwork(nil).form(f)
        (n["name"], n["subnet"]) = ("Asia", "10.251.0.0/16")
        XCTAssertEqual(wrong(.newNetwork(nil), n, f), "name")
        n["name"] = "Asia Pacific"
        XCTAssertEqual(wrong(.newNetwork(nil), n, f), "standard")
        n.set("standard", ["tokyo"])
        n["connect"] = "false"
        XCTAssertEqual(calls(try SASEWhat.newNetwork(nil).plan(n, f)).first, SASECall("POST", "/networks/standard", ["network": ["name": "Asia Pacific", "subnet": "10.251.0.0/16", "tags": []], "regions": [["harmonySaseRegionId": "tokyo", "idle": true]]]))
        var r = SASEWhat.network("n1").form(f)
        XCTAssertEqual([r["name"], r.list("tags").joined()], ["Europe", "office"])
        r["name"] = "United States"
        XCTAssertEqual(undo(try SASEWhat.network("n1").plan(r, f)), [SASECall("PUT", "/networks/standard/n1", ["network": ["name": "Europe", "tags": ["office"]]])])

        // An application needs somebody who may open it.
        var a = SASEWhat.application.form(f)
        (a["name"], a["host"]) = ("Intranet", "10.40.20.60")
        XCTAssertEqual(wrong(.application, a, f), "groups")
        a.set("groups", ["gr1"])
        let ab = try XCTUnwrap(calls(try SASEWhat.application.plan(a, f)).first?.body)
        XCTAssertEqual([ab["network"].text, ab["type"].text, ab["port"]["value"].text, ab["host"]["value"].text], ["n1", "https", "443", "10.40.20.60"])
        XCTAssertEqual(ab["attributes"]["sslCertificateVerification"], true)

        // Members of a group: only what differs, and how it is undone.
        var g = SASEWhat.groupMembers("gr1").form(f)
        XCTAssertEqual(g.list("members"), ["u1", "u2"])
        XCTAssertEqual(wrong(.groupMembers("gr1"), g, f), "members")
        g.set("members", ["u1", "u3"])
        let gp = try SASEWhat.groupMembers("gr1").plan(g, f)
        XCTAssertEqual(calls(gp), [SASECall("POST", "/groups/gr1/member/u3"), SASECall("DELETE", "/groups/gr1/member/u2")])
        XCTAssertEqual(undo(gp), [SASECall("DELETE", "/groups/gr1/member/u3"), SASECall("POST", "/groups/gr1/member/u2")])

        // Objects.
        var sv = SASEWhat.service(nil).form(f)
        sv["name"] = "Proxmox"
        sv.set("tcp", ["8006", "5900-5999", "22"])
        sv.set("udp", ["0"])
        XCTAssertEqual(wrong(.service(nil), sv, f), "udp")
        sv.set("udp", [])
        XCTAssertEqual(calls(try SASEWhat.service(nil).plan(sv, f)).first?.body?["protocols"], [["protocol": "tcp", "valueType": "range", "value": [5900, 5999]], ["protocol": "tcp", "valueType": "list", "value": [8006, 22]]])
        var ad = SASEWhat.address("ad1").form(f)
        XCTAssertEqual([ad["name"], ad["kind"], ad.list("values").joined()], ["Lab", "cidr", "10.40.40.0/24"])
        ad.set("values", ["10.40.40.0"])
        XCTAssertEqual(wrong(.address("ad1"), ad, f), "values")
        ad.set("values", ["10.0.41.0/24"])
        XCTAssertEqual(undo(try SASEWhat.address("ad1").plan(ad, f)), [SASECall("PUT", "/objects/addresses/ad1", ["name": "Lab", "valueType": "cidr", "value": ["10.40.40.0/24"]])])
        var u = SASEWhat.urls(nil).form(f)
        u["name"] = "Partners"
        u.set("urls", ["https://example.com/a"])
        XCTAssertEqual(wrong(.urls(nil), u, f), "urls")
        var mem = SASEWhat.member.form(f)
        mem["email"] = "robin"
        XCTAssertEqual(wrong(.member, mem, f), "email")
        mem["email"] = "robin@example.com"
        XCTAssertEqual(calls(try SASEWhat.member.plan(mem, f)).first?.body?["idpType"], "database")

        // Everything that a form can become may be sent, and nothing else.
        for p in [made, gp] { XCTAssertTrue(calls(p).allSatisfy(\.isAllowed)) }
    }

    func testTakingAway() throws {
        var f = try facts()
        let ask = SASEDelete.network("n1").ask(f)
        XCTAssertEqual(ask.type, "Europe")
        XCTAssertTrue(ask.say.contains("4 regions, 3 gateways and 3 tunnels"))
        XCTAssertTrue(ask.say.contains("Everyone in All Users"))
        func call(_ d: SASEDelete) throws -> SASECall? { if case .calls(_, _, let c, let u) = try d.plan(f) { XCTAssertTrue(u.isEmpty); return c.first }; return nil }
        XCTAssertEqual(try call(.network("n1")), SASECall("DELETE", "/networks/standard/n1"))
        XCTAssertEqual(try call(.tunnel(network: "n1", tunnel: "t1"))?.path, "/networks/standard/n1/tunnels/ipsec/single/t1")
        XCTAssertEqual(try call(.tunnel(network: "n1", tunnel: "t2"))?.path, "/networks/standard/n1/tunnels/openvpn/t2")
        XCTAssertEqual(try call(.tunnel(network: "n1", tunnel: "t3"))?.path, "/networks/standard/n1/tunnels/wireguard/t3")
        XCTAssertEqual(try call(.gateway(network: "n1", region: "r1", gateway: "g1")), SASECall("DELETE", "/networks/standard/n1/instances", ["regions": [["regionId": "r1", "instances": [["id": "g1"]]]]]))
        XCTAssertEqual(try call(.region(network: "n1", region: "r2")), SASECall("DELETE", "/networks/standard/n1/regions", ["regionId": "r2"]))
        XCTAssertThrowsError(try SASEDelete.tunnel(network: "n1", tunnel: "nope").plan(f))
        // Two tunnels that stand in for each other go together.
        f.reading.regions[0].gateways[0].tunnels[0].ha = "h1"
        XCTAssertEqual(try call(.tunnel(network: "n1", tunnel: "t1"))?.path, "/networks/standard/n1/tunnels/ipsec/redundant/h1")
        XCTAssertFalse(SASEWhat.canChange(f.reading.regions[0].gateways[0].tunnels[0]))
        // What names an object is said before it goes.
        f.more.docs[.firewall("n1")] = ["policyRules": [["id": "ad1", "name": "Named like it", "sources": ["addresses": []]], ["id": "x", "name": "Uses it", "destinations": ["addresses": ["ad1"]]]]]
        XCTAssertTrue(SASEDelete.address("ad1").ask(f).say.contains("1 firewall rule"))
    }

    func testRulesAreSavedWhole() throws {
        XCTAssertEqual(try SASEDoc.firewall("n1").body(["id": "f1", "enabled": true, "allowed": false, "policyRules": [["id": "p1", "sources": ["users": []], "destinations": ["addresses": ["a1"]], "services": []]]]).body?["policyRules"],
                       [["id": "p1", "sources": [:], "destinations": ["addresses": ["a1"]]]])
        let doc = SASEDoc.web
        let base: JSON = ["controlledBy": "hsase", "webRules": [
            ["id": "w1", "name": "First", "action": "block", "status": "active", "priority": 1, "appliedOn": "both", "sources": [], "destinations": [["type": "categories", "value": ["c1"]]], "extra": ["kept": true]],
            ["id": "w2", "name": "Second", "action": "allow", "status": "active", "priority": 2, "appliedOn": "both", "sources": [], "destinations": [["type": "categories", "value": ["c2"]]]]]]
        var f = try facts()
        f.more.known["categories"] = ["c1": "Gambling", "c2": "News"]
        f.doc = base

        // A rule that is changed keeps what the form doesn't show.
        var form = SASEWhat.rule(doc, "w1").form(f)
        XCTAssertEqual([form["name"], form["action"], form.list("destinations.categories").joined()], ["First", "block", "c1"])
        form["action"] = "warning"
        form.set("sources.groups", ["gr1"])
        guard case .op(_, let change) = try SASEWhat.rule(doc, "w1").plan(form, f), case .change(_, let changed) = change else { return XCTFail() }
        XCTAssertEqual(changed["extra"], ["kept": true])
        XCTAssertEqual(changed["sources"], [["type": "groups", "value": ["gr1"]]])
        // A new one names what it is about.
        var fresh = SASEWhat.rule(doc, nil).form(f)
        fresh["name"] = "Third"
        XCTAssertThrowsError(try SASEWhat.rule(doc, nil).plan(fresh, f))
        fresh.set("destinations.categories", ["c2"])
        guard case .op(_, let add) = try SASEWhat.rule(doc, nil).plan(fresh, f), case .add(let added) = add else { return XCTFail() }

        var e = SASEEdits(doc, base)
        e.ops = [change, add, .move(SASEEdits.key(added), -2), .turn("w2", false)]
        let now = e.now().doc
        XCTAssertEqual(now["webRules"].list.map { $0["name"].text }, ["Third", "First", "Second"])
        XCTAssertEqual(EditLines(SASEEdits.differences(doc, from: base, to: now)), ["Added Third", "Changed First", "Changed Second Was on, now off"])
        let call = try doc.body(now)
        XCTAssertEqual([call.method, call.path], ["POST", "/ia/access/policy"])
        XCTAssertEqual(call.body?["webRules"].list.map { $0["priority"].int }, [1, 2, 3])
        XCTAssertFalse(String(decoding: try XCTUnwrap(call.body).data, as: UTF8.self).contains("_tunnels"))
        XCTAssertNil(call.body?["controlledBy"].isOn)
        XCTAssertEqual(call.body?.dict.keys.sorted(), ["webRules"])

        // Somebody else took the first rule away meanwhile: the steps are made on what is there now.
        let newer: JSON = ["webRules": [base["webRules"].list[1], ["id": "w9", "name": "Theirs", "status": "active"]]]
        let again = e.now(on: newer)
        XCTAssertEqual(again.lost, ["First"])
        var turned = SASEEdits(doc, base)
        turned.ops = [.turn(SASEEdits.key(base["webRules"].list[0]), false)]
        XCTAssertEqual(turned.now(on: newer).lost, ["First"])
        XCTAssertEqual(again.doc["webRules"].list.map { $0["name"].text }, ["Third", "Second", "Theirs"])
        XCTAssertEqual(again.doc["webRules"].list[1]["status"], "inactive")
        // What only changed places says so.
        XCTAssertEqual(EditLines(SASEEdits.differences(doc, from: base, to: ["webRules": [base["webRules"].list[1], base["webRules"].list[0]]])), ["Moved Second The order changed"])

        // Check Point wants a rule in these lists; file rules can all go.
        e.ops = [.remove("w1"), .remove("w2")]
        XCTAssertThrowsError(try doc.body(e.now().doc))
        XCTAssertEqual(try SASEDoc.files.body(["fileAccessRules": []]), SASECall("DELETE", "/ia/file-access/policy"))

        // The firewall: kinds that are empty are left out, and its switch goes with it.
        let fw = SASEDoc.firewall("n1")
        f.doc = ["enabled": true, "allowed": false, "id": "p1", "policyRules": []]
        var rule = SASEWhat.rule(fw, nil).form(f)
        rule["name"] = "SSH to the lab"
        rule.set("sources.groups", ["gr1"])
        rule.set("destinations.addresses", ["ad1"])
        rule.set("services", ["s1"])
        guard case .op(_, let op) = try SASEWhat.rule(fw, nil).plan(rule, f) else { return XCTFail() }
        var fe = SASEEdits(fw, f.doc)
        fe.ops = [op, .set("allowed", true)]
        let sent = try XCTUnwrap(try fw.body(fe.now().doc).body)
        XCTAssertEqual([sent["enabled"], sent["allowed"], sent["id"]], [true, true, "p1"])
        XCTAssertEqual(sent["policyRules"].list.first, ["name": "SSH to the lab", "enabled": true, "allowed": true, "logEnabled": true, "sources": ["groups": ["gr1"]], "destinations": ["addresses": ["ad1"]], "services": ["s1"]])
        XCTAssertEqual(SASEMore.rules(fw, fe.now().doc, f.more.known).map { [$0.from, $0.to, $0.also] }, [["All Users", "Lab", "SSH"]])
        XCTAssertEqual(EditLines(SASEEdits.differences(fw, from: f.doc, to: fe.now().doc)), ["Changed The firewall Everything else is allowed", "Added SSH to the lab"])
    }
    private func EditLines(_ l: [SASEEdits.Line]) -> [String] { l.map { [$0.kind.rawValue, $0.name, $0.say].filter { !$0.isEmpty }.joined(separator: " ") } }

    func testChangingThroughTheAPI() throws {
        let gate = "https://public-apigw.us.sase.checkpoint.com/v3"
        var sent: [String] = [], answers: [String: (Int, String)] = [:], bodies: [String: Data] = [:]
        let api = SASEAPI(tenant()) { method, url, headers, body in
            XCTAssertEqual(url.host, "public-apigw.us.sase.checkpoint.com")
            if url.path.hasSuffix("/auth/authorize") { return (200, Data(#"{"data":{"accessToken":"T","accessTokenExpire":4102444800}}"#.utf8)) }
            XCTAssertEqual(headers["Authorization"], "Bearer T")
            let k = method + " " + String(url.absoluteString.dropFirst(gate.count))
            sent.append(k)
            bodies[k] = body
            let a = answers[k] ?? (404, "{}")
            return (a.0, Data(a.1.utf8))
        }
        // What isn't on the list is never sent.
        XCTAssertThrowsError(try api.run("k", SASECall("DELETE", "/applications/a1"))) { XCTAssertEqual($0 as? SASEFailure, .notAllowed) }
        XCTAssertThrowsError(try api.run("k", SASECall("GET", "/users"))) { XCTAssertEqual($0 as? SASEFailure, .notAllowed) }
        XCTAssertEqual(sent, [])

        // Check Point takes it and does it later. Where it says so is asked at the tenant's own address only.
        answers["POST /networks/standard/n1/tunnels/openvpn"] = (202, #"{"statusUrl":"https://elsewhere.example.com/v3/networks/standard/status/op-1","samplingTime":5,"secretAccessKey":"hidden-1","data":{"passphrase":"hidden-2","name":"kept"}}"#)
        let r = try api.run("k", SASECall("POST", "/networks/standard/n1/tunnels/openvpn", ["regionID": "r1", "gatewayID": "g1", "tunnelName": "Branch1"]))
        XCTAssertEqual(r.wait?.path, "/networks/standard/status/op-1")
        XCTAssertEqual(r.wait?.every, 10)
        XCTAssertFalse("\(r)".contains("hidden"))
        XCTAssertEqual(r.answer?["data"]["name"], "kept")
        XCTAssertEqual(try JSON(XCTUnwrap(bodies["POST /networks/standard/n1/tunnels/openvpn"] ?? nil))?["tunnelName"], "Branch1")
        let wait = try XCTUnwrap(r.wait)
        answers["GET /networks/standard/status/op-1"] = (200, #"{"completed":false}"#)
        XCTAssertNil(try api.check("k", wait))
        answers["GET /networks/standard/status/op-1"] = (200, #"{"completed":true,"result":{"resource":{},"statusCode":201}}"#)
        XCTAssertEqual(try api.check("k", wait), true)
        answers["GET /networks/standard/status/op-1"] = (200, #"{"completed":true,"result":{"statusCode":409,"reason":["The name is taken"]}}"#)
        XCTAssertThrowsError(try api.check("k", wait)) { XCTAssertEqual($0 as? SASEFailure, .later("The name is taken")) }
        XCTAssertNil(SASEWait(["statusUrl": "https://example.com/v3/users/u1"]))
        XCTAssertNil(SASEWait(["statusUrl": "/networks/status/../../users"]))

        // What it refuses is said in its own words.
        answers["PUT /networks/n1/firewall-policy"] = (422, #"{"message":"Unprocessable","data":{"errors":[{"ruleName":"SSH","message":"name is too short","field":"name"}]}}"#)
        XCTAssertThrowsError(try api.run("k", SASECall("PUT", "/networks/n1/firewall-policy", [:]))) {
            XCTAssertEqual($0 as? SASEFailure, .refused(422, "SSH: name is too short"))
            XCTAssertEqual(Wording.sase($0 as! SASEFailure), "Check Point didn\u{2019}t accept it: SSH: name is too short")
        }
        answers["DELETE /groups/g1"] = (403, "{}")
        XCTAssertThrowsError(try api.run("k", SASECall("DELETE", "/groups/g1"))) { XCTAssertTrue(Wording.sase($0 as! SASEFailure).contains("isn\u{2019}t allowed")) }
        answers["DELETE /users/u1"] = (429, #"{"message":"Too many concurrent operations on this network"}"#)
        XCTAssertThrowsError(try api.run("k", SASECall("DELETE", "/users/u1"))) { XCTAssertEqual($0 as? SASEFailure, .problem(.busy)) }
        answers["DELETE /objects/addresses/ad1"] = (204, "")
        XCTAssertNil(try api.run("k", SASECall("DELETE", "/objects/addresses/ad1")).wait)

        // Before a list of rules is saved it is read again, in its order.
        answers["GET /ia/access/policy"] = (200, #"{"data":{"controlledBy":"hsase","webRules":[{"id":"b","priority":0},{"id":"a","priority":1}]}}"#)
        XCTAssertEqual(try api.fresh("k", .web)["webRules"].list.map { $0["id"].text }, ["a", "b"])

        // What a form needs is asked when it opens, and a tunnel comes without its key.
        let f = try facts()
        answers["GET /networks/standard/n1/tunnels/ipsec/single/t1"] = (200, #"{"tunnelID":"t1","remotePublicIP":"198.51.100.77","remoteGatewaySubnets":["10.20.0.0/16"],"p81GatewaySubnets":["10.60.0.0/16"],"keyExchange":"ikev2","passphrase":"hidden-3"}"#)
        let edit = SASEWhat.editTunnel(network: "n1", tunnel: "t1")
        let tf = try api.facts("k", edit, f.reading, f.more)
        XCTAssertFalse("\(tf.doc)".contains("hidden"))
        var form = edit.form(tf)
        XCTAssertEqual([form["end"], form.list("there").joined(), form["key"]], ["198.51.100.77", "10.20.0.0/16", ""])
        form.set("there", ["10.20.0.0/16", "10.21.0.0/16"])
        guard case .calls(_, _, let c, _) = try edit.plan(form, tf) else { return XCTFail() }
        XCTAssertEqual(c.first, SASECall("PUT", "/networks/standard/n1/tunnels/ipsec/single/t1", ["keyExchange": "ikev2", "remotePublicIP": "198.51.100.77", "remoteGatewaySubnets": ["10.20.0.0/16", "10.21.0.0/16"], "p81GatewaySubnets": ["10.60.0.0/16"]]))
        XCTAssertThrowsError(try api.fresh("k", .firewall("n1/../../users?x="))) { XCTAssertEqual($0 as? SASEFailure, .notAllowed) }
        XCTAssertFalse(SASECall("DELETE", "/users/u1\n").isAllowed)
        var odd = f
        odd.reading.regions[0].networkID = "n1/../../users?x="
        XCTAssertThrowsError(try api.facts("k", .split("n1/../../users?x="), odd.reading, odd.more)) { XCTAssertEqual($0 as? SASEFailure, .notAllowed) }
        answers["GET /networks/standard/harmony-sase-regions"] = (200, #"[{"id":"tokyo","displayName":"Tokyo"},{"id":"paris","displayName":"Paris"}]"#)
        XCTAssertEqual(try api.facts("k", .newNetwork(nil), f.reading, f.more).options("standard").map(\.name), ["Paris", "Tokyo"])
    }

    func testWhatWasChanged() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sase-changes-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let id = UUID(), now = Date()
        var j = SASEJournal()
        j.add(.init(tenant: id, at: now.addingTimeInterval(-40 * 86400), title: "Old", say: "Added", state: .done), now: now)
        j.add(.init(tenant: id, at: now, title: "Network Europe", say: "Name and tags changed", state: .done, undo: .calls([SASECall("PUT", "/networks/standard/n1", ["network": ["name": "Europe"]])])), now: now)
        j.add(.init(tenant: id, at: now, title: "Internet rules", say: "2 changes", state: .waiting, wait: SASEWait(["statusUrl": "/v3/networks/status/x"]), undo: .doc(.web, ["webRules": []])), now: now)
        XCTAssertEqual(j.entries.map(\.title), ["Internet rules", "Network Europe"])
        try j.save(url)
        XCTAssertEqual(SASEJournal.load(url), j)
        for i in 0..<70 { j.add(.init(tenant: UUID(), at: now, title: "\(i)", say: "", state: .done), now: now) }
        XCTAssertEqual(j.entries.count, 60)
        j.remove(tenant: id)
        XCTAssertFalse(j.entries.contains { $0.tenant == id })
        // A tenant may be changed only when its owner said so; one kept by an earlier version says nothing.
        let old = try JSONDecoder().decode(SASETenant.self, from: JSONEncoder().encode(tenant()))
        XCTAssertFalse(old.canChange)
    }

    func testWhereTheAPIIs() throws {
        func doors(_ t: SASETenant) -> [String] { SASEAPI.doors(t).map(\.root) }
        XCTAssertEqual(doors(tenant()), ["https://public-apigw.us.sase.checkpoint.com/v3", "https://api.perimeter81.com/api/rest/v3"])
        XCTAssertEqual(doors(SASETenant(name: "A", source: .command("x"), region: .other, host: "https://api.ca.sase.checkpoint.com/api")), ["https://public-apigw.ca.sase.checkpoint.com/v3", "https://api.ca.sase.checkpoint.com/api/rest/v3"])
        XCTAssertEqual(doors(SASETenant(name: "A", source: .command("x"), region: .other, host: "http://127.0.0.1:8099/api")), ["http://127.0.0.1:8099/api/rest/v3"])
        // A key that its gateway doesn't know may do at the older address.
        let reading = try SASEReading(networks: Data(networks.utf8), applications: Data("[]".utf8))
        var asked: [String] = []
        let m = SASEAPI(tenant()) { method, url, _, _ in
            asked.append(method + " " + (url.host ?? ""))
            if method == "POST" { return url.host == "api.perimeter81.com" ? (200, Data(#"{"data":{"accessToken":"T"}}"#.utf8)) : (401, Data()) }
            return (404, Data())
        }.read("k", reading, before: nil, all: true)
        XCTAssertNil(m.problem)
        XCTAssertEqual(Array(asked.prefix(3)), ["POST public-apigw.us.sase.checkpoint.com", "POST api.perimeter81.com", "GET api.perimeter81.com"])
        XCTAssertEqual(SASEAPI(tenant()) { _, _, _, _ in (401, Data()) }.read("k", reading, before: nil, all: true).problem, .keyRefused)
        XCTAssertEqual(SASEAPI(tenant()) { _, _, _, _ in throw URLError(.timedOut) }.read("k", reading, before: nil, all: true).problem, .unreachable)
        XCTAssertFalse(SASEAPI.isID("../users"))
    }

    func testASlowTenantIsNotReadForEver() throws {
        let reading = try SASEReading(networks: Data(networks.utf8), applications: Data("[]".utf8))
        var asked = 0
        let api = SASEAPI(tenant()) { method, _, _, _ in
            asked += 1
            if method == "POST" { return (200, Data(#"{"data":{"accessToken":"T"}}"#.utf8)) }
            usleep(30_000)
            return (200, Data(#"{"data":[]}"#.utf8))
        }
        api.longest = 0.1
        var before = SASEMore()
        before.docs[.web] = ["webRules": [["id": "a"]]]
        let m = api.read("k", reading, before: before, all: true)
        XCTAssertEqual(m.problem, .late)
        XCTAssertLessThan(asked, 9)
        XCTAssertEqual(m.docs, before.docs, "what it said before stays")
        // A change isn't held to the time that a reading has.
        XCTAssertNoThrow(try api.fresh("k", .web))
        // An answer that was cut off because it is too large says nothing, and the others count.
        let big = Data(count: MCPClient.mostBytes + 1)
        let b = SASEAPI(tenant()) { method, u, _, _ in method == "POST" ? (200, Data(#"{"data":{"accessToken":"T"}}"#.utf8)) : (200, u.path.hasSuffix("/groups") ? big : Data(#"{"data":[]}"#.utf8)) }.read("k", reading, before: nil, all: true)
        XCTAssertNil(b.problem)
        XCTAssertEqual(b.gaps[.groups], .failed)
        XCTAssertNil(b.gaps[.members])
    }

    /// A program that says more than anybody asked for is ended, and so is a list of tools without an end.
    func testAProgramThatNeverStops() throws {
        let p = try MCPProgram("/bin/sh", ["-c", "read a; yes '{\"method\":\"x\",\"params\":\"\(String(repeating: "x", count: 4000))\"}' | head -c 40000000; sleep 20"], environment: ["PATH": "/usr/bin:/bin"])
        defer { p.end() }
        _ = try p.send(Data("{}".utf8), id: nil, timeout: 1)
        sleep(3)
        XCTAssertThrowsError(try p.send(Data("{}".utf8), id: 1, timeout: 20)) { XCTAssertEqual($0 as? MCPClient.Problem, .strange) }

        final class Endless: MCPWire {
            var n = 0
            func send(_ m: Data, id: Int?, timeout: TimeInterval) throws -> Data? {
                n += 1
                usleep(60_000)
                return id.map { Data(#"{"id":\#($0),"result":{"tools":[],"nextCursor":"more"}}"#.utf8) }
            }
            func end() {}
        }
        let w = Endless()
        XCTAssertThrowsError(try MCPClient(w, version: "1", timeout: 0.2)) { XCTAssertEqual($0 as? MCPClient.Problem, .slow) }
        XCTAssertLessThan(w.n, 8)
    }

    func testPuttingRulesBack() {
        func list(_ r: [(String, String, Bool)]) -> JSON { ["webRules": .array(r.map { ["id": .string($0.0), "name": .string($0.1), "status": $0.2 ? "active" : "inactive"] })] }
        let old = list([("a", "Ads", true)]), sent = list([("a", "Ads", false)])
        XCTAssertEqual(SASEPutBack.made(.web, sent: sent, read: sent), sent)
        XCTAssertNil(SASEPutBack.made(.web, sent: sent, read: list([("a", "Other", true)])), "somebody was faster, or it isn't there yet")
        XCTAssertNil(SASEPutBack.made(.web, sent: sent, read: nil))
        // Nobody else was there.
        var p = SASEPutBack(.web, old: old, made: sent, now: sent)
        XCTAssertEqual(p.since, [])
        XCTAssertEqual(p.does, [.init(kind: .changed, name: "Ads", say: "Was off, now on")])
        // Somebody added a rule since, which goes.
        p = SASEPutBack(.web, old: old, made: sent, now: list([("a", "Ads", false), ("b", "News", true)]))
        XCTAssertEqual(p.since, [.init(kind: .added, name: "News", say: "")])
        XCTAssertEqual(p.does.map(\.kind), [.changed, .removed])
        // Kept by an earlier version, which didn't write it down.
        XCTAssertNil(SASEPutBack(.web, old: old, made: nil, now: sent).since)
        XCTAssertTrue(SASEPutBack(.web, old: old, made: sent, now: old).does.isEmpty)
    }

    /// Check Point wants lists for both sides, and at least one kind of file.
    func testAFileRule() throws {
        var f = try facts()
        f.doc = ["fileAccessRules": []]
        let what = SASEWhat.rule(.files, nil)
        var form = what.form(f)
        form["name"] = "Programs"
        XCTAssertThrowsError(try what.plan(form, f)) { XCTAssertEqual(($0 as? SASEForm.Wrong)?.field, "families") }
        form.set("families", ["executable"])
        guard case .op(let doc, let op) = try what.plan(form, f) else { return XCTFail() }
        var e = SASEEdits(doc, f.doc)
        e.ops.append(op)
        func sent(_ d: JSON) throws -> JSON { try XCTUnwrap(try doc.body(d).body?["fileAccessRules"].list.first) }
        var r = try sent(e.now().doc)
        XCTAssertEqual([r["sources"], r["destinations"]], [[], []])
        XCTAssertEqual(r["fileConstraints"], [["type": "family", "value": ["executable"]]])
        XCTAssertEqual(r["priority"], 1)
        form.set("sources.groups", ["g1"])
        guard case .op(_, .add(let g)) = try what.plan(form, f) else { return XCTFail() }
        XCTAssertEqual(g["sources"], [["type": "groups", "value": ["g1"]]])
        // One that was read in the other form goes back as a list too.
        r = try sent(["fileAccessRules": [["id": "x", "name": "Old", "sources": ["users": [], "groups": ["g1"]], "destinations": ["categories": []]]]])
        XCTAssertEqual([r["sources"], r["destinations"]], [[["type": "groups", "value": ["g1"]]], []])
    }

    /// The order can decide which rule wins, so the list has to read as the
    /// portal shows it. What Check Point gives back was seen on a real tenant.
    func testRulesKeepTheirOrder() throws {
        func rule(_ n: String, _ id: String? = nil) -> JSON { var r: JSON = ["name": .string(n), "action": "block", "status": "active", "sources": [], "destinations": []]; if let id { r["id"] = .string(id) }; return r }
        /// It takes 1 for the first, and gives numbers from 0. `turns`: with the highest for the first.
        func tenantThat(turns: Bool) -> SASEAPI {
            var kept: [JSON] = []
            return SASEAPI(tenant()) { method, url, _, body in
                if url.path.hasSuffix("/authorize") { return (200, Data(#"{"data":{"accessToken":"T"}}"#.utf8)) }
                if method == "POST" {
                    let b = JSON(body ?? Data()) ?? .null
                    var l = (b["fileAccessRules"].list + b["webRules"].list).sorted { $0["priority"].int! < $1["priority"].int! }
                    for i in l.indices { l[i]["priority"] = .number(Double(turns ? l.count - 1 - i : i)); if l[i]["id"].isNull { l[i]["id"] = .string("new\(i)") } }
                    kept = l.sorted { $0["priority"].int! < $1["priority"].int! }
                    return (200, Data("{}".utf8))
                }
                return (200, (["data": ["webRules": .array(kept), "fileAccessRules": .array(kept)]] as JSON).data)
            }
        }
        for (doc, turns, right) in [(SASEDoc.files, true, true), (.web, true, true), (.web, false, false)] {
            let api = tenantThat(turns: turns)
            var list: JSON = [:]
            list[doc.rules] = [rule("A", "a"), rule("B"), rule("C", "c")]
            let s = try api.save("k", doc, list)
            XCTAssertEqual(s.inOrder, right, "\(doc) \(turns)")
            XCTAssertEqual(s.made?[doc.rules].list.map { $0["name"].text }, right ? ["A", "B", "C"] : nil)
        }
        // Saved, and then it can't be read.
        let blind = SASEAPI(tenant()) { method, url, _, _ in url.path.hasSuffix("/authorize") ? (200, Data(#"{"data":{"accessToken":"T"}}"#.utf8)) : method == "POST" ? (200, Data("{}".utf8)) : (500, Data()) }
        XCTAssertNil(try blind.save("k", .web, ["webRules": [rule("A")]]).inOrder)
        // Two of the same name are told apart by what they do.
        var allow = rule("A")
        allow["action"] = "allow"
        XCTAssertEqual(SASEDoc.web.order(["webRules": [rule("A"), rule("B"), allow]], ["webRules": [allow, rule("B"), rule("A")]]), .other)
        XCTAssertEqual(SASEDoc.web.order(["webRules": [rule("A")]], ["webRules": []]), .unknown)
        // Numbers decide only where each rule has one: a rule that was just added has none.
        XCTAssertEqual(SASEDoc.web.sorted(["webRules": [["id": "a", "priority": 0], ["id": "new"]]])["webRules"].list.map { $0["id"].text }, ["a", "new"])
        XCTAssertEqual(SASEDoc.inspection.sorted(["bypassRules": [["id": "a", "priority": 0], ["id": "b", "priority": 1]]])["bypassRules"].list.map { $0["id"].text }, ["b", "a"])
    }

    func testHowOftenAChangeIsAskedAbout() throws {
        let slow = try XCTUnwrap(SASEWait(["statusUrl": "/networks/status/x", "samplingTime": 120])), quick = try XCTUnwrap(SASEWait(["statusUrl": "/networks/status/x", "samplingTime": 5]))
        XCTAssertEqual([slow.pause(after: 0), slow.pause(after: 299), slow.pause(after: 300)], [15, 15, 120])
        XCTAssertEqual([quick.pause(after: 0), quick.pause(after: 900)], [10, 10])
    }

    func testACommandWithAVersion() {
        let v = SASETenant.packageVersion
        XCTAssertEqual(SASETenant.pinned("npx -y @chkp/harmony-sase-mcp"), "npx -y @chkp/harmony-sase-mcp@\(v)")
        XCTAssertEqual(SASETenant.pinned("npx -y '@chkp/harmony-sase-mcp' --x"), "npx -y '@chkp/harmony-sase-mcp@\(v)' --x")
        for c in [SASETenant.command, "npx -y @chkp/harmony-sase-mcp@1.2.0", "npx -y @chkp/harmony-sase-mcp-other", "node /opt/@chkp/harmony-sase-mcp", "node server.js", ""] { XCTAssertNil(SASETenant.pinned(c), c) }
    }

    func testAnswersFromAWebAddress() {
        let a = #"{"jsonrpc":"2.0","id":2,"result":{}}"#
        XCTAssertNotNil(MCPClient.answer(in: Data(a.utf8), to: 2))
        XCTAssertNil(MCPClient.answer(in: Data(a.utf8), to: 3))
        XCTAssertEqual(MCPClient.answer(in: Data("event: message\r\ndata: {\"method\":\"x\",\"id\":2}\r\n\r\nevent: message\r\ndata: \(a)\r\n\r\n".utf8), to: 2), Data(a.utf8))
    }

    func testAManifest() throws {
        func m(_ name: String = "harmony-sase", _ type: String = "node", _ first: String = "${__dirname}/server/index.js") -> Data {
            Data(#"{"name":"\#(name)","display_name":"Check Point\n MCP","version":"1.3.15","author":{"name":"Check Point"},"server":{"type":"\#(type)","mcp_config":{"command":"\#(type)","args":["\#(first)"]}}}"#.utf8)
        }
        let p = try MCPPackage(manifest: m(), id: "x")
        XCTAssertEqual([p.name, p.version, p.maker, p.arguments[0]], ["Check Point MCP", "1.3.15", "Check Point", "server/index.js"])
        func wrong(_ d: Data, _ e: MCPPackage.Problem) { XCTAssertThrowsError(try MCPPackage(manifest: d, id: "x")) { XCTAssertEqual($0 as? MCPPackage.Problem, e) } }
        wrong(m("other"), .notSASE("Check Point MCP"))
        wrong(m("harmony-sase", "python"), .notNode)
        for f in ["--eval", "/etc/x.js", "${__dirname}/../x.js", "${HOME}/x.js"] { wrong(m("harmony-sase", "node", f), .unreadable) }
        wrong(Data("[]".utf8), .unreadable)
        XCTAssertEqual(MCPPackage.major("v22.24.0\n"), 22)
        XCTAssertNil(MCPPackage.major("22"))
    }

    /// A program that answers as an MCP server does, with a note in between.
    func testAProgram() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID().uuidString).sh")
        defer { try? FileManager.default.removeItem(at: f) }
        try Data("""
        read a; echo '{"jsonrpc":"2.0","method":"notifications/message","params":{}}'; echo '{"jsonrpc":"2.0","id":1,"result":{}}'; echo noise >&2
        read b; read c; echo '{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"t"}]}}'
        read d; echo "{\\"jsonrpc\\":\\"2.0\\",\\"id\\":3,\\"result\\":{\\"content\\":[{\\"type\\":\\"text\\",\\"text\\":\\"$API_KEY\\"}]}}"
        """.utf8).write(to: f)
        let c = try MCPClient(MCPProgram("/bin/sh", [f.path], environment: ["API_KEY": "k1"]), version: "1", timeout: 10)
        XCTAssertEqual(c.tools, ["t"])
        XCTAssertEqual(String(decoding: try c.call("t", timeout: 10), as: UTF8.self), "k1")
        XCTAssertThrowsError(try c.call("t", timeout: 5)) { XCTAssertEqual($0 as? MCPClient.Problem, .gone) }
        XCTAssertThrowsError(try MCPProgram("/nowhere", [], environment: [:])) { XCTAssertEqual($0 as? MCPClient.Problem, .noStart) }
        XCTAssertThrowsError(try MCPClient(MCPProgram("/bin/sleep", ["5"], environment: [:]), version: "1", timeout: 0.3)) { XCTAssertEqual($0 as? MCPClient.Problem, .slow) }
    }

    /// npx runs the server as another program, which must not stay behind.
    func testWhatAProgramStartsEndsWithIt() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: f) }
        // One that no longer listens, started by one that waits for it.
        let p = try MCPProgram("/bin/sh", ["-c", "/bin/sleep 300 & echo $! > '\(f.path)'; wait"], environment: [:])
        var child: Int32?
        for _ in 0..<100 where child == nil { usleep(50_000); child = (try? String(contentsOf: f, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) } }
        let pid = try XCTUnwrap(child)
        func runs() -> Bool {
            // One that has ended and that nobody collected (in a container) has ended too.
            Spawn.run("/bin/sh", ["-c", "s=$(ps -o stat= -p \(pid) 2>/dev/null || sed 's/.*) //' /proc/\(pid)/stat 2>/dev/null); case \"$s\" in ''|Z*) exit 1;; esac"])?.status == 0
        }
        XCTAssertTrue(runs())
        p.end()
        for _ in 0..<100 where runs() { usleep(50_000) }
        XCTAssertFalse(runs())
    }

    /// 3 MB of zeros that say they are 10 bytes.
    func testAPackageThatLiesAboutItsSize() throws {
        guard Spawn.which("/usr/bin/unzip") != nil, let zip = Spawn.which("/usr/bin/zip") else { throw XCTSkip("no zip here") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("zip-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let big = root.appendingPathComponent("big"), file = root.appendingPathComponent("x.mcpb")
        try Data(count: 3 << 20).write(to: big)
        XCTAssertEqual(Spawn.run(zip, ["-q", "-j", file.path, big.path])?.status, 0)
        func problem(_ most: Int) -> MCPPackage.Problem? {
            do { _ = try MCPPackage.unpack(file, to: root.appendingPathComponent("to"), most: most); return nil } catch { return error as? MCPPackage.Problem }
        }
        XCTAssertEqual(problem(1 << 20), .tooBig)
        XCTAssertEqual(problem(4 << 20), .unreadable, "no manifest in it")
        var d = try Data(contentsOf: file)
        let entry = try XCTUnwrap(d.range(of: Data([0x50, 0x4B, 1, 2]))).lowerBound
        d.replaceSubrange(entry + 24..<entry + 28, with: [10, 0, 0, 0])
        try d.write(to: file)
        XCTAssertEqual(problem(1 << 20), .tooBig)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("to").path)) ?? [], [])
    }

    /// Check Point's own package against a stand-in for its API, when both are
    /// given: TUNNELS_SASE_PACKAGE=/path/to/x.mcpb TUNNELS_SASE_API=http://127.0.0.1:8099/api
    func testCheckPointsPackage() throws {
        let e = ProcessInfo.processInfo.environment
        guard let path = e["TUNNELS_SASE_PACKAGE"], let api = e["TUNNELS_SASE_API"] else { throw XCTSkip("no package given") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sase-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let p = try MCPPackage.unpack(URL(fileURLWithPath: path), to: root)
        XCTAssertTrue(p.isHere(root))
        XCTAssertTrue(p.maker.hasPrefix("Check Point"))
        let t = try SASETenant(name: "Office", source: .package(p), region: .other, host: api, origin: "https://t.example.com").checked()
        let r = try t.read(key: "good", version: "1", packages: root, web: none)
        XCTAssertEqual(r.regions.map(\.name), ["Madrid", "Oslo", "Dublin", "Vienna"])
        XCTAssertEqual(r.applications[0].groups, ["All Users", "Admins"])
        XCTAssertThrowsError(try t.read(key: "bad", version: "1", packages: root, web: none)) { XCTAssertEqual($0 as? SASETenant.Problem, .keyRefused) }
        var away = t
        away.host = "http://127.0.0.1:9/api"
        XCTAssertThrowsError(try away.read(key: "good", version: "1", packages: root, web: none)) { XCTAssertEqual($0 as? SASETenant.Problem, .unreachable) }
        MCPPackage.tidy(keeping: [], in: root)
        XCTAssertFalse(p.isHere(root))
    }
}
