import XCTest
@testable import TunnelsCore

final class RunManyTests: XCTestCase {
    private let old = RunAnswer(text: "OpenSSL 1.1.1n  15 Mar 2022"), new = RunAnswer(text: "OpenSSL 3.0.13 30 Jan 2024")

    func testWhatOnlyReads() {
        for c in ["openssl version", "uptime", "df -h", "nginx -v", "docker ps", "git --version", "cat /etc/os-release"] { XCTAssertEqual(RunRisk(c), .onlyReads, c) }
        for c in ["sudo df -h", "rm x", "reboot", "openssl version; rm x", "openssl version extra", "node -e", "bash -v", "uptime\nrm x", "echo $(rm x)", "df > x", "unknown --version", "docker restart web",
                  "sudo reboot", "ls & reboot", "python -v", "find / -delete"] { XCTAssertEqual(RunRisk(c), .couldChange, c) }
    }

    func testOneAfterAnotherAndTheOddOneOnTop() throws {
        var l = try XCTUnwrap(RunList(command: " openssl version ", count: 6))
        XCTAssertEqual(l.command, "openssl version")
        for a in [new, new, old, new, new] {
            let i = try XCTUnwrap(l.next())
            XCTAssertNil(l.next(), "one at a time")
            l.got(a, from: i)
        }
        let i = try XCTUnwrap(l.next())
        l.got(RunAnswer(text: nil, code: 255, took: 15, problem: "No answer: the server timed out"), from: i)
        XCTAssertTrue(l.isDone)
        XCTAssertNil(l.pause, "it was the last")
        XCTAssertEqual(l.compared.different, [2])
        XCTAssertEqual(l.order, [2, 0, 1, 3, 4, 5])
        XCTAssertEqual(Wording.runTitle(l).title, "1 is different")
        XCTAssertEqual(Wording.runTitle(l).text, "4 the same, 1 did not answer")
        let names = ["web-1", "db-staging", "legacy-erp", "metrics-1", "cache-1", "media-1"], d = try XCTUnwrap(Wording.runDifference(l, names: names))
        XCTAssertEqual(d.name + d.text, "legacy-erp has OpenSSL 1.1.1n. The other four have 3.0.13.")
        XCTAssertTrue(Wording.runText(l, names: names).hasPrefix("$ openssl version\n\nweb-1 (0.0 s)\n  OpenSSL 3.0.13"))
    }

    /// Something that could change a server: one first, then the person.
    func testAChangeWaitsAfterTheFirst() throws {
        var l = try XCTUnwrap(RunList(command: "sudo reboot", count: 3))
        l.got(RunAnswer(text: "ok"), from: try XCTUnwrap(l.next()))
        XCTAssertEqual(l.pause, .first)
        XCTAssertNil(l.next())
        l.goOn()
        l.got(RunAnswer(text: "no", code: 1), from: try XCTUnwrap(l.next()))
        XCTAssertEqual(l.pause, .failed(1), "a code that isn't 0 stops a change")
        XCTAssertNil(l.next())
        l.goOn()
        l.got(RunAnswer(text: "ok"), from: try XCTUnwrap(l.next()))
        XCTAssertTrue(l.isDone)
    }

    /// The first one failing is not a go-ahead for the rest.
    func testAChangeThatFailsFirstStillWaitsAfterOneWorked() throws {
        var l = try XCTUnwrap(RunList(command: "reboot", count: 3))
        l.got(RunAnswer(text: nil, code: -1, problem: "x"), from: try XCTUnwrap(l.next()))
        l.goOn()
        l.got(RunAnswer(text: "ok"), from: try XCTUnwrap(l.next()))
        XCTAssertEqual(l.pause, .first)
    }

    func testAFailureStopsItAndNothingIsTriedAgain() throws {
        var l = try XCTUnwrap(RunList(command: "uptime", count: 3))
        l.got(RunAnswer(text: nil, code: -1, problem: "No answer"), from: try XCTUnwrap(l.next()))
        XCTAssertEqual(l.pause, .failed(0))
        XCTAssertNil(l.next())
        l.goOn()
        XCTAssertEqual(l.next(), 1, "not the first again")
        l.stop()
        l.got(RunAnswer(text: "up", code: 1), from: 1)
        XCTAssertNil(l.next())
        XCTAssertEqual(l.pause, .stopped)
        XCTAssertTrue(l.again(0))
        l.got(RunAnswer(text: "up"), from: 0)
        XCTAssertFalse(l.again(0))
        XCTAssertEqual(l.pause, .stopped)
        XCTAssertNil(RunList(command: "", count: 1))
        XCTAssertNil(RunList(command: "ls\u{202E}", count: 1))
        XCTAssertNil(RunList(command: "ls", count: RunList.most + 1))
    }

    func testNobodyIsOddWhenAllDiffer() throws {
        var l = try XCTUnwrap(RunList(command: "uptime", count: 4))
        for t in ["1", "2", "3", "4"] { l.got(RunAnswer(text: t), from: try XCTUnwrap(l.next())) }
        XCTAssertEqual(l.compared.different, [])
        XCTAssertEqual(Wording.runTitle(l).title, "4 answers")
        var two = try XCTUnwrap(RunList(command: "uptime", count: 4))
        for t in ["1", "1", "2", "2"] { two.got(RunAnswer(text: t), from: try XCTUnwrap(two.next())) }
        XCTAssertEqual(two.compared.different, [], "half and half")
    }

    // MARK: What a server answers

    func testAnAnswerIsOnlyText() {
        let a = RunAnswer.clean(Data("\u{1B}]52;c;aGk=\u{07}\u{1B}[31mred\u{1B}[0m\u{202E}x\r\n10%\r20%\n\n\n".utf8), cut: false)
        XCTAssertEqual(a.text, "red\\u{202E}x\n20%")
        XCTAssertTrue(RunAnswer.clean(Data(String(repeating: "x\n", count: 9000).utf8), cut: false).cut)
        XCTAssertEqual(RunAnswer(text: "").line, "Done, and printed nothing")
    }

    private func fake(_ body: String) throws -> String {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("fake-" + UUID().uuidString)
        try ("#!/bin/sh\n" + body).write(to: u, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: u.path)
        addTeardownBlock { try? FileManager.default.removeItem(at: u) }
        return u.path
    }
    private let t = Tunnel(name: "x", host: "web-1", user: "me", keyPath: "/k", forwards: [])

    func testRunningOne() throws {
        let sh = try fake("exec sh")
        let a = ServerRun().run("echo hi; echo oops >&2; exit 3", .over(arguments: ["secret stays out"]), tunnel: t, ssh: sh, limit: 10)
        XCTAssertEqual(a.text, "hi\noops")
        XCTAssertEqual(a.code, 3)
        XCTAssertNil(a.problem)
        let big = ServerRun().run("yes | head -c 2000000", .over(arguments: []), tunnel: t, ssh: sh, limit: 10)
        XCTAssertTrue(big.cut)
        XCTAssertEqual(big.code, 0)
    }

    func testNoAnswer() throws {
        let dead = try fake("echo 'ssh: connect to host web-1 port 22: Operation timed out' >&2; exit 255")
        XCTAssertEqual(ServerRun().run("uptime", .over(arguments: []), tunnel: t, ssh: dead, limit: 10).problem, "No answer: the server timed out")
        let no = try fake("echo 'me@web-1: Permission denied (publickey).' >&2; exit 255")
        XCTAssertEqual(ServerRun().run("uptime", .over(arguments: []), tunnel: t, ssh: no, limit: 10).problem, "The server refused the login")
        let hangs = try fake("exec sleep 30")
        let a = ServerRun().run("uptime", .over(arguments: []), tunnel: t, ssh: hangs, limit: 0.3)
        XCTAssertTrue(a.problem?.hasPrefix("No answer after") == true)
        XCTAssertLessThan(a.took, 5)
        let r = ServerRun()
        r.stop()
        XCTAssertNotNil(r.run("uptime", .over(arguments: []), tunnel: t, ssh: hangs, limit: 5).problem, "stopped before it began")
    }

    func testCost() {
        XCTAssertEqual(Wording.runCost(servers: 6, logins: 1, done: true), "Here: 1 new login, because five of the six were already connected.")
        XCTAssertEqual(Wording.runTook(0.42), "0.4 s")
        XCTAssertEqual(Wording.runTook(15), "15 s")
    }
}
