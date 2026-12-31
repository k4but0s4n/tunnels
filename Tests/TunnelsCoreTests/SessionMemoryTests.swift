import XCTest
@testable import TunnelsCore

final class SessionMemoryTests: XCTestCase {
    private let key = AIAccount(id: "k", kind: .key, provider: .openai, model: "gpt-6")
    private let prompt = ShellPrompt("ops@web-1:~$ ")!
    private let rules = SessionMemory.Rules(known: [], fine: [])

    private func host() -> HostList.Host {
        HostList.Host(id: "h", name: "web", detail: "", tunnelUp: nil, server: Tunnel(name: "web", host: "web-1.example.com", user: "ops", keyPath: "", forwards: []))
    }
    private func made(_ c: [(String, String, Int?)]) -> SessionMemory {
        var m = SessionMemory()
        for x in c { m.add("ops@web-1:~$ " + x.0, prompt: prompt, output: x.1, code: x.2) }
        return m
    }
    private func answer(_ text: String, look: [Int]) -> String { FakeWeb.json(["title": "", "text": text, "commands": [], "look": look]) }
    private func engine(_ answers: String...) -> (AIEngine, FakeWeb) {
        let web = FakeWeb { _, n in FakeWeb.responses(answers[min(n, answers.count) - 1]) }
        return (AIEngine(web: web, secrets: AISecretsInMemory(["k": "sk-test"])), web)
    }
    private func lines(_ m: SessionMemory?, small: Bool = false) -> AILines {
        AILines(session: "ops@web-1:~$ uptime\nup 3 days", asked: "what did I do?", server: nil, on: host(), tunnels: [], small: small, memory: m)
    }

    // MARK: The list

    func testTheList() {
        let m = made([("cd /srv", "", 0), ("docker ps", "a\nb", nil), ("make", "error", 2)])
        XCTAssertEqual(m.list(rules, most: 9, longest: 900).text, "1. cd /srv (worked, printed nothing)\n2. docker ps (2 lines)\n3. make (failed with 2, 1 line)")
        XCTAssertEqual(m.list(rules, most: 1, longest: 900).text, "(2 older not listed)\n3. make (failed with 2, 1 line)")
        XCTAssertEqual(m.list(rules, most: 9, longest: 5).text, "(2 older not listed)\n3. make (failed with 2, 1 line)")
        XCTAssertTrue(made([("", "x", 0)]).isEmpty, "Return at an empty prompt")
    }

    func testTheOldestOutputsGoFirst() {
        let big = String(repeating: "0123456789 line\n", count: 1_400)
        var m = SessionMemory()
        for i in 1...120 { m.add("ops@web-1:~$ cat \(i)", prompt: prompt, output: big) }
        XCTAssertEqual(m.commands.count, 120)
        XCTAssertTrue(m.commands[0].forgotten)
        XCTAssertFalse(m.commands[119].output.isEmpty)
        XCTAssertLessThanOrEqual(m.commands.reduce(0) { $0 + $1.output.utf8.count }, SessionMemory.all)
        XCTAssertEqual(m.output(1, rules, longest: 900)?.text, "(not kept any more)")
        for i in 0..<1_000 { m.add("ops@web-1:~$ x\(i)", prompt: prompt, output: "") }
        XCTAssertEqual(m.commands.count, SessionMemory.most)
        XCTAssertEqual(m.commands.last?.id, 1_120)
    }

    func testALongOutputKeepsItsEnds() throws {
        let long = (1...9_000).map { "row \($0)" }.joined(separator: "\n")
        let o = try XCTUnwrap(made([("seq", long, 0)]).output(1, rules, longest: 900)).text
        XCTAssertTrue(o.hasPrefix("row 1\n") && o.hasSuffix("row 9000") && o.contains(SessionMemory.between), o)
        XCTAssertLessThan(o.count, 1_000)
        XCTAssertTrue(made([("seq", long, 0)]).list(rules, most: 9, longest: 900).text.contains("9000 lines"))
    }

    // MARK: Secrets

    func testSecretsStayHere() throws {
        let m = made([("cat .env", "A=plainword\nB=other", 0), ("mysql -u root -phunter2x db", "ok", 0), ("Moonlight77!", "-bash: Moonlight77!: command not found", 127),
                      ("cat note", "the key\nSunflower77!\nend", 0), ("Rainbow88#", "", nil), ("echo hi", "API_TOKEN=abc123def", 0)])
        let l = m.list(rules, most: 99, longest: 9_000).text
        for s in ["hunter2x", "Moonlight77", "Rainbow88"] { XCTAssertFalse(l.contains(s), l) }
        XCTAssertTrue(l.contains("1. cat .env (worked") && l.contains("6. echo hi"), l)
        let all = (1...6).compactMap { m.output($0, rules, longest: 9_000) }.map { $0.name + "\n" + $0.text }.joined(separator: "\n")
        for s in ["plainword", "other", "hunter2x", "Moonlight77", "Sunflower77", "Rainbow88", "abc123def"] { XCTAssertFalse(all.contains(s), all) }
        XCTAssertTrue(all.contains("the key"))
        XCTAssertTrue(try XCTUnwrap(m.output(4, .init(known: [], fine: ["Sunflower77!"]), longest: 900)).text.contains("Sunflower77!"), "the person said that it isn't one")
        XCTAssertFalse(try XCTUnwrap(made([("x", "say plainword", 0)]).output(1, .init(known: ["plainword"], fine: []), longest: 900)).text.contains("plainword"))
    }

    // MARK: Asking

    func testItLooksUpWhatItNeeds() throws {
        let m = made([("docker ps", "litellm on 10.0.0.7 up 8 days", 0), ("uptime", "up 3 days", 0)])
        var l = lines(m)
        XCTAssertTrue(l.shown.contains("1. docker ps (worked, 1 line)") && !l.shown.contains("litellm"), l.shown)
        let (e, web) = engine(answer("", look: [1, 77]), answer("LiteLLM is up.", look: []), answer("Yes.", look: []))
        let a = try l.ask(e, key)
        XCTAssertEqual(a.text, "LiteLLM is up.")
        XCTAssertEqual(a.looked, ["docker ps"])
        XCTAssertEqual(web.asked.count, 2)
        XCTAssertFalse(web.asked[0].text.contains("litellm on"))
        XCTAssertTrue((web.asked[0].object["instructions"] as? String)?.contains("\"look\": [3]") == true, "it is told how")
        XCTAssertTrue(web.asked[1].text.contains("litellm on address-1 up 8 days"), web.asked[1].text)
        XCTAssertFalse(web.asked[1].text.contains("10.0.0.7"))
        XCTAssertTrue(l.shown.contains("Looked up:\nCommand 1: docker ps"), "what went can be seen")

        // The next question has the list again, not what was looked up.
        l.look("ops@web-1:~$", memory: m)
        XCTAssertEqual(try l.ask(e, key, followUp: "sure?").looked, [])
        XCTAssertFalse(web.asked[2].text.contains("litellm on"))
        XCTAssertTrue(web.asked[2].text.contains("1. docker ps"))
        XCTAssertEqual(l.said.count, 4)
        // Stopped: nothing of it goes.
        l.look("")
        XCTAssertTrue(l.seesNothing)
        _ = try l.ask(e, key, followUp: "and now?")
        XCTAssertFalse(web.asked[3].text.contains("1. docker ps"))
    }

    func testItCannotLookForever() throws {
        let m = made((1...30).map { ("c\($0)", "out \($0)", 0) })
        var n = 0
        let web = FakeWeb { _, _ in n += 1; return FakeWeb.responses(self.answer("", look: [n])) }
        var l = lines(m)
        XCTAssertThrowsError(try l.ask(AIEngine(web: web, secrets: AISecretsInMemory(["k": "sk-test"])), key))
        XCTAssertEqual(web.asked.count, 5)
        // The same one again is nothing new; words beside it are an answer.
        let (e, again) = engine(answer("", look: [2]), answer("Done.", look: [2]))
        l = lines(m)
        XCTAssertEqual(try l.ask(e, key).text, "Done.")
        XCTAssertEqual(again.asked.count, 2)
    }

    func testASmallModelOnlyGetsTheList() throws {
        let m = made((1...90).map { ("cmd\($0)", "x", 0) })
        let l = lines(m, small: true)
        XCTAssertTrue(l.first.contains("90. cmd90") && !l.first.contains("\n1. cmd1 "), l.first)
        XCTAssertFalse(lines(nil).first.contains("commands of this session"))
    }

    // MARK: Following a session

    /// A terminal: its lines, and the place of each.
    private final class Screen {
        var rows: [String] = ["ops@web-1:~$ "]
        var follower = SessionFollower<Int>()
        func seen(_ o: SessionFollower<Int>.Open) -> SessionFollower<Int>.Seen {
            guard rows.indices.contains(o.anchor) else { return .init(line: "", output: "") }
            return .init(line: rows[o.anchor], output: rows[min(o.anchor + 1, rows.count)..<max(o.anchor + 1, rows.count - 1)].joined(separator: "\n"))
        }
        func enter(_ typed: String, _ printed: [String], shown: String? = nil, code: Int? = nil) {
            let bare = rows[rows.count - 1]
            rows[rows.count - 1] = bare + (shown ?? typed)
            let line = rows[rows.count - 1], at = rows.count - 1
            follower.pressedReturn(line, upToCursor: line, anchor: at, same: follower.open?.anchor == at) { self.seen($0) }
            rows[rows.count - 1] = bare + typed
            if let code { follower.ended(code) }
            rows += printed + ["ops@web-1:~$ "]
        }
        var now: SessionMemory { follower.now({ self.seen($0) }, atPrompt: rows.last!, full: false) }
    }

    func testCommandsAreFollowed() {
        let s = Screen()
        s.enter("ls", ["a", "b"], code: 0)
        s.enter("", [])
        s.enter("echo 50%", ["50%"], code: 0)
        // The server hadn't shown the end of it at Return.
        s.enter("systemctl status nginx", ["dead"], shown: "systemctl sta", code: 3)
        XCTAssertEqual(s.now.commands.map(\.text), ["ls", "echo 50%", "systemctl status nginx"])
        XCTAssertEqual(s.now.commands.map(\.output), ["a\nb", "50%", "dead"])
        XCTAssertEqual(s.now.commands.map(\.code), [0, 0, 3])
        XCTAssertEqual(s.now, s.now, "looking changes nothing")

        // An answer to a program isn't a command.
        s.rows[s.rows.count - 1] = "Continue? [Y/n] y"
        s.follower.pressedReturn("Continue? [Y/n] y", upToCursor: "Continue? [Y/n] y", anchor: s.rows.count - 1, same: false) { s.seen($0) }
        XCTAssertEqual(s.now.commands.count, 3)
        XCTAssertTrue(s.now.commands[2].runs)
    }

    func testClearLosesNothing() {
        let s = Screen()
        s.enter("cat log", ["the error"])
        s.enter("clear", [])
        s.rows = ["ops@web-1:~$ "]
        s.enter("ls", ["new"])
        XCTAssertEqual(s.now.commands.map(\.text), ["cat log", "clear", "ls"])
        XCTAssertEqual(s.now.commands.map(\.output), ["the error", "", "new"])
    }

    func testSeveralEndedAtOnce() {
        let s = Screen()
        s.enter("a", ["ops@web-1:~$ b", "x"], code: 0)
        s.follower.ended(1)
        XCTAssertNil(s.now.commands[0].code, "which of them failed isn't known")
    }

    func testTheListIsQuick() {
        let m = made((1...1_000).map { ("docker logs --tail 50 app-\($0)", String(repeating: "line of a log 12:00:01 GET /index\n", count: 50), 0) })
        let t = Date()
        _ = m.list(rules, most: 200, longest: 8_000)
        print("list took \(Date().timeIntervalSince(t))")
        XCTAssertLessThan(Date().timeIntervalSince(t), 1.5)
    }
}
