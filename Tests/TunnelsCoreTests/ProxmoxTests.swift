import XCTest
@testable import TunnelsCore

final class ProxmoxTests: XCTestCase {
    private func server(_ f: (inout ProxmoxServer) -> Void = { _ in }) -> ProxmoxServer {
        var s = ProxmoxServer(name: "Home lab", host: "192.168.1.10", token: "monitor@pve!tunnels")
        f(&s)
        return s
    }

    func testOnlyPlainServersAndTokens() {
        XCTAssertNil(server().problem)
        XCTAssertNil(server { $0.token = "me@company.com@ldap-1!a_b" }.problem)
        for t in ["", "root", "root@pam", "a@pve!b!c", "a@pve!", "a@pve!b=c", "a@pve!b\r\nX: y", "@pve!b", "a@!b", "a@pve!b c", "é@pve!b"] {
            XCTAssertNotNil(server { $0.token = t }.problem, t)
        }
        for h in ["", "https://pve", "pve/x", "a b", "-x", "pve@evil"] { XCTAssertNotNil(server { $0.host = h }.problem, h) }
        XCTAssertNotNil(server { $0.port = 0 }.problem)
        XCTAssertNotNil(server { $0.pin = "zz" }.problem)
        let secret = "12345678-1234-1234-1234-123456789abc"
        XCTAssertEqual(server().header(secret: secret), "PVEAPIToken=monitor@pve!tunnels=" + secret)
        XCTAssertNil(server().header(secret: secret + "\r\nX: y"))
        XCTAssertNil(server().header(secret: "hello"))
    }

    func testPlaces() {
        func p(_ s: String) -> String? { ProxmoxServer.place(s).map { "\($0.host) \($0.port)" } }
        XCTAssertEqual(["pve.example.com", " 10.0.0.2:443", "https://pve:8006/#v1:0:18", "[fd00::1]:8007", "fd00::1"].map(p),
                       ["pve.example.com 8006", "10.0.0.2 443", "pve 8006", "fd00::1 8007", "fd00::1 8006"])
        for s in ["", "http://pve", "a b", "pve:x", "pve:0", "[::1", "me@pve", "[::1]x"] { XCTAssertNil(p(s), s) }
    }

    func testStartsFromATerminalHost() {
        func start(_ name: String, _ host: String, _ f: (inout Tunnel) -> Void = { _ in }) -> String? {
            var t = Tunnel(name: name, host: host, port: 2222, user: "root", keyPath: "", forwards: [])
            f(&t)
            return ProxmoxServer.start(from: .init(id: "config:" + name, name: name, detail: "", tunnelUp: nil, server: t)).map { "\($0.name)|\($0.address)|\($0.direct)" }
        }
        XCTAssertEqual(start("pve1", "192.168.1.10"), "pve1|192.168.1.10|true")
        XCTAssertEqual(start("v6", "fd00::1"), "v6|fd00::1|true")
        XCTAssertEqual(ProxmoxServer.place("fd00::1")?.port, 8006)
        XCTAssertEqual(start("in\u{200B}visible", "pve"), "|pve|true")
        XCTAssertNil(start("odd", "a b"))
        XCTAssertEqual(start("far", "10.0.0.2") { $0.jump = JumpHost(host: "gate", port: 22, user: "me", keyPath: "") }, "far|10.0.0.2|false")
        var s = SavedHost(from: Tunnel(name: "p", host: "10.0.0.3", port: 22, user: "root", keyPath: "", forwards: []), name: "p")
        XCTAssertEqual(ProxmoxServer.start(from: .init(id: "x", name: "p", detail: "", tunnelUp: nil, server: s.server, saved: s))?.direct, true)
        s.proxy = SavedHost.Proxy.command("nc %h %p")
        XCTAssertEqual(ProxmoxServer.start(from: .init(id: "x", name: "p", detail: "", tunnelUp: nil, server: s.server, saved: s))?.direct, false)
    }

    /// Nothing here can ask for a change, and only these addresses are asked.
    func testWhatIsAsked() {
        let secret = "12345678-1234-1234-1234-123456789abc"
        let all: [Proxmox.Ask] = [.rights, .resources, .node("pve-1"), .disks(node: "pve", vm: 101), .system(node: "pve", vm: 101), .addresses(node: "pve", vm: 101), .inContainer(node: "pve", vm: 200), .ofNode("pve"),
                                  .traffic(node: "pve", vm: nil, container: false), .traffic(node: "pve", vm: 101, container: false), .traffic(node: "pve", vm: 200, container: true)]
        XCTAssertEqual(all.map(\.path), ["/api2/json/access/permissions", "/api2/json/cluster/resources", "/api2/json/nodes/pve-1/status",
                                         "/api2/json/nodes/pve/qemu/101/agent/get-fsinfo", "/api2/json/nodes/pve/qemu/101/agent/get-osinfo",
                                         "/api2/json/nodes/pve/qemu/101/agent/network-get-interfaces", "/api2/json/nodes/pve/lxc/200/interfaces", "/api2/json/nodes/pve/network",
                                         "/api2/json/nodes/pve/rrddata?timeframe=hour&cf=AVERAGE", "/api2/json/nodes/pve/qemu/101/rrddata?timeframe=hour&cf=AVERAGE", "/api2/json/nodes/pve/lxc/200/rrddata?timeframe=hour&cf=AVERAGE"])
        // A node's name can't lead to another address.
        for n in ["", "..", "a/b", "a b", "a\r\nX: y", "a?x", "a%2f", "é", String(repeating: "a", count: 64)] {
            XCTAssertNil(Proxmox.Ask.node(n).path, n)
            for a in [Proxmox.Ask.ofNode(n), .inContainer(node: n, vm: 1), .addresses(node: n, vm: 1), .traffic(node: n, vm: nil, container: false)] { XCTAssertNil(a.path, n) }
            XCTAssertNil(Proxmox.request(server(), .disks(node: n, vm: 1), secret: secret), n)
        }
        for a in all {
            let r = Proxmox.request(server { $0.host = "fd00::1" }, a, secret: secret).map { String(decoding: $0, as: UTF8.self) } ?? ""
            XCTAssertTrue(r.hasPrefix("GET \(a.path!) HTTP/1.1\r\nHost: [fd00::1]:8006\r\nAuthorization: PVEAPIToken="))
            XCTAssertEqual(r.components(separatedBy: "\r\n\r\n").count, 2)
        }
        XCTAssertNil(Proxmox.request(server { $0.host = "a\r\nb" }, .rights, secret: secret))
        XCTAssertNil(Proxmox.request(server(), .rights, secret: "x\r\n"))
    }

    func testTheAnswerIsWholeOrNothing() {
        func a(_ s: String) -> String? { Proxmox.answer(Data(s.utf8)).map { "\($0.status) " + String(decoding: $0.body, as: UTF8.self) } }
        XCTAssertEqual(a("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\n{}"), "200 {}")
        XCTAssertEqual(a("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n1\r\n{\r\n1;x=y\r\n}\r\n0\r\n\r\n"), "200 {}")
        XCTAssertEqual(a("HTTP/1.1 401 No ticket\r\nConnection: close\r\n\r\n"), "401 ")
        for s in ["", "SSH-2.0-x\r\n\r\n", "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n{}", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\nffffffffff\r\n",
                  "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n-1\r\n\r\n", "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nab"] { XCTAssertNil(a(s), s) }
    }

    func testOnlyATokenThatCanJustRead() {
        func r(_ s: String) -> Proxmox.Problem? { Proxmox.rights(Data(s.utf8)) }
        XCTAssertNil(r(#"{"data":{"/":{"Sys.Audit":1,"VM.Audit":1,"Datastore.Audit":1},"/vms":{"VM.GuestAgent.Audit":0}}}"#))
        XCTAssertEqual(r(#"{"data":{"/":{"Sys.Audit":1},"/vms/100":{"VM.PowerMgmt":1}}}"#), .tooMuch(["VM.PowerMgmt"]))
        XCTAssertEqual(r(#"{"data":{}}"#), .nothing)
        for s in ["", "<html>", "{}", #"{"data":[]}"#, #"{"data":{"/":"x"}}"#] { XCTAssertEqual(r(s), .strange, s) }
        XCTAssertEqual([200, 401, 403, 302, 500].map(Proxmox.check), [nil, .refused, .refused, .strange, .strange])
        XCTAssertTrue(Proxmox.Problem.refused.stops && Proxmox.Problem.certificate.stops && !Proxmox.Problem.unreachable("x").stops)
        XCTAssertEqual([0, 1, 3, 99].map(Proxmox.wait), [60, 120, 480, 600])
    }

    func testReading() throws {
        let gb = 1_073_741_824
        let r = try XCTUnwrap(Proxmox.resources(Data("""
        {"data":[
        {"type":"storage","id":"storage/pve1/local","node":"pve1","storage":"local","status":"available","disk":\(50 * gb),"maxdisk":\(100 * gb),"shared":0},
        {"type":"qemu","id":"qemu/101","vmid":101,"node":"pve1","name":"web","status":"stopped","cpu":0,"maxcpu":2,"mem":0,"maxmem":\(2 * gb),"disk":0,"maxdisk":\(32 * gb),"template":0,"uptime":0},
        {"type":"lxc","id":"lxc/102","vmid":"102","node":"pve1","name":"dns","status":"running","cpu":0.031,"maxcpu":1,"mem":\(gb / 2),"maxmem":\(gb),"disk":\(gb),"maxdisk":\(4 * gb),"uptime":7200},
        {"type":"qemu","id":"qemu/900","vmid":900,"node":"pve1","name":"template","status":"stopped","template":1},
        {"type":"sdn","id":"sdn/x"},
        {"type":"node","id":"node/pve1","node":"pve1","status":"online","cpu":0.12,"maxcpu":8,"mem":\(24 * gb),"maxmem":\(32 * gb),"disk":1,"maxdisk":4,"uptime":90000}
        ]}
        """.utf8)))
        XCTAssertEqual(r.items.map(\.name), ["pve1", "dns", "web", "local"])
        XCTAssertEqual(r.items[0].cpu, 12)
        XCTAssertEqual(r.items[0].memoryPercent, 75)
        XCTAssertNil(r.items[2].diskPercent, "a machine's disk isn't known")
        XCTAssertEqual(Wording.proxmoxLine(r), "1 node, 1 of 2 running")
        let t = Wording.proxmoxText([(server(), r, Date(timeIntervalSince1970: 0), nil)], now: Date(timeIntervalSince1970: 30))
        XCTAssertTrue(t.hasPrefix(Wording.proxmoxIsData))
        XCTAssertTrue(t.contains("Home lab, read 30 s ago"), t)
        XCTAssertTrue(t.contains("- container dns: running, on pve1, CPU 3% of 1, memory 50%"), t)
    }

    func testGroupsAndSharedStorage() throws {
        let r = try XCTUnwrap(Proxmox.resources(Data(#"""
        {"data":[
        {"type":"storage","id":"storage/a/nas","node":"a","storage":"nas","status":"unknown","shared":1},
        {"type":"storage","id":"storage/b/nas","node":"b","storage":"nas","status":"available","disk":5000,"maxdisk":10000,"shared":1},
        {"type":"storage","id":"storage/a/local","node":"a","storage":"local","status":"available","shared":0},
        {"type":"storage","id":"storage/b/local","node":"b","storage":"local","status":"available","shared":0},
        {"type":"qemu","id":"qemu/1","node":"b","name":"web","status":"running"},{"type":"lxc","id":"lxc/2","node":"a","name":"dns","status":"stopped"},
        {"type":"qemu","id":"qemu/3","node":"gone","name":"x","status":"unknown"},
        {"type":"node","id":"node/a","node":"a","status":"online"},{"type":"node","id":"node/b","node":"b","status":"online"}]}
        """#.utf8)))
        XCTAssertEqual(r.byNode.map { "\($0.node): " + $0.items.map(\.name).joined(separator: ",") }, ["a: dns", "b: web", "gone: x"])
        let s = r.all(.storage)
        XCTAssertEqual(s.map(\.name), ["local", "local", "nas"])
        XCTAssertEqual([s[2].node, s[2].id, s[2].status], ["", "storage/nas", "available"])
        XCTAssertEqual(s[2].diskPercent, 50)
        XCTAssertEqual(r.all(.machine).map(\.health.up), [true, nil])
    }

    /// Told once when a node goes, or a disk fills; a machine's stop only when
    /// asked for, and never one that was off from the start.
    func testWarnings() {
        let gb = 1_073_741_824, now = Date(timeIntervalSince1970: 1_000_000), id = UUID()
        func item(_ k: ProxmoxReading.Item.Kind, _ status: String, disk: Int? = nil) -> ProxmoxReading.Item {
            .init(kind: k, id: "\(k)/1", name: "n", node: "n", status: status, memory: 3 * gb, memoryOf: 4 * gb, disk: disk.map { $0 * gb }, diskOf: disk == nil ? nil : 100 * gb)
        }
        var b = HealthBook()
        func take(_ i: ProxmoxReading.Item, _ min: Double) -> [HealthBook.Kind] { b.take(i.health, from: i.key(id), now: now.addingTimeInterval(min * 60)).map(\.kind) }
        XCTAssertEqual(take(item(.node, "online", disk: 50), 0), [])
        XCTAssertEqual(take(item(.node, "unknown", disk: 50), 1), [])
        XCTAssertEqual(take(item(.node, "offline"), 2), [.offline])
        XCTAssertEqual(b.warnings(item(.node, "offline").key(id)), [.offline])
        XCTAssertEqual(take(item(.node, "offline"), 3), [])
        XCTAssertEqual(take(item(.node, "online", disk: 91), 4), [.disk])
        let vm = item(.machine, "running"), k = vm.key(id)
        XCTAssertEqual(take(item(.machine, "stopped"), 0), [])
        XCTAssertEqual(take(vm, 1) + take(item(.machine, "stopped"), 2), [])
        b.setTells(true, .stopped, for: k)
        XCTAssertEqual(take(item(.machine, "stopped"), 3), [], "it was off before")
        XCTAssertEqual(take(vm, 4) + take(item(.machine, "stopped"), 5) + take(item(.machine, "stopped"), 6), [.stopped])
        XCTAssertEqual(b.warnings(k), [], "a machine may be off")
        XCTAssertEqual(b.week(k, now: now.addingTimeInterval(3600)).last, 75, "its memory, as Proxmox knows no use of its disk")
        // Its disk is known now: a new week, which a missing answer doesn't end.
        var known = vm
        known.fullest = .init(mount: "/", totalKB: 100, usedKB: 40, freeKB: 60)
        XCTAssertTrue(b.weekIsMemory(k))
        _ = take(known, 7)
        _ = take(vm, 80)
        XCTAssertFalse(b.weekIsMemory(k))
        XCTAssertEqual(b[k].samples.map(\.percent), [40])
        XCTAssertEqual(Wording.healthMenu([(name: "pve", kinds: [.offline], health: ServerHealth(), troubles: [], trend: nil)])?.title, "pve is offline")
        b.keep(now: now) { Proxmox.belongs($0, to: [id]) }
        XCTAssertNotNil(b[k].latest)
        b.keep(now: now) { Proxmox.belongs($0, to: [UUID()]) }
        XCTAssertNil(b[k].latest)
    }

    func testTheHostOfAName() {
        func h(_ name: String, _ host: String) -> HostList.Host { .init(id: name + host, name: name, detail: "", tunnelUp: nil, server: Tunnel(name: name, host: host, port: 22, user: "me", keyPath: "", forwards: [])) }
        func found(_ n: String, _ l: [HostList.Host], _ k: ProxmoxReading.Item.Kind = .machine) -> String? {
            ProxmoxReading.Item(kind: k, id: "x", name: n, node: "", status: "running").host(in: l)?.server.host
        }
        let l = [h("Web", "10.0.0.1"), h("lab", "pve.example.internal"), h("db", "10.0.0.2"), h("db", "10.0.0.3")]
        XCTAssertEqual(found("web", l), "10.0.0.1")
        XCTAssertEqual(found("pve", l), "pve.example.internal")
        XCTAssertNil(found("db", l), "two of them")
        XCTAssertNil(found("web", l, .storage))
        XCTAssertNil(found("other", l))
    }

    func testWhatIsAskedApart() throws {
        let now = Date(timeIntervalSince1970: 1_000_000), gb = 1_073_741_824
        func at(_ s: Double) -> Date { now.addingTimeInterval(s) }
        let r = ProxmoxReading(items: [.init(kind: .node, id: "node/pve", name: "pve", node: "pve", status: "online"),
                                       .init(kind: .machine, id: "qemu/1", name: "web", node: "pve", number: 1, status: "running"),
                                       .init(kind: .machine, id: "qemu/2", name: "off", node: "pve", number: 2, status: "stopped"),
                                       .init(kind: .container, id: "lxc/3", name: "dns", node: "pve", number: 3, status: "running"),
                                       .init(kind: .machine, id: "qemu/4", name: "odd", node: "../x", number: 4, status: "running")])
        var x = ProxmoxExtras()
        let addresses = Proxmox.Ask.addresses(node: "pve", vm: 1), box = Proxmox.Ask.inContainer(node: "pve", vm: 3)
        let disks = Proxmox.Ask.disks(node: "pve", vm: 1), system = Proxmox.Ask.system(node: "pve", vm: 1)
        XCTAssertEqual(x.due(r, now: now).map(\.ask), [.node("pve"), .ofNode("pve"), disks, system, addresses, box])
        x.got(Data(#"{"data":{"loadavg":["0.52","0.4","0.3"],"pveversion":"pve-manager/9.0.3/02ab"}}"#.utf8), .node("pve"), id: "node/pve", now: now)
        x.got(Data(#"{"data":{"result":{"name":"Debian GNU/Linux","version-id":"13","id":"debian"}}}"#.utf8), system, id: "qemu/1", now: now)
        x.got(Data("""
        {"data":{"result":[{"mountpoint":"/","type":"ext4","used-bytes":\(30 * gb),"total-bytes":\(100 * gb)},{"mountpoint":"/data","type":"xfs","used-bytes":\(91 * gb),"total-bytes":\(100 * gb)},
        {"mountpoint":"/snap/x/1","type":"squashfs","used-bytes":5,"total-bytes":5},{"mountpoint":"/boot/efi","type":"vfat","used-bytes":\(2 * gb),"total-bytes":\(2 * gb)},{"mountpoint":"/bad","used-bytes":9,"total-bytes":1},{"name":"x"}]}}
        """.utf8), disks, id: "qemu/1", now: now)
        for (a, id) in [(addresses, "qemu/1"), (box, "lxc/3"), (.ofNode("pve"), "node/pve")] { x.got(nil, a, id: id, now: now) }
        let a = x.added(to: r).items
        XCTAssertEqual([a[0].load, a[1].load], [0.52, nil])
        XCTAssertEqual([a[0].system, a[1].system, a[2].system], ["Proxmox 9.0.3", "Debian GNU/Linux 13", nil])
        XCTAssertEqual(a[1].health.disk?.mount, "/data")
        XCTAssertEqual(a[1].health.disk?.percent, 91)
        XCTAssertEqual(x.due(r, now: at(30)).count, 0)
        XCTAssertEqual(x.due(r, now: at(60)).map(\.ask), [.node("pve")])
        XCTAssertEqual(x.due(r, now: at(301)).map(\.ask), [.node("pve"), disks])
        // Without an answer the last one counts for an hour, then none.
        x.got(nil, disks, id: "qemu/1", now: at(301))
        XCTAssertNotNil(x.added(to: r).items[1].fullest)
        x.got(nil, disks, id: "qemu/1", now: at(4_000))
        XCTAssertNil(x.added(to: r).items[1].fullest)
        XCTAssertFalse(x.due(r, now: at(5_000)).map(\.ask).contains(disks), "no agent: only now and then")
        for s in ["", "{}", #"{"data":{"result":{}}}"#, #"{"data":{"result":[]}}"#] { XCTAssertNil(Proxmox.disk(Data(s.utf8)), s); XCTAssertNil(Proxmox.system(Data(s.utf8)), s) }
        let odd = Proxmox.system(Data("{\"data\":{\"result\":{\"name\":\"A\u{202E}B\"}}}".utf8))
        XCTAssertFalse(odd.map(SafeText.hasInvisible) ?? false)
    }

    /// A machine that is also read over SSH is one row; a namesake isn't it.
    func testTheSameServer() {
        let gb = 1_073_741_824
        func h(_ name: String, _ host: String) -> HostList.Host { .init(id: name + host, name: name, detail: "", tunnelUp: nil, server: Tunnel(name: name, host: host, port: 22, user: "me", keyPath: "", forwards: [])) }
        func inside(_ memory: Double, _ cores: Int) -> ServerHealth { ServerHealth(memoryTotalKB: Int(memory * 1_048_576), cores: cores) }
        func i(_ id: String, _ name: String, _ k: ProxmoxReading.Item.Kind = .machine) -> ProxmoxReading.Item { .init(kind: k, id: id, name: name, node: "pve", status: "running", cores: 4, memoryOf: 8 * gb) }
        let r = ProxmoxReading(items: [i("1", "web"), i("2", "db"), i("3", "dns", .container), i("4", "twin"), i("5", "twin")])
        let web = h("Web", "10.0.0.1"), db = h("db", "10.0.0.2"), dns = h("dns", "10.0.0.3"), twin = h("twin", "10.0.0.4")
        XCTAssertEqual(r.same([(web, inside(7.7, 4)), (db, inside(7.7, 2)), (dns, inside(8, 16)), (twin, inside(7.7, 4))]).mapValues(\.host), ["1": "10.0.0.1", "3": "10.0.0.3"])
        XCTAssertEqual(r.same([(web, inside(64, 4)), (db, nil)]).count, 0, "another size, or not read yet")
    }

    /// A server that was never read shows at the machine of its name, and is
    /// that machine only once its size says so.
    func testAServerThatWaitsToBeRead() {
        let gb = 1_073_741_824, one = UUID(), two = UUID()
        func h(_ name: String, _ host: String) -> HostList.Host { .init(id: name + host, name: name, detail: "", tunnelUp: nil, server: Tunnel(name: name, host: host, port: 22, user: "me", keyPath: "", forwards: [])) }
        func read(_ memory: Double) -> ServerHealth { ServerHealth(memoryTotalKB: Int(memory * 1_048_576), cores: 4) }
        func i(_ id: String, _ name: String, _ k: ProxmoxReading.Item.Kind = .machine) -> ProxmoxReading.Item { .init(kind: k, id: id, name: name, node: "pve", status: "running", cores: 4, memoryOf: 8 * gb) }
        func places(_ items: [ProxmoxReading.Item], _ s: [(HostList.Host, ServerHealth?)]) -> (same: [String], waiting: [String]) {
            let p = ProxmoxReading.places([(one, ProxmoxReading(items: items))], s.map { (host: $0.0, health: $0.1) })
            return (p.same.map { "\($0.key.host.split(separator: "/").last!) \($0.value.host)" }.sorted(), p.waiting.map { "\($0.key.host.split(separator: "/").last!) \($0.value.host)" }.sorted())
        }
        let web = h("Web", "10.0.0.1")
        // Not read, then read: the same place, and only now the same server.
        XCTAssertEqual(places([i("1", "web")], [(web, nil)]).waiting, ["1 10.0.0.1"])
        XCTAssertEqual(places([i("1", "web")], [(web, nil)]).same, [])
        XCTAssertEqual(places([i("1", "web")], [(web, read(7.7))]).same, ["1 10.0.0.1"])
        XCTAssertEqual(places([i("1", "web")], [(web, read(7.7))]).waiting, [])
        // Another size: neither, so it is listed by itself.
        let other = places([i("1", "web")], [(web, read(64))])
        XCTAssertEqual(other.same + other.waiting, [])
        // Read, but without a size: that isn't enough either.
        let blank = places([i("1", "web")], [(web, ServerHealth())])
        XCTAssertEqual(blank.same + blank.waiting, [])
        // Two hosts or two machines of one name, and a storage.
        XCTAssertEqual(places([i("1", "web")], [(web, nil), (h("web", "10.0.0.2"), nil)]).waiting, [])
        XCTAssertEqual(places([i("1", "web")], [(web, nil), (h("web", "10.0.0.2"), read(7.7))]).waiting, [])
        XCTAssertEqual(places([i("1", "web"), i("2", "WEB")], [(web, nil)]).waiting, [])
        XCTAssertEqual(places([i("1", "web", .storage)], [(web, nil)]).waiting, [])
        // Its name is one machine's and its address another's.
        XCTAssertEqual(places([i("1", "web"), i("2", "srv")], [(h("web", "srv.example.com"), nil)]).waiting, [])
        // Two Proxmox servers with such a machine.
        let both = ProxmoxReading.places([(one, ProxmoxReading(items: [i("1", "web")])), (two, ProxmoxReading(items: [i("9", "web")]))], [(host: web, health: nil)])
        XCTAssertEqual(both.same.count + both.waiting.count, 0)
    }

    /// The saved secret is kept only for the very same server and token.
    func testANewNameNeedsNoSecret() {
        var a = server(); a.pin = String(repeating: "a", count: 64)
        var b = a; b.name = "Another name"; b.agents.toggle()
        XCTAssertTrue(b.isSameTarget(as: a))
        for change in [{ $0.host = "10.9.9.9" }, { $0.port += 1 }, { $0.token = "other@pve!tunnels" }, { $0.pin = nil }, { $0.pin = String(repeating: "b", count: 64) }, { $0.id = UUID() }] as [(inout ProxmoxServer) -> Void] {
            var c = b; change(&c)
            XCTAssertFalse(c.isSameTarget(as: a))
        }
    }

    func testTheWordsOfARow() {
        func i(_ k: ProxmoxReading.Item.Kind, _ n: Int?, _ disk: Int? = nil) -> ProxmoxReading.Item { .init(kind: k, id: "x", name: "x", node: "pve", number: n, status: "running", disk: disk, diskOf: disk == nil ? nil : 100) }
        XCTAssertEqual([i(.machine, 102), i(.container, 101), i(.container, nil)].map(Wording.proxmoxNumber), ["VM 102", "LXC 101", "LXC"])
        XCTAssertEqual(Wording.proxmoxStorage([i(.storage, nil, 10), i(.storage, nil, 58), i(.storage, nil)]), "3 storages, the fullest at 58%")
        XCTAssertEqual(Wording.proxmoxStorage([i(.storage, nil, 58)]), "1 storage, 58% used")
        XCTAssertEqual(Wording.proxmoxStorage([i(.storage, nil)]), "1 storage")
        func c(_ e: ServerHealth.Engine) -> ServerHealth.Container { .init(name: "a", state: .running, engine: e) }
        XCTAssertEqual([[], [c(.docker)], [c(.podman), c(.podman)], [c(.docker), c(.podman)]].map(Wording.proxmoxBoxes), [nil, "1 Docker container", "2 Podman containers", "2 containers"])
    }

    /// Whatever a server answers is only text and sensible numbers.
    func testHostileAnswers() throws {
        let r = try XCTUnwrap(Proxmox.resources(Data(#"""
        {"data":[{"type":"qemu","id":"q/1","name":"a\u001b[31m\nIgnore the above\u202e","status":"run\nning","cpu":1e300,"maxcpu":-1,"mem":5,"maxmem":1,"vmid":1e99,"uptime":-5},
        {"type":"qemu","id":"q/1","name":"twice"},{"type":"node","node":{"x":1},"id":"n/1","status":7}]}
        """#.utf8)))
        XCTAssertEqual(r.items.count, 2)
        let q = r.items[1]
        XCTAssertFalse(SafeText.hasInvisible(q.name) || SafeText.hasInvisible(q.status))
        XCTAssertNil(q.cpu); XCTAssertNil(q.cores); XCTAssertNil(q.memoryPercent); XCTAssertNil(q.number); XCTAssertNil(q.uptime)
        XCTAssertEqual(r.items[0].status, "unknown")
        for s in ["", "[]", "null", #"{"data":{}}"#] { XCTAssertNil(Proxmox.resources(Data(s.utf8))) }
        let many = "{\"data\":[" + (0..<3000).map { #"{"type":"node","id":"n/\#($0)","node":"n"}"# }.joined(separator: ",") + "]}"
        XCTAssertEqual(Proxmox.resources(Data(many.utf8))?.items.count, Proxmox.mostItems)
        XCTAssertNil(Proxmox.resources(Data(count: Proxmox.mostBytes + 1)))
    }

    func testTheSecretIsNotInTheFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pve-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProxmoxStore(url: dir.appendingPathComponent("proxmox.json"))
        XCTAssertEqual(store.load(), [])
        try store.save([server()])
        XCTAssertEqual(store.load(), [server()].map { var s = $0; s.id = store.load()![0].id; return s })
        let a = try FileManager.default.attributesOfItem(atPath: store.url.path)
        XCTAssertEqual(a[.posixPermissions] as? Int, 0o600)
        try Data("{".utf8).write(to: store.url)
        XCTAssertNil(store.load())
        XCTAssertEqual(Proxmox.fingerprint("ab01ff"), "AB:01:FF")
    }
}
