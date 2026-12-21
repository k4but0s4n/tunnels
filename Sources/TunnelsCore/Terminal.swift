import Foundation

/// How a terminal tab reaches its server (see `Supervisor.terminalPlan`).
public enum TerminalPlan: Equatable, Sendable {
    /// Over an open connection (a tunnel's, or another tab's): no new login.
    /// `via` says whose, in words.
    case reuse(arguments: [String], via: String, controlPath: String)
    /// One new login, already counted toward the limit. Its connection is
    /// shared at `controlPath` while it lasts.
    case login(arguments: [String], controlPath: String?)
    /// Not now, in words (login limit, missing key…).
    case refused(String)
}

/// The terminal's host list, as in the Terminal mockup: the servers of your
/// tunnels by group, then hosts only in ~/.ssh/config, recent ones first in
/// each section.
public struct HostList: Equatable, Sendable {
    public struct Host: Equatable, Sendable, Identifiable {
        /// The tunnel it came from, or the ~/.ssh/config alias.
        public var id: String
        public var name: String
        public var detail: String
        /// A tunnel to the same server that is up, so a tab costs no login.
        public var tunnelUp: String?
        public var server: Tunnel

        public init(id: String, name: String, detail: String, tunnelUp: String?, server: Tunnel) {
            self.id = id
            self.name = name
            self.detail = detail
            self.tunnelUp = tunnelUp
            self.server = server
        }
    }

    public struct Section: Equatable, Sendable {
        public var title: String
        public var hosts: [Host]

        public init(title: String, hosts: [Host]) {
            self.title = title
            self.hosts = hosts
        }
    }

    public var sections: [Section]

    public static let configTitle = "From ~/.ssh/config"

    public static func make(tunnels: [Tunnel], config: [Tunnel], up: Set<UUID>, recents: [String]) -> HostList {
        func rank(_ id: String) -> Int { recents.firstIndex(of: id) ?? Int.max }
        // One entry per server (host, port, user): the first tunnel names it.
        var seen = Set<String>()
        var byGroup: [String: [Host]] = [:]
        var order: [String] = []
        for t in tunnels where t.shareRelay == nil {
            let key = "\(t.user)@\(t.host.lowercased()):\(t.port)"
            guard seen.insert(key).inserted else { continue }
            let upName = tunnels.first { up.contains($0.id) && $0.host == t.host && $0.port == t.port && $0.user == t.user }?.name
            var detail = "\(t.user)@\(t.host)" + (t.port == 22 ? "" : ":\(t.port)")
            if !t.jumpChain.isEmpty { detail += " · via " + t.jumpChain.map(\.host).joined(separator: ", ") }
            if let u = upName { detail += " · \(u) up" }
            let g = Tunnel.cleanGroup(t.group) ?? "Personal"
            if byGroup[g] == nil { order.append(g) }
            byGroup[g, default: []].append(Host(id: t.id.uuidString, name: t.name, detail: detail, tunnelUp: upName, server: t))
        }
        var sections = order.map { Section(title: $0, hosts: byGroup[$0]!.enumerated().sorted {
            (rank($0.element.id), $0.offset) < (rank($1.element.id), $1.offset)
        }.map(\.element)) }
        let extra = config.filter { c in !seen.contains("\(c.user)@\(c.host.lowercased()):\(c.port)") }
            .map { c in Host(id: "config:" + (c.sshConfigHost ?? c.name), name: c.sshConfigHost ?? c.name,
                             detail: "\(c.user)@\(c.host)" + (c.port == 22 ? "" : ":\(c.port)"), tunnelUp: nil, server: c) }
            .sorted { (rank($0.id), $0.name) < (rank($1.id), $1.name) }
        if !extra.isEmpty { sections.append(Section(title: configTitle, hosts: extra)) }
        return HostList(sections: sections)
    }

    public var all: [Host] { sections.flatMap(\.hosts) }

    /// Hosts whose name or address contains every word of `query`.
    public func search(_ query: String) -> [Host] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return all }
        return all.filter { h in
            let text = (h.name + " " + h.detail).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }
}

/// "user@host", "user@host:2222", "host" for Quick connect's new host line.
public struct QuickHost: Equatable, Sendable {
    public var user: String
    public var host: String
    public var port: Int

    public init(user: String, host: String, port: Int) {
        self.user = user
        self.host = host
        self.port = port
    }

    public static func parse(_ s: String, defaultUser: String = NSUserName()) -> QuickHost? {
        var rest = s.trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("ssh ") { rest = String(rest.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
        guard !rest.isEmpty, !rest.contains(" "), !rest.hasPrefix("-") else { return nil }
        var user = defaultUser
        if let at = rest.lastIndex(of: "@") {
            user = String(rest[..<at])
            rest = String(rest[rest.index(after: at)...])
            guard !user.isEmpty else { return nil }
        }
        var port = 22
        if rest.hasPrefix("[") , let close = rest.firstIndex(of: "]") {
            let host = String(rest[rest.index(after: rest.startIndex)..<close])
            let after = rest[rest.index(after: close)...]
            if after.hasPrefix(":") { guard let p = Int(after.dropFirst()), (1...65535).contains(p) else { return nil }; port = p }
            else if !after.isEmpty { return nil }
            return host.isEmpty ? nil : QuickHost(user: user, host: host, port: port)
        }
        if rest.filter({ $0 == ":" }).count == 1, let colon = rest.firstIndex(of: ":") {
            guard let p = Int(rest[rest.index(after: colon)...]), (1...65535).contains(p) else { return nil }
            port = p
            rest = String(rest[..<colon])
        }
        guard !rest.isEmpty, rest.allSatisfy({ $0.isLetter || $0.isNumber || ".-_:".contains($0) }) else { return nil }
        return QuickHost(user: user, host: rest, port: port)
    }
}

/// Finds dev servers starting in a terminal's output ("Local:
/// http://localhost:3000", "listening on port 8080") so the tab can offer a
/// forward, as in the mockup.
public struct PortSniffer: Sendable {
    private var pending = ""
    private var offered = Set<Int>()

    public init() {}

    /// Feed raw output; returns ports seen for the first time.
    public mutating func feed(_ text: String) -> [Int] {
        pending += Self.stripEscapes(text)
        var found: [Int] = []
        while let nl = pending.firstIndex(where: \.isNewline) {
            let line = String(pending[..<nl])
            pending = String(pending[pending.index(after: nl)...])
            for p in Self.ports(in: line) where offered.insert(p).inserted { found.append(p) }
        }
        if pending.count > 4096 { pending = String(pending.suffix(1024)) }
        return found
    }

    public static func ports(in line: String) -> [Int] {
        let l = line.lowercased()
        var out: [Int] = []
        // http://localhost:3000, http://127.0.0.1:8000/, http://0.0.0.0:5173
        for host in ["localhost:", "127.0.0.1:", "0.0.0.0:", "[::]:", "[::1]:"] {
            var search = l[...]
            while let r = search.range(of: host) {
                let digits = search[r.upperBound...].prefix { $0.isNumber }
                if let p = Int(digits), (1024...65535).contains(p) { out.append(p) }
                search = search[r.upperBound...]
            }
        }
        // "listening on port 8080", "running on port 4000"
        for marker in ["on port ", "listening on :", "port: "] {
            if let r = l.range(of: marker) {
                let digits = l[r.upperBound...].prefix { $0.isNumber }
                if let p = Int(digits), (1024...65535).contains(p), !out.contains(p) { out.append(p) }
            }
        }
        // In the order they appear in the line.
        func at(_ p: Int) -> Int { l.range(of: ":\(p)").map { l.distance(from: l.startIndex, to: $0.lowerBound) } ?? Int.max }
        return out.reduce(into: [Int]()) { if !$0.contains($1) { $0.append($1) } }.sorted { at($0) < at($1) }
    }

    /// Drops terminal colour and cursor codes.
    static func stripEscapes(_ s: String) -> String {
        var out = ""
        var it = s.unicodeScalars.makeIterator()
        while let c = it.next() {
            if c == "\u{1B}" {
                guard let n = it.next() else { break }
                if n == "[" { while let x = it.next(), !(0x40...0x7E).contains(x.value) {} }
                else if n == "]" { while let x = it.next(), x != "\u{07}", x != "\u{1B}" {} }
                continue
            }
            out.unicodeScalars.append(c)
        }
        return out
    }
}

/// Saved commands for the terminal (snippets.json), as in Quick connect's
/// "Snippet: pi reboot · asks first".
public struct Snippet: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var command: String
    /// Asks before sending, for anything that changes the server.
    public var asksFirst: Bool

    public init(id: UUID = UUID(), name: String, command: String, asksFirst: Bool? = nil) {
        self.id = id
        self.name = name
        self.command = command
        self.asksFirst = asksFirst ?? Snippet.looksRisky(command)
    }

    /// sudo, rm, reboot, shutdown, kill, drop, docker rm/stop… ask first by default.
    public static func looksRisky(_ command: String) -> Bool {
        let words = command.lowercased().split(whereSeparator: { " ;|&\n".contains($0) }).map(String.init)
        let risky: Set<String> = ["sudo", "rm", "reboot", "shutdown", "poweroff", "halt", "kill", "killall", "pkill",
                                  "mkfs", "dd", "truncate", "drop", "systemctl", "docker", "kubectl"]
        return words.contains { risky.contains($0) }
    }

    /// The text sent to the terminal: the command and Enter.
    public var typed: String { command.hasSuffix("\n") ? command : command + "\n" }
}

public struct SnippetStore: Sendable {
    public let url: URL
    public init(url: URL = AppPaths.directory.appendingPathComponent("snippets.json")) { self.url = url }

    public func load() -> [Snippet] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Snippet].self, from: d)) ?? []
    }

    public func save(_ list: [Snippet]) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try e.encode(list).write(to: url, options: .atomic)
    }
}

/// Recently opened hosts, newest first (terminal-recents.json).
public struct TerminalRecents: Sendable {
    public let url: URL
    public init(url: URL = AppPaths.directory.appendingPathComponent("terminal-recents.json")) { self.url = url }
    public func load() -> [String] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([String].self, from: d)) ?? []
    }
    public func add(_ id: String) {
        let list = [id] + load().filter { $0 != id }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Array(list.prefix(20))).write(to: url, options: .atomic)
    }
}
