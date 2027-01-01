import XCTest
@testable import TunnelsCore

/// What a server, a Proxmox or another computer sends is anyone's. Swift stops
/// the whole app at a number that is too big or a place outside a list, so
/// broken answers of every kind go through all that reads them.
final class HostileInputTests: XCTestCase {
    /// The same numbers in every run, so that a failure can be found again.
    private struct Dice: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return s }
    }

    private static let nasty = ["9223372036854775807", "-9223372036854775808", "99999999999999999999999", "-1", "0", "1e308", "1e999", "nan", "inf", "", " ", "|", "||||||", "\u{0}", "\u{1b}[2J", "\u{202e}", "\r\n", "\n",
                                "%", "100%", "[", "]", "{", "}", "\"", "\\", ":", "->", "-", "/", "..", "é", "👩‍👩‍👧", "$(id)", "`id`", "'; id; '", "0-65535", "65536", "ffffffff", "null", "true", "\\ud800", "\\uZZZZ", "[[[[[[[[", String(repeating: "9", count: 400)]

    private func spoil(_ s: String, _ d: inout Dice) -> Data {
        var b = Array(s.utf8)
        for _ in 0..<Int.random(in: 1...6, using: &d) {
            let i = Int.random(in: 0...b.count, using: &d), n = min(b.count - i, Int.random(in: 0...12, using: &d))
            switch Int.random(in: 0..<5, using: &d) {
            case 0: b.replaceSubrange(i..<(i + n), with: Self.nasty.randomElement(using: &d)!.utf8)
            case 1: b.removeSubrange(i..<(i + n))
            case 2: b.insert(contentsOf: b[i..<(i + n)], at: i)
            case 3: if i < b.count { b[i] = UInt8.random(in: 0...255, using: &d) }
            default:
                // A number in it becomes another one.
                if let f = b[i...].firstIndex(where: { (48...57).contains($0) }) {
                    let e = b[f...].firstIndex { !(48...57).contains($0) } ?? b.count
                    b.replaceSubrange(f..<e, with: Self.nasty[Int.random(in: 0..<8, using: &d)].utf8)
                }
            }
        }
        return Data(b)
    }

    private func each(_ start: String, _ times: Int = 4000, _ f: (Data, String) -> Void) {
        var d = Dice(s: 0x7475_6E6E_656C_7335)
        f(Data(start.utf8), start)
        for _ in 0..<times { let x = spoil(start, &d); f(x, String(decoding: x, as: UTF8.self)) }
    }

    func testAServersHealth() {
        let m = ServerHealth.marker
        let answer = ["begin", "name \"Debian GNU/Linux\"", "version \"13\"", "uptime 3600.5", "load 0.52", "cores 4", "memory 8000000", "used 3000000", "restart yes",
                      "disk /dev/sda1 100000000 91000000 4000000 96% /", "disk /dev/sdb1 200000000 1000000 190000000 1% /data", "engine docker",
                      "box docker 0a1b2c3d4e5f|web|nginx:1.27@sha256:00|Up 3 hours (unhealthy)|0.0.0.0:80->80/tcp, 127.0.0.1:9000-9002->9000-9002/tcp|\"shop\"",
                      "box docker 1a1b2c3d4e5f|db|postgres|Restarting (1) 5 seconds ago||null", "silent podman", "end"].map { m + $0 }.joined(separator: "\n")
        XCTAssertEqual(ServerHealth.parse(answer)?.containers?.count, 2)
        let k = ServerKey(host: "192.0.2.1", port: 22)
        var book = HealthBook(), now = Date(timeIntervalSince1970: 1_800_000_000)
        each(answer) { _, s in
            guard let h = ServerHealth.parse(s) else { return }
            now += 4000
            _ = book.take(h, from: k, now: now)
            _ = (book.trend(k), book.week(k, now: now), book.warnings(k), h.memoryPercent)
            _ = (ServerReadings.text(h, trend: book.trend(k), now: now), Wording.containersCell(h), Wording.engines(h))
            // Nothing a server says gets into a command unless it is plain.
            XCTAssertNil(ServerHealth.spaceCommand(h.disk).rangeOfCharacter(from: CharacterSet(charactersIn: "`$;'\"\n")), s)
            for c in h.containers ?? [] {
                _ = (Wording.containerFacts(c, nil), c.tunnelPorts)
                for t in [c.logCommand, c.shellCommand, c.restartCommand].compactMap({ $0 }) { XCTAssertNotNil(t.range(of: "^(docker|podman) [a-zA-Z0-9 _.-]+$", options: .regularExpression), t) }
            }
        }
    }

    func testContainers() {
        let m = ContainerUse.marker, id = "0a1b2c3d4e5f"
        let answer = ["begin", "now 1800000000", "fact docker \(id)|3|always|536870912|\"2027-01-15T07:00:00.123456789Z\"",
                      "health docker \(id)|5 \"2027-01-15T07:10:00.1+01:00\" \"2027-01-15T07:20:00.1+01:00\"", "use docker \(id)|2.5%|96.5MiB / 512MiB", "end"].map { m + $0 }.joined(separator: "\n")
        XCTAssertEqual(ContainerUse.parse(answer)?.count, 1)
        let c = ServerHealth.Container(name: "web", state: .unhealthy, number: id)
        each(answer) { _, s in for u in (ContainerUse.parse(s) ?? [:]).values { _ = (Wording.containerFacts(c, u), Wording.containerTrouble(c, u), ServerReadings.text(c, u)) } }
    }

    func testProxmox() {
        let list = #"{"data":[{"type":"node","id":"node/pve","node":"pve","status":"online","cpu":0.12,"maxcpu":8,"mem":8000000000,"maxmem":16000000000,"disk":10000000000,"maxdisk":100000000000,"uptime":86400},{"type":"qemu","id":"qemu/100","node":"pve","name":"web","vmid":100,"status":"running","cpu":0.5,"maxcpu":2,"mem":1000000000,"maxmem":2000000000,"maxdisk":30000000000,"uptime":5000},{"type":"storage","id":"storage/pve/local","node":"pve","storage":"local","status":"available","shared":1,"disk":5,"maxdisk":10}]}"#
        XCTAssertEqual(Proxmox.resources(Data(list.utf8))?.items.count, 3)
        let s = ProxmoxServer(name: "pve", host: "192.0.2.2", token: "monitor@pve!tunnels")
        var book = HealthBook()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        each(list) { d, _ in
            _ = Proxmox.rights(d)
            guard let r = Proxmox.resources(d) else { return }
            for i in r.items {
                _ = (book.take(i.health, from: i.key(s.id), now: now), i.memoryPercent, i.diskPercent)
                // A name leads to no other address.
                if let p = Proxmox.Ask.node(i.name).path { XCTAssertNotNil(p.range(of: "^/api2/json/nodes/[a-zA-Z0-9-]+/status$", options: .regularExpression), p) }
            }
            _ = (r.byNode, Wording.proxmoxText([(s, r, now, nil)], now: now))
        }
        let reply = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6\r\n world\r\n0\r\n\r\n"
        XCTAssertEqual(Proxmox.answer(Data(reply.utf8))?.body, Data("hello world".utf8))
        each(reply) { d, _ in _ = Proxmox.answer(d) }
        each(#"{"data":{"loadavg":["0.5","0.4","0.3"],"pveversion":"pve-manager/9.0.3/0258"}}"#, 1500) { d, _ in _ = Proxmox.node(d) }
        each(#"{"data":{"result":[{"mountpoint":"/","type":"ext4","used-bytes":5000000000,"total-bytes":30000000000}]}}"#, 1500) { d, _ in _ = Proxmox.disk(d)?.percent }
        each(#"{"data":{"result":{"name":"Debian GNU/Linux","version-id":"13"}}}"#, 1500) { d, _ in _ = Proxmox.system(d) }
    }

    /// The addresses, the traffic and the command that waits at a prompt.
    func testWhatAMachineSaysOfItsNetwork() {
        func good(_ l: [ProxmoxReading.Address]?, _ x: String) { for a in l ?? [] { XCTAssertTrue(ConnectService.isIP(a.ip), x); XCTAssertNil(a.on?.rangeOfCharacter(from: .controlCharacters), x) } }
        each(#"{"data":{"result":[{"name":"ens18","ip-addresses":[{"ip-address":"192.168.1.31"},{"ip-address":"2001:db8::1"}]}]}}"#, 1500) { d, x in good(Proxmox.machineAddresses(d), x) }
        each(#"{"data":[{"name":"eth0","inet":"192.168.1.5/24","inet6":"2001:db8::5/64"}]}"#, 1500) { d, x in good(Proxmox.containerAddresses(d), x) }
        each(#"{"data":[{"iface":"vmbr0","address":"192.168.1.10","type":"bridge"}]}"#, 1500) { d, x in good(Proxmox.nodeAddresses(d), x) }
        each(#"{"data":[{"time":1767190000,"netin":1200.5,"netout":90},{"time":1767190060,"netin":5e6,"netout":1},{"time":1767190120}]}"#, 1500) { d, _ in
            if let t = Proxmox.traffic(d) { XCTAssertTrue(t.top.isFinite); _ = (Wording.bits(t.top), Wording.trafficStart(t)) }
        }
        each(#"{"data":[{"type":"qemu","id":"qemu/104","vmid":104,"name":"a","node":"pve","status":"running","uptime":5}]}"#, 1500) { d, x in
            for i in Proxmox.resources(d)?.items ?? [] { if let c = i.restartCommand(user: "me") { XCTAssertNotNil(c.range(of: "^sudo (qm|pct) reboot [0-9]+$", options: .regularExpression), x) } }
        }
    }

    #if canImport(Darwin)
    func testESXi() throws {
        func soap(_ s: String) -> String { "<?xml version=\"1.0\" encoding=\"UTF-8\"?><Envelope><Body>\(s)</Body></Envelope>" }
        let s = ProxmoxServer(kind: .esxi, name: "esxi", host: "192.0.2.3", token: "tunnels"), now = Date()
        let hello = soap("<R><returnval><rootFolder>root</rootFolder><propertyCollector>pc</propertyCollector><about><version>8.0.3</version><build>25429389</build><apiType>HostAgent</apiType></about><sessionManager>sm</sessionManager><perfManager>pm</perfManager><authorizationManager>am</authorizationManager></returnval></R>")
        let about = try ESXi.about(Data(hello.utf8)).get()
        each(hello, 1500) { d, x in
            guard case .success(let a) = ESXi.about(d) else { return }
            _ = (a.problem, a.system)
            // What it says goes into later requests: it can't add a line or a part there.
            let r = ESXi.request(s, .everything(a), session: nil).map { String(decoding: $0, as: UTF8.self) } ?? ""
            XCTAssertEqual(r.components(separatedBy: "\r\n").count, ESXi.request(s, .everything(about), session: nil).map { String(decoding: $0, as: UTF8.self).components(separatedBy: "\r\n").count }, x)
            XCTAssertEqual(r.filter { $0 == "<" }.count, ESXi.Ask.everything(about).body.filter { $0 == "<" }.count + 5, x)
        }
        func object(_ t: String, _ id: String, _ v: [(String, String)]) -> String { "<returnval><obj type=\"\(t)\">\(id)</obj><propSet><name>effectiveRole</name><val><int>-2</int></val></propSet>" + v.map { "<propSet><name>\($0.0)</name><val>\($0.1)</val></propSet>" }.joined() + "</returnval>" }
        let all = soap("<RetrievePropertiesResponse>" + object("HostSystem", "ha-host", [("runtime.connectionState", "connected"), ("summary.hardware.cpuMhz", "2000"), ("summary.hardware.numCpuCores", "24"), ("summary.hardware.memorySize", "137438953472"), ("summary.quickStats", "<overallCpuUsage>8640</overallCpuUsage><overallMemoryUsage>93184</overallMemoryUsage><uptime>5443200</uptime>"), ("config.network.vnic", "<HostVirtualNic><device>vmk0</device><spec><ip><ipAddress>192.168.1.20</ipAddress></ip></spec></HostVirtualNic>")])
            + object("VirtualMachine", "12", [("name", "mail"), ("runtime.powerState", "poweredOn"), ("runtime.maxCpuUsage", "8000"), ("summary.config.numCpu", "4"), ("summary.config.memorySizeMB", "16384"), ("summary.storage", "<committed>100</committed><uncommitted>50</uncommitted>"), ("summary.quickStats", "<overallCpuUsage>720</overallCpuUsage><hostMemoryUsage>8192</hostMemoryUsage><uptimeSeconds>7200</uptimeSeconds>"),
                                              ("guest.disk", "<GuestDiskInfo><diskPath>/</diskPath><capacity>100000000000</capacity><freeSpace>36000000000</freeSpace></GuestDiskInfo>"), ("guest.toolsRunningStatus", "guestToolsRunning"), ("guest.net", "<GuestNicInfo><network>VM Network</network><ipAddress>192.168.1.41</ipAddress><deviceConfigId>4000</deviceConfigId></GuestNicInfo>")])
            + object("Datastore", "d1", [("summary.name", "ds"), ("summary.url", "ds:///vmfs/volumes/aa-1/"), ("summary.type", "VMFS"), ("summary.accessible", "true"), ("summary.capacity", "2000000000000"), ("summary.freeSpace", "180000000000")]) + "</RetrievePropertiesResponse>")
        XCTAssertEqual(ESXi.reading(Data(all.utf8), name: "esxi", about: about, load: 1)?.items.count, 3)
        XCTAssertEqual(ESXi.roles(Data(all.utf8)), .onlyRead)
        each(all, 3000) { d, x in
            _ = (ESXi.roles(d), ESXi.hostID(d))
            guard let r = ESXi.reading(d, name: "esxi", about: about, load: 1) else { return }
            for i in r.items {
                for a in i.addresses { XCTAssertTrue(ConnectService.isIP(a.ip), x) }
                if let c = i.restartCommand(user: "root") { XCTAssertNotNil(c.range(of: "^vim-cmd vmsvc/power\\.(reset|reboot) [0-9]+$", options: .regularExpression), x) }
                _ = i.health
            }
            _ = (r.lost, Wording.proxmoxText([(s, r, now, nil)], now: now))
        }
        let n = ESXi.Counters(load: 1, received: 2, sent: 3)
        each(soap("<Q><returnval><value><id><counterId>2</counterId></id><value>5</value><value>-1</value><value>7</value><value>9</value><value>9</value><value>9</value></value><value><id><counterId>3</counterId></id><value>5</value><value>-1</value><value>7</value><value>9</value><value>9</value><value>9</value></value></returnval></Q>"), 1500) { d, _ in
            _ = ESXi.load(d)
            if let t = ESXi.traffic(d, n) { XCTAssertTrue(t.top.isFinite); _ = (Wording.bits(t.top), Wording.trafficStart(t)) }
        }
        each(soap("<Fault><detail><InvalidLoginFault type=\"InvalidLogin\"></InvalidLoginFault></detail></Fault>"), 1500) { d, _ in _ = (ESXi.check(status: 500, d), ESXi.counters(d), ESXi.roles(d, [12])) }
        each("HTTP/1.1 200 OK\r\nSet-Cookie: vmware_soap_session=\"52-abc\"; Path=/\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n0\r\n\r\n") { d, x in
            _ = Proxmox.isWhole(d)
            if let c = ESXi.reply(d)?.session { XCTAssertNotNil(c.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression), x) }
        }
    }
    #endif

    func testAnotherComputersSetup() throws {
        let t = Tunnel(name: "db", host: "db.example.com", user: "me", keyPath: "/k/id", forwards: [Forward(kind: .local, listenPort: 5432, targetHost: "localhost", targetPort: 5432)])
        let h = SavedHost(label: "web", host: "web.example.com", user: "me")
        let items = [SetupItem(t), SetupItem(h), SetupItem(Snippet(name: "disk", command: "df -h"))].compactMap { $0 }
        let m = SetupMessage(name: "studio", system: "Mac", on: true, kinds: [.tunnels, .hosts, .snippets], items: items)
        let d = try XCTUnwrap(m.encoded())
        XCTAssertEqual(SetupMessage.read(d)?.items.count, 3)
        each(String(decoding: d, as: UTF8.self)) { d, _ in
            guard let m = SetupMessage.read(d) else { return }
            _ = SetupMerge(mine: items, theirs: m.items, base: [:], kinds: Set(SetupKind.allCases)) { SetupMerge.look($0, $1, on: true, secret: true, typed: true) }
            for i in m.items {
                // Never a path to a key, and never on.
                XCTAssertTrue(i.logins.allSatisfy { !$0.key.contains("/") })
                if case .tunnel(let t) = i.value { XCTAssertTrue(t.paused && t.keyPath.isEmpty) }
                if case .host(let h) = i.value { if case .command? = h.proxy { XCTFail("a program from elsewhere") } }
            }
        }
        // Parts in any order, of any length.
        var dice = Dice(s: 5), parts = SetupParts()
        let cut = try XCTUnwrap(SetupParts.cut(Data(repeating: 7, count: 20_000), number: 1))
        for _ in 0..<4000 {
            let p = cut.randomElement(using: &dice)!
            _ = parts.add(Bool.random(using: &dice) ? p : spoil(String(decoding: p.prefix(20), as: UTF8.self), &dice))
        }
        parts = SetupParts()
        XCTAssertEqual(cut.compactMap { parts.add($0) }, [Data(repeating: 7, count: 20_000)])
    }

    func testWhatATenantSays() throws {
        let networks = #"{"data":[{"id":"n1","name":"Europe","subnet":"10.60.0.0/16","regions":[{"id":"r1","name":"Madrid","instances":[{"id":"g1","ip":"203.0.113.20","statusFailed":false,"tunnels":[{"id":"t1","interfaceName":"A","type":"ipsec","leftAllowedIP":["10.40.1.0/24"]}]}]}]}],"itemsTotal":1}"#
        let applications = #"{"data":[{"id":"a1","name":"Grafana","type":"https","host":"10.40.20.42","port":3000,"enabled":true,"network":{"id":"n1","name":"Europe"}}],"itemsTotal":3}"#
        func use(_ n: Data, _ a: Data) {
            guard let r = try? SASEReading(networks: n, applications: a) else { return }
            _ = (Wording.saseWorks(r), Wording.saseApplications([r, r, r], tenants: 3), r.byNetwork, r.after(r, now: Date()), r.tunnel(of: "203.0.113.20:1194, UDP"))
        }
        each(networks) { d, _ in use(d, Data(applications.utf8)) }
        each(applications) { d, _ in use(Data(networks.utf8), d) }
        for n in Self.nasty.prefix(6) {
            use(Data(networks.utf8), Data(#"{"data":[],"itemsTotal":\#(n)}"#.utf8))
        }
        XCTAssertEqual(try SASEReading(networks: Data(networks.utf8), applications: Data(#"{"data":[],"itemsTotal":9223372036854775807}"#.utf8)).unlisted, 1_000_000)
        XCTAssertEqual(try SASEReading(networks: Data(networks.utf8), applications: Data(#"{"data":[],"itemsTotal":-9223372036854775808}"#.utf8)).unlisted, 0)
    }

    func testThePiecesOfConnect() {
        each(#"{"event":"setup","device":"A","session":3,"data":"AAAA"}"#, 2000) { d, _ in _ = ReceiverEvent.parse(d) }
        each(#"{"services":[{"name":"web","port":3000}],"setup":1}"#, 2000) { _, s in _ = (ConnectorMessage.news(s), ConnectorMessage.setupPart(s), ConnectorMessage.canSetup(s)) }
    }

    func testWhatACommandPrints() {
        each("OpenSSL 3.0.13\r\n\u{1b}[31mred\u{1b}[0m\tx\nlast\n") { d, _ in
            let a = RunAnswer.clean(d, cut: false)
            for l in a.text.split(separator: "\n") { XCTAssertFalse(SafeText.hasInvisible(String(l)), l.debugDescription) }
        }
        each("TUNNELS-KEY has 1 0 OpenSSH_9.6p1 Ubuntu") { _, s in
            for l in s.split(separator: "\n") { if case .has(_, _, let v)? = KeyScript.said(String(l)) { _ = KeyScript.isTooOld(v, for: KeyFacts(publicKey: "ssh-ed25519 AAAA")) } }
        }
        each("ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAAgQC7 me") { _, s in _ = KeyFacts(publicKey: s).name }
        each("10.40.20.0/24", 3000) { _, s in _ = LanSearch.range(s) }
    }
}
