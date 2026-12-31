#if canImport(Darwin)
import XCTest
@testable import TunnelsCore

/// Answers in the shape that an ESXi host gives them, with made-up names.
final class ESXiTests: XCTestCase {
    private let host = ProxmoxServer(kind: .esxi, name: "esxi-1", host: "192.168.1.20", token: "tunnels")
    private func soap(_ s: String) -> Data { Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<soapenv:Envelope xmlns:soapenv=\"http://schemas.xmlsoap.org/soap/envelope/\" xmlns:xsd=\"http://www.w3.org/2001/XMLSchema\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\">\n<soapenv:Body>\n\(s)\n</soapenv:Body>\n</soapenv:Envelope>".utf8) }
    private func content(_ version: String = "8.0.3", _ build: String = "25429389", api: String = "HostAgent") -> Data {
        soap("<RetrieveServiceContentResponse xmlns=\"urn:vim25\"><returnval><rootFolder type=\"Folder\">ha-folder-root</rootFolder><propertyCollector type=\"PropertyCollector\">ha-property-collector</propertyCollector><about><name>VMware ESXi</name><version>\(version)</version><build>\(build)</build><apiType>\(api)</apiType></about><sessionManager type=\"SessionManager\">ha-sessionmgr</sessionManager><authorizationManager type=\"AuthorizationManager\">ha-authmgr</authorizationManager><perfManager type=\"PerformanceManager\">ha-perfmgr</perfManager></returnval></RetrieveServiceContentResponse>")
    }
    private func about() throws -> ESXi.About { try ESXi.about(content()).get() }

    private func object(_ type: String, _ id: String, role: String = "-2", _ v: [(String, String)] = []) -> String {
        "<returnval><obj type=\"\(type)\">\(id)</obj><propSet><name>effectiveRole</name><val xsi:type=\"ArrayOfInt\"><int xsi:type=\"xsd:int\">\(role)</int></val></propSet>" + v.map { "<propSet><name>\($0)</name><val>\($1)</val></propSet>" }.joined() + "</returnval>"
    }
    private func store(_ id: String, _ name: String, _ type: String, _ of: Int, _ free: Int, url: String, there: Bool = true, role: String = "-2") -> String {
        object("Datastore", id, role: role, [("summary.name", name), ("summary.url", "ds:///vmfs/volumes/\(url)/"), ("summary.type", type), ("summary.accessible", "\(there)"), ("summary.capacity", "\(of)"), ("summary.freeSpace", "\(free)")])
    }
    private func everything(role: String = "-2", vm: String = "-2", url: String = "aa-1") -> Data {
        soap("<RetrievePropertiesResponse xmlns=\"urn:vim25\">" + object("Folder", "ha-folder-root") + object("Datacenter", "ha-datacenter") + object("ResourcePool", "ha-root-pool")
            + object("HostSystem", "ha-host", role: role, [("runtime.connectionState", "connected"), ("summary.hardware.cpuMhz", "2000"), ("summary.hardware.numCpuCores", "24"), ("summary.hardware.memorySize", "137438953472"),
                                               ("summary.quickStats", "<overallCpuUsage>8640</overallCpuUsage><overallMemoryUsage>93184</overallMemoryUsage><uptime>5443200</uptime>")])
            + object("VirtualMachine", "2", role: vm, [("name", "mail &amp; more"), ("runtime.powerState", "poweredOn"), ("runtime.maxCpuUsage", "8000"), ("summary.config.template", "false"), ("summary.config.numCpu", "4"), ("summary.config.memorySizeMB", "16384"),
                                               ("summary.config.guestFullName", "Ubuntu Linux (64-bit)"), ("summary.storage", "<committed>100000000000</committed><uncommitted>50000000000</uncommitted>"),
                                               ("summary.quickStats", "<overallCpuUsage>720</overallCpuUsage><guestMemoryUsage>900</guestMemoryUsage><hostMemoryUsage>8192</hostMemoryUsage><uptimeSeconds>7200</uptimeSeconds>"),
                                               ("guest.disk", "<GuestDiskInfo><diskPath>/</diskPath><capacity>100000000000</capacity><freeSpace>36000000000</freeSpace><filesystemType>ext4</filesystemType></GuestDiskInfo><GuestDiskInfo><diskPath>/boot</diskPath><capacity>2000000000</capacity><freeSpace>1</freeSpace></GuestDiskInfo>")])
            + object("VirtualMachine", "3", [("name", "old"), ("runtime.powerState", "poweredOff"), ("summary.config.numCpu", "2"), ("summary.config.memorySizeMB", "4096"), ("summary.config.guestFullName", "Other Linux")])
            + object("VirtualMachine", "4", [("name", "tmpl"), ("runtime.powerState", "poweredOff"), ("summary.config.template", "true")])
            + store("d1", "datastore1", "VMFS", 2_000_000_000_000, 180_000_000_000, url: url) + store("d2", "nas", "NFS41", 8_000_000_000_000, 100_000_000_000, url: "nfs-1") + store("d3", "gone", "VMFS", 0, 0, url: "bb-2", there: false)
            + "</RetrievePropertiesResponse>")
    }

    func testTheVersion() throws {
        XCTAssertNil(try about().problem)
        XCTAssertEqual(try about().system, "ESXi 8.0 U3j, build 25429389")
        // The offline bundle's number, the next update, and the next version, whose builds count from lower.
        for (v, b) in [("8.0.3", "25410958"), ("8.0.3", "25500000"), ("9.0.0", "24755229"), ("8.1.0", "1")] { XCTAssertNil(try ESXi.about(content(v, b)).get().problem, v + b) }
        for (v, b) in [("8.0.3", "24677879"), ("8.0.3", "25410957"), ("8.0.2", "99999999"), ("7.0.3", "25429389"), ("6.5.0", "5969303")] { XCTAssertNotNil(try ESXi.about(content(v, b)).get().problem, v + b) }
        let old = try XCTUnwrap(ESXi.about(content("8.0.3", "24677879")).get().problem)
        XCTAssertTrue(old.stops)
        XCTAssertEqual(Wording.proxmox(old, .esxi), "This host has ESXi 8.0 U3 (build 24677879). Tunnels needs 8.0 U3j (build 25429389) or newer. Update the host, then add it.")
        func why(_ d: Data) -> Proxmox.Problem? { if case .failure(let p) = ESXi.about(d) { return p }; return nil }
        XCTAssertEqual(why(content(api: "VirtualCenter")), .center)
        for d in [Data(), Data("<html>".utf8), content("8.0.3\"", "1"), content("8.0.3", "x"), content(api: "x"), soap("")] { XCTAssertEqual(why(d), .strange) }
    }

    func testOnlyPlainUsersAndPasswords() throws {
        for u in ["tunnels", "me@lab.local", "LAB\\me", "a_b-c.d"] { var s = host; s.token = u; XCTAssertNil(s.problem, u) }
        for u in ["", "a b", "a<b", "a\r\nb", "é", String(repeating: "a", count: 101)] { var s = host; s.token = u; XCTAssertNotNil(s.problem, u) }
        XCTAssertEqual(host.port, 443)
        XCTAssertEqual(ProxmoxServer.place("https://esxi-1.lan/ui/", .esxi)?.port, 443)
        XCTAssertNil(host.header(secret: "12345678-1234-1234-1234-123456789abc"), "never a Proxmox request")
        XCTAssertNil(Proxmox.request(host, .rights, secret: "12345678-1234-1234-1234-123456789abc"))
        let a = try about()
        let r = String(decoding: try XCTUnwrap(ESXi.request(host, .login(a, user: "tunnels", password: "p<&>\"é x"), session: nil)), as: UTF8.self)
        XCTAssertTrue(r.contains("<password>p&lt;&amp;&gt;\"é x</password>"), r)
        let head = r.components(separatedBy: "\r\n\r\n")
        XCTAssertTrue(head[0].contains("Content-Length: \(head[1].utf8.count)"))
        for p in ["", "a\nb", "a\u{0}", String(repeating: "a", count: 257)] { XCTAssertNil(ESXi.request(host, .login(a, user: "tunnels", password: p), session: nil)) }
        XCTAssertNil(ESXi.request(host, .everything(a), session: "x\"\r\nHost: y"))
        XCTAssertNil(ESXi.request(ProxmoxServer(name: "pve", host: "pve", token: "a@pve!b"), .about, session: nil))
    }

    /// Nothing here can ask for a change.
    func testWhatIsAsked() throws {
        let a = try about()
        let all: [ESXi.Ask] = [.about, .login(a, user: "u", password: "p"), .logout(a), .everything(a), .counters(a), .load(a, host: "ha-host", counter: 7), .roles(a), .traffic(a, type: "VirtualMachine", id: "12", received: 1, sent: 2)]
        XCTAssertEqual(all.map { String($0.body.dropFirst().prefix { $0 != " " }) }, ["RetrieveServiceContent", "Login", "Logout", "RetrieveProperties", "RetrieveProperties", "QueryPerf", "RetrieveProperties", "QueryPerf"])
        for x in all {
            let r = String(decoding: try XCTUnwrap(ESXi.request(host, x, session: "abc-1")), as: UTF8.self)
            XCTAssertTrue(r.hasPrefix("POST /sdk HTTP/1.1\r\nHost: 192.168.1.20:443\r\nCookie: vmware_soap_session=\"abc-1\"\r\n"), r)
            XCTAssertNotNil(ESXi.body(Data(r.components(separatedBy: "\r\n\r\n")[1].utf8)), "it is whole XML")
        }
        // Ids from the host go into requests: only plain ones.
        XCTAssertThrowsError(try ESXi.about(Data(String(decoding: content(), as: UTF8.self).replacingOccurrences(of: ">ha-sessionmgr<", with: ">a&lt;/x&gt;<").utf8)).get())
    }

    func testOnlyAUserThatCanJustRead() {
        XCTAssertEqual(ESXi.roles(everything()), .onlyRead)
        XCTAssertEqual(ESXi.roles(everything(role: "-1")), .no(.tooMuch(["Administrator"])))
        XCTAssertEqual(ESXi.roles(everything(vm: "-1")), .no(.tooMuch(["Administrator"])), "on one machine is enough")
        XCTAssertEqual(ESXi.roles(everything(vm: "-9")), .no(.tooMuch([])))
        XCTAssertEqual(ESXi.roles(everything(vm: "12")), .unknown([12]))
        XCTAssertEqual(ESXi.roles(everything(vm: "x")), .no(.tooMuch([])), "it has to say so")
        XCTAssertEqual(ESXi.roles(soap("<RetrievePropertiesResponse xmlns=\"urn:vim25\"></RetrievePropertiesResponse>")), .no(.nothing))
        func list(_ p: String) -> Data { soap("<RetrievePropertiesResponse><returnval><obj type=\"AuthorizationManager\">ha-authmgr</obj><propSet><name>roleList</name><val><AuthorizationRole><roleId>12</roleId><name>x</name><privilege>System.View</privilege>\(p)</AuthorizationRole></val></propSet></returnval></RetrievePropertiesResponse>") }
        XCTAssertNil(ESXi.roles(list("<privilege>System.Read</privilege>"), [12]))
        XCTAssertEqual(ESXi.roles(list("<privilege>VirtualMachine.Interact.PowerOff</privilege>"), [12]), .tooMuch(["VirtualMachine.Interact.PowerOff"]))
        XCTAssertEqual(ESXi.roles(list(""), [13]), .tooMuch([]))
    }

    func testReading() throws {
        let r = try XCTUnwrap(ESXi.reading(everything(), name: "esxi-1", about: about(), load: 4.2))
        XCTAssertEqual(r.items.map(\.name), ["esxi-1", "mail & more", "old", "datastore1", "nas", "gone"])
        let h = r.items[0], m = r.items[1]
        XCTAssertEqual([h.cpu, h.cores, h.memoryPercent, h.health.disk?.percent, m.cpu, m.memoryPercent, m.health.disk?.percent], [18, 24, 71, 91, 9, 50, 64])
        XCTAssertEqual([h.system, m.system, r.items[2].system, h.health.disk?.mount], ["ESXi 8.0 U3j, build 25429389", "Ubuntu Linux", "Other Linux", "datastore1"])
        XCTAssertEqual([h.uptime, m.uptime, h.load], [5_443_200, 7200, 4.2])
        XCTAssertEqual(r.items.map(Wording.proxmoxStatus), ["Online", "Running", "Stopped", "Available", "Available", "Unavailable"])
        XCTAssertEqual(r.all(.storage).map(Wording.proxmoxUnder), ["VMFS on esxi-1", "NFS41, shared", "VMFS on esxi-1"])
        XCTAssertEqual([h, m].map(Wording.proxmoxNumber), ["Host", "VM"])
        XCTAssertEqual(r.byNode.map { $0.items.count }, [2])
        XCTAssertNil(r.items[2].cpu)
        let t = Wording.proxmoxText([(host, r, Date(timeIntervalSince1970: 0), nil)], now: Date(timeIntervalSince1970: 30))
        XCTAssertTrue(t.contains("esxi-1 (ESXi), read 30 s ago"), t)
    }

    func testTheLoad() {
        func info(_ n: Int, _ g: String, _ c: String) -> String { "<PerfCounterInfo><key>\(n)</key><nameInfo><label>x</label><key>\(c)</key></nameInfo><groupInfo><key>\(g)</key></groupInfo></PerfCounterInfo>" }
        let l = soap("<RetrievePropertiesResponse><returnval><obj type=\"PerformanceManager\">ha-perfmgr</obj><propSet><name>perfCounter</name><val>\(info(2, "cpu", "usage"))\(info(327680, "rescpu", "actav1"))</val></propSet></returnval></RetrievePropertiesResponse>")
        XCTAssertEqual(ESXi.counters(l).load, 327680)
        // A real host at 10.9% of two cores says 2327.
        XCTAssertEqual(ESXi.load(soap("<QueryPerfResponse><returnval xsi:type=\"PerfEntityMetric\"><entity type=\"HostSystem\">ha-host</entity><value xsi:type=\"PerfMetricIntSeries\"><id><counterId>327680</counterId><instance></instance></id><value>2327</value></value></returnval></QueryPerfResponse>")) ?? 0, 0.2327, accuracy: 0.0001)
        XCTAssertNil(ESXi.load(soap("<QueryPerfResponse></QueryPerfResponse>")))
    }

    func testWhatItRefuses() {
        func c(_ status: Int, _ fault: String) -> String {
            switch ESXi.check(status: status, soap("<soapenv:Fault><faultcode>ServerFaultCode</faultcode><faultstring>x</faultstring><detail><\(fault)Fault xmlns=\"urn:vim25\" xsi:type=\"\(fault)\"/></detail></soapenv:Fault>")) {
            case .ok: "ok"
            case .loggedOut: "out"
            case .no(let p): "\(p)"
            }
        }
        XCTAssertEqual([c(200, "x"), c(500, "NotAuthenticated"), c(500, "InvalidLogin"), c(500, "NoPermission"), c(500, "Other"), c(302, "x"), c(503, "x")], ["ok", "out", "refused", "nothing", "strange", "strange", "strange"])
        let head = "HTTP/1.1 200 OK\r\nSet-Cookie: vmware_soap_session=\"52a1-b\"; Path=/; HttpOnly; Secure;\r\nContent-Length: 2\r\n\r\n"
        XCTAssertEqual(ESXi.reply(Data((head + "{}").utf8))?.session, "52a1-b")
        XCTAssertNil(ESXi.reply(Data((head.replacingOccurrences(of: "52a1-b", with: "a\u{1}b") + "{}").utf8))?.session)
        XCTAssertFalse(Proxmox.isWhole(Data((head + "{").utf8)))
        XCTAssertTrue(Proxmox.isWhole(Data((head + "{}").utf8)))
        XCTAssertTrue(Proxmox.isWhole(Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1\r\n{\r\n0\r\n\r\n".utf8)))
        XCTAssertFalse(Proxmox.isWhole(Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\n0\r\n\r\n".utf8)))
    }

    func testAnswersThatAreMadeToHurt() throws {
        XCTAssertNil(ESXi.body(Data("<!DOCTYPE x [<!ENTITY a \"b\">]><Envelope><Body><x>&a;</x></Body></Envelope>".utf8)))
        // Nor in an encoding where that isn't seen.
        let own = "<!DOCTYPE x [<!ENTITY a \"b\">]><Envelope><Body><x>&a;</x></Body></Envelope>", fine = "<Envelope><Body><x>é</x></Body></Envelope>"
        for e in [String.Encoding.utf16, .utf16LittleEndian, .utf16BigEndian, .utf32] { XCTAssertNil(ESXi.body(try XCTUnwrap(own.data(using: e)))); XCTAssertNil(ESXi.body(try XCTUnwrap(fine.data(using: e)))) }
        XCTAssertNil(ESXi.body(Data(("<?xml version=\"1.0\" encoding=\"UTF-7\"?>" + own.replacingOccurrences(of: "<!", with: "+ADwAIQ-")).utf8)))
        for start in ["", "\u{FEFF}", "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n", "\u{FEFF}<?xml version=\"1.0\"?>"] { XCTAssertEqual(ESXi.body(Data((start + fine).utf8))?.text, "é", start) }
        XCTAssertNil(ESXi.body(soap(String(repeating: "<a>", count: 100_000))))
        XCTAssertNil(ESXi.body(soap(String(repeating: "<a>", count: 80) + String(repeating: "</a>", count: 80))))
        let a = try about(), all = everything()
        for n in stride(from: 0, to: all.count, by: 97) {
            _ = ESXi.reading(all.prefix(n), name: "x", about: a, load: nil)
            var d = all
            d[n] = UInt8.random(in: 0...255)
            if let r = ESXi.reading(d, name: "x", about: a, load: nil) { _ = (Wording.proxmoxText([(host, r, nil, nil)], now: Date()), r.items.map(\.health.diskOrMemory)) }
            _ = ESXi.roles(d)
        }
    }

    /// One full datastore is one warning, however many rows show it.
    func testOneDiskIsToldOnce() throws {
        let a = UUID(), b = UUID(), r = try XCTUnwrap(ESXi.reading(everything(), name: "esxi-1", about: about(), load: nil)), other = try XCTUnwrap(ESXi.reading(everything(url: "cc-3"), name: "esxi-2", about: about(), load: nil))
        func told(_ l: [(id: UUID, reading: ProxmoxReading)], _ tells: (ServerKey) -> Bool = { _ in true }) -> [String] { ProxmoxReading.toldElsewhere(l, tells: tells).map(\.host).sorted() }
        func key(_ id: UUID, _ r: ProxmoxReading, _ name: String) -> String { r.items.first { $0.name == name }!.key(id).host }
        XCTAssertEqual(told([(a, r)]), [key(a, r, "datastore1")])
        XCTAssertEqual(told([(a, r)]) { $0.host.contains("storage") }, [], "the host's switch is off")
        XCTAssertEqual(told([(a, r), (b, other)]), [key(a, r, "datastore1"), key(b, other, "datastore1"), key(b, other, "nas"), key(b, other, "gone")].sorted())
        XCTAssertEqual(told([(a, r), (b, r)]), [key(a, r, "datastore1"), key(b, r, "esxi-1"), key(b, r, "datastore1"), key(b, r, "nas"), key(b, r, "gone")].sorted())
    }

    func testAHostThatDoesntAnswer() throws {
        let r = try XCTUnwrap(ESXi.reading(everything(), name: "esxi-1", about: about(), load: 1))
        var book = HealthBook()
        let k = r.items[0].key(UUID())
        XCTAssertEqual(book.take(r.items[0].health, from: k, now: Date(timeIntervalSince1970: 0)).map(\.kind), [.disk])
        XCTAssertEqual(book.take(r.lost.items[0].health, from: k, now: Date(timeIntervalSince1970: 300)).map(\.kind), [.offline])
        XCTAssertEqual(r.lost.items[1].health.up, nil, "nothing is known of its machines")
    }

    func testTheFileFromBefore() throws {
        let old = #"[{"id":"6C0F2D3E-0000-4000-8000-000000000001","name":"Home lab","host":"pve","port":8006,"token":"a@pve!b","agents":true}]"#
        let l = try JSONDecoder().decode([ProxmoxServer].self, from: Data(old.utf8))
        XCTAssertEqual(l[0].kind, .proxmox)
        XCTAssertEqual(try JSONDecoder().decode([ProxmoxServer].self, from: JSONEncoder().encode(l + [host])), l + [host])
    }

    func testAddressesAndTools() throws {
        let nic = { (n: String, id: Int, ips: [String]) in "<GuestNicInfo><network>\(n)</network>" + ips.map { "<ipAddress>\($0)</ipAddress>" }.joined() + "<connected>true</connected><deviceConfigId>\(id)</deviceConfigId><ipConfig><ipAddress><ipAddress>\(ips[0])</ipAddress></ipAddress></ipConfig></GuestNicInfo>" }
        let d = soap("<RetrievePropertiesResponse xmlns=\"urn:vim25\">" + object("HostSystem", "ha-host", [("runtime.connectionState", "connected"), ("config.network.vnic", "<HostVirtualNic><device>vmk0</device><portgroup>Management</portgroup><spec><ip><dhcp>false</dhcp><ipAddress>192.168.1.20</ipAddress></ip></spec></HostVirtualNic><HostVirtualNic><device>vmk1</device><spec></spec></HostVirtualNic>")])
            + object("VirtualMachine", "12", [("name", "mail"), ("runtime.powerState", "poweredOn"), ("guest.toolsRunningStatus", "guestToolsRunning"), ("guest.net", nic("VM Network", 4000, ["192.168.1.31", "fe80::1"]) + nic("", -1, ["172.17.0.1"]))])
            + object("VirtualMachine", "13", [("name", "firewall"), ("runtime.powerState", "poweredOn"), ("guest.toolsRunningStatus", "guestToolsNotRunning")]) + "</RetrievePropertiesResponse>")
        let items = try XCTUnwrap(ESXi.reading(d, name: "esxi-1", about: about(), load: nil)).items
        XCTAssertEqual(items.first { $0.kind == .node }?.addresses, [.init(ip: "192.168.1.20", on: "vmk0")])
        let mail = try XCTUnwrap(items.first { $0.name == "mail" }), wall = try XCTUnwrap(items.first { $0.name == "firewall" })
        XCTAssertEqual(mail.addresses, [.init(ip: "192.168.1.31", on: "VM Network")])
        XCTAssertEqual([mail.tools, wall.tools], [true, false])
        XCTAssertEqual(wall.addresses, [])
        XCTAssertEqual(mail.restartCommand(user: "root"), "vim-cmd vmsvc/power.reboot 12")
        XCTAssertEqual(wall.restartCommand(user: "root"), "vim-cmd vmsvc/power.reset 13")
    }

    func testTraffic() throws {
        let a = try about(), n = ESXi.Counters(received: 7, sent: 8)
        func counter(_ k: Int, _ name: String, _ roll: String) -> String { "<PerfCounterInfo><key>\(k)</key><nameInfo><key>\(name)</key></nameInfo><groupInfo><key>net</key></groupInfo><rollupType>\(roll)</rollupType></PerfCounterInfo>" }
        let all = soap("<RetrievePropertiesResponse xmlns=\"urn:vim25\"><returnval><obj type=\"PerformanceManager\">ha-perfmgr</obj><propSet><name>perfCounter</name><val>" + counter(6, "received", "maximum") + counter(7, "received", "average") + counter(8, "transmitted", "average") + "</val></propSet></returnval></RetrievePropertiesResponse>")
        XCTAssertEqual(ESXi.counters(all), n)
        XCTAssertEqual(ESXi.counters(soap("")), .init())
        var i = ProxmoxReading.Item(kind: .machine, id: "vm/12", name: "mail", node: "esxi-1", status: "running")
        XCTAssertNil(ESXi.Ask.traffic(of: i, a, n), "not on an ESXi")
        i.on = .esxi
        XCTAssertNil(ESXi.Ask.traffic(of: i, a, .init(received: 7)))
        let ask = try XCTUnwrap(ESXi.Ask.traffic(of: i, a, n))
        XCTAssertTrue(ask.body.contains("<entity type=\"VirtualMachine\">12</entity><maxSample>180</maxSample>"), ask.body)
        i.id = "vm/1</entity>"
        XCTAssertNil(ESXi.Ask.traffic(of: i, a, n).flatMap { ESXi.request(host, $0, session: nil) })
        func series(_ id: Int, _ v: [Int]) -> String { "<value xsi:type=\"PerfMetricIntSeries\"><id><counterId>\(id)</counterId><instance></instance></id>" + v.map { "<value>\($0)</value>" }.joined() + "</value>" }
        func answer(_ s: String) -> Data { soap("<QueryPerfResponse xmlns=\"urn:vim25\"><returnval xsi:type=\"PerfEntityMetric\"><entity type=\"VirtualMachine\">12</entity>\(s)</returnval></QueryPerfResponse>") }
        let t = try XCTUnwrap(ESXi.traffic(answer(series(8, [9, 1, 1, 1, 0, 0, 3]) + series(7, [9, 10, 20, 30, -1, 5, 5])), n))
        XCTAssertEqual(t.points, [.init(into: 20 * 1024, out: 1024), .init(into: 5 * 1024, out: 1024)])
        XCTAssertEqual(t.span, 140)
        for s in ["", series(7, [1, 2, 3, 4, 5, 6]), series(7, [1, 2]) + series(8, [1, 2])] { XCTAssertNil(ESXi.traffic(answer(s), n), s) }
    }
}

private extension ServerHealth { var diskOrMemory: Int? { disk?.percent ?? memoryPercent }
}
#endif
