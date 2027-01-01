import XCTest
import Foundation
@testable import TunnelsCore

final class ServerCheckTests: XCTestCase {
    static func said(_ software: String, _ exchange: String, _ offers: String, _ logins: String = "publickey,password") -> String {
        """
        OpenSSH_9.9p2, LibreSSL 3.3.6
        debug1: Connecting to web-1 [192.0.2.7] port 22.
        debug1: Connection established.
        debug1: Remote protocol version 2.0, remote software version \(software)
        debug2: local client KEXINIT proposal
        debug2: KEX algorithms: mlkem768x25519-sha256,curve25519-sha256,ext-info-c
        debug2: peer server KEXINIT proposal
        debug2: KEX algorithms: \(offers),ext-info-s,kex-strict-s-v00@openssh.com
        debug1: kex: algorithm: \(exchange)
        debug1: Server host key: ssh-ed25519 SHA256:7pUZl9/1vYjakYVHLQW7lODPmNzOmDDUPbPojCcj7QU
        Authentications that can continue: none
        debug1: Authentications that can continue: \(logins)
        nobody@web-1: Permission denied (\(logins)).
        """
    }
    func got(_ software: String, _ exchange: String, _ offers: String, _ logins: String = "publickey,password") throws -> ServerCheck {
        try ServerCheck.parse(Self.said(software, exchange, offers, logins)).get()
    }

    func testReadsWhatAServerSays() throws {
        var c = try got("OpenSSH_10.0p2 Debian-7", "mlkem768x25519-sha256", "mlkem768x25519-sha256,sntrup761x25519-sha512,curve25519-sha256")
        XCTAssertEqual([c.encryption, c.best], [.standard, .standard])
        XCTAssertEqual(KeyExchange.words(c.exchange), "ML-KEM-768 with X25519")
        XCTAssertEqual(c.software.name, "OpenSSH 10.0")
        XCTAssertEqual(c.software.system, .debian(13))
        XCTAssertEqual(c.offers.count, 3)
        XCTAssertEqual([c.hostKey, c.fingerprint], ["ssh-ed25519", "SHA256:7pUZl9/1vYjakYVHLQW7lODPmNzOmDDUPbPojCcj7QU"])
        XCTAssertTrue(c.takesPasswords && c.takesKeys)
        XCTAssertEqual(ServerRemedy.ways(c), [])

        c = try got("OpenSSH_10.2", "mlkem768x25519-sha256", "mlkem768x25519-sha256", "publickey")
        XCTAssertFalse(c.takesPasswords)
        XCTAssertNil(c.software.system)
        // Most systems ask for the password this way.
        XCTAssertTrue(try got("OpenSSH_10.2", "x", "x", "publickey,keyboard-interactive").takesPasswords)
    }

    func testWhatToDoAboutAnOldOne() throws {
        var c = try got("OpenSSH_8.4p1 Debian-5+deb11u3", "curve25519-sha256", "curve25519-sha256,ecdh-sha2-nistp256")
        XCTAssertEqual(c.encryption, .classical)
        XCTAssertEqual(ServerRemedy.ways(c, newer: ["bastion"]), [.upgradeSystem(from: "Debian 11", to: "Debian 13", through: "Debian 12", ssh: "OpenSSH 10.0"), .through("bastion"), .vpn])
        // Post-quantum, but not as NIST has it.
        c = try got("OpenSSH_9.6p1 Ubuntu-3ubuntu13.20", "sntrup761x25519-sha512@openssh.com", "sntrup761x25519-sha512@openssh.com,curve25519-sha256")
        XCTAssertEqual(c.encryption, .other)
        XCTAssertEqual(ServerRemedy.ways(c).first, .upgradeSystem(from: "Ubuntu 24.04", to: "Ubuntu 26.04", through: nil, ssh: "OpenSSH 10.2"))
        // The server can, and this computer can't.
        c = try got("OpenSSH_10.0", "curve25519-sha256", "mlkem768x25519-sha256,curve25519-sha256")
        XCTAssertTrue(c.heldBackHere)
        XCTAssertEqual(ServerRemedy.ways(c), [.updateHere])
        XCTAssertEqual(ServerRemedy.ways(try got("OpenSSH_9.9", "curve25519-sha256", "curve25519-sha256")).first, .setting)
        XCTAssertEqual(ServerRemedy.ways(try got("dropbear_2022.83", "curve25519-sha256", "curve25519-sha256")).first, .updateSSH)
        XCTAssertEqual(ServerSoftware("dropbear_2022.83").name, "Dropbear 2022.83")
        XCTAssertEqual(ServerSoftware("OpenSSH_9.2p1 Raspbian-2+deb12u5").system, .raspberryPi(12))
        XCTAssertNil(ServerSoftware("OpenSSH_9.0p1 Ubuntu-1ubuntu7").system)
    }

    func testWhenNothingCanBeSeen() {
        func problem(_ s: String) -> ServerCheck.Problem? { if case .failure(let p) = ServerCheck.parse(s) { return p }; return nil }
        XCTAssertEqual(problem("ssh: connect to host web-1 port 22: Connection refused\n"), .unreachable)
        XCTAssertEqual(problem("debug1: Connection established.\nkex_exchange_identification: Connection closed by remote host\n"), .closed)
        XCTAssertEqual(problem("debug1: Connection established.\nkex_exchange_identification: banner line contains invalid characters\n"), .notSSH)
        XCTAssertEqual(problem("debug1: Connection established.\ndebug1: Remote protocol version 2.0, remote software version OpenSSH_5.3\nUnable to negotiate with 192.0.2.7 port 22: no matching key exchange method found. Their offer: diffie-hellman-group1-sha1\n"), .tooOld)
        // A name can't become an option, and nothing of this computer is offered.
        XCTAssertEqual(ServerCheck.run(host: "-oProxyCommand=x", port: 22, user: "a"), .failure(.unreachable))
        let a = ServerCheck.arguments(host: "web-1", port: 22, user: "ops", timeout: 8).joined(separator: " ")
        for want in ["-F none", "PreferredAuthentications=none", "PubkeyAuthentication=no", "IdentityAgent=none", "UserKnownHostsFile=/dev/null", "-l ops -- web-1"] { XCTAssertTrue(a.contains(want), want) }
    }
}
