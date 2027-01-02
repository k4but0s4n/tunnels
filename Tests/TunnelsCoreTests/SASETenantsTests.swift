import XCTest
@testable import TunnelsCore

final class SASETenantsTests: XCTestCase {
    private typealias R = SASEReading

    private func tenant(_ name: String, _ organization: String? = nil) -> SASETenant {
        var t = SASETenant(name: name, source: .web("https://mcp.example.com/mcp"), workspace: "example")
        t.organization = organization
        return t
    }
    private func tunnel(_ name: String, _ leads: [String], end: String = "", _ status: R.Gateway.Status? = .ok) -> R.Tunnel {
        R.Tunnel(id: "t-" + name, name: name, kind: "ipsec", leads: leads, facts: end.isEmpty ? [] : [.init(name: "Other end", value: end), .init(name: "Phase 1", value: "AES-256"), .init(name: "Created", value: "1 Jan 2027")], status: status)
    }
    private func region(_ network: String, _ subnet: String, _ place: String, ip: String, _ status: R.Gateway.Status = .ok, _ tunnels: [R.Tunnel] = []) -> R.Region {
        R.Region(id: "r-" + network + place, name: place, network: network, subnet: subnet, networkID: "n-" + network,
                 gateways: [R.Gateway(id: "g-" + network + place, ip: ip, name: "", status: status, tunnels: tunnels)])
    }

    /// Two that are managed together, and a third on its own with the same addresses as one of them.
    private func three() -> (tenants: [SASETenant], look: SASELook) {
        let l = [tenant("Corp", "Example Group"), tenant("Retail", "Example Group"), tenant("Partner")]
        return (l, SASELook(l, [
            l[0].id: R(regions: [region("Services", "10.61.0.0/16", "Madrid", ip: "203.0.113.1"),
                                 region("Office", "10.60.0.0/16", "Oslo", ip: "203.0.113.2", .ok, [tunnel("Branch", ["192.168.8.0/24", "0.0.0.0/0"], end: "198.51.100.7", .failed)])], applications: []),
            l[1].id: R(regions: [region("Stores", "10.61.0.0/16", "Paris", ip: "203.0.113.3", .ok, [tunnel("Depot", ["10.66.0.0/24"], end: "Any address")]),
                                 region("Small", "10.64.1.0/24", "Paris", ip: "203.0.113.5"), region("Smaller", "10.64.2.0/24", "Paris", ip: "203.0.113.6")], applications: []),
            l[2].id: R(regions: [region("Main", "10.61.0.0/16", "Vienna", ip: "203.0.113.4", .unknown), region("Lab", "100.64.0.0/16", "Vienna", ip: "203.0.113.7", .failed)], applications: []),
        ]))
    }

    func testRanges() {
        XCTAssertEqual(SASERange("10.60.3.9/16")?.ends, "10.60.0.0 to 10.60.255.255")
        XCTAssertEqual(SASERange("10.60.3.9")?.ends, "10.60.3.9 to 10.60.3.9")
        XCTAssertEqual(SASERange("0.0.0.0/0")?.ends, "0.0.0.0 to 255.255.255.255")
        for s in ["", "10.60", "10.60.0.0/33", "10.60.0.0/", "10.60.0.0/+8", "10.60.0.300", "Madrid", "10.60.0.0/16/2"] { XCTAssertNil(SASERange(s), s) }
        XCTAssertTrue(SASERange("10.0.0.0/8")!.contains(SASERange("10.255.255.255")!))
        XCTAssertFalse(SASERange("10.60.0.0/16")!.overlaps(SASERange("10.61.0.0/16")!))
    }

    func testWhatNeedsALook() {
        let (_, look) = three()
        XCTAssertEqual(look.spots.map { Wording.saseSpot($0) }, ["Overlap", "1 tunnel down", "Overlap", "No tunnel", "No tunnel", "1 gateway failed", "No tunnel"])
        XCTAssertEqual(look.troubled.count, 2)
        // The one on its own is nobody's twin, whatever its addresses are.
        XCTAssertEqual(look.spots[0].twins, [look.spots[2].id])
        XCTAssertEqual(look.spots[2].twins, [look.spots[0].id])
        XCTAssertEqual(SASELook.first(look.spots)?.network.name, "Lab")
        XCTAssertEqual(SASELook.first(Array(look.spots.prefix(4)))?.network.name, "Office")
        XCTAssertNil(SASELook.first([]))
        XCTAssertEqual(Wording.saseLook(look.spots, tenants: 3), "7 networks in 3 tenants, 7 gateways, 2 tunnels")
        XCTAssertEqual(Wording.saseLook([look.spots[1]], tenants: 1), "1 network, 1 gateway, 1 tunnel")
        XCTAssertTrue(Wording.saseTwins(look.spots[0], [look.spots[2]]).hasPrefix("Stores in Retail has the same addresses."))
    }

    func testRegionsInWords() {
        let (_, look) = three()
        func say(_ n: String) -> String { let r = look.spots.first { $0.network.name == n }!.network.regions[0], s = Wording.saseState(r); return Wording.saseRegion(r) + ": " + s.text + (s.bad ? "!" : "") }
        XCTAssertEqual(["Office", "Services", "Main", "Lab"].map(say), ["1 gateway, 1 tunnel: 1 tunnel down!", "1 gateway: OK", "1 gateway: Not reported", "1 gateway: 1 gateway failed!"])
        XCTAssertEqual(Wording.saseBehind(look.spots[1].network.tunnels[0]), "192.168.8.0/24, Everything")
    }

    func testFilters() {
        var m = SASEMore()
        m.groups = [.init(id: "g0", name: "Everyone", isDefault: true, users: ["a", "b", "c"], networks: [], applications: []),
                    .init(id: "g2", name: "Team 10", isDefault: false, users: ["a"], networks: ["n1"], applications: []),
                    .init(id: "g1", name: "Team 9", isDefault: false, users: ["b"], networks: ["n2"], applications: [])]
        m.members = [.init(id: "a", name: "Ada Example", email: "ada@example.com", role: "Administrator", groups: ["Everyone", "Team 10"]),
                     .init(id: "b", name: "Ben Example", email: "ben@example.com", role: "", groups: ["Everyone", "Team 9"]),
                     .init(id: "c", name: "Cem Example", email: "cem@example.com", role: "", groups: ["Everyone"])]
        let networks = ["n1": "Europe", "n2": "Asia"]
        func who(_ set: (inout SASEFind) -> Void) -> [String] { var f = SASEFind(); set(&f); return f.members(m, networks).map(\.id) }
        XCTAssertEqual(who { _ in }, ["a", "b", "c"])
        XCTAssertEqual(who { $0.typed = " example BEN " }, ["b"])
        XCTAssertEqual(who { $0.typed = "team 10" }, ["a"])
        XCTAssertEqual(who { $0.group = "Team 9" }, ["b"])
        XCTAssertEqual(who { $0.group = SASEFind.nobody }, ["c"])
        XCTAssertEqual(who { $0.network = "Europe" }, ["a"])
        XCTAssertEqual(who { $0.role = "Administrator"; $0.typed = "ben" }, [])
        var f = SASEFind()
        XCTAssertFalse(f.isOn)
        XCTAssertEqual(f.groups(m, networks).map(\.name), ["Team 9", "Team 10", "Everyone"])
        f.network = "Asia"
        XCTAssertTrue(f.isFiltered)
        XCTAssertEqual(f.groups(m, networks).map(\.name), ["Team 9"])

        f = SASEFind()
        f.typed = "  "
        XCTAssertFalse(f.isOn)
        f.action = "block"
        f.on = true
        let rules = [SASEMore.Rule(id: "1", name: "Guests", on: true, action: "block", sources: [.init(kind: "groups", name: "Team 9")], destinations: [], also: ""),
                     SASEMore.Rule(id: "2", name: "Old", on: false, action: "block", sources: [], destinations: [], also: ""), SASEMore.Rule(id: "3", name: "Web", on: true, action: "allow", sources: [], destinations: [], also: "")]
        XCTAssertEqual(f.rules(rules).map(\.id), ["1"])
        f.typed = "team"
        XCTAssertEqual(f.rules(rules).map(\.id), ["1"])

        f = SASEFind()
        f.used = false
        let things = [SASEMore.Thing(id: "x", name: "Server", say: "", value: "10.60.0.7", raw: .null), SASEMore.Thing(id: "y", name: "Old", say: "", value: "10.60.0.8", raw: .null)]
        XCTAssertEqual(f.things(things, ["x": "1 firewall rule"]).map(\.id), ["y"])
        f = SASEFind()
        f.typed = "0.7"
        XCTAssertEqual(f.things(things, [:]).map(\.id), ["x"])
    }

    func testFoldedSectionsStayAsTheyWereLeft() throws {
        var f = SASEFolds()
        XCTAssertTrue(f.isShut("a", page: "Users", otherwise: true))
        f.set("a", page: "Users", shut: false)
        XCTAssertFalse(f.isShut("a", page: "Users", otherwise: true))
        f.setAll(page: "Users", shut: true)
        XCTAssertTrue(f.isShut("a", page: "Users", otherwise: false))
        XCTAssertFalse(f.isShut("a", page: "Objects", otherwise: false))
        f.set("a", page: "Users", shut: false)
        XCTAssertFalse(try JSONDecoder().decode(SASEFolds.self, from: JSONEncoder().encode(f)).isShut("a", page: "Users", otherwise: true))
        // A tenant that is gone leaves no name behind.
        let gone = UUID(), stays = UUID()
        f.set("\(gone) Firewall of Lab", page: "Policies", shut: true)
        f.set("region \(gone) n1 r1", page: "Networks", shut: true)
        f.set("\(stays) Firewall of Office", page: "Policies", shut: true)
        f.forget(gone)
        let kept = String(decoding: try JSONEncoder().encode(f), as: UTF8.self)
        XCTAssertFalse(kept.contains(gone.uuidString) || kept.contains("Lab"))
        XCTAssertTrue(f.isShut("\(stays) Firewall of Office", page: "Policies", otherwise: false))
    }

    /// Other scripts have digits too, and some of them are no number: neither
    /// what is typed nor what a tenant says may stop the app.
    func testDigitsOfOtherScripts() {
        for s in ["10.0.0.\u{b2}", "\u{661}0.0.0.1", "10.0.0.\u{bd}/24", "\u{ff11}0.0.0.1", "10.0.0.0/\u{b2}"] {
            XCTAssertNil(SASERange(s), s)
            XCTAssertFalse(SASEForm.isIP(s) || SASEForm.isNetwork(s), s)
            let t = tenant("Corp"), look = SASELook([t], [t.id: R(regions: [region("Office", s, "Oslo", ip: s)], applications: [])])
            XCTAssertEqual(look.find(s).count, 1)
            XCTAssertTrue(look.others.isEmpty)
        }
    }

    func testWhatCantBeReadIsNotJudged() {
        let t = tenant("Corp")
        let look = SASELook([t], [t.id: R(regions: [region("Office", "10.60.0.0/16", "Oslo", ip: "203.0.113.2", .failed)], applications: [])], old: [t.id])
        XCTAssertNil(look.spots[0].trouble)
        XCTAssertEqual(Wording.saseSpot(look.spots[0]), "Not read")
    }

    func testFinding() {
        let (_, look) = three()
        func names(_ q: String) -> [String] { look.find(q).map(\.spot.network.name) }
        XCTAssertEqual(names("").count, 7)
        XCTAssertEqual(names(" oslo "), ["Office"])
        XCTAssertEqual(names("retail"), ["Stores", "Small", "Smaller"])
        XCTAssertEqual(names("depot"), ["Stores"])
        XCTAssertEqual(names("192.168.8"), ["Office"])
        XCTAssertEqual(names("10.61.4.7"), ["Services", "Stores", "Main"])
        // Everything goes through Branch, and that is no answer.
        XCTAssertEqual(names("203.0.113.200"), [])
        XCTAssertEqual(look.find("192.168.8.20").map(\.why), [.behind("Branch")])
        XCTAssertEqual(look.find("198.51.100.7").map(\.why), [.end("Branch")])
        XCTAssertEqual(look.find("203.0.113.1").map(\.why), [.gateway])
        XCTAssertEqual(names("10.64.0.0/16"), ["Small", "Smaller"])

        func say(_ q: String, alone: Bool = false) -> String? { Wording.saseFound(q, look.find(q), alone: alone) }
        XCTAssertNil(say("oslo"))
        XCTAssertEqual(say("10.61.4.7"), "10.61.4.7 belongs to Services in Corp, Stores in Retail and Main in Partner. More than one network has this address, so check which one you mean.")
        XCTAssertEqual(say("192.168.8.20", alone: true), "192.168.8.20 is behind the tunnel Branch of Office.")
        XCTAssertEqual(say("203.0.113.200"), "203.0.113.200 is not used here.")
    }

    func testAddressPlan() {
        let (tenants, look) = three()
        XCTAssertEqual(look.blocks.map(\.title), ["10.48.0.0 to 10.63.255.255", "10.64.0.0 to 10.79.255.255"])
        let a = look.blocks[0], b = look.blocks[1]
        XCTAssertEqual(a.cells.map(\.range).first, "10.48.0.0/16")
        XCTAssertEqual(a.free, 14)
        XCTAssertEqual(a.cells[13].spots.map(\.network.name), ["Services", "Stores", "Main"])
        XCTAssertTrue(a.cells[13].twice)
        // Two small ones in one cell don't touch.
        XCTAssertEqual(b.cells[0].spots.count, 2)
        XCTAssertFalse(b.cells[0].twice)
        // Behind a tunnel isn't free either.
        XCTAssertEqual(b.cells[2].tunnels, ["Depot"])
        XCTAssertFalse(b.cells[2].isFree)
        XCTAssertEqual(look.free, "10.48.0.0/16")
        XCTAssertEqual(look.others.map { "\($0.range) \($0.tunnel ?? "-")" }, ["10.66.0.0/24 Depot", "100.64.0.0/16 -", "192.168.8.0/24 Branch"])

        // The last block there is, and none at all.
        let t = tenants[2]
        let last = SASELook([t], [t.id: R(regions: [region("Main", "10.250.0.0/16", "Vienna", ip: "203.0.113.4")], applications: [])])
        XCTAssertEqual(last.blocks.map(\.title), ["10.240.0.0 to 10.255.255.255"])
        XCTAssertEqual(SASELook([], [:]).free, "10.0.0.0/16")
        XCTAssertEqual(SASELook([t], [t.id: R(regions: [region("Main", "172.20.0.0/16", "Vienna", ip: "203.0.113.4")], applications: [])]).blocks.map(\.title), ["172.16.0.0 to 172.31.255.255"])
        XCTAssertEqual(SASEWhat.newNetwork("10.48.0.0/16").form(SASEFacts(R(regions: [], applications: []), SASEMore()))["subnet"], "10.48.0.0/16")
    }

    func testTogetherOrOnItsOwn() throws {
        var b = SASEBook()
        b.tenants = [tenant("Corp"), tenant("Partner"), tenant("Retail"), tenant("Labs")]
        let id = b.tenants.map(\.id)
        XCTAssertTrue(b.organizations.isEmpty)
        // From before Tunnels asked about it.
        XCTAssertTrue(b.asks)
        var apart = b
        apart.leave(id[0])
        XCTAssertFalse(apart.asks)
        b.arrange("Example Group", [id[0], id[2]])
        XCTAssertFalse(b.asks)
        XCTAssertEqual(b.organizations.map(\.name), ["Example Group"])
        XCTAssertEqual(b.organizations[0].tenants.map(\.name), ["Corp", "Retail"])
        XCTAssertEqual(b.alone.map(\.name), ["Partner", "Labs"])
        XCTAssertEqual(b.organization(of: id[2]), "Example Group")
        // Another name, with one more and one less.
        b.arrange("Example", [id[0], id[1]], replacing: "Example Group")
        XCTAssertEqual(b.tenants.map(\.organization), ["Example", "Example", nil, nil])
        // It is kept, and a list of an earlier version has none.
        let d = try JSONEncoder().encode(b)
        XCTAssertEqual(try JSONDecoder().decode(SASEBook.self, from: d), b)
        let before = String(decoding: d, as: UTF8.self).replacingOccurrences(of: #""organization":"Example","#, with: "").replacingOccurrences(of: #","organization":"Example""#, with: "")
        XCTAssertFalse(before.contains("organization"))
        XCTAssertTrue(try JSONDecoder().decode(SASEBook.self, from: Data(before.utf8)).organizations.isEmpty)
        // Nobody is together with itself.
        var c = b
        b.leave(id[1])
        XCTAssertEqual(b.tenants.compactMap(\.organization), [])
        c.remove(id[0])
        XCTAssertEqual(c.tenants.compactMap(\.organization), [])
        XCTAssertFalse(c.asks)
        XCTAssertEqual(SASEBook.cleanName("  Example \n"), "Example")
        XCTAssertNil(SASEBook.cleanName(" "))
        XCTAssertNil(SASEBook.cleanName(String(repeating: "a", count: 61)))
    }

    func testAnotherTenantBehindTheSameEntryIsOnItsOwn() {
        let old = tenant("Corp", "Example Group"), said = R(regions: [region("Office", "10.60.0.0/16", "Oslo", ip: "203.0.113.2")], applications: [])
        XCTAssertEqual(old.inPlace(of: old, newKey: true, said, before: said).tenant.organization, "Example Group")
        XCTAssertNil(old.inPlace(of: old, newKey: true, R(regions: [region("Else", "10.60.0.0/16", "Oslo", ip: "203.0.113.2")], applications: []), before: said).tenant.organization)
    }

    func testTiles() {
        XCTAssertEqual(SASELetters.of(["Corp", "Core", "Retail", "New Brands", "X", "X", "北京", "--"]), ["CO", "CR", "RE", "NB", "X", "X2", "北京", "?"])
        XCTAssertEqual(Set(SASELetters.of(Array(repeating: "Aa", count: 12))).count, 12)
    }

    func testCopyForTheRouter() {
        XCTAssertEqual(Wording.saseCopy(tunnel("Branch", ["192.168.8.0/24"], end: "198.51.100.7"), gateway: "203.0.113.2"), """
        Tunnel: Branch (IPsec)
        Check Point\u{2019}s gateway: 203.0.113.2
        Other end: 198.51.100.7
        Phase 1: AES-256
        The shared key is not in this text.
        """)
    }
}
