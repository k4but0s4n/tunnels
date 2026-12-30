import XCTest
@testable import TunnelsCore

final class ServerFilterTests: XCTestCase {
    private let all: [ServerFilter.Entry] = [
        .init(name: "web-1", also: ["web-1.example.com", "deploy", "prod", "Ubuntu 24.04"], group: "Work", kind: .server, states: [.on]),
        .init(name: "db-staging", also: ["192.168.1.20", "Debian 13"], group: "Work", kind: .server, states: [.on, .warns]),
        .init(name: "legacy", also: ["10.0.0.9"], group: "No group", kind: .server, states: [.unread]),
        .init(name: "pve-2", also: ["Proxmox"], group: "Proxmox", kind: .node, states: [.on]),
        .init(name: "elastic", also: ["pve", "VM 102", "Debian 13"], group: "On pve", kind: .machine, states: [.on]),
        .init(name: "windows-build", also: ["pve-2", "VM 114"], group: "On pve-2", kind: .machine, states: [.off]),
    ]
    private func names(_ f: ServerFilter) -> [String] { all.filter(f.matches).map(\.name) }

    func testTypingFindsByNameAddressTagNodeNumberAndSystem() {
        XCTAssertFalse(ServerFilter(text: "  ").isOn)
        XCTAssertEqual(names(ServerFilter(text: "  ")).count, all.count)
        XCTAssertEqual(names(ServerFilter(text: "WEB")), ["web-1"])
        XCTAssertEqual(names(ServerFilter(text: "192.168")), ["db-staging"])
        XCTAssertEqual(names(ServerFilter(text: "prod")), ["web-1"])
        XCTAssertEqual(names(ServerFilter(text: "vm 102")), ["elastic"])
        XCTAssertEqual(names(ServerFilter(text: "debian 13")), ["db-staging", "elastic"])
        XCTAssertEqual(names(ServerFilter(text: "work debian")), ["db-staging"], "every word has to fit")
        XCTAssertEqual(names(ServerFilter(text: "nothing here")), [])
    }

    func testBoxes() {
        XCTAssertEqual(names(ServerFilter(states: [.warns])), ["db-staging"])
        XCTAssertEqual(names(ServerFilter(states: [.off, .unread])), ["legacy", "windows-build"], "any of them")
        XCTAssertEqual(names(ServerFilter(states: [.on], kinds: [.machine])), ["elastic"], "of each part one")
        XCTAssertEqual(names(ServerFilter(text: "pve", groups: ["ON PVE"])), ["elastic"])
        var f = ServerFilter(states: [.on], groups: ["Work", "Gone"])
        XCTAssertEqual(f.count, 3)
        f = f.kept(in: all.map(\.group))
        XCTAssertEqual(f.count, 2, "a group that is gone can't empty the page")
        f.toggle(group: "work"); f.toggle(.on)
        XCTAssertFalse(f.isOn)
    }
}
