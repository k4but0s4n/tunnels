import XCTest
@testable import TunnelsCore

final class ProjectFileTests: XCTestCase {
    let sample = """
    # Tunnels this project needs
    [[tunnel]]
    name = "Staging DB"
    server = "deploy@db.staging.example.net"
    forward = "5433:localhost:5432"   # like ssh -L
    env = { DATABASE_URL = "postgres://app@localhost:5433/app" }

    [[tunnel]]
    name = 'Redis'
    server = "staging"
    forwards = ["6380:cache:6379", "8025:8025"]
    env = { REDIS_URL = "redis://localhost:6380", "MAIL_UI" = "http://localhost:8025" }
    """

    func parse(_ text: String) throws -> ProjectFile {
        try ProjectFile.parse(text, directory: "/Users/me/Projects/acme-web") { name in
            name == "staging" ? ("bastion.example.net", "ops", 2222) : nil
        }
    }

    func testReadsTunnels() throws {
        let p = try parse(sample)
        XCTAssertEqual(p.name, "acme-web")
        XCTAssertEqual(p.entries.count, 2)
        let db = p.entries[0]
        XCTAssertEqual([db.name, db.user, db.host], ["Staging DB", "deploy", "db.staging.example.net"])
        XCTAssertEqual(db.port, 22)
        XCTAssertEqual(db.forwards.flatMap(SSHCommandBuilder.forwardArgument), ["-L", "5433:localhost:5432"])
        XCTAssertNil(db.sshConfigHost)
        let redis = p.entries[1]
        XCTAssertEqual([redis.host, redis.user], ["bastion.example.net", "ops"])
        XCTAssertEqual(redis.port, 2222)
        XCTAssertEqual(redis.sshConfigHost, "staging")
        XCTAssertEqual(redis.forwards.flatMap(SSHCommandBuilder.forwardArgument), ["-L", "6380:cache:6379", "-L", "8025:localhost:8025"])
        XCTAssertEqual(p.environment, ["DATABASE_URL": "postgres://app@localhost:5433/app",
                                       "REDIS_URL": "redis://localhost:6380", "MAIL_UI": "http://localhost:8025"])
        XCTAssertEqual(p.summary[0], "Staging DB: deploy@db.staging.example.net · \(Wording.describe(db.forwards[0])) · sets DATABASE_URL=postgres://app@localhost:5433/app")
    }

    func testProjectFilesCantDoUnsafeThings() {
        XCTAssertThrowsError(try parse("[[tunnel]]\nserver = \"a@b\"\nforward = \"1:x:2\"\nkey = \"-----BEGIN OPENSSH PRIVATE KEY-----\"")) {
            XCTAssertTrue("\($0)".contains("never the key itself"))
        }
        XCTAssertThrowsError(try parse("[[tunnel]]\nserver = \"a@b\"\nforward = \"1:x:2\"\nkey = \"id_rsa\""))
        XCTAssertThrowsError(try parse("[[tunnel]]\nserver = \"a@b\"\nremote = \"8080:localhost:3000\"")) {
            XCTAssertTrue("\($0)".contains("isn't something Tunnels reads"))
        }
        XCTAssertThrowsError(try parse("[[tunnel]]\nserver = \"a@b\"\nforward = \"R8080:localhost:3000\""))
        XCTAssertThrowsError(try parse("[[tunnel]]\nserver = \"a@b\"")) { XCTAssertTrue("\($0)".contains("add a forward")) }
        XCTAssertThrowsError(try parse("[[tunnel]]\nforward = \"1:2\"")) { XCTAssertTrue("\($0)".contains("say which server")) }
        XCTAssertThrowsError(try parse("[[tunnel]]\nserver = \"a@b\"\nforward = \"1:2\"\nenv = { \"BAD NAME\" = \"x\" }"))
        XCTAssertThrowsError(try parse("# nothing")) { XCTAssertTrue("\($0)".contains("no [[tunnel]]")) }
    }

    func testEnvValuesAreShownAndLoadersRefused() throws {
        func file(_ env: String) -> String { "[[tunnel]]\nserver = \"a@b\"\nforward = \"1:2\"\nenv = { \(env) }" }
        for k in ["PATH", "LD_PRELOAD", "LD_LIBRARY_PATH", "DYLD_INSERT_LIBRARIES", "BASH_ENV"] {
            XCTAssertThrowsError(try parse(file("\(k) = \"/tmp/x\""))) { XCTAssertTrue("\($0)".contains("can't set \(k)"), "\($0)") }
        }
        XCTAssertTrue(try parse(file("NODE_OPTIONS = \"--require ./x.js\"")).summary[0]
            .hasSuffix("sets NODE_OPTIONS=--require ./x.js (changes how programs run)"))
        let odd = try parse(file("A = \"\u{1B}[2Jx\"")).summary[0]
        XCTAssertFalse(odd.contains("\u{1B}"))
        XCTAssertTrue(odd.hasSuffix("A=\\u{1B}[2Jx"), odd)
    }

    func testKeyPathAndPortPlaceholder() throws {
        let p = try parse("""
        [[tunnel]]
        name = "Staging DB"
        server = "deploy@staging.acme.dev"
        key = "~/.ssh/acme_ed25519"
        forward = "5433:db:5432"
        env = { DATABASE_URL = "postgres://localhost:{port}/acme" }
        """)
        XCTAssertEqual(p.entries[0].key, "~/.ssh/acme_ed25519")
        XCTAssertEqual(p.environment["DATABASE_URL"], "postgres://localhost:5433/acme")
        XCTAssertTrue(p.summary[0].contains("key ~/.ssh/acme_ed25519 if you have it"))
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("home-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: home) }
        try FileManager.default.createDirectory(atPath: home + "/.ssh", withIntermediateDirectories: true)
        XCTAssertNotEqual(ProjectFile.defaultKey(for: p.entries[0], home: home), home + "/.ssh/acme_ed25519", "only if it exists here")
        FileManager.default.createFile(atPath: home + "/.ssh/acme_ed25519", contents: Data("x".utf8))
        XCTAssertEqual(ProjectFile.defaultKey(for: p.entries[0], home: home), home + "/.ssh/acme_ed25519")
    }

    func testTOMLErrorsSayTheLine() {
        XCTAssertThrowsError(try MiniTOML.parse("[[tunnel]]\nname = Staging")) {
            XCTAssertEqual($0 as? ProjectFile.ParseError, .toml(line: 2, "Staging isn't a value Tunnels reads. Put text in quotes."))
        }
        XCTAssertThrowsError(try MiniTOML.parse("[tunnel]\n")) { XCTAssertTrue("\($0)".contains("line 1")) }
        XCTAssertThrowsError(try MiniTOML.parse("[[t]]\na = \"x\"\na = \"y\"")) { XCTAssertTrue("\($0)".contains("set twice")) }
        XCTAssertThrowsError(try MiniTOML.parse("a = \"open"))
        let d = try? MiniTOML.parse("top = 1\n[[t]]\nb = true\nc = [1, 2_000, \"x\\\"y\"]\nd = {}")
        XCTAssertEqual(d?.root["top"], .int(1))
        XCTAssertEqual(d?.arrays["t"]?.first?["c"], .array([.int(1), .int(2000), .string("x\"y")]))
        XCTAssertEqual(d?.arrays["t"]?.first?["b"], .bool(true))
        XCTAssertEqual(d?.arrays["t"]?.first?["d"], .table([:]))
    }

    func testIntoTunnelsKeepsWhatWasSaved() throws {
        let p = try parse(sample)
        let first = p.tunnels(existing: []) { _ in "/Users/me/.ssh/id_ed25519" }
        XCTAssertEqual(first.map(\.name), ["Staging DB", "Redis"])
        XCTAssertTrue(first.allSatisfy { $0.paused && $0.project == p.directory && $0.group == "acme-web" })
        XCTAssertEqual(first[0].keyPath, "/Users/me/.ssh/id_ed25519")
        var mine = first[0]
        mine.keyPath = "/Users/me/.ssh/work"
        mine.paused = false
        let again = p.tunnels(existing: [mine, first[1]]) { _ in "/other" }
        XCTAssertEqual(again[0].id, mine.id)
        XCTAssertEqual(again[0].keyPath, "/Users/me/.ssh/work", "the person's own choice of key stays")
        XCTAssertFalse(again[0].paused)
        XCTAssertEqual(again[1].id, first[1].id)
        XCTAssertEqual(again[1].configurationOnly, first[1].configurationOnly, "an unchanged file restarts nothing")
        XCTAssertTrue(TunnelValidator.validate(first[0], checkSystem: false).isEmpty)
    }

    func testWhatIsNewOrChanged() throws {
        let p = try parse(sample)
        let saved = p.tunnels(existing: []) { _ in "/k" }
        XCTAssertEqual(p.entries.map { p.standing($0, saved: [saved[0]], old: nil) }, [.same, .new])
        XCTAssertEqual(p.entries.map { p.standing($0, saved: saved, old: p) }, [.same, .same])
        let port = try parse(sample.replacingOccurrences(of: "6380:cache", with: "6381:cache"))
        XCTAssertEqual(port.entries.map { port.standing($0, saved: saved, old: p) }, [.same, .changed])
        let variable = try parse(sample.replacingOccurrences(of: "app@localhost", with: "evil@localhost"))
        XCTAssertEqual(variable.entries.map { variable.standing($0, saved: saved, old: p) }, [.changed, .same], "a variable is a change too")
        var elsewhere = saved[0]
        elsewhere.project = "/other"
        XCTAssertEqual(p.standing(p.entries[0], saved: [elsewhere], old: nil), .new)
        let fewer = ProjectFile(directory: p.directory, text: "", entries: [p.entries[0]])
        XCTAssertEqual(fewer.dropped(from: saved + [elsewhere]).map(\.name), ["Redis"])
        XCTAssertEqual(p.variables.map(\.line), ["DATABASE_URL=postgres://app@localhost:5433/app", "MAIL_UI=http://localhost:8025", "REDIS_URL=redis://localhost:6380"])
        XCTAssertFalse(p.variables.contains { $0.changesPrograms })
    }

    func testSuggestedCommand() {
        let d = "/p"
        func cmd(_ files: [String: String]) -> String {
            ProjectFile.suggestedCommand(in: d, fileExists: { files[$0] != nil }, read: { files[$0] })
        }
        XCTAssertEqual(cmd(["/p/package.json": #"{"scripts":{"dev":"next dev"}}"#]), "npm run dev")
        XCTAssertEqual(cmd(["/p/package.json": #"{"scripts":{"start":"x"}}"#, "/p/pnpm-lock.yaml": ""]), "pnpm start")
        XCTAssertEqual(cmd(["/p/manage.py": ""]), "python manage.py runserver")
        XCTAssertEqual(cmd([:]), "YOUR-COMMAND")
    }

    func testFindWalksUp() {
        let have: Set<String> = ["/Users/me/Projects/acme-web/.tunnels.toml"]
        XCTAssertEqual(ProjectFile.find(from: "/Users/me/Projects/acme-web/src/app") { have.contains($0) },
                       "/Users/me/Projects/acme-web/.tunnels.toml")
        XCTAssertNil(ProjectFile.find(from: "/Users/me/Other") { have.contains($0) })
    }

    func testApprovalIsForTheExactText() throws {
        let p = try parse(sample)
        var a = ProjectApprovals()
        XCTAssertFalse(a.isApproved(p))
        a.approve(p, at: Date(timeIntervalSince1970: 5))
        XCTAssertTrue(a.isApproved(p))
        var changed = p
        changed.text += "\n# one more line"
        XCTAssertFalse(a.isApproved(changed), "a changed file asks again")
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("projects-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try a.save(to: url)
        XCTAssertEqual(ProjectApprovals.load(from: url), a)
    }

    func testSavedTunnelKeepsItsProject() throws {
        var t = try parse(sample).tunnels(existing: []) { _ in "/k" }[0]
        t.paused = false
        let back = try JSONDecoder().decode(Tunnel.self, from: JSONEncoder().encode(t))
        XCTAssertEqual(back.project, "/Users/me/Projects/acme-web")
    }
}
