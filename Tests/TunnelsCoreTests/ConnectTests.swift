import XCTest
import Foundation
@testable import TunnelsCore

/// Tunnels Connect's settings, invitations and activity, without a receiver.
final class ConnectTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("connect-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    static func key(_ n: UInt8) -> String {
        "ssh-ed25519 " + (Data([0, 0, 0, 11]) + Data("ssh-ed25519".utf8) + Data([0, 0, 0, 32]) + Data(repeating: n, count: 32)).base64EncodedString()
    }

    // MARK: Invitations

    func testAnInvitationSurvivesCopyingAndNothingElse() throws {
        let i = try Invitation(host: "10.0.2.2", port: 8443, hostKey: Self.key(1))
        XCTAssertEqual(try Invitation(text: i.text), i)
        XCTAssertEqual(try Invitation(text: " " + i.text.prefix(40) + "\r\n  " + i.text.dropFirst(40) + "\n"), i)
        for bad in ["", "tunnels1-", "tunnels2-" + i.text.dropFirst(9), String(i.text.dropLast(8)), String(i.text.dropFirst()), i.text + i.text,
                    "tunnels1-" + String(repeating: "A", count: 2000)] {
            XCTAssertThrowsError(try Invitation(text: String(bad)), String(bad))
        }
        XCTAssertNotEqual(try Invitation(host: "a", port: 1, hostKey: Self.key(1)).text, try Invitation(host: "a", port: 1, hostKey: Self.key(1)).text)
    }

    func testAnInvitationCannotCarryAnOption() {
        for host in ["-oProxyCommand=x", "a b", "a;b", "", "a\nb", "$(x)", "a/b", String(repeating: "a", count: 300)] {
            XCTAssertThrowsError(try Invitation(host: host, port: 8443, hostKey: Self.key(1)), host)
        }
        for host in ["10.0.2.2", "fe80::1", "my-mac.local", "192.168.1.20"] {
            XCTAssertNoThrow(try Invitation(host: host, port: 8443, hostKey: Self.key(1)), host)
        }
    }

    func testAnInvitationIsNeverPrinted() throws {
        let i = try Invitation(host: "10.0.2.2", port: 8443, hostKey: Self.key(1))
        var dumped = ""
        dump(i, to: &dumped)
        for t in ["\(i)", String(reflecting: i), dumped, "\([i])", "\(Optional(i) as Any)"] {
            XCTAssertFalse(t.contains(i.token.bytes.base64EncodedString()) || t.contains("tunnels1-") || t.contains("16 bytes"), t)
        }
    }

    // MARK: The file

    func sample() -> ConnectFile {
        var f = ConnectFile()
        f.incoming.on = true
        f.incoming.computers = [.init(id: UUID(), name: "omarchy", key: Self.key(1), fingerprint: "SHA256:x", system: "linux",
                                      pairedAt: Date(timeIntervalSince1970: 1_766_000_000), services: [.init(service: .ssh, localPort: 2223)])]
        f.macs = [.init(id: UUID(), name: "My Mac", host: "10.0.2.2", port: 8443, hostKey: Self.key(2),
                        pairedAt: Date(timeIntervalSince1970: 1_766_000_000), services: [.init(service: .ssh, localPort: 0)])]
        return f
    }
    var store: ConnectStore { ConnectStore(url: dir.appendingPathComponent("connect.json")) }
    func put(_ s: String, mode: Int = 0o600) throws {
        try s.write(to: store.url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: store.url.path)
    }

    func testTheFileIsPrivateAndOffAtFirst() throws {
        XCTAssertFalse(try store.load().incoming.on)
        XCTAssertEqual(try store.load().incoming.listen, "127.0.0.1:8443")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
        let f = sample()
        try store.save(f)
        XCTAssertEqual(try store.load(), f)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int, 0o600)
    }

    func testAWrongFileIsSetAsideAndLetsNobodyIn() throws {
        func changed(_ body: (inout ConnectFile) -> Void) throws -> String {
            var f = sample()
            body(&f)
            let e = JSONEncoder()
            e.dateEncodingStrategy = .iso8601
            return String(decoding: try e.encode(f), as: UTF8.self)
        }
        let bad = [
            "", "{}", "[]", "{\"version\":1}",
            try changed { $0.incoming.computers.append($0.incoming.computers[0]) },
            try changed { $0.incoming.computers[0].key += " x" },
            try changed { $0.incoming.computers[0].key = "* " + $0.incoming.computers[0].key },
            try changed { $0.incoming.computers[0].name = "a\u{1B}[2J" },
            try changed { $0.incoming.computers[0].services[0].localPort = 22 },
            try changed { $0.incoming.computers[0].services[0].localPort = 8443 },
            try changed { $0.incoming.computers[0].services.append($0.incoming.computers[0].services[0]) },
            try changed { $0.incoming.address = "0.0.0.0" },
            try changed { $0.incoming.address = "::" },
            try changed { $0.incoming.address = "::ffff:0.0.0.0" },
            try changed { $0.incoming.address = "localhost" },
            try changed { $0.incoming.port = 443 },
            try changed { $0.macs[0].host = "-oProxyCommand=x" },
            try changed { $0.macs[0].hostKey = "" },
        ]
        for s in bad {
            try put(s)
            XCTAssertThrowsError(try store.load(), s) {
                guard case .broken(let name)? = $0 as? ConnectStore.Problem else { return XCTFail("\($0)") }
                XCTAssertEqual(try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8), s)
            }
            XCTAssertEqual(try store.load(), ConnectFile())
        }
    }

    func testAFileFromANewerVersionOrAnotherUserIsLeftAlone() throws {
        try put("{\"version\":2,\"new\":true}")
        XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? ConnectStore.Problem, .newer) }
        XCTAssertEqual(try String(contentsOf: store.url, encoding: .utf8), "{\"version\":2,\"new\":true}")
        try store.save(sample())
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: store.url.path)
        XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? ConnectStore.Problem, .notPrivate) }
        // A link could lead to a file someone else controls.
        let real = dir.appendingPathComponent("real.json")
        try FileManager.default.moveItem(at: store.url, to: real)
        try FileManager.default.createSymbolicLink(at: store.url, withDestinationURL: real)
        XCTAssertThrowsError(try store.load()) { XCTAssertEqual($0 as? ConnectStore.Problem, .notPrivate) }
    }

    func testAWrongFileIsNeverWritten() {
        var f = sample()
        f.incoming.address = "0.0.0.0"
        XCTAssertThrowsError(try store.save(f))
        f.incoming.everyNetwork = true
        XCTAssertNoThrow(try store.save(f))
    }

    /// The other end may send a line that never ends.
    func testAnEndlessLineIsNotKept() {
        var lines: [String] = []
        let j = OutputJoiner(onLine: { lines.append($0) }, onExit: { _ in })
        for _ in 0..<100 { j.feed(Data(repeating: 0x61, count: 32_768)) }
        XCTAssertEqual(lines.count, 1)
        XCTAssertLessThan(lines[0].count, 300)
        j.feed(Data("rest\nnext\n".utf8))
        XCTAssertEqual(lines.last, "next")
        XCTAssertEqual(lines.count, 2)
    }

    // MARK: Activity

    func testRefusedLoginsCannotPushTheRestOut() {
        var log = ConnectActivityLog(url: dir.appendingPathComponent("a.json"))
        log.add(.init(date: Date(), kind: .approved, computer: "omarchy"))
        for i in 0..<1000 { log.add(.init(date: Date(), kind: .loginRefused, reason: "unknown-key", fingerprint: "\(i)", from: "127.0.0.1")) }
        XCTAssertEqual(log.items.first?.kind, .approved)
        XCTAssertEqual(log.items.count, 1 + ConnectActivityLog.mostRefused)
        for _ in 0..<10 { log.add(.init(date: Date(), kind: .loginRefused, reason: "no-login", from: "127.0.0.1")) }
        XCTAssertEqual(log.items.last?.count, 10)
        for _ in 0..<1000 { log.add(.init(date: Date(), kind: .connected, computer: "a")) }
        XCTAssertEqual(log.items.count, 1 + ConnectActivityLog.mostConnections + ConnectActivityLog.mostRefused)
        XCTAssertEqual(log.items.first?.kind, .approved, "a computer that reconnects pushed it out")
        for _ in 0..<1000 { log.add(.init(date: Date(), kind: .invited)) }
        XCTAssertEqual(log.items.count, ConnectActivityLog.mostOthers + ConnectActivityLog.mostConnections + ConnectActivityLog.mostRefused)
        log.save()
        XCTAssertEqual(ConnectActivityLog(url: log.url).items.count, log.items.count)
    }
}
