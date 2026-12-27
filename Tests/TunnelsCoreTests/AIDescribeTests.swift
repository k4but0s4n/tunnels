import XCTest
@testable import TunnelsCore

final class AIDescribeTests: XCTestCase {
    static let config = SSHConfig.parse("""
    Host db-staging
      HostName db-staging.example.com
      User ops
    Host bastion
      HostName bastion.example.com
      User jump
      IdentityFile ~/.ssh/bastion
    Host keyed
      HostName keyed.example.com
      User ops
      IdentityFile ~/.ssh/keyed
    """)

    private func json(_ o: [String: Any]) -> String {
        let all: [String: Any] = ["kind": "forward", "name": "", "server": "", "through": "", "user": "", "sshPort": 0, "target": "", "there": 0, "here": 0]
        return FakeWeb.json(all.merging(o) { $1 })
    }
    private func read(_ sentence: String, _ o: [String: Any], tunnels: [Tunnel] = [], busy: Set<Int> = []) throws -> AIDraft {
        try AIDescribe.read(json(o), sentence, tunnels: tunnels, config: Self.config) { !busy.contains($0) }
    }

    func testTheExampleFillsInTheForm() throws {
        let d = try read("The Postgres on db-staging, through the bastion, on port 5433 here",
                         ["name": "Postgres staging", "server": "db-staging", "through": "bastion", "there": 5432, "here": 5433])
        XCTAssertEqual(d.tunnel.name, "Postgres staging")
        XCTAssertEqual(d.tunnel.host, "db-staging.example.com")
        XCTAssertEqual(d.tunnel.user, "ops")
        XCTAssertEqual(d.tunnel.jump?.host, "bastion.example.com")
        XCTAssertEqual(d.tunnel.jump?.user, "jump")
        XCTAssertEqual(d.tunnel.forwards.first?.listenPort, 5433)
        XCTAssertEqual(d.tunnel.forwards.first?.targetPort, 5432)
        XCTAssertEqual(d.tunnel.forwards.first?.targetHost, "localhost")
        XCTAssertEqual(d.tunnel.keyPath, "")
        XCTAssertEqual(d.understood, ["“db-staging” and “bastion” are in your ssh config.", "Postgres usually listens on 5432, so that is the server’s port.",
                                      Wording.AI.portFree(5433)])
        XCTAssertEqual(d.choose, [Wording.AI.chooseKey])
        XCTAssertEqual(d.filled, [.name, .server, .through, .user])
        XCTAssertTrue(try XCTUnwrap(d.plain).hasSuffix("’s port 5433 reaches Postgres on db-staging, through bastion."))
    }

    func testAServerIsNeverMadeUp() throws {
        // Not in the sentence, not in the config.
        let a = try read("my postgres database", ["server": "db.example.com", "user": "postgres-admin", "there": 5432])
        XCTAssertEqual(a.tunnel.host, "")
        XCTAssertEqual(a.tunnel.user, "")
        XCTAssertTrue(a.choose.contains(Wording.AI.chooseServer))
        XCTAssertNil(a.plain)
        XCTAssertFalse(a.filled.contains(.server))
        // In the config, but nothing in the sentence hints at it.
        XCTAssertEqual(try read("redis at work", ["server": "db-staging"]).tunnel.host, "")
        // Only a word for a server.
        let b = try read("web app on the server, through the gateway", ["server": "server", "through": "gateway", "there": 80])
        XCTAssertEqual(b.tunnel.host, "")
        XCTAssertNil(b.tunnel.jump)
        XCTAssertTrue(b.choose.contains(Wording.AI.chooseThrough))
        // Never something ssh would read as an option.
        XCTAssertEqual(try read("redis on -oProxyCommand=x", ["server": "-oProxyCommand=x"]).tunnel.host, "")
    }

    func testAServerAsItWasTyped() throws {
        let d = try read("grafana on ops@web.example.com, ssh port 2222", ["server": "ops@web.example.com", "user": "ops", "sshPort": 2222])
        XCTAssertEqual(d.tunnel.host, "web.example.com")
        XCTAssertEqual(d.tunnel.user, "ops")
        XCTAssertEqual(d.tunnel.port, 2222)
        XCTAssertEqual(d.tunnel.forwards.first?.targetPort, 3000)
        XCTAssertEqual(d.understood.first, "“web.example.com” is used as you typed it.")
        // One word can be a part of a name: say so.
        XCTAssertTrue(try read("redis on homebox", ["server": "homebox"]).choose.contains(Wording.AI.checkName("homebox")))
        // The staging database: a guess, and shown as one.
        XCTAssertTrue(try read("the staging postgres", ["server": "db-staging"]).choose.contains(Wording.AI.closest("db-staging")))
    }

    func testTheKeyComesFromTheConfigOrAnotherTunnel() throws {
        let a = try read("redis on keyed", ["server": "keyed"])
        XCTAssertTrue(a.tunnel.keyPath.hasSuffix("/.ssh/keyed"))
        XCTAssertTrue(a.understood.contains(Wording.AI.keyFromConfig))
        XCTAssertFalse(a.choose.contains(Wording.AI.chooseKey))
        let have = Tunnel(name: "Web", host: "app.example.com", port: 2200, user: "deploy", keyPath: "/k/app", forwards: [.local(6379, to: "localhost", 80)])
        let b = try read("redis on app.example.com", ["name": "web", "server": "app.example.com"], tunnels: [have])
        XCTAssertEqual([b.tunnel.user, b.tunnel.keyPath, b.tunnel.name], ["deploy", "/k/app", "web 2"])
        XCTAssertEqual(b.tunnel.port, 2200)
        XCTAssertNotEqual(b.tunnel.id, have.id)
        // Its port is taken by that tunnel.
        XCTAssertEqual(b.tunnel.forwards.first?.listenPort, 6380)
        XCTAssertTrue(b.understood.contains(Wording.AI.portTaken(6379, 6380)))
    }

    func testPorts() throws {
        XCTAssertEqual(try read("redis on keyed, port 7000 here", ["server": "keyed", "here": 7000], busy: [7000]).tunnel.forwards.first?.listenPort, 7001)
        // No port and no known service: a gap.
        let a = try read("the thing on keyed", ["server": "keyed"])
        XCTAssertEqual(a.tunnel.forwards.first?.targetPort, 0)
        XCTAssertTrue(a.choose.contains(Wording.AI.choosePort))
        XCTAssertNil(a.plain)
        // From the AI alone: filled in, and to be checked.
        let b = try read("the web page on keyed", ["server": "keyed", "there": 80])
        XCTAssertEqual(b.tunnel.forwards.first?.listenPort, 8080)
        XCTAssertTrue(b.choose.contains(Wording.AI.checkPort(80)))
        // An AI's port for Postgres is not used against the usual one.
        XCTAssertEqual(try read("postgres on keyed", ["server": "keyed", "there": 5433]).tunnel.forwards.first?.targetPort, 5432)
        XCTAssertEqual(try read("postgres on 10.0.0.5 behind keyed", ["server": "keyed", "target": "10.0.0.5"]).tunnel.forwards.first?.targetHost, "10.0.0.5")
        XCTAssertEqual(try read("postgres on keyed", ["server": "keyed", "target": "10.9.9.9"]).tunnel.forwards.first?.targetHost, "localhost")
    }

    func testWhatTheJumpHostStillNeeds() throws {
        let d = try read("redis on keyed through jump.example.com", ["server": "keyed", "through": "jump.example.com"])
        XCTAssertEqual(d.tunnel.jump?.host, "jump.example.com")
        // The server's own key is used for it until another is chosen.
        XCTAssertEqual(d.tunnel.jump?.keyPath, d.tunnel.keyPath)
        XCTAssertTrue(d.choose.contains("The jump host’s user name, further down in the form."))
    }

    func testWhatASmallModelGetsWrong() throws {
        // The login in the sentence names the server, but not when it is the way there.
        XCTAssertEqual(try read("jupyter on alice@gpu.example.org", ["server": "jupyter"]).tunnel.host, "gpu.example.org")
        let hop = try read("my database through alice@gpu.example.org", ["through": "alice@gpu.example.org"])
        XCTAssertEqual(hop.tunnel.host, "")
        XCTAssertEqual(hop.tunnel.jump?.host, "gpu.example.org")
        // A jump host that nobody asked for, one that was missed, and one that is the server.
        XCTAssertFalse(try read("redis on keyed", ["server": "keyed", "through": "gateway"]).choose.contains(Wording.AI.chooseThrough))
        let none = SSHConfig.parse("Host keyed\n  HostName keyed.example.com\n")
        XCTAssertTrue(try AIDescribe.read(json(["server": "keyed"]), "redis on keyed through the bastion", tunnels: [], config: none) { _ in true }.choose.contains(Wording.AI.chooseThrough))
        XCTAssertFalse(try read("redis on bastion", ["server": "bastion"]).choose.contains(Wording.AI.chooseThrough))
        // The service's name is no address, and its port may be the one here.
        let d = try read("redis on keyed, port 7000", ["server": "keyed", "target": "Redis", "there": 7000])
        XCTAssertEqual(d.tunnel.forwards.first?.targetHost, "localhost")
        XCTAssertTrue(d.choose.contains(Wording.AI.unusualPort("Redis", 6379, 7000)))
    }

    func testReverseAndProxy() throws {
        let r = try read("let keyed reach my dev server on 3000", ["kind": "reverse", "server": "keyed", "here": 3000])
        XCTAssertEqual(r.tunnel.forwards.first?.kind, .remote)
        XCTAssertEqual(r.tunnel.forwards.first?.listenPort, 3000)
        XCTAssertEqual(r.tunnel.forwards.first?.targetPort, 3000)
        let s = try read("browse through keyed", ["kind": "socks", "server": "keyed"])
        XCTAssertEqual(s.tunnel.forwards.first?.kind, .dynamic)
        XCTAssertEqual(s.tunnel.forwards.first?.listenPort, 1080)
        XCTAssertNotNil(s.plain)
    }

    func testWhatIsSentAndItsShape() throws {
        let web = FakeWeb { _, _ in FakeWeb.responses(self.json(["server": "db-staging"])) }
        let e = AIEngine(web: web, secrets: AISecretsInMemory(["k": "k"]))
        let have = Tunnel(name: "Private one", host: "secret.example.org", user: "me", keyPath: "/k", forwards: [])
        let a = AIAccount(id: "k", kind: .key, provider: .openai, model: "m")
        let (d, who) = try AIDescribe.ask("postgres on db-staging password=hunter2", e, a, tunnels: [have], config: Self.config)
        let q = AIDescribe.question("postgres on db-staging password=hunter2", aliases: Self.config.hostAliases)
        XCTAssertTrue(q.messages[0].text.contains("Known servers: db-staging, bastion, keyed"))
        XCTAssertFalse(q.messages[0].text.contains("hunter2"))
        XCTAssertFalse(q.messages[0].text.contains("example.com"))
        XCTAssertEqual(d.tunnel.host, "db-staging.example.com")
        XCTAssertEqual(who.model, "m")
        XCTAssertEqual(web.asked.count, 1)
        for r in web.asked { XCTAssertFalse(r.text.contains("secret.example.org")) }
        XCTAssertTrue(FakeWeb.json(AIWire.ollama.body(q, model: "m")).contains("sshPort"))
        XCTAssertThrowsError(try AIDescribe.read("I can't", "x", tunnels: [], config: Self.config))
    }

    func testTheSettingIsOnAndCanBeTurnedOff() throws {
        // Settings from before it was there have no word for it.
        var s = try JSONDecoder().decode(AISettings.self, from: Data(#"{"explain":true}"#.utf8))
        XCTAssertFalse(s.canDescribe)
        s.accounts = [AIAccount(kind: .apple)]
        XCTAssertTrue(s.canDescribe)
        s.describe = false
        XCTAssertFalse(s.canDescribe)
        XCTAssertFalse(AISettings().canDescribe)
    }

    func testAnotherAICanGetTheSameQuestion() {
        let gpt = AIAccount(id: "g", kind: .chatgpt).with(AIEngine.Model(id: "gpt-x", name: "GPT-X")), apple = AIAccount(id: "a", kind: .apple)
        let mine = AIAccount(id: "m", kind: .key, provider: .compatible, address: "http://10.0.0.5:4000/v1", model: "small")
        var s = AISettings()
        s.accounts = [mine, gpt, apple]
        // Another model of the same AI is still the same AI.
        XCTAssertEqual(s.others(than: mine.with(AIEngine.Model(id: "big", name: "big"))).map(\.id), ["g", "a"])
        XCTAssertEqual(s.accounts.map(Wording.AI.nameAndModel), ["10.0.0.5:4000 · small", "ChatGPT · GPT-X", "Apple’s model"])
        XCTAssertEqual(Wording.AI.nameAndModel(AIAccount(kind: .chatgpt)), "ChatGPT")
        // What stayed on this computer is shown before it leaves it.
        XCTAssertTrue(s.showsAgain(apple, gpt))
        XCTAssertFalse(s.showsAgain(mine, gpt))
        XCTAssertFalse(s.showsAgain(gpt, apple))
        s.showFirst = false
        XCTAssertFalse(s.showsAgain(apple, gpt))
    }
}
