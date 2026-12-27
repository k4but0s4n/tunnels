import XCTest
@testable import TunnelsCore

final class AgentGateTests: XCTestCase {
    var file: URL!
    var t = Date(timeIntervalSince1970: 1000)
    var done: [AgentGate.Request] = []

    override func setUp() {
        file = FileManager.default.temporaryDirectory.appendingPathComponent("agents-\(UUID().uuidString).json")
        done = []
    }
    override func tearDown() {
        try? FileManager.default.removeItem(at: file)
        try? FileManager.default.removeItem(atPath: file.deletingPathExtension().path + "-lately.json")
    }

    func gate() -> AgentGate {
        let g = AgentGate(file: file, now: { [unowned self] in self.t })
        g.perform = { [unowned self] r in self.done.append(r); return (true, "ok: \(r.what)") }
        return g
    }

    func testStartWaitsForThePerson() {
        let g = gate()
        var asked: [AgentGate.Request] = []
        g.onAsk = { asked.append($0) }
        let id = g.ask(client: "Claude Code", action: .start("Staging DB"), directory: "/code/acme-web")
        XCTAssertEqual(g.status(id).0, .waiting)
        XCTAssertEqual(asked.map(\.what), ["start “Staging DB”"])
        XCTAssertEqual(asked.first?.command, "tunnels start 'Staging DB' (via tunnels mcp)")
        XCTAssertTrue(done.isEmpty, "nothing happens before the answer")
        XCTAssertTrue(g.answer(String(id.prefix(8)), .once))
        XCTAssertEqual(g.status(id).0, .allowed)
        XCTAssertEqual(g.status(id).1, "ok: start “Staging DB”")
        XCTAssertEqual(done.count, 1)
        // Once means once.
        let again = g.ask(client: "Claude Code", action: .start("Staging DB"), directory: "/code/acme-web")
        XCTAssertEqual(g.status(again).0, .waiting)
    }

    func testAlwaysAllowIsPerProjectAndTunnel() {
        let g = gate()
        let id = g.ask(client: "Cursor", action: .start("Redis"), directory: "/code/acme-web")
        g.answer(id, .always)
        XCTAssertEqual(g.status(g.ask(client: "Cursor", action: .start("Redis"), directory: "/code/acme-web")).0, .allowed)
        XCTAssertEqual(g.status(g.ask(client: "Cursor", action: .start("Redis"), directory: "/code/other")).0, .waiting)
        XCTAssertEqual(g.status(g.ask(client: "Cursor", action: .start("Staging DB"), directory: "/code/acme-web")).0, .waiting)
        // Kept across restarts.
        XCTAssertEqual(gate().currentAllowances.projects, ["/code/acme-web": ["Redis"]])
        g.forgetAllowances()
        XCTAssertEqual(gate().currentAllowances, AgentGate.Allowances())
    }

    func testSharingAlwaysAsks() {
        let g = gate()
        let id = g.ask(client: "Claude Code", action: .share(3000), directory: "/code/acme-web")
        XCTAssertFalse(g.waiting.first!.canAlwaysAllow)
        g.answer(id, .always)
        XCTAssertEqual(g.status(id).0, .allowed)
        XCTAssertEqual(g.status(g.ask(client: "Claude Code", action: .share(3000), directory: "/code/acme-web")).0, .waiting,
                       "\"always\" never covers sharing")
        XCTAssertTrue(g.currentAllowances.projects.isEmpty)
    }

    func testDenyAndExpire() {
        let g = gate()
        let a = g.ask(client: "x", action: .start("A"), directory: "/d")
        g.answer(a, .deny)
        XCTAssertEqual(g.status(a).0, .denied)
        XCTAssertTrue(done.isEmpty)
        let b = g.ask(client: "", action: .start("B"), directory: "/d")
        XCTAssertEqual(g.waiting.first?.client, "An AI agent")
        t += 121
        XCTAssertEqual(g.status(b).0, .expired)
        XCTAssertFalse(g.answer(b, .once), "too late")
        XCTAssertTrue(done.isEmpty)
        XCTAssertEqual(g.status("nope").0, .expired)
    }

    func testTellsAWindowAndTakesBackOneFolder() {
        let g = gate()
        var told = 0
        g.onChange = { told += 1 }
        for d in ["/one", "/two"] { g.answer(g.ask(client: "x", action: .start("A"), directory: d), .always) }
        XCTAssertEqual(told, 4, "each question, and each answer")
        XCTAssertEqual(g.state, AgentGate.State(waiting: [], allowed: ["/one": ["A"], "/two": ["A"]], log: g.currentLog))
        g.forgetAllowances(in: "/one")
        XCTAssertEqual(told, 5)
        XCTAssertEqual(g.state.allowed, ["/two": ["A"]])
        let again = g.ask(client: "x", action: .start("A"), directory: "/one")
        XCTAssertEqual(g.state.waiting.map(\.id), [again], "one folder asks again")
        XCTAssertEqual(g.status(g.ask(client: "x", action: .start("A"), directory: "/two")).0, .allowed, "the other doesn't")
    }

    func testWordsOfTheQuestion() {
        let t = Tunnel(name: "Staging DB", host: "db.staging.example.net", user: "u", keyPath: "/k", forwards: [.local(5433, 5432), .local(8025, 8025)])
        let r = AgentGate.Request(client: "Claude\nCode", action: .start("Staging DB"), directory: "/home/me/code/acme-web")
        XCTAssertEqual(Wording.agentTitle(r), "Claude\\u{A}Code wants to start a tunnel", "an agent can't write a second line")
        XCTAssertEqual(Wording.agentQuestion(r), "Start “Staging DB”?")
        let routes = Wording.routes(t)
        XCTAssertEqual(routes.count, 2)
        XCTAssertEqual(Wording.agentDetail(r, tunnel: t, home: "/home/me"), "From ~/code/acme-web. It opens \(routes[0]), \(routes[1]). It never sees your key.", "every forward is named")
        let s = AgentGate.Request(client: "Cursor", action: .share(3000), directory: "/home/me")
        XCTAssertEqual(Wording.agentTitle(s), "Cursor wants to share a port")
        XCTAssertTrue(Wording.agentDetail(s, tunnel: nil, home: "/home/me").hasPrefix("From ~. Anyone with the address can open it for 1 hour"))
    }

    func testAmbiguousShortIdIsRefused() {
        let g = gate()
        _ = g.ask(client: "x", action: .start("A"), directory: "/d")
        XCTAssertFalse(g.answer("", .once))
        XCTAssertFalse(g.answer("abc", .once), "too short to be sure")
    }

    func testThroughTheManager() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mgr-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TunnelStore(url: dir.appendingPathComponent("tunnels.json"))
        let paused = Tunnel(name: "Staging DB", host: "h.example", user: "u", keyPath: "/k", forwards: [.local(5433, 5432)], paused: true)
        try store.save([paused])
        let m = TunnelManager(store: store, supervisor: Supervisor(builder: SSHCommandBuilder(sshPath: "/bin/false", appleKeychain: false)),
                              agents: AgentGate(file: dir.appendingPathComponent("agents.json")))
        let r = m.handle(ControlRequest(command: "agent-ask", name: "staging db", client: "Claude Code", directory: "/code/acme-web"))
        XCTAssertEqual(r.agentStatus, "waiting")
        let id = try XCTUnwrap(r.agentRequest)
        XCTAssertTrue(m.handle(ControlRequest(command: "agents")).message!.contains("Claude Code wants to start “Staging DB”"))
        XCTAssertTrue(m.tunnels[0].paused)
        m.agentsAnsweredByCommand = false // as in the Mac app
        let refused = m.handle(ControlRequest(command: "agent-answer", name: id, answer: "once"))
        XCTAssertFalse(refused.ok)
        XCTAssertEqual(refused.message, Wording.answerAgentInWindow)
        XCTAssertEqual(m.handle(ControlRequest(command: "agent-status", name: id)).agentStatus, "waiting")
        XCTAssertTrue(m.tunnels[0].paused)
        m.agentsAnsweredByCommand = true
        XCTAssertTrue(m.handle(ControlRequest(command: "agent-answer", name: id, answer: "once")).ok)
        let s = m.handle(ControlRequest(command: "agent-status", name: id))
        XCTAssertEqual(s.agentStatus, "allowed")
        XCTAssertEqual(s.message, "Starting Staging DB. It will reach localhost:5433. Check list_tunnels for when it's up.")
        XCTAssertFalse(m.tunnels[0].paused)
        XCTAssertFalse(m.handle(ControlRequest(command: "agent-ask", name: "nope")).ok)
        m.supervisor.shutdown()
    }

    // MARK: A suggested tunnel

    let search = AgentGate.Suggestion(name: "Search", host: "search-1.example.com", user: "ops", port: 9200, reason: "The tests need the search index.")

    func testASuggestionAddsNothingByItself() throws {
        let m = TunnelManager(store: TunnelStore(url: file.deletingPathExtension().appendingPathExtension("list")), supervisor: Supervisor(builder: SSHCommandBuilder(sshPath: "/bin/false", appleKeychain: false)), agents: AgentGate(file: file))
        var r = ControlRequest(command: "agent-ask", client: "Claude Code", directory: "/code/acme")
        r.suggestion = search
        let id = try XCTUnwrap(m.handle(r).agentRequest)
        let q = try XCTUnwrap(m.agents.waiting.first)
        XCTAssertFalse(q.canAlwaysAllow)
        XCTAssertEqual(q.command, "tunnels add Search -- ssh -L 9200:localhost:9200 ops@search-1.example.com")
        XCTAssertEqual(Wording.agentTitle(q), "Claude Code suggests a new tunnel")
        XCTAssertEqual(Wording.agentQuestion(q), "“Search”, to reach port 9200 on search-1")
        // Even "always" is this once.
        XCTAssertTrue(m.agents.answer(id, .always))
        XCTAssertTrue(m.agents.currentAllowances.projects.isEmpty)
        XCTAssertTrue(m.tunnels.isEmpty, "the form adds it, not the agent")
        XCTAssertEqual(m.agents.currentLog.entries.map(\.outcome), [.once])
        XCTAssertNotNil(m.handle(r).agentRequest, "it asks again")
        m.supervisor.shutdown()
    }

    func testABadSuggestionIsRefusedBeforeAnyoneIsAsked() {
        XCTAssertNil(search.problem(others: []))
        XCTAssertEqual(search.tunnel.keyPath, "")
        XCTAssertTrue(search.tunnel.paused)
        var s = search; s.host = "-oProxyCommand=x"; XCTAssertNotNil(s.problem(others: []))
        s = search; s.host = "a\nb"; XCTAssertNotNil(s.problem(others: []))
        s = search; s.name = "x\u{1B}[2J"; XCTAssertNotNil(s.problem(others: []))
        s = search; s.user = "-l"; XCTAssertNotNil(s.problem(others: []))
        s = search; s.port = 70000; XCTAssertNotNil(s.problem(others: []))
        s = search; s.user = ""; XCTAssertNil(s.problem(others: []), "the person fills it in")
        XCTAssertNotNil(search.problem(others: [Tunnel(name: "x", host: "h", user: "u", keyPath: "/k", forwards: [.local(9200, 1)])]))
    }

    func testLately() {
        let g = gate()
        g.saw("Claude Code", directory: "/home/me/code/acme")
        let a = g.ask(client: "Claude Code", action: .start("Staging DB"), directory: "/home/me/code/acme")
        g.answer(a, .always)
        t += 60
        _ = g.ask(client: "Claude Code", action: .start("Staging DB"), directory: "/home/me/code/acme")
        t += 60
        g.answer(g.ask(client: "Claude Code", action: .share(3000), directory: "/home/me/code/acme"), .deny)
        _ = g.ask(client: "Cursor", action: .share(1), directory: "")
        t += 200
        _ = g.waiting
        let words = gate().currentLog.entries.map { Wording.agentDid($0, home: "/home/me") }
        XCTAssertEqual(words.map(\.title), ["Cursor asked to share port 1", "Claude Code asked to share port 3000", "Claude Code started Staging DB", "Claude Code started Staging DB"], "kept for the next start")
        XCTAssertEqual(words.map(\.detail), ["Nobody answered in time", "You said no", "Always allowed in ~/code/acme", "Always allowed in ~/code/acme"])
        XCTAssertEqual(Wording.agentSeen(g.currentLog.seen["Claude Code"], now: t, home: "/home/me"), "Connected. Last used today, in ~/code/acme.")
        XCTAssertEqual(Wording.agentSeen(nil), "Connected. Not used yet.")
        XCTAssertEqual(Wording.agentsAllowed(["/home/me/code/acme": ["A", "B"]], home: "/home/me"), "2 tunnels always allowed in ~/code/acme.")
        for i in 0..<80 { g.answer(g.ask(client: "x", action: .share(i + 1), directory: ""), .deny) }
        XCTAssertEqual(g.currentLog.entries.count, AgentGate.logLimit)
    }
}
