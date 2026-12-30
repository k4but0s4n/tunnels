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

/// The terminal's host list: every host once, by group, the ones used last
/// first in each. It holds the hosts saved in Tunnels, the servers of your
/// tunnels and the hosts in ~/.ssh/config; the ones without a group come last.
public struct HostList: Equatable, Sendable {
    public struct Host: Equatable, Sendable, Identifiable {
        /// The tunnel it came from, or the ~/.ssh/config alias.
        public var id: String
        public var name: String
        public var detail: String
        /// A tunnel to the same server that is up, so a tab costs no login.
        public var tunnelUp: String?
        public var server: Tunnel
        /// Set for a host from the host editor: its login and session options.
        public var saved: SavedHost?
        /// Entries of the same name that go somewhere else, in words. They
        /// aren't listed themselves: "root@10.0.0.4 in ~/.ssh/config".
        public var also: [String] = []

        public init(id: String, name: String, detail: String, tunnelUp: String?, server: Tunnel, saved: SavedHost? = nil) {
            self.id = id
            self.name = name
            self.detail = detail
            self.tunnelUp = tunnelUp
            self.server = server
            self.saved = saved
        }

        static let configPrefix = "config:"
        public static func savedID(_ id: UUID) -> String { "saved:" + id.uuidString }

        /// No AI gets anything from its sessions, as it is set now: also in a
        /// session that was open before.
        public func neverAI(_ now: [SavedHost]) -> Bool { (now.first { $0.id == saved?.id } ?? saved)?.neverAI == true }

        /// It is only in ~/.ssh/config.
        public var isFromConfig: Bool { id.hasPrefix(Self.configPrefix) }

        /// "deploy@web-1.example.com:2222"
        public var address: String { HostList.address(server) }

        /// Where a host that isn't saved in Tunnels comes from.
        public var origin: String? { saved != nil ? nil : isFromConfig ? "~/.ssh/config" : "Your tunnels" }

        /// It logs in with a key file, and none is named: ~/.ssh/config has
        /// no IdentityFile for it. It can't connect until one is picked.
        public var needsKey: Bool {
            saved?.auth != .password && server.agent == nil && saved?.auth != .agent && server.keyPath.isEmpty
        }

        /// This host to edit: its own settings when it is saved, else new
        /// ones that log in the same way. Saving those leaves the tunnel or
        /// ~/.ssh/config as it is.
        public var editable: SavedHost {
            if let saved { return saved }
            var s = SavedHost(from: server, name: name)
            if isFromConfig { s.configAlias = String(id.dropFirst(Self.configPrefix.count)) }
            return s
        }

        /// What saving an edit of it does, in words; nil when it is saved already.
        public var editNote: String? {
            if saved != nil { return nil }
            return "Saved in Tunnels. " + (isFromConfig ? "Your ~/.ssh/config stays as it is." : "The tunnel stays as it is.")
        }

        /// This host once it is saved as `s`, for its open sessions; nil when
        /// `s` goes to another server. A changed login counts from the next
        /// session: an open one keeps what it logged in with.
        public func adopting(_ s: SavedHost) -> Host? {
            guard s.host.lowercased() == server.host.lowercased(), s.port == server.port, s.user == server.user else { return nil }
            var h = self
            h.id = Self.savedID(s.id)
            h.name = s.name
            let was = editable
            if s.auth == was.auth, s.identity == was.identity, s.agent == was.agent, s.jumps == was.jumps, s.proxy == was.proxy { h.saved = s }
            return h
        }

        /// The tunnel to this server: the one it came from, else one to the
        /// same address, as for a host saved in Tunnels.
        public func tunnel(in tunnels: [Tunnel]) -> Tunnel? {
            tunnels.first { $0.id == server.id }
                ?? tunnels.first { !$0.isShare && $0.host.lowercased() == server.host.lowercased() && $0.port == server.port && $0.user == server.user }
        }

        /// This host with a theme of its own; nil is the one in Settings. A
        /// host that isn't saved yet becomes a saved one, with a new id. Nil
        /// when there is nothing to change.
        public func themed(_ theme: String?) -> Host? {
            guard saved?.theme != theme else { return nil }
            var h = self
            if saved == nil {
                let s = editable
                h.saved = s
                h.id = Self.savedID(s.id)
            }
            h.saved?.theme = theme
            return h
        }

        /// What picking a theme for it does, in words.
        public var themeNote: String {
            if saved != nil { return "Changes this host only, also in sessions that are open." }
            return "Picking one saves this host in Tunnels." + (isFromConfig ? " Your ~/.ssh/config stays as it is." : "")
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

    /// The hosts without a group, last in the list.
    public static let noGroup = "No group"

    static func address(_ t: Tunnel) -> String { "\(t.user)@\(t.host)" + (t.port == 22 ? "" : ":\(t.port)") }
    private static func key(_ t: Tunnel) -> String { "\(t.user)@\(t.host.lowercased()):\(t.port)" }

    public static func make(tunnels: [Tunnel], config: [Tunnel], up: Set<UUID>, recents: [String],
                            saved: [SavedHost] = []) -> HostList {
        var hosts: [Host] = []
        var groups: [String?] = []
        // Servers that are listed already, so that a tunnel to one, or
        // another name for it in ~/.ssh/config, isn't a host of its own.
        var servers = Set<String>()
        var byName: [String: Int] = [:]

        func add(_ h: Host, group: String?) {
            hosts.append(h)
            groups.append(Tunnel.cleanGroup(group))
            if byName[h.name.lowercased()] == nil { byName[h.name.lowercased()] = hosts.count - 1 }
        }
        /// An entry with a listed host's name belongs to that host.
        func fold(_ t: Tunnel, _ i: Int, _ place: String) {
            let words = address(t) + " in " + place
            if key(t) != key(hosts[i].server), !hosts[i].also.contains(words) { hosts[i].also.append(words) }
        }
        func upName(_ s: Tunnel) -> String? { tunnels.first { up.contains($0.id) && $0.host == s.host && $0.port == s.port && $0.user == s.user }?.name }

        // Every saved host is listed: only here can it be edited or deleted.
        let aliases = Dictionary(config.map { (($0.sshConfigHost ?? $0.name).lowercased(), key($0)) }, uniquingKeysWith: { a, _ in a })
        var standsFor: [String: Int] = [:]
        for h in saved {
            let server = h.server
            let up = upName(server)
            var detail = h.address
            if !h.jumps.isEmpty { detail += " · via " + h.jumps.map(\.host).joined(separator: ", ") }
            if let p = h.proxy { detail += " · " + p.summary }
            if let up { detail += " · \(up) up" }
            add(Host(id: Host.savedID(h.id), name: h.name, detail: detail, tunnelUp: up, server: server, saved: h), group: h.group)
            // It takes the place of its own ~/.ssh/config entry only: other
            // names there for the same server stay. Any other saved host
            // stands for the server under every name.
            if let a = h.configAlias?.lowercased(), aliases[a] != nil {
                if standsFor[a] == nil { standsFor[a] = hosts.count - 1 }
            } else if aliases[h.name.lowercased()] != key(server) {
                servers.insert(key(server))
            }
        }
        let savedServers = Set(hosts.map { key($0.server) })
        for t in tunnels where t.shareRelay == nil {
            // A server with a tunnel is listed under that name, not also
            // under the ones in ~/.ssh/config.
            let known = !servers.insert(key(t)).inserted || savedServers.contains(key(t))
            if known { continue }
            // Two tunnels may share a name and go to two servers.
            if let i = byName[t.name.lowercased()], hosts[i].saved != nil { fold(t, i, "your tunnels"); continue }
            let up = upName(t)
            var detail = address(t)
            if !t.jumpChain.isEmpty { detail += " · via " + t.jumpChain.map(\.host).joined(separator: ", ") }
            if let up { detail += " · \(up) up" }
            add(Host(id: t.id.uuidString, name: t.name, detail: detail, tunnelUp: up, server: t), group: t.group)
        }
        for c in config {
            let alias = c.sshConfigHost ?? c.name
            if let i = standsFor[alias.lowercased()] ?? byName[alias.lowercased()] { fold(c, i, "~/.ssh/config"); continue }
            if servers.contains(key(c)) { continue }
            add(Host(id: Host.configPrefix + alias, name: alias, detail: address(c), tunnelUp: nil, server: c), group: c.group)
        }

        func rank(_ id: String) -> Int { recents.firstIndex(of: id) ?? Int.max }
        var sections: [Section] = []
        var place: [String: Int] = [:]
        for (h, g) in zip(hosts, groups) {
            let title = g ?? noGroup
            if place[title.lowercased()] == nil {
                place[title.lowercased()] = sections.count
                sections.append(Section(title: title, hosts: []))
            }
            sections[place[title.lowercased()]!].hosts.append(h)
        }
        for i in sections.indices {
            sections[i].hosts.sort { (rank($0.id), $0.name.lowercased(), $0.id) < (rank($1.id), $1.name.lowercased(), $1.id) }
        }
        if let i = place[noGroup.lowercased()] { sections.append(sections.remove(at: i)) }
        return HostList(sections: sections)
    }

    /// The list without the hosts put away with "Hide", and those hosts.
    public func hiding(_ ids: Set<String>) -> (shown: HostList, hidden: [Host]) {
        let shown = sections.map { Section(title: $0.title, hosts: $0.hosts.filter { !ids.contains($0.id) }) }.filter { !$0.hosts.isEmpty }
        return (HostList(sections: shown), all.filter { ids.contains($0.id) })
    }

    /// All that is one row under Servers with `h`: a server is one address and
    /// port there, whatever it is called and however many hosts lead to it.
    public func sameServer(_ h: Host) -> [Host] {
        all.filter { $0.server.host == h.server.host && $0.server.port == h.server.port }
    }

    /// The entries that only show now that another one is gone: what was
    /// listed under a saved host, from a tunnel or ~/.ssh/config. Deleting a
    /// host deletes these too, else it would be back at once.
    public func uncovered(since before: HostList) -> Set<String> {
        Set(all.filter { $0.saved == nil }.map(\.id)).subtracting(before.all.map(\.id))
    }

    public var all: [Host] { sections.flatMap(\.hosts) }

    /// Hosts whose name or address contains every word of `query`.
    public func search(_ query: String) -> [Host] {
        let words = query.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return all }
        return all.filter { h in
            let text = ([h.name, h.detail] + (h.saved?.tags ?? [])).joined(separator: " ").lowercased()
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
/// forward, as in the mockup. A list of ports that were open already
/// (`docker ps`, `ss`), a failed connection and a typed command are not that.
public struct PortSniffer: Sendable {
    /// The offers kept in a session, the newest: more would cover it.
    public static let shown = 2
    private var pending = ""
    private var offered = Set<Int>()

    public init() {}

    /// Feed raw output; returns ports seen for the first time.
    public mutating func feed(_ text: String) -> [Int] {
        pending += Self.stripEscapes(text)
        var found: [Int] = []
        // Not at "\r" alone: a shell sends it inside a long command that is typed.
        while let nl = pending.firstIndex(where: { $0 == "\n" || $0 == "\r\n" }) {
            let line = String(pending[..<nl].drop { $0 == "\r" })
            pending = String(pending[pending.index(after: nl)...])
            for p in Self.ports(in: line) where offered.insert(p).inserted { found.append(p) }
        }
        if pending.count > 4096 { pending = String(pending.suffix(1024)) }
        return found
    }

    public static func ports(in line: String) -> [Int] {
        guard !isListing(line) else { return [] }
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

    /// A row of `docker ps`, `docker port`, `ss`, `netstat` or `lsof`, a
    /// connection that failed, or a command behind a prompt such as "ops@web-1:~$ ".
    private static func isListing(_ line: String) -> Bool {
        if line.range(of: #":\d+(-\d+)?->\d+|/(tcp|udp) -> |\b(LISTEN|ESTABLISHED|ESTAB|(TIME|CLOSE)[_-]WAIT)\b"#, options: .regularExpression) != nil { return true }
        let l = line.lowercased()
        if ["connection refused", "failed to connect", "couldn't connect", "could not connect"].contains(where: l.contains) { return true }
        return line.range(of: #"^(\(\S+\) )?\[?[^\s@]+@[^$#]*[$#] "#, options: .regularExpression) != nil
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
    /// Only offered on this server (its host name), when set.
    public var host: String?
    /// The project whose `.tunnels.toml` it came from; nil for the person's own.
    public var project: String?

    public init(id: UUID = UUID(), name: String, command: String, asksFirst: Bool? = nil,
                host: String? = nil, project: String? = nil) {
        self.id = id
        self.name = name
        self.command = command
        self.asksFirst = asksFirst ?? Snippet.looksRisky(command)
        self.host = host
        self.project = project
    }

    /// The same id every time the same file is read, so a reread changes nothing.
    public static func stableID(_ key: String) -> UUID {
        func h(_ seed: UInt64) -> UInt64 {
            var v = seed
            for b in key.utf8 { v = (v ^ UInt64(b)) &* 0x100000001b3 }
            return v
        }
        let a = h(0xcbf29ce484222325), b = h(0x84222325cbf29ce4)
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 { bytes[i] = UInt8(truncatingIfNeeded: a >> (8 * UInt64(i))); bytes[8 + i] = UInt8(truncatingIfNeeded: b >> (8 * UInt64(i))) }
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// Whether it belongs in a tab on `host`.
    public func applies(to host: String) -> Bool {
        guard let h = self.host else { return true }
        return h.caseInsensitiveCompare(host) == .orderedSame
    }

    /// The person's own first, then project ones, each only where it applies.
    public static func offered(own: [Snippet], projects: [Snippet], host: String) -> [Snippet] {
        (own + projects).filter { $0.applies(to: host) }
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
        try AppPaths.writePrivate(try e.encode(list), to: url)
    }
}

/// Recently opened hosts, newest first (terminal-recents.json), with when.
public struct TerminalRecents: Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var id: String
        public var at: Date?
        public init(id: String, at: Date?) { self.id = id; self.at = at }
    }
    /// Enough for the list to say of every host when it was last used.
    static let kept = 500
    public let url: URL
    public init(url: URL = AppPaths.directory.appendingPathComponent("terminal-recents.json")) { self.url = url }

    /// Newest first. A file from before times were kept still reads.
    public func entries() -> [Entry] {
        guard let d = try? Data(contentsOf: url) else { return [] }
        if let list = try? JSONDecoder().decode([Entry].self, from: d) { return list }
        return ((try? JSONDecoder().decode([String].self, from: d)) ?? []).map { Entry(id: $0, at: nil) }
    }
    public func load() -> [String] { entries().map(\.id) }
    public func add(_ id: String, at: Date = Date()) {
        let list = [Entry(id: id, at: at)] + entries().filter { $0.id != id }
        write(list)
    }

    /// A host got another id, by being saved: it keeps its place and time.
    public func rename(_ id: String, to new: String) {
        let list = entries()
        guard id != new, list.contains(where: { $0.id == id }) else { return }
        write(list.filter { $0.id != new }.map { $0.id == id ? Entry(id: new, at: $0.at) : $0 })
    }

    private func write(_ list: [Entry]) {
        if let d = try? JSONEncoder().encode(Array(list.prefix(Self.kept))) { try? AppPaths.writePrivate(d, to: url) }
    }
}

extension Wording {
    /// "just now", "5 min ago", "3 d ago".
    public static func ago(_ date: Date, now: Date) -> String {
        let s = now.timeIntervalSince(date)
        if s < 60 { return "just now" }
        if s < 86_400 { return duration(s) + " ago" }
        return "\(Int(s / 86_400)) d ago"
    }
}

/// The panel's "Shells" list: hosts with open tabs first, then the most
/// recent others, each saying how many tabs it has or when it was last used.
public enum ShellList {
    public struct Row: Equatable, Sendable, Identifiable {
        public var host: HostList.Host
        public var openTabs: Int
        public var note: String
        public var id: String { host.id }
    }

    /// `recent` false: only hosts with a tab still connected (the panel);
    /// true: those, then recent ones (the Dock menu).
    public static func make(hosts: [HostList.Host], openTabs: [String], recents: [TerminalRecents.Entry],
                            limit: Int = 3, recent: Bool = true, now: Date = Date()) -> [Row] {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for id in openTabs {
            if counts[id] == nil { order.append(id) }
            counts[id, default: 0] += 1
        }
        if recent { for r in recents where counts[r.id] == nil && !order.contains(r.id) { order.append(r.id) } }
        let when = Dictionary(recents.map { ($0.id, $0.at) }, uniquingKeysWith: { a, _ in a })
        var rows: [Row] = []
        for id in order {
            guard let h = hosts.first(where: { $0.id == id }) else { continue }
            let n = counts[id] ?? 0
            let note: String
            if n > 0 { note = n == 1 ? "Connected" : "Connected · \(n) tabs" }
            else if let at = when[id] ?? nil { note = Wording.ago(at, now: now) }
            else { note = "" }
            rows.append(Row(host: h, openTabs: n, note: note))
            if rows.count == limit { break }
        }
        return rows
    }
}

/// Keeping a shell alive on the server across closed tabs and lost Wi-Fi:
/// each tab joins the session "tunnels", or starts it, when the multiplexer
/// is installed there; otherwise it is a plain login shell.
public enum Reattach: String, CaseIterable, Sendable {
    case off, tmux, zellij

    public static let sessionName = "tunnels"

    /// The command run on the server, or nil for a plain shell.
    public var command: String? {
        switch self {
        case .off: return nil
        case .tmux:
            return "command -v tmux >/dev/null 2>&1 && exec tmux new -A -s \(Self.sessionName) || exec \"$SHELL\" -l"
        case .zellij:
            return "command -v zellij >/dev/null 2>&1 && exec zellij attach -c \(Self.sessionName) || exec \"$SHELL\" -l"
        }
    }

    /// "tmux session "tunnels" · "
    public var note: String {
        self == .off ? "" : "\(rawValue) session \"\(Self.sessionName)\" · "
    }

    public var title: String {
        switch self {
        case .off: return "Don't reattach"
        case .tmux: return "Reattach to tmux"
        case .zellij: return "Reattach to zellij"
        }
    }
}

/// When a tab whose connection dropped (sleep, Wi-Fi change, a server
/// restart) is opened again by itself. Only a tab that was connected and
/// ended with ssh's own error (255, not the shell's exit), at most twice in a
/// row without getting back in, and only while there is a network; the
/// login limit still applies to every try.
public enum TabReconnect {
    public static let maxTries = 2

    public enum Decision: Equatable, Sendable {
        /// Leave the tab as it ended.
        case no
        /// Wait for the network or the Mac to wake.
        case whenOnline
        /// Try again after a short pause.
        case now
    }

    /// The exit code in what `waitpid` gives: 255 from 65280, as a shell
    /// would say it, with 128 and the signal's number for a killed program.
    public static func exitCode(waitStatus s: Int32) -> Int32 {
        s & 0x7f == 0 ? (s >> 8) & 0xff : 128 + (s & 0x7f)
    }

    public static func decide(exitCode: Int32?, wasConnected: Bool, tries: Int, online: Bool) -> Decision {
        guard exitCode == 255, wasConnected, tries < maxTries else { return .no }
        return online ? .now : .whenOnline
    }
}

/// Which dropped tabs reopen by themselves, and when. Each pending reopen
/// is tied to one tab (a reopened tab gets a new id) and, for the short
/// pause, to one attempt, so a late timer or wake can never act on a tab
/// that was closed or already replaced. A drop schedules at most one reopen,
/// so it costs at most one login.
public struct TabRetryBook: Equatable, Sendable {
    public enum Pending: Equatable, Sendable {
        /// The short pause after a drop while online; `attempt` names it.
        case pause(attempt: UUID)
        /// Waiting for the network or the Mac to wake.
        case network
    }

    public private(set) var pending: [UUID: Pending] = [:]

    public init() {}

    /// A tab's connection ended with `decision`. Returns the attempt to
    /// pass back to `pauseOver` when a short pause starts, else nil. A tab
    /// that already has a reopen pending (its second pane ending too) keeps
    /// the one it has.
    public mutating func dropped(tab: UUID, decision: TabReconnect.Decision) -> UUID? {
        guard pending[tab] == nil else { return nil }
        switch decision {
        case .no:
            return nil
        case .whenOnline:
            pending[tab] = .network
            return nil
        case .now:
            let attempt = UUID()
            pending[tab] = .pause(attempt: attempt)
            return attempt
        }
    }

    /// The pause for `attempt` is over: true when the tab should reopen now.
    /// False when the tab was closed, already reopened, or the Mac slept in
    /// between (it then waits for the network instead).
    public mutating func pauseOver(tab: UUID, attempt: UUID) -> Bool {
        guard pending[tab] == .pause(attempt: attempt) else { return false }
        pending[tab] = nil
        return true
    }

    /// The Mac is going to sleep: a pause would end before Wi-Fi is back
    /// and spend a login on a connection that can't work, so every pending
    /// pause waits for the network instead.
    public mutating func willSleep() {
        for (tab, p) in pending where p != .network { pending[tab] = .network }
    }

    /// The network is back (or the Mac woke with it): the tabs to reopen
    /// now, each once. `open` is the tabs still in the window.
    public mutating func networkBack(open: [UUID]) -> [UUID] {
        let due = open.filter { pending[$0] == .network }
        for t in due { pending[t] = nil }
        // A tab no longer in the window can't come back: drop what's left of it.
        let still = Set(open)
        for t in pending.keys where !still.contains(t) { pending[t] = nil }
        return due
    }

    /// The tab was closed or reopened by hand: nothing reopens it later.
    public mutating func forget(tab: UUID) {
        pending[tab] = nil
    }

    public func isWaitingForNetwork(_ tab: UUID) -> Bool { pending[tab] == .network }
}

/// The terminal's colours. Each has a background, text, cursor and the 16
/// ANSI colours, as "#rrggbb".
public struct TerminalTheme: Equatable, Sendable, Identifiable {
    public var name: String
    public var background: String
    public var foreground: String
    public var cursor: String
    public var ansi: [String]
    public var id: String { name }

    public init(name: String, background: String, foreground: String, cursor: String, ansi: [String]) {
        self.name = name
        self.background = background
        self.foreground = foreground
        self.cursor = cursor
        self.ansi = ansi
    }

    public static let tunnels = TerminalTheme(
        name: "Tunnels", background: "#1c1d20", foreground: "#e6e6ea", cursor: "#2f6fde",
        ansi: ["#1c1d20", "#e5534b", "#57ab5a", "#c69026", "#539bf5", "#b083f0", "#39c5cf", "#c5c7cc",
               "#6e7076", "#ff7b72", "#7ee787", "#e3b341", "#79c0ff", "#d2a8ff", "#56d4dd", "#ffffff"])
    public static let solarizedDark = TerminalTheme(
        name: "Solarized Dark", background: "#002b36", foreground: "#93a1a1", cursor: "#93a1a1",
        ansi: ["#073642", "#dc322f", "#859900", "#b58900", "#268bd2", "#d33682", "#2aa198", "#eee8d5",
               "#586e75", "#cb4b16", "#93a1a1", "#839496", "#839496", "#6c71c4", "#93a1a1", "#fdf6e3"])
    public static let solarizedLight = TerminalTheme(
        name: "Solarized Light", background: "#fdf6e3", foreground: "#586e75", cursor: "#586e75",
        ansi: ["#073642", "#dc322f", "#859900", "#b58900", "#268bd2", "#d33682", "#2aa198", "#eee8d5",
               "#002b36", "#cb4b16", "#586e75", "#657b83", "#839496", "#6c71c4", "#93a1a1", "#fdf6e3"])
    public static let oneDark = TerminalTheme(
        name: "One Dark", background: "#282c34", foreground: "#abb2bf", cursor: "#528bff",
        ansi: ["#282c34", "#e06c75", "#98c379", "#e5c07b", "#61afef", "#c678dd", "#56b6c2", "#abb2bf",
               "#5c6370", "#e06c75", "#98c379", "#e5c07b", "#61afef", "#c678dd", "#56b6c2", "#ffffff"])
    public static let plainLight = TerminalTheme(
        name: "Light", background: "#ffffff", foreground: "#1f2328", cursor: "#0969da",
        ansi: ["#24292f", "#cf222e", "#116329", "#4d2d00", "#0969da", "#8250df", "#1b7c83", "#6e7781",
               "#57606a", "#a40e26", "#1a7f37", "#633c01", "#218bff", "#a475f9", "#3192aa", "#8c959f"])

    /// "Same as the app": light text area in a light window, dark in a dark
    /// one. It has no colours of its own: `named(_:dark:)` picks them.
    public static let sameAsApp = "Same as the app"
    public static let appLight = TerminalTheme(
        name: "Tunnels Light", background: "#fbfbfc", foreground: "#1d1d1f", cursor: "#1d1d1f",
        ansi: ["#1d1d1f", "#b3261e", "#1b7a3d", "#8a5200", "#0a50b0", "#7a3fb8", "#0f6f7c", "#5f6068",
               "#5f6068", "#c4372d", "#1e7d3a", "#9a6200", "#0a62d6", "#8f55cc", "#157f8d", "#1d1d1f"])
    public static let appDark = TerminalTheme(
        name: "Tunnels Dark", background: "#17181a", foreground: "#f2f2f4", cursor: "#f2f2f4",
        ansi: ["#2c2d32", "#ffa39c", "#86dba0", "#efc67a", "#8fbcff", "#d2a8ff", "#7fd6df", "#d7d8dc",
               "#a9abb3", "#ffb8b2", "#a3e6b7", "#f5d79c", "#a9ccff", "#e0c4ff", "#a0e4eb", "#ffffff"])

    /// The colours for a chosen theme; "Same as the app" follows `dark`.
    public static func named(_ name: String, dark: Bool) -> TerminalTheme {
        all.first { $0.name == name } ?? (dark ? .appDark : .appLight)
    }

    /// The theme called `name`, else Tunnels' own.
    public static func named(_ name: String) -> TerminalTheme { all.first { $0.name == name } ?? .tunnels }

    /// "#1c1d20" → (0x1c, 0x1d, 0x20).
    public static func rgb(_ hex: String) -> (r: UInt8, g: UInt8, b: UInt8)? {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff))
    }

    /// WCAG contrast ratio between two colours (1…21).
    public static func contrast(_ a: String, _ b: String) -> Double {
        func lum(_ h: String) -> Double {
            guard let c = rgb(h) else { return 0 }
            func ch(_ v: UInt8) -> Double {
                let x = Double(v) / 255
                return x <= 0.03928 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b)
        }
        let (x, y) = (lum(a), lum(b))
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }
}

/// The terminal's font size, kept within what stays readable.
public enum TerminalFont {
    public static let defaultSize = 13.0
    public static let sizes = 9.0...28.0
    public static func clamp(_ size: Double) -> Double { min(max(size, sizes.lowerBound), sizes.upperBound) }

    /// One step larger (⌘+) or smaller (⌘−), staying within `sizes`.
    public enum Step: Double, Sendable {
        case larger = 1, smaller = -1

        /// What a key pressed with ⌘ means. "=" is the key with the plus on
        /// it on many keyboards, so ⌘+ works there without ⇧.
        public init?(key: String) {
            switch key {
            case "+", "=": self = .larger
            case "-": self = .smaller
            default: return nil
            }
        }
    }

    public static func stepped(_ size: Double, _ step: Step) -> Double { clamp(clamp(size) + step.rawValue) }
}
