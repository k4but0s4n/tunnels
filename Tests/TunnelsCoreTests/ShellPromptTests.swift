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
}
