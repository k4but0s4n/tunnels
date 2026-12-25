import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// `.tunnels.toml`: the tunnels a project needs, kept in its repository so
/// everyone on the team gets the same ones. Example:
///
///     # Tunnels this project needs. https://github.com/k4but0s4n/tunnels
///     [[tunnel]]
///     name = "Staging DB"
///     server = "deploy@db.staging.example.net"   # or a Host from ~/.ssh/config
///     forward = "5433:localhost:5432"             # like ssh -L
///     env = { DATABASE_URL = "postgres://app@localhost:5433/app" }
///
///     [[snippet]]                                 # for the built-in terminal
///     name = "Tail the app log"
///     command = "journalctl -fu acme-web"
///     server = "deploy@db.staging.example.net"   # optional: only on this server
///
/// A project file can never make Tunnels connect on its own: the person
/// approves it once (and again whenever it changes), the key always comes
/// from their own computer (never from the file), and only forwards *to*
/// this computer are allowed, so a repository can't expose a port here.
public struct ProjectFile: Equatable, Sendable {
    public static let fileName = ".tunnels.toml"

    public struct Entry: Equatable, Sendable {
        public var name: String
        public var host: String
        public var user: String
        public var port: Int
        public var forwards: [Forward]
        /// Variables set for `tunnels run`.
        public var env: [String: String]
        /// A Host alias from ~/.ssh/config, when `server` named one.
        public var sshConfigHost: String?
        /// The key file the project suggests (a path on each person's own
        /// computer, never the key itself). Used only if it exists there.
        public var key: String? = nil
    }

    /// The project's folder.
    public var directory: String
    public var text: String
    public var entries: [Entry]
    /// `[[snippet]]`: commands for the built-in terminal. They always ask
    /// before sending, because the repository wrote them, not the person.
    public var snippets: [Snippet] = []

    /// The folder's name: "acme-web".
    public var name: String { (directory as NSString).lastPathComponent }

    public enum ParseError: Error, Equatable, CustomStringConvertible {
        case toml(line: Int, String)
        case entry(Int, String)
        case snippet(Int, String)
        public var description: String {
            switch self {
            case .toml(let l, let m): return "\(ProjectFile.fileName), line \(l): \(m)"
            case .entry(let i, let m): return "\(ProjectFile.fileName), tunnel \(i): \(m)"
            case .snippet(let i, let m): return "\(ProjectFile.fileName), snippet \(i): \(m)"
            }
        }
    }

    /// Reads the file's text. `sshHosts` resolves a bare name such as
    /// "staging" from ~/.ssh/config (host, user, port).
    public static func parse(_ text: String, directory: String,
                             sshHosts: (String) -> (host: String, user: String, port: Int)? = { _ in nil }) throws -> ProjectFile {
        let doc = try MiniTOML.parse(text)
        var entries: [Entry] = []
        for (i, t) in (doc.arrays["tunnel"] ?? []).enumerated() {
            let n = i + 1
            func string(_ k: String) throws -> String? {
                guard let v = t[k] else { return nil }
                guard case .string(let s) = v else { throw ParseError.entry(n, "\(k) must be text in quotes.") }
                return s
            }
            for k in t.keys where !["name", "server", "port", "forward", "forwards", "socks", "env", "key"].contains(k) {
                throw ParseError.entry(n, "\(k) isn't something Tunnels reads here.")
            }
            let key = try string("key")
            if let k = key, k.contains("BEGIN") || k.contains("\n") || !(k.hasPrefix("~/") || k.hasPrefix("/")) {
                throw ParseError.entry(n, "key is the path of a key file on each person's computer, such as \"~/.ssh/acme_ed25519\", never the key itself.")
            }
            guard let server = try string("server"), !server.isEmpty else { throw ParseError.entry(n, "say which server: server = \"user@host\".") }
            var user = ""
            var host = server
            var port = 22
            var alias: String?
            if let at = server.lastIndex(of: "@") {
                user = String(server[..<at])
                host = String(server[server.index(after: at)...])
            }
            if let c = host.lastIndex(of: ":"), !host.contains("]"), let p = Int(host[host.index(after: c)...]) {
                port = p
                host = String(host[..<c])
            }
            if case .int(let p)? = t["port"] { port = p }
            if user.isEmpty, let known = sshHosts(host) {
                alias = host
                host = known.host
                user = known.user
                if t["port"] == nil { port = known.port }
            }
            var forwards: [Forward] = []
            var specs: [String] = []
            if let f = try string("forward") { specs.append(f) }
            if case .array(let list)? = t["forwards"] {
                for v in list {
                    guard case .string(let s) = v else { throw ParseError.entry(n, "forwards must be a list of \"local:host:port\".") }
                    specs.append(s)
                }
            }
            for s in specs {
                guard let f = Self.forward(s) else {
                    throw ParseError.entry(n, "\"\(s)\" isn't a forward. Write it like ssh -L: \"5433:localhost:5432\".")
                }
                forwards.append(f)
            }
            if case .int(let socks)? = t["socks"] { forwards.append(.socks(socks)) }
            if forwards.isEmpty { throw ParseError.entry(n, "add a forward, such as forward = \"5433:localhost:5432\".") }
            var env: [String: String] = [:]
            let firstLocal = forwards.first { $0.kind != .remote }?.listenPort
            if let e = t["env"] {
                guard case .table(let tab) = e else { throw ParseError.entry(n, "env must be { NAME = \"value\" }.") }
                for (k, v) in tab {
                    guard case .string(let s) = v else { throw ParseError.entry(n, "env \(k) must be text in quotes.") }
                    guard k.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil else {
                        throw ParseError.entry(n, "\(k) isn't a valid variable name.")
                    }
                    if Self.isLoaderVariable(k) {
                        throw ParseError.entry(n, "env can't set \(k): it changes which programs run. Set it in your own shell if you need it.")
                    }
                    // {port}: this tunnel's port on this computer.
                    env[k] = firstLocal.map { s.replacingOccurrences(of: "{port}", with: String($0)) } ?? s
                }
            }
            let name = try string("name") ?? "\(host) \(forwards.map { String($0.listenPort) }.joined(separator: ","))"
            entries.append(Entry(name: name, host: host, user: user, port: port, forwards: forwards, env: env, sshConfigHost: alias, key: key))
        }
        if entries.isEmpty { throw ParseError.toml(line: 1, "no [[tunnel]] in the file.") }
        var snippets: [Snippet] = []
        for (i, t) in (doc.arrays["snippet"] ?? []).enumerated() {
            let n = i + 1
            for k in t.keys where !["name", "command", "server"].contains(k) {
                throw ParseError.snippet(n, "\(k) isn't something Tunnels reads here.")
            }
            func text(_ k: String) throws -> String? {
                guard let v = t[k] else { return nil }
                guard case .string(let s) = v else { throw ParseError.snippet(n, "\(k) must be text in quotes.") }
                return s.trimmingCharacters(in: .whitespaces)
            }
            guard let command = try text("command"), !command.isEmpty else {
                throw ParseError.snippet(n, "say what to run: command = \"journalctl -fu app\".")
            }
            let name = try text("name").flatMap { $0.isEmpty ? nil : $0 } ?? command
            var host: String?
            if let server = try text("server"), !server.isEmpty {
                var h = server
                if let at = h.lastIndex(of: "@") { h = String(h[h.index(after: at)...]) }
                if let c = h.lastIndex(of: ":"), !h.contains("]"), Int(h[h.index(after: c)...]) != nil { h = String(h[..<c]) }
                host = sshHosts(h)?.host ?? h
            }
            snippets.append(Snippet(id: Snippet.stableID("\(directory)\n\(n)\n\(name)\n\(command)\n\(host ?? "")"), name: name, command: command, asksFirst: true, host: host, project: (directory as NSString).lastPathComponent))
        }
        return ProjectFile(directory: directory, text: text, entries: entries, snippets: snippets)
    }

    /// "5433:localhost:5432" or "5433:db:5432". Only toward this computer.
    static func forward(_ s: String) -> Forward? {
        let p = s.split(separator: ":").map(String.init)
        if p.count == 3, let l = Int(p[0]), let r = Int(p[2]), !p[1].isEmpty, (1...65535).contains(l), (1...65535).contains(r) {
            return .local(l, to: p[1], r)
        }
        if p.count == 2, let l = Int(p[0]), let r = Int(p[1]), (1...65535).contains(l), (1...65535).contains(r) {
            return .local(l, to: "localhost", r)
        }
        return nil
    }

    /// The nearest `.tunnels.toml`, from `start` up to the filesystem root.
    public static func find(from start: String, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> String? {
        var dir = (start as NSString).standardizingPath
        while true {
            let f = (dir as NSString).appendingPathComponent(fileName)
            if fileExists(f) { return f }
            let up = (dir as NSString).deletingLastPathComponent
            if up == dir || up.isEmpty { return nil }
            dir = up
        }
    }

    public static func load(_ path: String, sshHosts: (String) -> (host: String, user: String, port: Int)? = ProjectFile.sshConfigLookup) throws -> ProjectFile {
        let text = try read(path)
        return try parse(text, directory: (path as NSString).deletingLastPathComponent, sshHosts: sshHosts)
    }

    /// The most a project file can hold.
    static let sizeLimit = 256 * 1024

    /// The file's text. It comes with a repository, and entering a folder is
    /// enough to have it read, so only a small, regular file is: never a
    /// device or a pipe that a link leads to, which would not end.
    public static func read(_ path: String) throws -> String {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ReadError.unreadable(path) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= sizeLimit else { throw ReadError.unreadable(path) }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        let d = try h.read(upToCount: sizeLimit + 1) ?? Data()
        guard d.count <= sizeLimit, let text = String(data: d, encoding: .utf8) else {
            throw ReadError.unreadable(path)
        }
        return text
    }

    public enum ReadError: Error, Equatable, CustomStringConvertible {
        case unreadable(String)
        public var description: String {
            switch self { case .unreadable(let p): return "\(SafeText.line(p)) can't be read: it must be a text file of at most 256 KB." }
        }
    }

    /// A Host from ~/.ssh/config, read the same way as import.
    public static func sshConfigLookup(_ name: String) -> (host: String, user: String, port: Int)? {
        let r = SSHConfig.load().resolve(name)
        // Only a Host that is really in the file.
        guard r.hostName != name || r.identityFile != nil || r.port != 22 else { return nil }
        return (r.hostName, r.user, r.port)
    }

    // MARK: Into tunnels

    /// The key Tunnels uses for an entry: the one ~/.ssh/config names for
    /// the server, else the usual ed25519 or RSA key.
    public static func defaultKey(for e: Entry, home: String = NSHomeDirectory()) -> String {
        if let k = e.key {
            let path = k.hasPrefix("~/") ? home + k.dropFirst(1) : k
            if FileManager.default.fileExists(atPath: path) { return path }
        }
        if let alias = e.sshConfigHost, let k = SSHConfig.load().resolve(alias).identityFile { return k }
        let ed = home + "/.ssh/id_ed25519"
        if FileManager.default.fileExists(atPath: ed) { return ed }
        let rsa = home + "/.ssh/id_rsa"
        return FileManager.default.fileExists(atPath: rsa) ? rsa : ed
    }

    /// The tunnels for this project. One already saved for the same project
    /// and name keeps its id, key and paused state; a new one gets `keyFor`'s
    /// key (the person's own), and starts paused.
    public func tunnels(existing: [Tunnel], keyFor: (Entry) -> String) -> [Tunnel] {
        entries.map { e in
            let old = existing.first { $0.project == directory && $0.name == e.name }
            // The same forward keeps its id, so an unchanged file restarts nothing.
            let forwards = e.forwards.map { f -> Forward in
                var f = f
                if let same = old?.forwards.first(where: {
                    $0.kind == f.kind && $0.listenPort == f.listenPort && $0.targetHost == f.targetHost && $0.targetPort == f.targetPort
                }) { f.id = same.id; f.web = same.web }
                return f
            }
            var t = Tunnel(id: old?.id ?? UUID(), name: e.name, host: e.host, port: e.port, user: e.user,
                           keyPath: old?.keyPath ?? keyFor(e), forwards: forwards, sshConfigHost: e.sshConfigHost,
                           paused: old?.paused ?? true, agent: old?.agent)
            t.project = directory
            t.group = name
            return t
        }
    }

    /// Whether a saved tunnel logs in and forwards as this file says.
    public func describes(_ t: Tunnel) -> Bool {
        func forwards(_ l: [Forward]) -> Set<[String]> {
            Set(l.map { [$0.kind.rawValue, String($0.listenPort), $0.bindAddress ?? "", $0.kind == .dynamic ? "" : $0.targetHost, $0.kind == .dynamic ? "" : String($0.targetPort)] })
        }
        return t.project == directory && entries.contains { e in
            e.name == t.name && e.host == t.host && e.user == t.user && e.port == t.port && e.sshConfigHost == t.sshConfigHost
                && forwards(e.forwards) == forwards(t.forwards)
        }
    }

    /// How one of its tunnels compares with the list.
    public enum Standing: Equatable, Sendable { case new, changed, same }

    /// `old`: the file as the person approved it before. A variable or a key
    /// path that is different since then is a change too.
    public func standing(_ e: Entry, saved: [Tunnel], old: ProjectFile?) -> Standing {
        guard let t = saved.first(where: { $0.project == directory && $0.name == e.name }) else { return .new }
        guard describes(t) else { return .changed }
        guard let before = old?.entries.first(where: { $0.name == e.name }) else { return .same }
        return before.env == e.env && before.key == e.key ? .same : .changed
    }

    /// Tunnels in the list that came from this file and are no longer in it.
    public func dropped(from saved: [Tunnel]) -> [Tunnel] {
        saved.filter { t in t.project == directory && !entries.contains { $0.name == t.name } }
    }

    /// "DATABASE_URL=…", each on one line, and whether it changes how common
    /// programs run.
    public var variables: [(line: String, changesPrograms: Bool)] {
        environment.sorted { $0.key < $1.key }.map { (SafeText.line("\($0.key)=\($0.value)"), Self.changesPrograms($0.key)) }
    }

    /// The variables `tunnels run` sets.
    public var environment: [String: String] {
        entries.reduce(into: [:]) { $0.merge($1.env) { a, _ in a } }
    }

    /// The command people likely run: `npm run dev` when package.json has a
    /// dev script, and so on.
    public static func suggestedCommand(in directory: String, fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                                        read: (String) -> String? = { try? String(contentsOfFile: $0, encoding: .utf8) }) -> String {
        let pkg = (directory as NSString).appendingPathComponent("package.json")
        if let text = read(pkg), let d = text.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let scripts = json["scripts"] as? [String: Any] {
            let runner = fileExists((directory as NSString).appendingPathComponent("pnpm-lock.yaml")) ? "pnpm"
                : fileExists((directory as NSString).appendingPathComponent("yarn.lock")) ? "yarn"
                : fileExists((directory as NSString).appendingPathComponent("bun.lockb")) ? "bun" : "npm"
            for s in ["dev", "start", "serve"] where scripts[s] != nil {
                return runner == "npm" || runner == "bun" ? "\(runner) run \(s)" : "\(runner) \(s)"
            }
        }
        if fileExists((directory as NSString).appendingPathComponent("manage.py")) { return "python manage.py runserver" }
        if fileExists((directory as NSString).appendingPathComponent("bin/rails")) { return "bin/rails server" }
        if fileExists((directory as NSString).appendingPathComponent("Cargo.toml")) { return "cargo run" }
        if fileExists((directory as NSString).appendingPathComponent("go.mod")) { return "go run ." }
        return "YOUR-COMMAND"
    }

    /// What the person approves: one line per tunnel.
    public var summary: [String] {
        entries.map { e in
            let fw = e.forwards.map { Wording.describe($0) }.joined(separator: ", ")
            let env = e.env.keys.sorted().map { "\($0)=\(e.env[$0]!)" + (Self.changesPrograms($0) ? " (changes how programs run)" : "") }
                .joined(separator: ", ")
            return SafeText.line("\(e.name): \(e.user.isEmpty ? "" : e.user + "@")\(e.host)\(e.port == 22 ? "" : ":\(e.port)") · \(fw)"
                + (e.key.map { " · key \($0) if you have it" } ?? "")
                + (env.isEmpty ? "" : " · sets \(env)"))
        }
    }

    /// What is different from an earlier text of the file: the lines of the
    /// summary that went and that came. Nil when the earlier one can't be read.
    public func changes(from old: String, sshHosts: (String) -> (host: String, user: String, port: Int)? = ProjectFile.sshConfigLookup) -> (gone: [String], new: [String])? {
        guard let before = try? Self.parse(old, directory: directory, sshHosts: sshHosts) else { return nil }
        let a = before.summary, b = summary
        return (a.filter { !b.contains($0) }, b.filter { !a.contains($0) })
    }

    /// Variables that decide which program or library runs: a project file
    /// may not set them.
    static func isLoaderVariable(_ name: String) -> Bool {
        name == "PATH" || name == "BASH_ENV" || name.hasPrefix("LD_") || name.hasPrefix("DYLD_")
    }

    /// Variables that make common programs load or run something else. They
    /// have honest uses, so the person sees them pointed out.
    static func changesPrograms(_ name: String) -> Bool {
        ["NODE_OPTIONS", "NODE_PATH", "PYTHONPATH", "PYTHONSTARTUP", "PYTHONHOME", "PERL5OPT", "PERL5LIB", "RUBYOPT", "RUBYLIB",
         "JAVA_TOOL_OPTIONS", "GIT_SSH_COMMAND", "GIT_SSH", "SHELL", "EDITOR", "VISUAL", "PAGER", "ZDOTDIR"].contains(name)
    }
}

/// Which project files the person approved, exactly as they read then: a
/// changed file needs approving again.
public struct ProjectApprovals: Codable, Equatable, Sendable {
    public var approved: [String: String] = [:] // directory → file text
    /// When each project was last used, for "This project" in the panel.
    public var lastUsed: [String: Date] = [:]
    /// The second yes: start the tunnels when a shell enters the folder. It
    /// holds the file's text too, so it is for exactly that file.
    public var startsInFolder: [String: String] = [:]

    public init() {}

    private enum CodingKeys: String, CodingKey { case approved, lastUsed, startsInFolder }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        approved = try c.decode([String: String].self, forKey: .approved)
        lastUsed = try c.decode([String: Date].self, forKey: .lastUsed)
        startsInFolder = try c.decodeIfPresent([String: String].self, forKey: .startsInFolder) ?? [:]
    }

    /// Entering the folder starts its tunnels: the file there now is, letter
    /// for letter, the one approved for that.
    public func startsInFolder(_ directory: String, text: String) -> Bool {
        Self.same(approved[directory], text) && Self.same(startsInFolder[directory], text)
    }

    /// The second yes, or taking it back. Only for the approved file.
    @discardableResult
    public mutating func setStartsInFolder(_ on: Bool, _ directory: String, text: String) -> Bool {
        guard on else { startsInFolder[directory] = nil; return true }
        guard Self.same(approved[directory], text) else { return false }
        startsInFolder[directory] = text
        return true
    }

    public func isApproved(_ p: ProjectFile) -> Bool { Self.same(approved[p.directory], p.text) }

    /// Byte for byte. Swift's == also takes an accented letter written in
    /// another way for the same one.
    static func same(_ a: String?, _ b: String) -> Bool { a.map { $0.utf8.elementsEqual(b.utf8) } ?? false }

    public mutating func approve(_ p: ProjectFile, at: Date = Date()) {
        approved[p.directory] = p.text
        lastUsed[p.directory] = at
    }

    public static var file: URL { AppPaths.directory.appendingPathComponent("projects.json") }

    public static func load(from url: URL = file) -> ProjectApprovals {
        guard let d = try? Data(contentsOf: url) else { return ProjectApprovals() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return (try? dec.decode(ProjectApprovals.self, from: d)) ?? ProjectApprovals()
    }

    public func save(to url: URL = file) throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AppPaths.writePrivate(try enc.encode(self), to: url)
    }
}

/// The part of TOML that `.tunnels.toml` needs: `[[array]]` tables,
/// `key = value` with strings, integers, booleans, `[lists]` and
/// `{ inline = "tables" }`, and comments.
public enum MiniTOML {
    public indirect enum Value: Equatable, Sendable {
        case string(String), int(Int), bool(Bool), array([Value]), table([String: Value])
    }

    public struct Document: Equatable, Sendable {
        public var root: [String: Value] = [:]
        public var arrays: [String: [[String: Value]]] = [:]
    }

    public static func parse(_ text: String) throws -> Document {
        var doc = Document()
        var current: (name: String, index: Int)?
        for (i, raw) in text.components(separatedBy: .newlines).enumerated() {
            let n = i + 1
            var p = Parser(Array(raw), line: n)
            p.skipSpace()
            if p.atEnd || p.peek == "#" { continue }
            if p.peek == "[" {
                guard raw.trimmingCharacters(in: .whitespaces).hasPrefix("[["),
                      let close = raw.range(of: "]]") else {
                    throw ProjectFile.ParseError.toml(line: n, "only [[tunnel]] sections are read.")
                }
                let open = raw.range(of: "[[")!
                let name = raw[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
                let rest = raw[close.upperBound...].trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty, rest.isEmpty || rest.hasPrefix("#") else {
                    throw ProjectFile.ParseError.toml(line: n, "write a section as [[tunnel]].")
                }
                doc.arrays[name, default: []].append([:])
                current = (name, doc.arrays[name]!.count - 1)
                continue
            }
            let key = try p.key()
            p.skipSpace()
            guard p.take() == "=" else { throw ProjectFile.ParseError.toml(line: n, "expected = after \(key).") }
            p.skipSpace()
            let v = try p.value()
            p.skipSpace()
            guard p.atEnd || p.peek == "#" else { throw ProjectFile.ParseError.toml(line: n, "unexpected text after the value.") }
            if let c = current {
                if doc.arrays[c.name]![c.index][key] != nil { throw ProjectFile.ParseError.toml(line: n, "\(key) is set twice.") }
                doc.arrays[c.name]![c.index][key] = v
            } else {
                doc.root[key] = v
            }
        }
        return doc
    }

    struct Parser {
        let c: [Character]
        var i = 0
        let line: Int
        init(_ c: [Character], line: Int) { self.c = c; self.line = line }
        var atEnd: Bool { i >= c.count }
        var peek: Character? { atEnd ? nil : c[i] }
        mutating func take() -> Character? { defer { i += 1 }; return peek }
        mutating func skipSpace() { while let ch = peek, ch == " " || ch == "\t" { i += 1 } }
        func fail(_ m: String) -> Error { ProjectFile.ParseError.toml(line: line, m) }

        mutating func key() throws -> String {
            if peek == "\"" { guard case .string(let s) = try value() else { throw fail("bad key.") }; return s }
            var s = ""
            while let ch = peek, ch.isLetter || ch.isNumber || ch == "_" || ch == "-" { s.append(ch); i += 1 }
            if s.isEmpty { throw fail("expected a name.") }
            return s
        }

        mutating func value() throws -> Value {
            guard let ch = peek else { throw fail("expected a value.") }
            switch ch {
            case "\"":
                i += 1
                var s = ""
                while let x = take() {
                    if x == "\"" { return .string(s) }
                    if x == "\\" {
                        switch take() {
                        case "n": s.append("\n")
                        case "t": s.append("\t")
                        case "\"": s.append("\"")
                        case "\\": s.append("\\")
                        default: throw fail("unknown escape in a string.")
                        }
                    } else {
                        s.append(x)
                    }
                }
                throw fail("a string isn't closed.")
            case "'":
                i += 1
                var s = ""
                while let x = take() {
                    if x == "'" { return .string(s) }
                    s.append(x)
                }
                throw fail("a string isn't closed.")
            case "[":
                i += 1
                var list: [Value] = []
                while true {
                    skipSpace()
                    if peek == "]" { i += 1; return .array(list) }
                    list.append(try value())
                    skipSpace()
                    if peek == "," { i += 1; continue }
                    if peek == "]" { i += 1; return .array(list) }
                    throw fail("expected , or ] in a list (lists must fit on one line).")
                }
            case "{":
                i += 1
                var table: [String: Value] = [:]
                skipSpace()
                if peek == "}" { i += 1; return .table(table) }
                while true {
                    skipSpace()
                    let k = try key()
                    skipSpace()
                    guard take() == "=" else { throw fail("expected = in { }.") }
                    skipSpace()
                    table[k] = try value()
                    skipSpace()
                    if peek == "," { i += 1; continue }
                    if peek == "}" { i += 1; return .table(table) }
                    throw fail("expected , or } in { }.")
                }
            default:
                var s = ""
                while let x = peek, x.isLetter || x.isNumber || x == "_" || x == "-" || x == "+" { s.append(x); i += 1 }
                if s == "true" { return .bool(true) }
                if s == "false" { return .bool(false) }
                if let n = Int(s.replacingOccurrences(of: "_", with: "")) { return .int(n) }
                throw fail("\(s.isEmpty ? String(ch) : s) isn't a value Tunnels reads. Put text in quotes.")
            }
        }
    }
}
