import XCTest
@testable import TunnelsCore

/// "Explain this" for a computer under Connect, and for a pairing that failed.
final class AIConnectTests: XCTestCase {
    let home = LocalNetwork(interface: "en0", address: "192.168.1.31"), office = LocalNetwork(interface: "en0", address: "10.40.20.31")
    let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEXAMPLE"
    func studio() -> ConnectFile.PairedMac { ConnectFile.PairedMac(id: UUID(), name: "studio", host: "192.168.1.20", port: 8443, hostKey: key, pairedAt: Date(), services: []) }
    func status(_ state: String = "waiting", _ problem: String? = "The other computer did not answer.") -> ConnectStatus {
        var s = ConnectStatus(id: UUID(), name: "studio", address: "192.168.1.20:8443", state: state, status: "", problem: problem, services: [])
        s.log = ["14:51:02 ssh: connect to host 192.168.1.20 port 8443: Operation timed out", "14:52:12 ssh: connect to host 192.168.1.20 port 8443: Operation timed out"]
        return s
    }
    func report(_ f: AIReport.Facts) -> AIReport { AIReport(f, tunnels: [], environment: AITests.env, home: "/home/sam") }
    func answer(_ buttons: [String]) -> String {
        FakeWeb.json(["title": "On another network", "cause": "Nothing answers at server-1.", "evidence": "connect to host server-1 port 8443: Operation timed out",
                      "steps": buttons.map { ["text": "Do this.", "button": $0, "command": "systemctl status ssh"] }])
    }

    func testNetworks() {
        XCTAssertEqual(LocalNetwork.has("192.168.1.20", [home]), true)
        XCTAssertEqual(LocalNetwork.has("192.168.1.20", [office]), false)
        XCTAssertEqual(LocalNetwork.has("100.80.1.2", [home]), false)
        for h in ["studio.local", "203.0.113.7", "fe80::1", "1.2.3", "192.168.1.999"] { XCTAssertNil(LocalNetwork.has(h, [home]), h) }
    }

    func testTheReportSaysWhatMattersAndNamesNobody() {
        let r = report(AIReport.Facts(status(), studio(), networks: [office]))
        XCTAssertTrue(r.text.contains("Same network: no"), r.text)
        XCTAssertTrue(r.text.contains("port 8443"), r.text)
        XCTAssertTrue(r.text.contains("Operation timed out"), r.text)
        for w in ["studio", "192.168.1.20", "10.40.20.31", "AAAAC3", "Tunnel:", "Server:"] { XCTAssertFalse(r.text.contains(w), w + " in\n" + r.text) }
        XCTAssertTrue(report(AIReport.Facts(status(), studio(), networks: [home])).text.contains("Same network: yes"))
    }

    func testOnlyButtonsForAComputer() throws {
        let r = report(AIReport.Facts(status(), studio(), networks: [office]))
        let a = try AIAnswer.read(answer(["reconnect", "pair", "command", "ports", "edit"]), report: r)
        XCTAssertEqual(a.steps.map(\.action), [.reconnect, .pair, nil, nil, nil])
        XCTAssertTrue(a.steps.allSatisfy { $0.command == nil })
        XCTAssertEqual(a.cause, "Nothing answers at 192.168.1.20.")
        XCTAssertEqual(a.evidenceCount, 2)
        // A tunnel never gets the button for an invitation.
        XCTAssertFalse(AIAnswer.possible(AIReport.Facts(tunnel: Tunnel(name: "a", host: "b", user: "c", keyPath: "", forwards: []), state: .up(since: Date()))).contains(.pair))
    }

    func testWhenThereIsSomethingToExplain() {
        func has(_ s: ConnectStatus) -> Bool { AIReport.Facts(s, studio(), networks: []).hasProblem }
        XCTAssertTrue(has(status()))
        XCTAssertTrue(has(status("failed")))
        XCTAssertFalse(has(status("up")))
        XCTAssertFalse(has(status("paused")))
        XCTAssertFalse(has(status("connecting", nil)))
    }

    func testAPairingThatFailed() throws {
        let f = AIReport.Facts(pairing: .unreachable("Nothing accepts connections there."), host: "10.40.20.8", port: 8443,
                               said: ["ssh: connect to host 10.40.20.8 port 8443: Connection refused"], networks: [office])
        let r = report(f)
        XCTAssertTrue(r.text.contains("Same network: yes"), r.text)
        XCTAssertTrue(r.text.contains("Connection refused"), r.text)
        XCTAssertFalse(r.text.contains("10.40.20.8"), r.text)
        let a = try AIAnswer.read(answer(["reconnect", "pair", "command"]), report: r)
        XCTAssertEqual(a.steps.map(\.action), [nil, nil, nil])
        XCTAssertTrue(AIExplain(r).question().instructions.contains("always \"none\""))
    }

    /// Another key can be an attack: what to do then is never an AI's words.
    func testAnotherKeyGetsOurOwnSteps() throws {
        let p = report(AIReport.Facts(pairing: .notTheReceiver, host: "10.40.20.8", port: 8443, said: [], networks: []))
        var s = status("failed", "It has another key.")
        s.log = ["14:51:02 @@@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @@@", "14:51:02 Host key verification failed."]
        for r in [p, report(AIReport.Facts(s, studio(), networks: []))] {
            let a = try AIAnswer.read(answer(["reconnect"]), report: r)
            XCTAssertFalse(a.steps.contains { $0.text == "Do this." || $0.action != nil }, "\(a.steps)")
            XCTAssertEqual(a.steps.count, 2)
        }
    }
}
