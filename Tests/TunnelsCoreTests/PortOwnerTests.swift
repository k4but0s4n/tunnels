import XCTest
@testable import TunnelsCore

final class PortOwnerTests: XCTestCase {
    func testReadsListeningInodesFromProcNetTCP() {
        let tcp = """
          sl  local_address rem_address   st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
           0: 0100007F:1F90 00000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 41234 1 0000000000000000 100 0 0 10 0
           1: 0100007F:1F90 0100007F:D431 01 00000000:00000000 00:00000000 00000000  1000        0 55555 1 0000000000000000 20 4 30 10 -1
           2: 00000000:0016 00000000:0000 0A 00000000:00000000 00:00000000 00000000     0        0 999 1 0000000000000000 100 0 0 10 0
        """
        let tcp6 = """
          sl  local_address                         remote_address                        st tx_queue rx_queue tr tm->when retrnsmt   uid  timeout inode
           0: 00000000000000000000000001000000:1F90 00000000000000000000000000000000:0000 0A 00000000:00000000 00:00000000 00000000  1000        0 41299 1 0000000000000000 100 0 0 10 0
        """
        // 0x1F90 = 8080. The established connection (st 01) is not a listener.
        XCTAssertEqual(PortOwner.listeningInodes(port: 8080, tables: [tcp, tcp6]), ["41234", "41299"])
        XCTAssertEqual(PortOwner.listeningInodes(port: 22, tables: [tcp]), ["999"])
        XCTAssertTrue(PortOwner.listeningInodes(port: 9443, tables: [tcp, tcp6]).isEmpty)
    }

    func testParsesLsof() {
        XCTAssertEqual(PortOwner.parseLsof("p4312\ncnode\n"), PortOwner(pid: 4312, name: "node"))
        XCTAssertNil(PortOwner.parseLsof(""))
    }

    func testNextFreePortSkipsTakenAndBusyPorts() {
        let busy: Set<Int> = [8081, 8083]
        XCTAssertEqual(PortOwner.nextFreePort(after: 8080, taken: [8082], isFree: { !busy.contains($0) }), 8084)
        XCTAssertNil(PortOwner.nextFreePort(after: 65535, isFree: { _ in true }))
        XCTAssertNil(PortOwner.nextFreePort(after: 8080, range: 3, isFree: { _ in false }))
    }

    func testWording() {
        XCTAssertEqual(Wording.localPortBusy(8080, owner: PortOwner(pid: 4312, name: "node"), suggestion: 8081),
                       "Local port 8080 is already used by node (process 4312). Quit node, or pick another port, such as 8081.")
        XCTAssertEqual(Wording.localPortBusy(8080, owner: nil, suggestion: nil),
                       "Local port 8080 is already used by another program. Close that program, or pick another port.")
    }

    func testRunTimeFailureNamesTheProgram() {
        let saved = PortOwner.lookup
        defer { PortOwner.lookup = saved }
        PortOwner.lookup = { $0 == 5433 ? PortOwner(pid: 77, name: "postgres") : nil }
        let t = Tunnel(name: "db", host: "h", user: "u", keyPath: "/k", forwards: [.local(5433, 5432)])
        XCTAssertEqual(Wording.problem(.localPortInUse(5433), tunnel: t),
                       "Local port 5433 is already used by postgres (process 77). Quit postgres, or pick another port.")
    }

    #if os(Linux)
    /// The real lookup finds this test process holding a port.
    func testFindsThisProcessOnLinux() throws {
        let l = try ControlLikeListener()
        defer { l.close() }
        let owner = PortOwner.systemLookup(l.port)
        XCTAssertEqual(owner?.pid, getpid())
    }
    #endif
}
