import Foundation

// A workspace: the tunnels, sessions and folder of a job, opened together.
// It keeps names, folders and layout, never what a session printed.
//
// A session's folder and command are first read from what the server's shell
// says about itself, so a server could make them up:
//
// - a folder is one plain line that starts with "/" or "~/", and is quoted
//   before it reaches a shell;
// - a command is one plain line, is shown before it is saved, never has a
//   password in it, and only waits at the prompt: Tunnels never presses Return.
//
// Opening never logs in more often than it says: sessions on a server with a
// tunnel wait for that tunnel, and don't try when it stopped.

/// How a view is split, without saying which session is where.
public indirect enum PaneShape: Codable, Equatable, Sendable {
    /// A session, by its place in the view's list.
    case pane(Int)
    case split(across: Bool, fraction: Double, PaneShape, PaneShape)

    enum CodingKeys: String, CodingKey { case pane, across, fraction, first, second }

    public init(from decoder: Decoder) throws {
        // A file can be nested deeper than any view is.
        guard decoder.codingPath.count <= 2 * PaneLayout.most else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "too deep"))
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let i = try c.decodeIfPresent(Int.self, forKey: .pane) { self = .pane(i); return }
        self = .split(across: try c.decode(Bool.self, forKey: .across), fraction: try c.decode(Double.self, forKey: .fraction),
                      try c.decode(PaneShape.self, forKey: .first), try c.decode(PaneShape.self, forKey: .second))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pane(let i): try c.encode(i, forKey: .pane)
        case .split(let across, let f, let a, let b):
            try c.encode(across, forKey: .across)
            try c.encode(f, forKey: .fraction)
            try c.encode(a, forKey: .first)
            try c.encode(b, forKey: .second)
        }
    }

    public var panes: [Int] {
        switch self {
        case .pane(let i): return [i]
        case .split(_, _, let a, let b): return a.panes + b.panes
        }
    }

    /// `count` sessions the way the pictures show them.
    public static func usual(_ count: Int) -> PaneShape {
        switch count {
        case ...1: return .pane(0)
        case 2: return .split(across: true, fraction: 0.5, .pane(0), .pane(1))
        case 3: return .split(across: true, fraction: 0.58, .pane(0), .split(across: false, fraction: 0.5, .pane(1), .pane(2)))
        default: return .split(across: true, fraction: 0.5, .split(across: false, fraction: 0.5, .pane(0), .pane(1)),
                               .split(across: false, fraction: 0.5, .pane(2), .pane(3)))
        }
    }

    /// Without one session; those after it move up. Nil when it was the last.
    func without(_ i: Int) -> PaneShape? {
        switch self {
        case .pane(let n): return n == i ? nil : .pane(n > i ? n - 1 : n)
        case .split(let across, let f, let a, let b):
            switch (a.without(i), b.without(i)) {
            case (let x?, let y?): return .split(across: across, fraction: f, x, y)
            case (let x?, nil), (nil, let x?): return x
            case (nil, nil): return nil
            }
        }
    }
}

public struct Workspace: Codable, Equatable, Identifiable, Sendable {
    public static let mostSessions = 12, mostTunnels = 40

    public struct Session: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        /// Its id in the host list, and where that was, for when it is gone.
        public var host: String
        public var name: String
        public var address: String
        public var folder: String?
        /// Waits at the prompt.
        public var command: String?

        public init(id: UUID = UUID(), host: String, name: String, address: String, folder: String? = nil, command: String? = nil) {
            self.id = id
            self.host = host
            self.name = name
            self.address = address
            self.folder = folder
            self.command = command
        }

        public init(_ h: HostList.Host, says: SessionTitle = SessionTitle()) {
            self.init(host: h.id, name: h.name, address: h.address, folder: RemoteFolder(says.folder)?.path, command: Workspace.command(says))
        }

        /// The host it is on, in today's list.
        public func find(in list: [HostList.Host]) -> HostList.Host? {
            list.first { $0.id == host } ?? list.first { $0.address == address }
        }

        public var problem: String? {
            let n = SafeText.line(name, limit: 40)
            if let f = folder, !f.isEmpty, RemoteFolder(f) == nil { return "\(n): a folder starts with / or ~/ and is one plain line." }
            if let c = command, !c.isEmpty {
                guard AICommand(c) != nil else { return "\(n): a command is one plain line of at most 300 characters." }
                if SecretFilter(c).count > 0 { return "\(n): that command looks like it has a password in it. Leave the password out: it asks for it when it runs." }
            }
            return nil
        }
    }

    /// Up to four sessions shown together.
    public struct View: Codable, Equatable, Sendable {
        public var sessions: [Session]
        public private(set) var shape: PaneShape

        public init(sessions: [Session], shape: PaneShape? = nil) {
            self.sessions = Array(sessions.prefix(PaneLayout.most))
            self.shape = shape ?? .usual(self.sessions.count)
            fix()
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(sessions: try c.decode([Session].self, forKey: .sessions), shape: try c.decodeIfPresent(PaneShape.self, forKey: .shape))
        }

        /// A layout with every session once, whatever the file says.
        private mutating func fix() { if shape.panes.sorted() != Array(sessions.indices) { shape = .usual(sessions.count) } }

        public mutating func remove(_ id: UUID) {
            guard let i = sessions.firstIndex(where: { $0.id == id }) else { return }
            sessions.remove(at: i)
            shape = shape.without(i) ?? .pane(0)
        }
    }

    /// A tunnel, and what it was called, for when it is gone.
    public struct Member: Codable, Equatable, Identifiable, Sendable {
        public var id: UUID
        public var name: String
        public init(id: UUID, name: String) { self.id = id; self.name = name }
    }

    public var id: UUID
    public var name: String
    public var tunnels: [Member]
    public var views: [View]
    /// A folder on this computer.
    public var folder: String?
    /// 1 to 9: ⌃⌥ and that digit open it from any app.
    public var key: Int?
    public var used: Date?

    public init(id: UUID = UUID(), name: String, tunnels: [Member] = [], views: [View] = [], folder: String? = nil, key: Int? = nil, used: Date? = nil) {
        self.id = id
        self.name = name
        self.tunnels = tunnels
        self.views = views.filter { !$0.sessions.isEmpty }
        self.folder = folder
        self.key = key
        self.used = used
    }

    public var sessions: [Session] { views.flatMap(\.sessions) }

    /// The view its picture shows: the one with most sessions.
    public var widest: View? { views.max { $0.sessions.count < $1.sessions.count } }

    /// Another session: beside the last ones, or in a view of its own.
    public mutating func add(_ s: Session) {
        if let last = views.last, last.sessions.count < PaneLayout.most {
            views[views.count - 1] = View(sessions: last.sessions + [s])
        } else { views.append(View(sessions: [s])) }
    }

    public mutating func remove(session id: UUID) {
        for i in views.indices { views[i].remove(id) }
        views.removeAll { $0.sessions.isEmpty }
    }

    /// What stops it from being saved, in words.
    public func problem(among others: [Workspace] = []) -> String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return "Give the workspace a name, such as Acme web." }
        if n.count > 60 || SafeText.hasInvisible(n) { return "Pick a shorter, plain name." }
        if others.contains(where: { $0.id != id && $0.name.lowercased() == n.lowercased() }) { return "Another workspace has that name." }
        if tunnels.isEmpty && sessions.isEmpty && folder == nil { return "Pick at least one tunnel, session or folder." }
        if sessions.count > Self.mostSessions { return "\(Self.mostSessions) sessions are enough for one workspace." }
        if tunnels.count > Self.mostTunnels { return "\(Self.mostTunnels) tunnels are enough for one workspace." }
        if let f = folder, !f.hasPrefix("/") || SafeText.hasInvisible(f) { return "Choose the folder again." }
        if let k = key, !(1...9).contains(k) { return "Pick another shortcut." }
        return sessions.compactMap(\.problem).first
    }

    /// The command a session's title names, when it is whole and safe to keep.
    static func command(_ says: SessionTitle) -> String? {
        // The title is cut at 60: half a command could be another command.
        guard let c = says.command, c.count < SessionTitle.longest, AICommand(c) != nil else { return nil }
        let f = SecretFilter(c)
        return f.count == 0 && f.doubts().isEmpty ? c : nil
    }
}

/// Whether a workspace is open already, though nobody opened it from there.
extension Workspace {
    /// A view that is open now, with its sessions in the view's order.
    public struct OpenView: Sendable {
        public var view: View
        public var sessions: [UUID]
        /// The workspace it was opened from. Nobody else takes it.
        public var owner: UUID?
        public init(view: View, sessions: [UUID], owner: UUID?) { (self.view, self.sessions, self.owner) = (view, sessions, owner) }
    }

    /// The open sessions that are this workspace, or none. All of its views
    /// have to be there: the same hosts in the same places. Shells change
    /// folder, so a folder decides only where it could be something else: for
    /// a session on its own, or when another workspace looks the same.
    public func found(in open: [OpenView], others: [Workspace]) -> [UUID] {
        var left = open.filter { $0.owner == nil }, out: [UUID] = []
        for v in views {
            let other = others.contains { $0.id != id && $0.views.contains { Self.same($0, v, folders: false) } }
            let i = left.firstIndex { Self.same($0.view, v, folders: true) } ?? (v.sessions.count > 1 && !other ? left.firstIndex { Self.same($0.view, v, folders: false) } : nil)
            guard let i else { return [] }
            out += left.remove(at: i).sessions
        }
        return out
    }

    static func same(_ a: View, _ b: View, folders: Bool) -> Bool {
        func inOrder(_ v: View) -> [Session] { v.shape.panes.compactMap { v.sessions.indices.contains($0) ? v.sessions[$0] : nil } }
        func folder(_ s: Session) -> String { s.folder.flatMap { $0.isEmpty || $0 == "~/" ? nil : $0 } ?? "~" }
        guard a.sessions.count == b.sessions.count, split(a.shape, b.shape) else { return false }
        return zip(inOrder(a), inOrder(b)).allSatisfy { x, y in (x.host == y.host || x.address == y.address) && (!folders || folder(x) == folder(y)) }
    }

    /// Divided the same way, wherever the dividers are now.
    private static func split(_ a: PaneShape, _ b: PaneShape) -> Bool {
        switch (a, b) {
        case (.pane, .pane): return true
        case (.split(let p, _, let a1, let a2), .split(let q, _, let b1, let b2)): return p == q && split(a1, b1) && split(a2, b2)
        default: return false
        }
    }
}

/// A folder on a server, to start a shell in.
public struct RemoteFolder: Equatable, Sendable {
    public let path: String

    /// Nil unless it is one plain line from "/" or the person's own home.
    public init?(_ raw: String?) {
        guard let p = raw?.trimmingCharacters(in: .whitespaces), p.count <= 1000, !SafeText.hasInvisible(p),
              p == "~" || p.hasPrefix("~/") || p.hasPrefix("/") else { return nil }
        path = p
    }

    /// The command run on the server: into the folder, then the login shell,
    /// or the kept tmux or zellij session. Nil for a plain shell at home.
    public func start(_ then: String?) -> String? {
        guard path != "~", path != "~/" else { return then }
        // The shell there puts its home in for "~"; the rest is only text.
        let to = path.hasPrefix("~/") ? "~/" + Self.quote(String(path.dropFirst(2))) : Self.quote(path)
        return "cd \(to); " + (then ?? "exec \"$SHELL\" -l")
    }

    private static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
}

public struct WorkspaceBook: Codable, Equatable, Sendable {
    public static let most = 50
    public var list: [Workspace] = []
    public init(_ list: [Workspace] = []) { self.list = list }

    /// Adds or replaces, with a shortcut only once.
    public mutating func put(_ w: Workspace) {
        if let k = w.key { for i in list.indices where list[i].id != w.id && list[i].key == k { list[i].key = nil } }
        if let i = list.firstIndex(where: { $0.id == w.id }) { list[i] = w } else { list.append(w) }
    }

    /// The first shortcut nobody has.
    public var freeKey: Int? { (1...9).first { k in !list.contains { $0.key == k } } }

    /// The one used last first.
    public var ordered: [Workspace] {
        list.enumerated().sorted { ($1.element.used ?? .distantPast, $0.offset) < ($0.element.used ?? .distantPast, $1.offset) }.map(\.element)
    }
}

/// The sessions that were open when Tunnels closed: hosts, folders and layout.
public struct LastSessions: Codable, Equatable, Sendable {
    public var at: Date
    public var views: [Workspace.View]
    /// For each view, the workspace it was opened from.
    public var from: [UUID?]?
    public init(at: Date, views: [Workspace.View], from: [UUID?]? = nil) {
        self.at = at
        self.from = from?.count == views.count ? from : nil
        self.views = views.map { v in
            // Commands aren't kept here: nobody looked at them.
            var v = v
            for i in v.sessions.indices { v.sessions[i].command = nil }
            return v
        }
    }
    public var count: Int { views.map(\.sessions.count).reduce(0, +) }
    public func workspace(_ view: Int) -> UUID? { from.flatMap { $0.count == views.count && $0.indices.contains(view) ? $0[view] : nil } }

    public enum Choice: String, CaseIterable, Sendable { case ask, bringBack, startEmpty }
}

public struct WorkspaceStore: Sendable {
    public let directory: URL
    public init(directory: URL = AppPaths.directory) { self.directory = directory }
    private var book: URL { directory.appendingPathComponent("workspaces.json") }
    private var last: URL { directory.appendingPathComponent("last-sessions.json") }

    /// Nil when there is a file that can't be read: it is not written over.
    public func load() -> WorkspaceBook? {
        guard FileManager.default.fileExists(atPath: book.path) else { return WorkspaceBook() }
        guard let b: WorkspaceBook = read(book) else { return nil }
        return WorkspaceBook(Array(b.list.filter { $0.problem() == nil }.prefix(WorkspaceBook.most)))
    }

    public func save(_ b: WorkspaceBook) throws { try write(b, book) }

    public func loadLast() -> LastSessions? {
        guard let l: LastSessions = read(last) else { return nil }
        let fine = l.views.indices.filter { i in !l.views[i].sessions.isEmpty && l.views[i].sessions.allSatisfy { $0.problem == nil } }
        let ok = LastSessions(at: l.at, views: fine.map { l.views[$0] }, from: fine.map(l.workspace))
        return ok.count == 0 || ok.count > 60 ? nil : ok
    }

    public func saveLast(_ l: LastSessions?) throws {
        if let l, l.count > 0 { try write(l, last) } else if FileManager.default.fileExists(atPath: last.path) { try FileManager.default.removeItem(at: last) }
    }

    private func read<T: Decodable>(_ url: URL) -> T? {
        guard let d = try? Data(contentsOf: url), d.count < 5_000_000 else { return nil }
        let j = JSONDecoder()
        j.dateDecodingStrategy = .secondsSince1970
        return try? j.decode(T.self, from: d)
    }

    private func write<T: Encodable>(_ v: T, _ url: URL) throws {
        let j = JSONEncoder()
        j.dateEncodingStrategy = .secondsSince1970
        j.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AppPaths.writePrivate(try j.encode(v), to: url)
    }
}

/// What opening sessions and tunnels costs, before anything is opened.
public struct OpenPlan: Equatable, Sendable {
    public enum Way: Equatable, Sendable {
        /// Over a tunnel that is up, or one that comes up first.
        case tunnel
        /// Over a session's connection.
        case session
        case login
        /// Its host isn't in the list any more.
        case gone
    }

    /// For each session, in order.
    public private(set) var ways: [Way] = []
    /// Tunnels to start: one login each.
    public private(set) var starting: [UUID] = []
    /// A session's tunnel that has to come up first.
    public private(set) var waitsFor: [Int: UUID] = [:]

    public var logins: Int { starting.count + ways.filter { $0 == .login }.count }

    /// `open`: whether a session on that host needs no login now; `tunnel`:
    /// by a tunnel. `running`: the tunnels that aren't paused.
    public init(sessions: [HostList.Host?], tunnels: [Tunnel], running: Set<UUID>, open: (HostList.Host) -> Way?) {
        starting = tunnels.filter { !running.contains($0.id) }.map(\.id)
        var new = Set<String>()
        for (i, h) in sessions.enumerated() {
            guard let h else { ways.append(.gone); continue }
            if let w = open(h) { ways.append(w); continue }
            let me = h.server.connectionIdentity(saved: h.saved)
            // Any tunnel of the workspace that goes there with the same
            // login: the session waits for it rather than log in itself.
            if let t = tunnels.first(where: { $0.shareRelay == nil && $0.receiver == nil && $0.connectionIdentity() == me }) {
                ways.append(.tunnel)
                waitsFor[i] = t.id
            } else {
                // Several sessions on one server share the first one's login.
                ways.append(new.insert("\(me)").inserted ? .login : .session)
            }
        }
    }
}

// MARK: - Words

extension Wording {
    public static func count(_ n: Int, _ one: String) -> String { "\(n) \(one)\(n == 1 ? "" : "s")" }

    /// "3 tunnels, 3 sessions, the folder ~/Projects/acme-web"
    public static func workspaceLine(_ w: Workspace, groups: [String?], home: String) -> String {
        var out: [String] = []
        if !w.tunnels.isEmpty { out.append(count(w.tunnels.count, "tunnel")) }
        if !w.sessions.isEmpty { out.append(count(w.sessions.count, "session")) }
        if let f = w.folder {
            out.append("the folder " + shortFolder(f, home: home))
        } else if groups.count > 1, let g = groups[0], groups.allSatisfy({ $0?.lowercased() == g.lowercased() }) {
            out.append("all on \(SafeText.line(g, limit: 40)) servers")
        }
        let s = out.joined(separator: ", ")
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    public static func shortFolder(_ f: String, home: String) -> String {
        SafeText.line(f == home ? "~" : f.hasPrefix(home + "/") ? "~" + f.dropFirst(home.count) : f, limit: 120)
    }

    /// "Used yesterday", "Used on Sunday", "Used on Dec 18"
    public static func workspaceUsed(_ d: Date?, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let d else { return "Not opened yet" }
        let w = lastUsed(d, now: now, calendar: calendar, locale: locale)
        return w == "Today" || w == "Yesterday" ? "Used " + w.lowercased() : "Used on " + w
    }

    /// "2 sessions side by side, and the 6 tunnels that are on"
    public static func openNow(views: [Workspace.View], tunnels: Int) -> String {
        let n = views.map(\.sessions.count).reduce(0, +)
        let t = tunnels == 0 ? "" : tunnels == 1 ? "the tunnel that is on" : "the \(tunnels) tunnels that are on"
        if n == 0 { return t.isEmpty ? "Open a session or start a tunnel first" : t.prefix(1).uppercased() + t.dropFirst() }
        var s = count(n, "session")
        if views.count == 1, n > 1 {
            if case .split(true, _, .pane, .pane) = views[0].shape { s += " side by side" } else if case .split(false, _, .pane, .pane) = views[0].shape { s += " one above the other" } else { s += " in one view" }
        }
        return t.isEmpty ? s : s + ", and " + t
    }

    /// The box in a workspace's details.
    public static func openCost(_ p: OpenPlan) -> (title: String, body: String, good: Bool) {
        let n = p.ways.filter { $0 != .gone }.count
        if p.logins == 0 {
            let who = n == 0 ? "Its tunnels are up already."
                : n == 1 ? "The session goes over a connection that is open."
                : "All \(spelled(n)) sessions go over tunnels that are up."
            return ("No new login", who + " If one needs a login, you see how many before it opens.", true)
        }
        var parts: [String] = []
        if !p.starting.isEmpty { parts.append(count(p.starting.count, "tunnel") + (p.starting.count == 1 ? " starts" : " start")) }
        let s = p.ways.filter { $0 == .login }.count
        if s > 0 { parts.append(count(s, "session") + (s == 1 ? " logs in by itself" : " log in by themselves")) }
        return (count(p.logins, "new login"), parts.joined(separator: ", and ") + ". Each counts toward its server\u{2019}s limit.", false)
    }

    static func spelled(_ n: Int) -> String { n < 10 ? ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"][max(n, 0)] : String(n) }

    /// "Tunnels closed yesterday at 6:12 PM with 4 sessions open."
    public static func closedWith(_ l: LastSessions, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let day = lastUsed(l.at, now: now, calendar: calendar, locale: locale)
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = locale
        f.dateStyle = .none
        f.timeStyle = .short
        let when = day == "Today" || day == "Yesterday" ? day.lowercased() : "on " + day
        return "Tunnels closed \(when) at \(f.string(from: l.at)) with \(count(l.count, "session")) open."
    }
}
