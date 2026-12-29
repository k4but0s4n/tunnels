import XCTest
@testable import TunnelsCore

final class SessionCheckTests: XCTestCase {
    /// Runs the script with a made-up list of processes. "ME" is the script's
    /// own process, whatever its number is.
    private func look(_ table: String, ps: Bool = true) throws -> [String?]? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ps-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try table.write(to: dir.appendingPathComponent("table"), atomically: true, encoding: .utf8)
        // The script's shell is an ancestor of this one, not always its parent.
        let fake = dir.appendingPathComponent("ps")
        try (ps ? "#!/bin/sh\nsed \"s/ME/$ME/g\" '\(dir.path)/table'\n" : "#!/bin/sh\necho 'ps: unknown option' >&2\nexit 1\n").write(to: fake, atomically: true, encoding: .utf8)
        chmod(fake.path, 0o755)
        let p = Process(), out = Pipe(), input = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.environment = ["PATH": dir.path + ":/usr/bin:/bin"]
        p.standardInput = input
        p.standardOutput = out
        try p.run()
        input.fileHandleForWriting.write(Data(("ME=$$; export ME\necho Welcome\n" + SessionCheck.script).utf8))
        try input.fileHandleForWriting.close()
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return SessionCheck.parse(String(decoding: d, as: UTF8.self))
    }

    /// pid, parent, group, the terminal's front group, terminal, name
    private let base = """
        1     0     1    -1 ?        systemd
      700     1   700    -1 ?        sshd
      800   700   800    -1 ?        sshd-session
      801   800   800    -1 ?        sshd-session
      ME    801   ME     -1 ?        sh

    """

    func testOnlyTheConnectionsOwnSessions() throws {
        let t = base + """
          810   801   810   810 pts/0    bash
          820   801   820   825 pts/1    zsh
          825   820   825   825 pts/1    apt-get
          826   825   825   825 pts/1    dpkg
          900   700   900    -1 ?        sshd-session
          901   900   900    -1 ?        sshd-session
          910   901   910   915 pts/7    bash
          915   910   915   915 pts/7    secret-job
        """
        let a = try XCTUnwrap(look(t))
        XCTAssertEqual(a.count, 2, "another login of the same person isn't in it")
        XCTAssertEqual(a.compactMap { $0 }, ["apt-get"])
        XCTAssertEqual(try look(base), [])
    }

    func testWhatItIsCalledElsewhere() throws {
        // macOS says the whole path and "??", FreeBSD "-"; root has one sshd.
        let mac = """
            1     0     1     0 ??       /sbin/launchd
          800     1   800     0 ??       /usr/libexec/sshd-session
          ME    800   ME      0 ??       sh
          810   800   810   830 ttys001  -zsh
          830   810   830   830 ttys001  /usr/bin/make
          840   800   840     0 -        sftp-server
        """
        XCTAssertEqual(try look(mac), ["make"])
        XCTAssertEqual(try look(mac.replacingOccurrences(of: "/usr/libexec/sshd-session", with: "dropbear")), ["make"])
        XCTAssertNil(try look(mac.replacingOccurrences(of: "/usr/libexec/sshd-session", with: "other")), "no sshd above it")
        XCTAssertNil(try look("", ps: false))
    }

    func testAnswersAreNotTrusted() {
        XCTAssertEqual(SessionCheck.parse("Hello\nsessions\nidle\nbusy vim\nbusy\nend\n"), [nil, "vim", ""])
        XCTAssertEqual(SessionCheck.parse("sessions\nbusy $(reboot)\nbusy \u{1B}[31mx\nbusy a b\nbusy -bash\nbusy \(String(repeating: "x", count: 25))\nend"), ["", "", "", "bash", ""])
        for bad in ["", "end", "sessions", "sessions\nidle", "sessions\nnothing runs\nend", "idle\nend", "sessions\n" + String(repeating: "idle\n", count: 41) + "end"] { XCTAssertNil(SessionCheck.parse(bad), bad) }
    }

    private typealias S = SessionCheck.Session
    private let now = Date(timeIntervalSince1970: 1_000_000)

    func testTheVerdict() {
        let l = [S(name: "pve-mac1", hasMarks: true, runningSince: now.addingTimeInterval(-240), connection: "a"),
                 S(name: "pve", connection: "b"), S(name: "pve-mac2", hasMarks: true, connection: "c"), S(name: "pve-mac3", connection: "d"),
                 S(name: "off", isUp: false, connection: "e"), S(name: "qwen3", kept: "tmux", connection: "f"), S(name: "vim-host", isFull: true, connection: "g"), S(name: "x", connection: nil)]
        XCTAssertEqual(SessionCheck.connections(l), ["b", "d"], "only those that can't be told here")
        let v = SessionCheck.verdict(l, answers: ["b": ["apt-get"], "d": [nil]], now: now)
        XCTAssertEqual(v.running, ["pve-mac1 (4 min)", "pve (apt-get)", "vim-host"])
        XCTAssertEqual(v.unknown, ["x"])
        XCTAssertEqual(v.kept, ["tmux": ["qwen3"]])
        // No answer is never "nothing runs".
        XCTAssertEqual(SessionCheck.verdict([l[1]], answers: [:], now: now).unknown, ["pve"])
        XCTAssertEqual(SessionCheck.verdict([l[1]], answers: ["b": []], now: now).unknown, ["pve"])
        XCTAssertTrue(SessionCheck.verdict([l[3]], answers: ["d": [nil]], now: now).isFine)
        // Two sessions over one connection, one of them busy.
        XCTAssertEqual(SessionCheck.verdict([l[1], l[1]], answers: ["b": [nil, "make"]], now: now).running, ["a session on pve (make)"])
        XCTAssertEqual(SessionCheck.verdict([l[1], l[1]], answers: ["b": ["", ""]], now: now).running, ["pve"])
    }

    func testTheQuestion() {
        XCTAssertNil(Wording.closing(4, of: "Home lab", .init(kept: ["tmux": ["a"]])), "nothing is lost")
        let q = Wording.closing(4, of: "Home lab", .init(running: ["pve-mac1 (4 min)", "pve"], unknown: ["nas"], kept: ["tmux": ["qwen3"]]), pausing: ["Grafana"], staying: 1)
        XCTAssertEqual(q?.title, "Close all of “Home lab”?")
        XCTAssertEqual(q?.body, "A command is still running in pve-mac1 (4 min) and pve. It ends when you close them. Tunnels can’t tell whether something runs in nas. What runs in qwen3 goes on there, in tmux.\n\nGrafana pauses. 1 tunnel stays up: another session goes over it.")
        XCTAssertEqual(q?.button, "Close all")
        XCTAssertEqual(Wording.closing(1, of: nil, .init(running: ["pve"]))?.title, "Close this session?")
        XCTAssertEqual(Wording.closing(4, of: nil, .init(running: ["pve"]))?.title, "Close all 4 sessions?")
        XCTAssertNotNil(Wording.closing(0, of: "Home lab", .init(), pausing: ["Grafana"]))
    }

    func testMarksAreKnown() {
        var w = SessionWatch()
        XCTAssertFalse(w.hasMarks)
        _ = w.take(.attention, at: now, watching: true, settings: .init())
        XCTAssertFalse(w.hasMarks, "a program that rings isn't a shell with marks")
        _ = w.take(.prompt, at: now, watching: true, settings: .init())
        XCTAssertTrue(w.hasMarks)
        w.ended()
        XCTAssertFalse(w.hasMarks)
    }
}
