import XCTest
@testable import TunnelsCore

final class TerminalTests: XCTestCase {
    private func t(_ name: String, host: String, user: String = "deploy", group: String? = nil) -> Tunnel {
        Tunnel(name: name, host: host, user: user, keyPath: "/k/id", forwards: [.local(5433, 5432)], group: group)
    }

    func testInteractiveArgumentsKeepTheRulesAndStayQuiet() {
        let b = SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false, controlDirectory: "/tmp/cm")
        let tun = t("Staging DB", host: "staging.acme.dev")
        let a = b.interactiveArguments(for: tun, reuse: nil, master: b.terminalControlPath(for: tun))
        XCTAssertEqual(Array(a.prefix(2)), ["-F", "none"])
        for o in ["IdentitiesOnly=yes", "StrictHostKeyChecking=yes", "PasswordAuthentication=no", "LogLevel=ERROR", "BatchMode=yes"] {
            XCTAssertTrue(a.contains(o), o)
        }
        XCTAssertFalse(a.contains("LogLevel=VERBOSE"))
        XCTAssertFalse(a.contains("-N"))
        XCTAssertTrue(a.contains("ControlMaster=auto"), "a tab that logs in shares its connection")
        XCTAssertTrue(a.contains("ControlPersist=no"))
        XCTAssertEqual(b.terminalControlPath(for: tun), b.terminalControlPath(for: t("other name", host: "STAGING.acme.dev")), "one per server")
        XCTAssertEqual(a.filter { $0 == "-i" }.count, 1)
        XCTAssertEqual(Array(a.suffix(2)), ["--", "staging.acme.dev"])

        let reuse = b.interactiveArguments(for: tun, reuse: "/tmp/cm/abc", command: "tmux new -A -s dev")
        XCTAssertTrue(reuse.contains("ControlMaster=no"))
        XCTAssertTrue(reuse.contains("ProxyCommand=false"))
        XCTAssertTrue(reuse.contains("-t"))
        XCTAssertFalse(reuse.contains("-n"), "a terminal needs its input")
        XCTAssertFalse(reuse.contains("ControlMaster=auto"))
        let sftp = b.sftpArguments(for: tun, over: "/tmp/cm/abc", batchFile: "/tmp/b")
        XCTAssertEqual(Array(sftp.prefix(2)), ["-b", "/tmp/b"])
        XCTAssertTrue(sftp.contains("ProxyCommand=false"), "files never log in")
        XCTAssertEqual(sftp.last, "deploy@staging.acme.dev")
        XCTAssertEqual(reuse.last, "tmux new -A -s dev")
    }

    /// The same private address behind two jump hosts is two servers: they
    /// never share a connection.
    func testASharedConnectionIsForOneRouteAndLogin() {
        let b = SSHCommandBuilder(sshPath: "/usr/bin/ssh", appleKeychain: false, controlDirectory: "/tmp/cm")
        let direct = t("a", host: "10.0.0.5")
        var viaA = direct, viaB = direct, twoHops = direct, otherKey = direct
        viaA.jump = JumpHost(host: "bastion-a.example.com", user: "ops", keyPath: "/k/id")
        viaB.jump = JumpHost(host: "bastion-b.example.com", user: "ops", keyPath: "/k/id")
        twoHops.jump = viaA.jump
        twoHops.viaJumps = [viaB.jump!]
        otherKey.keyPath = "/k/other"
        let paths = [direct, viaA, viaB, twoHops, otherKey].map { b.terminalControlPath(for: $0)! }
        XCTAssertEqual(Set(paths).count, 5)
        XCTAssertTrue(paths.allSatisfy { $0.count == paths[0].count && $0.hasPrefix("/tmp/cm/t") })
        var saved = SavedHost(host: "10.0.0.5", user: "deploy", identity: "/k/id")
        XCTAssertEqual(saved.server.connectionIdentity(saved: saved), direct.connectionIdentity(), "a host saved from the tunnel")
        saved.proxy = .socks5(host: "127.0.0.1", port: 1080)
        XCTAssertNotEqual(saved.server.connectionIdentity(saved: saved), direct.connectionIdentity())
        saved.proxy = nil
        saved.auth = .password
        XCTAssertNotEqual(saved.server.connectionIdentity(saved: saved), direct.connectionIdentity())
        var home = direct
        home.keyPath = "~/.ssh/id"
        otherKey.keyPath = NSHomeDirectory() + "/.ssh/id"
        XCTAssertEqual(home.connectionIdentity(), otherKey.connectionIdentity(), "~ is the same key")
    }

    func testHostListGroupsAndRecentsAndSearch() {
        let staging = t("staging", host: "staging.acme.dev", group: "Acme web")
        let db = t("Staging DB", host: "staging.acme.dev", group: "Acme web") // same server: listed once
        let prod = t("production", host: "prod.acme.dev", group: "Acme web")
        let nas = t("nas", host: "nas.local", user: "me")
        let cfgPi = t("pi", host: "raspberrypi.local", user: "pi")
        var cfgDup = t("dup", host: "nas.local", user: "me"); cfgDup.sshConfigHost = "nas-alias"
        var share = t("Share :3000", host: "localhost.run"); share.shareRelay = "localhost.run"
        let list = HostList.make(tunnels: [staging, db, prod, nas, share], config: [cfgPi, cfgDup],
                                 up: [db.id], recents: [prod.id.uuidString])
        XCTAssertEqual(list.sections.map(\.title), ["Acme web", HostList.noGroup])
        XCTAssertEqual(list.sections[0].hosts.map(\.name), ["production", "staging"])
        XCTAssertEqual(list.sections[0].hosts[1].tunnelUp, "Staging DB")
        XCTAssertEqual(list.sections[0].hosts[1].detail, "deploy@staging.acme.dev · Staging DB up")
        XCTAssertEqual(list.sections[1].hosts.map(\.name), ["nas", "pi"], "hosts without a group are together, wherever they come from")
        XCTAssertEqual(list.search("acme prod").map(\.name), ["production"])
        XCTAssertEqual(list.search("").count, 4)
    }

    func testQuickHostParsing() {
        XCTAssertEqual(QuickHost.parse("deploy@staging:2222", defaultUser: "me"), QuickHost(user: "deploy", host: "staging", port: 2222))
        XCTAssertEqual(QuickHost.parse("ssh pi@raspberrypi.local", defaultUser: "me"), QuickHost(user: "pi", host: "raspberrypi.local", port: 22))
        XCTAssertEqual(QuickHost.parse("box", defaultUser: "me"), QuickHost(user: "me", host: "box", port: 22))
        XCTAssertEqual(QuickHost.parse("u@[fe80::1]:22", defaultUser: "me"), QuickHost(user: "u", host: "fe80::1", port: 22))
        XCTAssertNil(QuickHost.parse("-oProxyCommand=x", defaultUser: "me"))
        XCTAssertNil(QuickHost.parse("a b", defaultUser: "me"))
        XCTAssertNil(QuickHost.parse("h:99999", defaultUser: "me"))
        XCTAssertNil(QuickHost.parse("h;rm", defaultUser: "me"))
    }

    func testPortsThatWereOpenAlreadyAreNotOffered() {
        for l in ["d0bcceb156b1   litellm:1.110.2   \"docker/prod_entrypo…\"   9 days ago   Up 9 days (healthy)   0.0.0.0:4000->4000/tcp, [::]:4000->4000/tcp   litellm-litellm-1",
                  "LISTEN 0      4096         0.0.0.0:11434      0.0.0.0:*",
                  "tcp        0      0 127.0.0.1:5432          0.0.0.0:*               LISTEN",
                  "4000/tcp -> 0.0.0.0:4000", "f1  img  Up 2 days  0.0.0.0:3000-3005->3000-3005/tcp",
                  "tcp4       0      0  127.0.0.1:8631          127.0.0.1:50123         ESTABLISHED",
                  "node    4242 deploy   21u  IPv4 0x1 0t0  TCP 127.0.0.1:3000 (LISTEN)",
                  "curl: (7) Failed to connect to localhost port 3000",
                  "connect to localhost:3000 failed: Connection refused",
                  "ops@web-1:~$ curl http://localhost:4000/health", "(venv) ops@web-1:~/app$ curl http://localhost:4000/health", "[root@web-1 ~]# curl http://localhost:4000/health"] {
            XCTAssertEqual(PortSniffer.ports(in: l), [], l)
        }
        XCTAssertEqual(PortSniffer.ports(in: "  ➜  Local:   http://localhost:5173/"), [5173])
        XCTAssertEqual(PortSniffer.ports(in: "Forwarding -> http://localhost:3000"), [3000])
        XCTAssertEqual(PortSniffer.ports(in: "Listening on http://0.0.0.0:8000"), [8000])
    }

    func testATypedCommandOverTwoRowsIsNotAServer() {
        // The shell sends "\r" where the row ends, and before a prompt.
        var s = PortSniffer()
        XCTAssertEqual(s.feed("\u{1B}[?2004l\rops@web-1:~$ curl -s -H 'Accept: application/json' \rhttp://localhost:4100/health\r\n"), [])
        XCTAssertEqual(s.feed("\rListening on http://localhost:4100\r"), [])
        XCTAssertEqual(s.feed("\n"), [4100])
    }

    func testPortSnifferFindsDevServersOnce() {
        var s = PortSniffer()
        XCTAssertEqual(s.feed("  ▲ Next.js 16.1\n  - Local:        \u{1B}[1mhttp://localhost:3000\u{1B}[0m\n"), [3000])
        XCTAssertEqual(s.feed("again http://localhost:3000\n"), [], "offered once")
        XCTAssertEqual(s.feed("Server listening on port 8080"), [], "waits for the end of the line")
        XCTAssertEqual(s.feed("\r\n"), [8080])
        XCTAssertEqual(PortSniffer.ports(in: "ssh on localhost:22"), [], "below 1024 is not a dev server")
        XCTAssertEqual(PortSniffer.ports(in: "VITE ready: http://0.0.0.0:5173/ and http://127.0.0.1:5174/"), [5173, 5174])
    }

    func testSnippets() throws {
        XCTAssertTrue(Snippet(name: "pi reboot", command: "sudo reboot").asksFirst)
        XCTAssertTrue(Snippet(name: "clean", command: "cd /tmp && rm -rf x").asksFirst)
        XCTAssertFalse(Snippet(name: "logs", command: "tail -f /var/log/app.log").asksFirst)
        XCTAssertEqual(Snippet(name: "x", command: "ls").typed, "ls\n")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SnippetStore(url: dir.appendingPathComponent("snippets.json"))
        XCTAssertEqual(store.load(), [])
        let list = [Snippet(name: "a", command: "ls")]
        try store.save(list)
        XCTAssertEqual(store.load(), list)
        let r = TerminalRecents(url: dir.appendingPathComponent("r.json"))
        r.add("a"); r.add("b"); r.add("a")
        XCTAssertEqual(r.load(), ["a", "b"])
    }
}

final class RemoteFilesTests: XCTestCase {
    func testParsesSftpListing() {
        let text = """
        sftp> ls -la "/home/deploy/acme-web"
        drwxr-xr-x    5 deploy   deploy       4096 Dec 21 11:42 .
        drwxr-xr-x    9 deploy   deploy       4096 Dec 12 09:00 ..
        -rw-------    1 deploy   deploy       1234 Dec 21 12:01 .env.production
        drwxr-xr-x    4 deploy   deploy       4096 Dec 21 11:42 app
        -rw-r--r--    1 deploy   deploy       2400 Dec 18 10:02 docker compose.yml
        lrwxrwxrwx    1 deploy   deploy         12 Dec 10  2025 current -> releases/42
        -rw-r--r--    1 deploy   deploy   48000000 Dec 21 12:04 /home/deploy/acme-web/app.log
        """
        let files = RemoteFiles.parseListing(text)
        XCTAssertEqual(files.map(\.name), ["app", ".env.production", "app.log", "current", "docker compose.yml"])
        XCTAssertTrue(files[0].isDirectory)
        XCTAssertEqual(files[1].size, 1234)
        XCTAssertEqual(files[1].modified, "Dec 21 12:01")
        XCTAssertTrue(files[3].isLink)
        XCTAssertEqual(files[3].modified, "Dec 10 2025")
    }

    /// The server writes the listing, so a name can't lead out of the folder
    /// a copy goes to.
    func testHostileNamesAreNotListed() {
        let text = """
        -rw-r--r--    1 u   u   10 Dec 18 10:02 ../../../.zshrc/
        -rw-r--r--    1 u   u   10 Dec 18 10:02 ../../evil
        -rw-r--r--    1 u   u   10 Dec 18 10:02 a/..
        -rw-r--r--    1 u   u   10 Dec 18 10:02 bell\u{7}
        -rw-r--r--    1 u   u   10 Dec 18 10:02 ..notes
        """
        XCTAssertEqual(RemoteFiles.parseListing(text).map(\.name).sorted(), ["..notes", "evil"])
        let dir = URL(fileURLWithPath: "/tmp/tunnels-edit-1")
        XCTAssertEqual(RemoteFiles.localCopy(of: "a b.txt", in: dir)?.path, "/tmp/tunnels-edit-1/a b.txt")
        for n in ["", ".", "..", "../x", "../../x/", "/etc/passwd", "x/", "a\nb", "a\0b"] {
            XCTAssertNil(RemoteFiles.localCopy(of: n, in: dir), n)
        }
    }

    func testAnEditedCopyIsNeverExecutable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f = dir.appendingPathComponent("notes.command")
        try "#!/bin/sh\n".write(to: f, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
        XCTAssertTrue(EditCopy.makeEditable(f))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int, 0o600)
        let link = dir.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: f)
        XCTAssertFalse(EditCopy.makeEditable(link))
        XCTAssertFalse(EditCopy.makeEditable(dir))
    }

    func testPathsAndQuoting() {
        XCTAssertEqual(RemoteFiles.quote("/a b/\"c\""), "\"/a b/\\\"c\\\"\"")
        XCTAssertEqual(RemoteFiles.join("/home", "x"), "/home/x")
        XCTAssertEqual(RemoteFiles.join("/", "x"), "/x")
        XCTAssertEqual(RemoteFiles.parent("/home/deploy"), "/home")
        XCTAssertEqual(RemoteFiles.parent("/home"), "/")
        XCTAssertEqual(RemoteFiles.parent("/"), "/")
        XCTAssertEqual(Wording.fileSize(840), "840 B")
        XCTAssertEqual(Wording.fileSize(1200), "1.2 KB")
        XCTAssertEqual(Wording.fileSize(48_000_000), "48 MB")
    }

    func testNoConnectionMeansNoLogin() {
        let t = Tunnel(name: "x", host: "h", user: "u", keyPath: "/k", forwards: [])
        let f = RemoteFiles(tunnel: t, controlPath: "/nonexistent/sock")
        if case .failure(let e) = f.list("/") { XCTAssertEqual(e, .connectionGone) } else { XCTFail() }
    }
}
