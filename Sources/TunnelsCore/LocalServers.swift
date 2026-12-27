import Foundation

/// The dev servers listening on this computer, for Quick share (⌃⌥S): the
/// port, a short name such as "next dev" or "vite", the program, the
/// project folder and when it started.
public struct LocalServer: Equatable, Sendable, Identifiable {
    /// Something answers on this port of this computer.
    public static func answers(_ port: Int) -> Bool {
        guard let fd = DemandRelay.connectLocal(port: port) else { return false }
        close(fd)
        return true
    }

    public var port: Int
    public var pid: Int32
    /// "node", "python3"
    public var program: String
    /// The whole command line, if it could be read.
    public var command: String
    /// The folder it runs in.
    public var directory: String?
    public var started: Date?

    public var id: Int { port }

    public init(port: Int, pid: Int32, program: String, command: String = "", directory: String? = nil, started: Date? = nil) {
        self.port = port
        self.pid = pid
        self.program = program
        self.command = command
        self.directory = directory
        self.started = started
    }

    /// Commands people know their dev servers by, matched in the command line.
    static let knownNames: [(match: String, name: String)] = [
        ("next dev", "next dev"), ("next-server", "next dev"), ("next start", "next start"),
        ("vite", "vite"), ("astro dev", "astro dev"), ("nuxt", "nuxt dev"), ("remix", "remix dev"),
        ("svelte-kit", "sveltekit"), ("webpack", "webpack"), ("react-scripts start", "react-scripts"),
        ("ng serve", "ng serve"), ("parcel", "parcel"), ("storybook", "storybook"),
        ("-m http.server", "python -m http.server"), ("manage.py runserver", "django runserver"),
        ("uvicorn", "uvicorn"), ("gunicorn", "gunicorn"), ("flask", "flask run"), ("fastapi", "fastapi dev"),
        ("rails server", "rails server"), ("puma", "rails server"), ("hugo server", "hugo server"),
        ("jekyll serve", "jekyll serve"), ("php -S", "php -S"), ("artisan serve", "artisan serve"),
        ("wrangler dev", "wrangler dev"), ("deno", "deno"), ("bun", "bun"),
    ]

    /// A short name: a known dev server, else the script or program.
    public var name: String {
        let c = command.lowercased()
        if let k = Self.knownNames.first(where: { c.contains($0.match.lowercased()) }) { return k.name }
        let words = command.split(separator: " ").map(String.init)
        let interpreters: Set<String> = ["node", "python", "python3", "ruby", "php", "java", "bun", "deno", "npx", "sh", "bash"]
        if let first = words.first, interpreters.contains((first as NSString).lastPathComponent),
           // Written on the command line: no script to name it after.
           !["-c", "-e"].contains(words.dropFirst().first),
           let script = words.dropFirst().first(where: { !$0.hasPrefix("-") }) {
            return (script as NSString).lastPathComponent
        }
        return program
    }

    /// The project: the last part of the folder it runs in (with ~ for home).
    public func project(home: String = NSHomeDirectory()) -> String? {
        guard let d = directory, !d.isEmpty, d != "/" else { return nil }
        if d == home { return "~" }
        if (d as NSString).deletingLastPathComponent == home + "/Downloads" || d == home + "/Downloads" {
            return "~/Downloads"
        }
        return (d as NSString).lastPathComponent
    }

    /// "node · acme-web · started 4 min ago"
    public func detail(now: Date = Date(), home: String = NSHomeDirectory()) -> String {
        var parts = [program]
        if let p = project(home: home) { parts.append(p) }
        if let s = started {
            let mins = Int(now.timeIntervalSince(s) / 60)
            parts.append(mins < 1 ? "started just now" : mins < 60 ? "started \(mins) min ago"
                         : mins < 48 * 60 ? "started \(mins / 60) h ago" : "started \(mins / 1440) days ago")
        }
        return parts.joined(separator: " · ")
    }

    /// Language runtimes dev servers run on.
    static let runtimes: Set<String> = [
        "node", "bun", "deno", "python", "python3", "ruby", "php", "java", "go", "dotnet",
        "beam.smp", "elixir", "cargo", "uvicorn", "gunicorn", "hugo", "caddy",
    ]

    /// A known dev server, or a program on a language runtime. Apps that
    /// listen on a high port for themselves (helpers, menu bar apps) are not.
    public var looksLikeDevServer: Bool {
        let c = command.lowercased()
        if Self.knownNames.contains(where: { c.contains($0.match.lowercased()) }) { return true }
        let p = program.lowercased()
        return Self.runtimes.contains(p) || p.hasPrefix("python")
    }

    // MARK: Finding them

    /// Programs that listen but aren't anyone's dev server.
    static let notDevServers: Set<String> = [
        "rapportd", "controlce", "controlcenter", "sharingd", "airplayxpchelper", "identityservicesd",
        "dropbox", "spotify", "figma_agent", "adobe", "postgres", "mysqld", "redis-server", "mongod",
        "sshd", "cupsd", "systemd", "systemd-resolve", "dnsmasq", "docker-proxy", "com.docker.backend",
        "tunnels", "tunnelsd", "ssh", "code helper", "cursor helper", "steam", "1password", "raycast",
    ]

    /// Ports this user's programs listen on, minus system services, ports
    /// below 1024 and `excluding` (Tunnels' own forwards). Sorted by port.
    public static func filter(_ all: [LocalServer], excluding: Set<Int> = []) -> [LocalServer] {
        var seen = Set<Int>()
        return all.filter { s in
            s.port >= 1024 && !excluding.contains(s.port)
                && (s.port < 10000 || s.looksLikeDevServer)
                && !notDevServers.contains(s.program.lowercased())
                && !s.program.lowercased().hasPrefix("com.apple")
                && seen.insert(s.port).inserted
        }
        .sorted { $0.port < $1.port }
    }

    /// Reads `lsof -nP -iTCP -sTCP:LISTEN -Fpcn`: "p123\ncnode\nn127.0.0.1:3000\nn[::1]:3000\n…".
    public static func parseLsof(_ out: String) -> [LocalServer] {
        var list: [LocalServer] = []
        var pid: Int32?
        var program = ""
        for line in out.split(separator: "\n") {
            guard let k = line.first else { continue }
            let v = String(line.dropFirst())
            switch k {
            case "p": pid = Int32(v)
            case "c": program = v
            case "n":
                guard let p = pid, let colon = v.lastIndex(of: ":"), let port = Int(v[v.index(after: colon)...]) else { continue }
                if !list.contains(where: { $0.port == port }) { list.append(LocalServer(port: port, pid: p, program: program)) }
            default: break
            }
        }
        return list
    }

    /// Reads `ps -o pid=,lstart=,command= -p …`:
    /// "  123 Sun Dec 20 12:00:01 2026     node /x/next dev".
    public static func parsePS(_ out: String) -> [Int32: (started: Date?, command: String)] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        var map: [Int32: (Date?, String)] = [:]
        for raw in out.split(separator: "\n") {
            let words = raw.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            guard words.count >= 7, let pid = Int32(words[0]) else { continue }
            let date = f.date(from: words[1...5].joined(separator: " "))
            map[pid] = (date, words.dropFirst(6).joined(separator: " "))
        }
        return map
    }

    /// The servers listening now. Replaceable in tests.
    nonisolated(unsafe) public static var scan: () -> [LocalServer] = { systemScan() }

    static func systemScan() -> [LocalServer] {
        #if os(Linux)
        return linuxScan()
        #else
        return macScan()
        #endif
    }

    static func macScan() -> [LocalServer] {
        guard let lsof = Spawn.which("/usr/sbin/lsof") ?? Spawn.which("lsof"),
              let out = Spawn.run(lsof, ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"]) else { return [] }
        var list = parseLsof(out.stdout)
        guard !list.isEmpty else { return [] }
        let pids = Set(list.map(\.pid)).map(String.init).joined(separator: ",")
        if let ps = Spawn.run("/bin/ps", ["-o", "pid=,lstart=,command=", "-p", pids]) {
            let info = parsePS(ps.stdout)
            for i in list.indices {
                list[i].started = info[list[i].pid]?.started
                list[i].command = info[list[i].pid]?.command ?? ""
            }
        }
        if let cwd = Spawn.run(lsof, ["-a", "-d", "cwd", "-p", pids, "-Fpn"]) {
            var pid: Int32?
            for line in cwd.stdout.split(separator: "\n") {
                if line.hasPrefix("p") { pid = Int32(line.dropFirst()) }
                if line.hasPrefix("n"), let p = pid {
                    for i in list.indices where list[i].pid == p { list[i].directory = String(line.dropFirst()) }
                }
            }
        }
        return list
    }

    static func linuxScan() -> [LocalServer] {
        let tables = ["/proc/net/tcp", "/proc/net/tcp6"].compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }
        var ports: [String: Int] = [:] // inode → port
        for table in tables {
            for line in table.split(separator: "\n").dropFirst() {
                let f = line.split(separator: " ", omittingEmptySubsequences: true)
                guard f.count > 9, f[3] == "0A", let colon = f[1].lastIndex(of: ":"),
                      let port = Int(f[1][f[1].index(after: colon)...], radix: 16), f[9] != "0" else { continue }
                ports[String(f[9])] = port
            }
        }
        guard !ports.isEmpty, let pids = try? FileManager.default.contentsOfDirectory(atPath: "/proc") else { return [] }
        let boot = (try? String(contentsOfFile: "/proc/uptime", encoding: .utf8)).flatMap { Double($0.split(separator: " ").first ?? "") }
            .map { Date().addingTimeInterval(-$0) }
        let ticks = 100.0
        var list: [LocalServer] = []
        for pid in pids {
            guard let p = Int32(pid), let fds = try? FileManager.default.contentsOfDirectory(atPath: "/proc/\(pid)/fd") else { continue }
            for fd in fds {
                guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/fd/\(fd)"),
                      target.hasPrefix("socket:["), let port = ports[String(target.dropFirst(8).dropLast())] else { continue }
                if list.contains(where: { $0.port == port }) { continue }
                let comm = (try? String(contentsOfFile: "/proc/\(pid)/comm", encoding: .utf8))?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "pid \(pid)"
                let cmd = (try? Data(contentsOf: URL(fileURLWithPath: "/proc/\(pid)/cmdline")))
                    .map { String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "\0", with: " ").trimmingCharacters(in: .whitespaces) } ?? ""
                let dir = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/cwd")
                var started: Date?
                if let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
                   let close = stat.lastIndex(of: ")") {
                    let rest = stat[stat.index(after: close)...].split(separator: " ")
                    if rest.count > 19, let t = Double(rest[19]), let boot { started = boot.addingTimeInterval(t / ticks) }
                }
                list.append(LocalServer(port: port, pid: p, program: comm, command: cmd, directory: dir, started: started))
            }
        }
        return list
    }
}

extension Share {
    /// Quick share through a share the person already set up on their own
    /// server: the same server, domain and server port, pointed at `localPort`
    /// now, for `lasts`.
    public static func repointed(_ share: Tunnel, toLocalPort localPort: Int, lasts: TimeInterval?, now: Date = Date()) -> Tunnel {
        var t = share
        if let i = t.forwards.firstIndex(where: { $0.kind == .remote }) {
            t.forwards[i].targetHost = "localhost"
            t.forwards[i].targetPort = localPort
        }
        t.stopsAt = lasts.map { now.addingTimeInterval($0) }
        t.paused = false
        return t
    }

    /// "Share :3000", or with a number when that is taken.
    public static func freeName(port: Int, among tunnels: [Tunnel]) -> String {
        var name = "Share :\(port)"
        var n = 2
        while tunnels.contains(where: { $0.name.lowercased() == name.lowercased() }) { name = "Share :\(port) (\(n))"; n += 1 }
        return name
    }

    /// A share of `port` through the free relay: the one there is for this
    /// port already, else a new one.
    public static func relayed(port: Int, among tunnels: [Tunnel], keyPath: String = ShareRelay.keyPath) -> (tunnel: Tunnel, isNew: Bool) {
        if var t = tunnels.first(where: { $0.shareRelay != nil && $0.forwards.first?.targetPort == port }) {
            t.paused = false
            return (t, false)
        }
        return (make(relay: .defaultRelay, localPort: port, keyPath: keyPath, name: freeName(port: port, among: tunnels)), true)
    }

    /// Shares through one's own server that Quick share can point elsewhere:
    /// through a web server, with an HTTPS address.
    public static func reusable(_ tunnels: [Tunnel]) -> [Tunnel] {
        tunnels.filter { $0.shareRelay == nil && $0.isShare && ($0.publicURL?.hasPrefix("https://") ?? false) }
    }
}
