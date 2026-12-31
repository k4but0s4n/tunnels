import XCTest
@testable import TunnelsCore

final class TunnelTableTests: XCTestCase {
    private func tunnel(_ name: String, _ host: String, _ f: [Forward]) -> Tunnel {
        Tunnel(name: name, host: host, port: 22, user: "me", keyPath: "/k", forwards: f)
    }

    func testAPortIsCalledByWhatItIs() {
        XCTAssertEqual(Wording.portName(.local(8022, to: "localhost", 22)), "SSH")
        XCTAssertEqual(Wording.portName(.local(8053, to: "localhost", 53)), "DNS")
        XCTAssertEqual(Wording.portName(.local(5433, to: "localhost", 5432)), "PostgreSQL")
        XCTAssertEqual(Wording.portName(.local(9443, to: "localhost", 9443)), "Port 9443")
        var f = Forward.local(3000, to: "localhost", 3000)
        f.service = "node"
        XCTAssertEqual(Wording.portName(f), "node")
        f.container = "grafana-1"
        XCTAssertEqual(Wording.portName(f), "grafana-1")
        f.label = "Grafana"
        XCTAssertEqual(Wording.portName(f), "Grafana", "its own name wins")
        XCTAssertEqual(Wording.portName(Forward(kind: .dynamic, listenPort: 1080)), "SOCKS proxy")
        XCTAssertEqual(Wording.portName(Forward(kind: .local, listenPort: 2375, targetSocket: "/var/run/docker.sock")), "docker.sock")
    }

    func testBothEndsOfAPort() {
        let here = Forward.local(8022, to: "localhost", 22), far = Forward.local(8080, to: "10.0.0.5", 80)
        XCTAssertEqual([Wording.portHere(here), Wording.portThere(here)], ["localhost:8022", "Port 22"])
        XCTAssertEqual(Wording.portThere(far), "10.0.0.5:80")
        var back = Forward(kind: .remote, listenPort: 8080, targetHost: "localhost", targetPort: 3000)
        XCTAssertEqual([Wording.portHere(back), Wording.portThere(back)], ["localhost:3000", "Port 8080"])
        XCTAssertEqual(Wording.portUsers(back), "Only the server")
        back.bindAddress = "0.0.0.0"
        XCTAssertEqual(Wording.portUsers(back), "Who can reach the server")
        back.publicURL = "https://demo.example.net"
        XCTAssertEqual(Wording.portUsers(back), "Anyone with its link")
        XCTAssertTrue(Wording.portUsers(here).hasPrefix("Only this"))
        XCTAssertNil(Wording.portUse(nil))
        XCTAssertEqual([0, 1, 2].map { Wording.portUse($0) }, ["Not now", "1 connection", "2 connections"])
    }

    func testTheCells() {
        let one = tunnel("db", "db-1", [.local(3306, to: "localhost", 3306)]), two = tunnel("way-test", "omarchy", [.local(8022, to: "localhost", 22), .local(8053, to: "localhost", 53)])
        XCTAssertEqual(Wording.portsCell(one).line, "localhost:3306")
        XCTAssertEqual(Wording.portsCell(one).under, "MySQL")
        XCTAssertEqual(Wording.portsCell(two).line, "2 ports")
        XCTAssertEqual(Wording.portsCell(two).under, "SSH, DNS")
        XCTAssertEqual([Wording.dropsCell(0, known: false), Wording.dropsCell(0, known: true), Wording.dropsCell(1, known: true)], ["No history", "No drops", "1 drop"])
        XCTAssertEqual(Wording.tunnelsLine(1, up: 0), "1 tunnel, 0 up")
    }

    func testTheSearchFindsATunnelByItsPorts() {
        let t = tunnel("way-test", "omarchy", [.local(8022, to: "localhost", 22), .local(8053, to: "localhost", 53)])
        func fits(_ s: String) -> Bool { TunnelFilter(text: s).matches(t, group: "Home lab", state: .up) }
        XCTAssertTrue(["way", "OMARCHY", "home lab", "ssh", "8053", "omarchy dns", " "].allSatisfy(fits))
        XCTAssertFalse(fits("grafana"))
        XCTAssertTrue(TunnelFilter(text: "omarchy dns").findsPort(in: t, group: "Home lab"))
        XCTAssertFalse(TunnelFilter(text: "omarchy").findsPort(in: t, group: "Home lab"), "about the tunnel: its row stays as it is")
        XCTAssertFalse(TunnelFilter().findsPort(in: t, group: "Home lab"))
    }

    func testTheFilter() {
        let t = tunnel("db", "db-1", [.local(3306, to: "localhost", 3306)])
        var f = TunnelFilter()
        XCTAssertFalse(f.isOn)
        f.toggle(.paused)
        XCTAssertTrue(f.isOn)
        XCTAssertFalse(f.matches(t, group: "Work", state: .up))
        XCTAssertTrue(f.matches(t, group: "Work", state: .paused))
        f.toggle(group: "WORK")
        XCTAssertEqual(f.count, 2)
        XCTAssertFalse(f.matches(t, group: "Home", state: .paused))
        XCTAssertEqual(f.kept(in: ["Home"]).count, 1, "a group that is gone doesn't empty the page")
        XCTAssertEqual([TunnelFilter.state(of: .paused), TunnelFilter.state(of: .connecting), TunnelFilter.state(of: .up(since: Date()))], [.paused, .down, .up])
    }
}
