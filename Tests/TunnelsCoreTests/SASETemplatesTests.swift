import XCTest
@testable import TunnelsCore

final class SASETemplatesTests: XCTestCase {
    private let corp = UUID(), shop = UUID()

    /// Two tenants with other ids for the same names, and one rule of its own each.
    private func more(_ p: String, groups: [String] = ["Staff", "Guests"]) -> SASEMore {
        var m = SASEMore()
        m.known = ["groups": Dictionary(uniqueKeysWithValues: groups.map { (p + "-g-" + $0, $0) }), "services": [p + "-ssh": "SSH"],
                   "categories": [p + "-c1": "Gambling", p + "-c2": "Malware"], "addresses": [p + "-a": "Lab"]]
        m.docs = [.web: ["webRules": [["id": "own", "name": "Own", "action": "allow", "status": "active", "sources": [], "destinations": []]]]]
        for n in ["n1", "n2"] { m.docs[.firewall(n)] = ["id": .string(n), "enabled": .bool(n == "n1"), "allowed": true, "policyRules": [["id": "own", "name": "Own rule", "allowed": true, "enabled": true]]] }
        return m
    }
    private func template() -> SASETemplate {
        var t = SASETemplate("Basic", tenants: [corp, shop])
        var a = SASETemplate.Rule(.web, "Risky sites", "block"), b = SASETemplate.Rule(.web, "Games for staff", "warning"), c = SASETemplate.Rule(.firewall, "Guests out", "block")
        a.destinations = ["categories": ["Malware"]]
        (b.sources, b.destinations) = (["groups": ["Staff"]], ["categories": ["Gambling"]])
        (c.sources, c.services) = (["groups": ["Guests"]], ["SSH"])
        for r in [a, b, c] { t.put(r) }
        return t
    }
    /// As if it was sent: Check Point gives each new rule an id.
    private func send(_ t: inout SASETemplate, _ tenant: UUID, _ m: inout SASEMore) {
        for s in t.look(tenant, m).steps {
            var d = s.edits.now().doc, l = d[s.doc.rules].list
            for i in l.indices where l[i]["id"].isNull { l[i]["id"] = .string("new " + l[i]["name"].text); l[i][SASEEdits.mark] = .null }
            d[s.doc.rules] = .array(l)
            m.docs[s.doc] = d
        }
        t.mark(Set(t.rules.map(\.id)), in: tenant)
        t.settle(tenant, m)
    }
    private func names(_ m: SASEMore, _ d: SASEDoc) -> [String] { m.docs[d]![d.rules].list.map { $0["name"].text } }

    func testItIsWrittenWithTheIdsOfEachTenant() throws {
        var t = template()
        for (tenant, p) in [(corp, "c"), (shop, "s")] {
            var m = more(p)
            let l = t.look(tenant, m)
            XCTAssertTrue(l.canSend)
            XCTAssertEqual([l.missing, l.changed, l.extra, l.off], [3, 0, 0, 1])
            XCTAssertEqual(Set(l.steps.map(\.doc)), [.web, .firewall("n1"), .firewall("n2")])
            XCTAssertTrue(l.steps.allSatisfy { $0.lines.allSatisfy { $0.kind == .added } })
            send(&t, tenant, &m)
            XCTAssertEqual(names(m, .web), ["Risky sites", "Games for staff", "Own"])
            XCTAssertEqual(names(m, .firewall("n2")), ["Guests out", "Own rule"])
            let body = try SASEDoc.web.body(m.docs[.web]!).body!["webRules"].list
            XCTAssertEqual(body[1]["sources"], [["type": "groups", "value": [.string(p + "-g-Staff")]]])
            XCTAssertEqual(m.docs[.firewall("n1")]!["policyRules"].list[0]["services"], [.string(p + "-ssh")])
            XCTAssertTrue(t.look(tenant, m).isDone)
            XCTAssertEqual(Wording.saseTemplate(t.look(tenant, m)).text, "Up to date")
            XCTAssertTrue(t.owns("Risky sites", .web, tenant) && !t.owns("Own", .web, tenant))
        }
    }

    /// A rule must never get wider because a group isn't there.
    func testANameThatIsMissingHasToBeMatched() {
        var t = template()
        let m = more("s", groups: ["Team", "Guests"])
        var l = t.look(shop, m)
        XCTAssertEqual(l.needs, [.init(kind: "groups", name: "Staff")])
        XCTAssertFalse(l.canSend)
        XCTAssertFalse(l.steps.contains { $0.lines.contains { $0.name == "Games for staff" } })
        t.stand("s-g-Team", for: l.needs[0], in: shop)
        l = t.look(shop, m)
        XCTAssertTrue(l.canSend)
        XCTAssertEqual(l.steps.first { $0.doc == .web }?.edits.now().doc["webRules"].list[1]["sources"], [["type": "groups", "value": ["s-g-Team"]]])
        XCTAssertEqual(t.stands(shop, m).map(\.name), ["Team"])
        // What stood for it was deleted there.
        XCTAssertEqual(t.look(shop, more("s", groups: ["Guests"])).needs.count, 1)
        // Two with the name: nobody guesses.
        var two = more("c")
        two.known["groups"]!["c-other"] = "Staff"
        XCTAssertEqual(t.look(corp, two).needs.count, 1)
    }

    func testWhatIsDifferentLater() {
        var t = template(), m = more("c")
        send(&t, corp, &m)
        // Turned off in the portal, and limited to some hours.
        var d = m.docs[.web]!, l = d["webRules"].list
        l[0]["status"] = "inactive"
        l[1]["conditions"] = [["days": ["mon"]]]
        d["webRules"] = .array(l)
        m.docs[.web] = d
        XCTAssertEqual(t.look(corp, m).changed, 2)
        send(&t, corp, &m)
        XCTAssertTrue(t.look(corp, m).isDone)
        XCTAssertEqual(names(m, .web), ["Risky sites", "Games for staff", "Own"])

        // Another name here is the same rule there.
        var r = t.rules[0]
        r.name = "Dangerous sites"
        t.put(r)
        XCTAssertEqual([t.look(corp, m).missing, t.look(corp, m).changed], [0, 1])
        send(&t, corp, &m)
        XCTAssertEqual(names(m, .web), ["Dangerous sites", "Games for staff", "Own"])

        // Taken out of the template, and then the tenant out of it.
        t.drop(r.id)
        XCTAssertEqual(t.look(corp, m).extra, 1)
        for s in t.look(corp, m).steps { m.docs[s.doc] = s.edits.now().doc }
        t.settle(corp, m)
        XCTAssertTrue(t.gone.isEmpty)
        t.tenants = [shop]
        XCTAssertEqual(Set(t.everywhere), [shop, corp])
        XCTAssertEqual(t.look(corp, m).extra, 2)
        for s in t.look(corp, m).steps { m.docs[s.doc] = s.edits.now().doc }
        t.settle(corp, m)
        XCTAssertEqual(names(m, .web), ["Own"])
        XCTAssertEqual(names(m, .firewall("n1")), ["Own rule"])
        XCTAssertEqual(t.everywhere, [shop])
    }

    /// What a tenant made itself is never changed or taken away unasked.
    func testRulesOfItsOwnStay() {
        var t = SASETemplate("Basic", tenants: [corp])
        let m = more("c")
        var r = SASETemplate.Rule(.web, "Own", "block")
        r.destinations = ["categories": ["Malware"]]
        t.put(r)
        XCTAssertEqual(t.look(corp, m).clashes.map(\.name), ["Own"])
        XCTAssertFalse(t.look(corp, m).canSend)
        t.drop(r.id)
        XCTAssertTrue(t.look(corp, m).isDone)
        t.put(r)
        t.tenants = []
        XCTAssertTrue(t.look(corp, m).isDone)
        t.tenants = [corp]
        // Said: this one is meant.
        t.mark([r.id], in: corp)
        XCTAssertEqual(t.look(corp, m).changed, 1)
        // And left to the tenant again.
        t.forget(corp)
        XCTAssertTrue(t.everywhere.isEmpty)
        XCTAssertTrue(t.look(corp, m).steps.isEmpty)
    }

    func testWhatCantBeReadOrChanged() {
        let t = template()
        var m = more("c")
        m.locked = [.web]
        XCTAssertEqual(t.look(corp, m).closed, [.web])
        m.locked = []
        m.gaps[.firewall] = .permission
        XCTAssertEqual(t.look(corp, m).closed, [.firewall])
        XCTAssertFalse(t.look(corp, m).isDone)
    }

    func testFormAndFile() throws {
        var t = SASETemplate("Basic", tenants: [corp])
        var f = SASETemplate.form(.web, nil, [["groups": ["Staff", "Team"], "categories": ["Malware"]], ["groups": ["Staff"], "categories": ["Malware"]]])
        XCTAssertEqual(f.fields.first { $0.id == "sources.groups" }?.options.map(\.name), ["Staff", "Team (in 1 of 2)"])
        f["name"] = "Risky sites"
        XCTAssertThrowsError(try t.rule(f, .web, nil)) { XCTAssertEqual(($0 as? SASEForm.Wrong)?.field, "destinations.categories") }
        f.set("destinations.categories", ["Malware"])
        t.put(try t.rule(f, .web, nil))
        XCTAssertThrowsError(try t.rule(f, .web, nil)) { XCTAssertEqual(($0 as? SASEForm.Wrong)?.field, "name") }
        XCTAssertEqual(try t.rule(f, .web, t.rules[0]).id, t.rules[0].id)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        var all = SASETemplates()
        all[t.id] = t
        try all.save(url)
        XCTAssertEqual(SASETemplates.load(url), all)
        try Data("{".utf8).write(to: url)
        XCTAssertNil(SASETemplates.load(url))
        all.forget(corp)
        XCTAssertEqual(all[t.id]?.tenants, [])
        all[t.id] = nil
        XCTAssertTrue(all.all.isEmpty)
    }
}
