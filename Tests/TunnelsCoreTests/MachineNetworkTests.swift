import XCTest
@testable import TunnelsCore

final class MachineNetworkTests: XCTestCase {
    private func ips(_ l: [ProxmoxReading.Address]?) -> [String]? { l?.map(\.ip) }

    func testAddressesFromTheGuestAgent() {
        let d = Data("""
        {"data":{"result":[{"name":"lo","ip-addresses":[{"ip-address":"127.0.0.1","ip-address-type":"ipv4","prefix":8},{"ip-address":"::1","prefix":128}]},
        {"name":"ens18","hardware-address":"bc:24:11:00:00:01","ip-addresses":[{"ip-address":"2001:db8::5","prefix":64},{"ip-address":"192.168.1.31","prefix":24},{"ip-address":"fe80::be24:11ff:fe00:1","prefix":64}]},
        {"name":"wan","ip-addresses":[{"ip-address":"203.0.113.9"}]},{"name":"ens19","ip-addresses":[{"ip-address":"10.20.0.31"}]},
        {"name":"docker0","ip-addresses":[{"ip-address":"172.17.0.1"}]},{"name":"br-0a1b2c3d4e5f","ip-addresses":[{"ip-address":"172.18.0.1"}]},{"name":"br-lan","ip-addresses":[{"ip-address":"192.168.8.1"}]},
        {"name":"veth12","ip-addresses":[{"ip-address":"169.254.3.4"}]},{"name":"down"},{"ip-addresses":[{}]},{"name":"evil","ip-addresses":[{"ip-address":"1.2.3.4; rm"},{"ip-address":"example.com"},{"ip-address":"-oProxyCommand=x"}]}]}}
        """.utf8)
        let l = Proxmox.machineAddresses(d)
        XCTAssertEqual(ips(l), ["192.168.1.31", "10.20.0.31", "192.168.8.1", "203.0.113.9", "2001:db8::5"])
        XCTAssertEqual(l?.first?.on, "ens18")
        for s in ["", "{}", #"{"data":{"result":{}}}"#, #"{"data":null}"#] { XCTAssertNil(Proxmox.machineAddresses(Data(s.utf8)), s) }
    }

    func testAddressesOfContainersAndNodes() {
        XCTAssertEqual(ips(Proxmox.containerAddresses(Data(#"{"data":[{"name":"lo","inet":"127.0.0.1/8"},{"name":"eth0","hwaddr":"x","inet":"192.168.1.5/24","inet6":"fe80::1/64"}]}"#.utf8))), ["192.168.1.5"])
        // Newer ones say it twice.
        XCTAssertEqual(ips(Proxmox.containerAddresses(Data(#"{"data":[{"name":"eth0","inet":"192.168.1.5/24","ip-addresses":[{"ip-address":"192.168.1.5"},{"ip-address":"192.168.1.6"}]}]}"#.utf8))), ["192.168.1.5", "192.168.1.6"])
        XCTAssertEqual(ips(Proxmox.nodeAddresses(Data(#"{"data":[{"iface":"enp1s0","type":"eth"},{"iface":"vmbr0","address":"192.168.1.10","address6":"fd00::10","active":1}]}"#.utf8))), ["192.168.1.10", "fd00::10"])
    }

    func testTheOneThisMacReachesFirst() {
        var i = ProxmoxReading.Item(kind: .machine, id: "qemu/1", name: "a", node: "pve", status: "running")
        i.addresses = [.init(ip: "10.0.0.5"), .init(ip: "192.168.7.5"), .init(ip: "192.168.1.5"), .init(ip: "fd00::5")]
        XCTAssertEqual(i.addresses(near: "192.168.1.10").map(\.ip), ["192.168.1.5", "192.168.7.5", "10.0.0.5", "fd00::5"])
        XCTAssertEqual(i.addresses(near: "pve.lan").map(\.ip), i.addresses.map(\.ip))
    }

    func testTheCommandThatRestarts() {
        func i(_ k: ProxmoxReading.Item.Kind, _ id: String, _ n: Int?, _ status: String = "running", esxi: Bool = false, tools: Bool? = nil) -> ProxmoxReading.Item {
            var i = ProxmoxReading.Item(kind: k, id: id, name: "x; reboot", node: "pve", number: n, status: status)
            if esxi { i.on = .esxi }
            i.tools = tools
            return i
        }
        XCTAssertEqual(i(.machine, "qemu/505", 505).restartCommand(user: "root"), "qm reboot 505")
        XCTAssertEqual(i(.machine, "qemu/505", 505).restartCommand(user: "me"), "sudo qm reboot 505")
        XCTAssertEqual(i(.container, "lxc/200", 200).restartCommand(user: ""), "pct reboot 200")
        XCTAssertEqual(i(.machine, "vm/12", nil, esxi: true, tools: true).restartCommand(user: "me"), "vim-cmd vmsvc/power.reboot 12")
        XCTAssertEqual(i(.machine, "vm/12", nil, esxi: true).restartCommand(user: "root"), "vim-cmd vmsvc/power.reboot 12", "not known: the gentle one")
        XCTAssertEqual(i(.machine, "vm/12", nil, esxi: true, tools: false).restartCommand(user: "root"), "vim-cmd vmsvc/power.reset 12")
        for x in [i(.machine, "qemu/5", 5, "stopped"), i(.node, "node/pve", nil, "online"), i(.machine, "qemu/5", nil), i(.machine, "qemu/5", -1), i(.machine, "vm/vm-12", nil, esxi: true), i(.node, "node/ha-host", nil, "online", esxi: true)] {
            XCTAssertNil(x.restartCommand(user: "root"), x.id)
        }
    }

    func testTheHostItRunsOn() {
        func h(_ name: String, _ host: String) -> HostList.Host { .init(id: name + host, name: name, detail: "", tunnelUp: nil, server: Tunnel(name: name, host: host, port: 22, user: "root", keyPath: "", forwards: [])) }
        func n(_ name: String) -> ProxmoxReading.Item { .init(kind: .node, id: "node/" + name, name: name, node: name, status: "online") }
        let one = ProxmoxReading(items: [n("pve")]), two = ProxmoxReading(items: [n("pve"), n("pve-2")])
        XCTAssertEqual(one.host(ofNode: "pve", at: "10.0.0.1", in: [h("PVE", "10.0.0.9"), h("other", "10.0.0.1")])?.name, "PVE")
        XCTAssertEqual(one.host(ofNode: "pve", at: "10.0.0.1", in: [h("lab", "10.0.0.1")])?.name, "lab")
        XCTAssertNil(two.host(ofNode: "pve", at: "10.0.0.1", in: [h("lab", "10.0.0.1")]), "the address may be the other node's")
        XCTAssertNil(one.host(ofNode: "gone", at: "10.0.0.1", in: [h("lab", "10.0.0.1")]))
    }

    func testProxmoxTraffic() throws {
        let d = Data(#"{"data":[{"time":60},{"time":120,"netin":1000,"netout":10.5},{"time":240,"netin":5000.5,"netout":-1},{"time":180,"netout":20},{"time":300}]}"#.utf8)
        let t = try XCTUnwrap(Proxmox.traffic(d))
        XCTAssertEqual(t.points, [.init(into: 1000, out: 10.5), .init(into: 0, out: 20), .init(into: 5000.5, out: 0)])
        XCTAssertEqual([t.span, t.topInto, t.topOut, t.top], [120, 5000.5, 20, 5000.5])
        XCTAssertEqual(Wording.trafficStart(t), "2 min ago")
        for s in ["", "{}", #"{"data":[]}"#, #"{"data":[{"time":1}]}"#, #"{"data":[{"time":1,"netin":1}]}"#] { XCTAssertNil(Proxmox.traffic(Data(s.utf8)), s) }
        XCTAssertEqual([0, 100, 125_000, 1_187_500, 11_875_000, 124_999_999, 1_250_000_000].map(Wording.bits), ["0 bit/s", "800 bit/s", "1.0 Mbit/s", "9.5 Mbit/s", "95 Mbit/s", "1.0 Gbit/s", "10 Gbit/s"])
    }

    /// Its agent starts after the machine, so it is asked again soon then.
    func testAskedAgainSoonerAfterAStart() {
        let now = Date(timeIntervalSince1970: 1_000_000), ask = Proxmox.Ask.addresses(node: "pve", vm: 1)
        func r(_ up: Double) -> ProxmoxReading { .init(items: [.init(kind: .machine, id: "qemu/1", name: "a", node: "pve", number: 1, status: "running", uptime: up)]) }
        func asks(_ x: ProxmoxExtras, _ up: Double, _ s: Double) -> Bool { var x = x; return x.due(r(up), now: now.addingTimeInterval(s)).contains { $0.ask == ask } }
        var x = ProxmoxExtras()
        _ = x.due(r(5), now: now)
        x.got(nil, ask, id: "qemu/1", now: now)
        XCTAssertFalse(asks(x, 100, 100))
        XCTAssertTrue(asks(x, 130, 125))
        XCTAssertFalse(asks(x, 5_000, 125))
        x.got(Data(#"{"data":{"result":[{"name":"eth0","ip-addresses":[{"ip-address":"10.0.0.7"}]}]}}"#.utf8), ask, id: "qemu/1", now: now)
        XCTAssertFalse(asks(x, 130, 125), "it answered")
        XCTAssertEqual(x.added(to: r(130)).items[0].addresses, [.init(ip: "10.0.0.7", on: "eth0")])
    }
}
