import XCTest
@testable import TunnelsCore

/// Runs the real commands and shells in a home folder of their own.
final class ShellMarksTests: XCTestCase {
    private var home = ""
    override func setUpWithError() throws {
        home = NSTemporaryDirectory() + "marks-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: home) }

    private func path(_ shell: String) -> String? {
        ["/bin/", "/usr/bin/", "/usr/local/bin/", "/opt/homebrew/bin/"].map { $0 + shell }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    private func run(_ exe: String, _ args: [String], shell: String = "/bin/bash", input: String = "") throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.environment = ["HOME": home, "SHELL": shell, "PATH": "/usr/bin:/bin", "TERM": "xterm-256color", "LC_ALL": "C"]
        let i = Pipe(), o = Pipe()
        p.standardInput = i; p.standardOutput = o; p.standardError = o // bash prints its prompts there
        try p.run()
        i.fileHandleForWriting.write(Data(input.utf8))
        try i.fileHandleForWriting.close()
        let d = o.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
    private func file(_ n: String) -> String? { try? String(contentsOfFile: home + "/" + n, encoding: .utf8) }

    func testAddsOnceAndTakesItOutAgain() throws {
        let mine = "export A='x y'\nalias ll='ls -l'"
        for s in ShellMarks.Shell.allCases {
            let rc = String(s.rc.dropFirst(2))
            try mine.write(toFile: home + "/" + rc, atomically: true, encoding: .utf8) // no newline at the end
            for _ in 0..<3 {
                XCTAssertEqual(ShellMarks.answer(try run("/bin/sh", ["-c", ShellMarks.addCommand], shell: "/usr/bin/" + s.rawValue)), .done(s))
            }
            XCTAssertEqual(file(rc), mine + "\n" + s.line + "\n")
            XCTAssertEqual(file(rc + ".before-tunnels"), mine)
            XCTAssertEqual(file(String(s.file.dropFirst(2))), ShellMarks.script(s))
            XCTAssertTrue(ShellMarks.removed(try run("/bin/sh", ["-c", ShellMarks.removeCommand])))
            XCTAssertEqual(file(rc), mine + "\n")
            XCTAssertNil(file(String(s.file.dropFirst(2))))
        }
        XCTAssertTrue(ShellMarks.removed(try run("/bin/sh", ["-c", ShellMarks.removeCommand])))
    }

    func testKeepsALinkedFileALink() throws {
        try "a=1\n".write(toFile: home + "/dot", atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: home + "/.bashrc", withDestinationPath: home + "/dot")
        _ = try run("/bin/sh", ["-c", ShellMarks.addCommand])
        XCTAssertEqual(file("dot"), "a=1\n\n" + ShellMarks.Shell.bash.line + "\n")
        _ = try run("/bin/sh", ["-c", ShellMarks.removeCommand])
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: home + "/.bashrc"))
    }

    func testOtherShellsAreLeftAlone() throws {
        for s in ["/usr/bin/fish", "/bin/sh", "", "bash; touch x", "/x/$(touch y)"] {
            XCTAssertEqual(ShellMarks.answer(try run("/bin/sh", ["-c", ShellMarks.addCommand], shell: s)), .otherShell, s)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home), [])
        XCTAssertEqual(ShellMarks.answer("welcome\n@@tunnels shell rm -rf\n"), .failed)
        XCTAssertEqual(ShellMarks.answer(""), .failed)
    }

    private func signals(_ out: String) -> [SessionSignal] {
        var s = SignalScanner()
        return s.scan(Array(out.utf8)).map(\.signal)
    }

    func testBashSaysWhenACommandEnds() throws {
        guard let bash = path("bash") else { throw XCTSkip("no bash") }
        let v = Int(try run(bash, ["-c", "echo ${BASH_VERSINFO[0]}${BASH_VERSINFO[1]}"]).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        try XCTSkipIf(v < 44, "bash is older than 4.4")
        // With a prompt command and a prompt of the person's own.
        try "PROMPT_COMMAND='seen=$?; echo P$seen'\nPS1='> '\n".write(toFile: home + "/.bashrc", atomically: true, encoding: .utf8)
        _ = try run("/bin/sh", ["-c", ShellMarks.addCommand])
        let out = try run(bash, ["-i"], input: "true\n\n(exit 3)\necho \"[$?]\"\n")
        XCTAssertEqual(signals(out), [.prompt, .started, .ended(0), .prompt, .prompt, .started, .ended(3), .prompt, .started, .ended(0), .prompt])
        XCTAssertTrue(out.contains("P3"), out) // their own still sees the code
        XCTAssertTrue(out.contains("[3]"), out)
    }

    func testBashWithSeveralPromptCommands() throws {
        guard let bash = path("bash") else { throw XCTSkip("no bash") }
        let v = Int(try run(bash, ["-c", "echo ${BASH_VERSINFO[0]}${BASH_VERSINFO[1]}"]).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        try XCTSkipIf(v < 51, "bash is older than 5.1")
        try "PROMPT_COMMAND=('echo one' 'echo two;')\n".write(toFile: home + "/.bashrc", atomically: true, encoding: .utf8)
        _ = try run("/bin/sh", ["-c", ShellMarks.addCommand])
        let out = try run(bash, ["-i"], input: "false\n")
        XCTAssertEqual(signals(out), [.prompt, .started, .ended(1), .prompt])
        XCTAssertTrue(out.contains("one") && out.contains("two"))
    }

    func testZshSaysWhenACommandEnds() throws {
        guard let zsh = path("zsh") else { throw XCTSkip("no zsh") }
        try "PS1='> '\nprecmd() { echo P$? }\n".write(toFile: home + "/.zshrc", atomically: true, encoding: .utf8)
        _ = try run("/bin/sh", ["-c", ShellMarks.addCommand], shell: zsh)
        let out = try run(zsh, ["-i"], input: "true\n\n(exit 3)\n")
        XCTAssertEqual(signals(out), [.prompt, .started, .ended(0), .prompt, .prompt, .started, .ended(3), .prompt])
        XCTAssertTrue(out.contains("P3"), out)
    }

    /// Also when a login file reads the shell's own file, or exports all it sets.
    func testANewShellIsQuietOnceItIsTakenOut() throws {
        for (shell, login) in [("zsh", ".zprofile"), ("bash", ".bash_profile")] {
            guard let exe = path(shell) else { continue }
            try "set -a\nPS1='> '\n".write(toFile: home + "/.\(shell)rc", atomically: true, encoding: .utf8)
            try ". ~/.\(shell)rc\n".write(toFile: home + "/" + login, atomically: true, encoding: .utf8)
            _ = try run("/bin/sh", ["-c", ShellMarks.addCommand], shell: exe)
            if shell == "zsh" { XCTAssertFalse(signals(try run(exe, ["-l", "-i"], input: "true\n")).isEmpty) }
            XCTAssertTrue(ShellMarks.removed(try run("/bin/sh", ["-c", ShellMarks.removeCommand], shell: exe)))
            for args in [["-i"], ["-l", "-i"]] {
                let out = try run(exe, args, input: "true\n")
                XCTAssertEqual(signals(out), [], "\(shell) \(args)")
                XCTAssertFalse(out.contains("tunnels"), out)
            }
        }
    }

    func testAScriptIsNotTouchedByIt() throws {
        _ = try run("/bin/sh", ["-c", ShellMarks.addCommand])
        XCTAssertEqual(try run("/bin/bash", ["-c", ". ~/.bashrc; echo hi"]), "hi\n")
    }

    /// The script is `sh`'s input, so the login shell never reads it.
    func testWorksWhenTheLoginShellIsAnotherKind() throws {
        guard let tcsh = path("tcsh") else { throw XCTSkip("no tcsh") }
        XCTAssertEqual(ShellMarks.answer(try run(tcsh, ["-f", "-c", "sh"], shell: tcsh, input: ShellMarks.addCommand)), .otherShell)
        XCTAssertNil(file(".tcshrc"))
        XCTAssertEqual(ShellMarks.answer(try run(tcsh, ["-f", "-c", "sh"], shell: "/bin/zsh", input: ShellMarks.addCommand)), .done(.zsh))
        XCTAssertEqual(file(".config/tunnels/shell.zsh"), ShellMarks.script(.zsh))
    }

    func testAskingChangesNothing() throws {
        for s in ShellMarks.Shell.allCases {
            XCTAssertEqual(ShellMarks.answer(try run("/bin/sh", [], shell: "/usr/bin/" + s.rawValue, input: ShellMarks.askCommand)), .done(s))
        }
        XCTAssertEqual(ShellMarks.answer(try run("/bin/sh", [], shell: "/usr/bin/fish", input: ShellMarks.askCommand)), .otherShell)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home), [])
    }
}
