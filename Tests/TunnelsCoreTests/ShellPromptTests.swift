import XCTest
@testable import TunnelsCore

final class ShellPromptTests: XCTestCase {
    func testTheLastCommand() {
        let s = "ops@box:~$ docker ps\nlitellm-1 Up $ 2\nops@box:/etc$ cat hosts\n127.0.0.1 localhost\nops@box:~$"
        XCTAssertEqual(ShellPrompt("ops@box:~$ ")?.last(in: s), "cat hosts")
        XCTAssertEqual(ShellPrompt("ops@box:~$ half a comm")?.last(in: s), "cat hosts")
        XCTAssertEqual(ShellPrompt("[root@box ~]# ")?.last(in: "[root@box ~]# ls\nx\n[root@box ~]#"), "ls")
        XCTAssertEqual(ShellPrompt("❯ ")?.last(in: "❯ ls\nx\n❯"), "ls")
        XCTAssertNil(ShellPrompt("ops@box:~$ ")?.last(in: "Welcome\nops@box:~$"))
        XCTAssertNil(ShellPrompt("Password: "))
        XCTAssertNil(ShellPrompt(""))
    }

    func testItWaitsForReturnAndForTheEnd() throws {
        var w = try XCTUnwrap(CommandWatch("docker logs x", line: "ops@box:~$ "))
        XCTAssertFalse(w.ended("ops@box:~$ docker logs x", full: false))
        // Taken out again, and not run.
        XCTAssertFalse(w.ended("ops@box:~$ ", full: false))
        w.pressedReturn("ops@box:~$ ")
        XCTAssertFalse(w.ran, "Return alone")
        w.pressedReturn("ops@box:~$ docker logs x --tail 5")
        XCTAssertTrue(w.ran, "changed first, and run")
        XCTAssertFalse(w.ended("", full: false))
        XCTAssertFalse(w.ended("ops@box:~$ ", full: false))
        XCTAssertFalse(w.ended("more output", full: false), "that was output")
        XCTAssertFalse(w.ended("ops@box:~$ ", full: true))
        XCTAssertFalse(w.ended("ops@box:~$ ", full: false))
        XCTAssertTrue(w.ended("ops@box:~$ ", full: false))
        XCTAssertFalse(w.ended("ops@box:~$ ", full: false), "once")
    }

    func testAnotherFolderIsTheSamePrompt() throws {
        var w = try XCTUnwrap(CommandWatch("cd /etc", line: "ops@box:~$ "))
        w.pressedReturn("ops@box:~$ cd /etc")
        XCTAssertFalse(w.ended("ops@box:/etc$ ", full: false))
        XCTAssertTrue(w.ended("ops@box:/etc$ ", full: false))
    }

    func testItIsOnlyReadWhenItIsTheOneThatRan() throws {
        var w = try XCTUnwrap(CommandWatch("docker rm old", line: "ops@box:~$ "))
        w.pressedReturn("ops@box:~$ ls")
        XCTAssertFalse(w.ran)
        w.pressedReturn("ops@box:~$ sudo docker rm old")
        XCTAssertTrue(w.ran)
    }

    func testTheNextOneMayBeTypedAlready() throws {
        var w = try XCTUnwrap(CommandWatch("make", line: "ops@box:~$ "))
        w.pressedReturn("ops@box:~$ make")
        XCTAssertFalse(w.ended("ops@box:~$ make", full: false))
        XCTAssertFalse(w.ended("ops@box:~$ make", full: false), "the server hasn't answered yet")
        XCTAssertFalse(w.ended("ops@box:~$ ls", full: false))
        XCTAssertTrue(w.ended("ops@box:~$ ls -l", full: false))
    }

    /// A session with "Ask" is left and comes back.
    func testTheKeyboardIsWhereItWas() {
        for field in [true, false] {
            XCTAssertEqual(AskKeyboard.back(inTerminal: true, hasField: field, focused: true), .terminal, "Return runs the command that waits there")
            XCTAssertNil(AskKeyboard.back(inTerminal: true, hasField: field, focused: false))
            XCTAssertNil(AskKeyboard.back(inTerminal: false, hasField: field, focused: false), "the session beside it has the keyboard")
        }
        XCTAssertEqual(AskKeyboard.back(inTerminal: false, hasField: true, focused: true), .field)
        XCTAssertEqual(AskKeyboard.back(inTerminal: false, hasField: false, focused: true), .panel)
    }

    func testTheMarkOfAnAnswer() {
        var w = SessionWatch()
        w.note(.done, watching: true)
        XCTAssertNil(w.mark, "seen as it comes")
        w.note(.done, watching: false)
        XCTAssertEqual(w.mark, .done)
        w.note(.needsYou, watching: false)
        w.note(.done, watching: false)
        XCTAssertEqual(w.mark, .needsYou)
        w.seen()
        XCTAssertNil(w.mark)
    }

    func testASlowModelIsNotOneThatIsGone() {
        XCTAssertEqual(AIProblem.nothing(after: 0.2, limit: 180), .unreachable)
        XCTAssertEqual(AIProblem.nothing(after: 75, limit: 180), .unreachable)
        XCTAssertEqual(AIProblem.nothing(after: 180, limit: 180), .slow(3))
        let a = AIAccount(kind: .apple)
        XCTAssertTrue(Wording.AI.problem(.slow(3), a).contains("after 3 minutes"))
        XCTAssertNotEqual(Wording.AI.title(.slow(3)), Wording.AI.title(.unreachable))
    }

    /// A real port on this computer that takes the question and says nothing.
    func testAnAIThatSaysNothingInTime() throws {
        let l = try ControlLikeListener()
        defer { l.close() }
        let u = try XCTUnwrap(URL(string: "http://127.0.0.1:\(l.port)/v1/chat/completions"))
        XCTAssertThrowsError(try AIWebTransport().send(AIRequest(url: u, body: Data("{}".utf8), timeout: 2), cancel: nil) { _ in }) { XCTAssertEqual($0 as? AIProblem, .slow(1)) }
    }
}
