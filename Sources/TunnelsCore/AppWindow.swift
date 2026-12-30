import Foundation

// The rules behind the app's window, its menu bar icon and ⌘K. The views
// are in TunnelsApp; what they decide is here, where tests can reach it.

/// The second line of a session in the sidebar: the folder and the command,
/// read from the titles the server's shell sends ("deploy@web-1: ~/app",
/// "npm run dev") and from the folder it reports.
public struct SessionTitle: Equatable, Sendable {
    /// A command's title is cut there.
    static let longest = 60
    public private(set) var folder: String?
    public private(set) var command: String?

    public init(folder: String? = nil, command: String? = nil) {
        self.folder = folder
        self.command = command
    }

    /// A new terminal title. bash sends "user@host: folder" at each prompt,
    /// so that also means the last command is over.
    public mutating func title(_ raw: String) {
        let t = String(raw.filter { !$0.isNewline }).trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { command = nil; return }
        if let f = Self.promptFolder(t) {
            folder = f
            command = nil
        } else if t.hasPrefix("~") || t.hasPrefix("/"), !t.contains(" ") {
            folder = t
            command = nil
        } else {
            command = String(t.prefix(Self.longest))
        }
    }

    /// A folder reported by the shell: "file://web-1/home/deploy/app".
    public mutating func directory(_ raw: String?, home user: String) {
        guard let raw, !raw.isEmpty else { return }
        var path = raw
        if raw.hasPrefix("file://") {
            guard let slash = raw.dropFirst(7).firstIndex(of: "/") else { return }
            path = String(raw[slash...]).removingPercentEncoding ?? String(raw[slash...])
        }
        for home in ["/home/" + user, "/Users/" + user, user == "root" ? "/root" : nil].compactMap({ $0 }) {
            if path == home { path = "~" } else if path.hasPrefix(home + "/") { path = "~" + path.dropFirst(home.count) }
        }
        folder = path
    }

    /// "~/app · npm run dev", "~ · 2 panes", or `fallback` when the shell
    /// says nothing about itself.
    public func line(panes: Int = 1, fallback: String) -> String {
        var parts = [folder, command].compactMap { $0 }
        if parts.isEmpty { parts = [fallback] }
        if panes > 1 { parts = [parts[0], "\(panes) panes"] }
        return parts.joined(separator: " · ")
    }

    /// "~/app" from "deploy@web-1: ~/app"; nil for anything else.
    static func promptFolder(_ t: String) -> String? {
        guard let colon = t.firstIndex(of: ":") else { return nil }
        let who = t[..<colon]
        guard who.contains("@"), !who.contains(" ") else { return nil }
        let f = t[t.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        return f.hasPrefix("~") || f.hasPrefix("/") ? f : nil
    }
}

/// Where Tunnels shows up: its menu bar icon and its Dock icon. One of them
/// is always there, so the window can always be reached.
public enum AppPresence {
    public enum Dock: String, CaseIterable, Sendable {
        case always, whileOpen, never

        public var title: String {
            switch self {
            case .always: return "Always"
            case .whileOpen: return "While a window is open"
            case .never: return "Never"
            }
        }
    }

    /// What a click on the menu bar icon does.
    public enum MenuClick: String, CaseIterable, Sendable {
        case menu, window
        public var title: String { self == .menu ? "Opens the menu" : "Opens the window" }
    }

    /// Without the menu bar icon, the Dock icon stays whatever was chosen.
    public static func showsDockIcon(_ choice: Dock, menuIcon: Bool, windowOpen: Bool) -> Bool {
        guard menuIcon else { return true }
        switch choice {
        case .always: return true
        case .whileOpen: return windowOpen
        case .never: return false
        }
    }
}

/// The settings pages, in the sidebar's order, and what is on each, for
/// Search settings and ⌘K.
public enum SettingsPage: String, CaseIterable, Sendable, Identifiable {
    case general, appearance, shortcuts, openWith, keys, agents, advanced, about

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .shortcuts: return "Shortcuts"
        case .openWith: return "Open with"
        case .keys: return "Keys and logins"
        case .agents: return "AI"
        case .advanced: return "Advanced"
        case .about: return "About and updates"
        }
    }

    /// The settings on the page, as they are named there.
    public var items: [String] {
        switch self {
        case .general: return ["Open at login", "Notifications: when a tunnel stops for good",
                               "Notifications: when it's back after a long drop", "Notifications: when an update is available",
                               "Import tunnels", "Export tunnels", "Add servers from ~/.ssh/config"]
        case .appearance: return ["Look: match the Mac, light or dark", "Terminal theme", "Font and size",
                                  "Keep sessions with tmux or zellij", "After a restart: bring sessions back", "Menu bar icon", "Dock icon",
                                  "Clicking the menu bar icon"]
        case .shortcuts: return ["Open the menu from any app", "Quick share from any app", "Terminal from any app",
                                 "Shortcuts app and tunnels:// links"]
        case .openWith: return ["Which app opens each service", "Offer new ports on the server"]
        case .keys: return ["Keys your tunnels use", "Keys with a passphrase", "Staying unbanned"]
        case .agents: return ["Connect an AI: ChatGPT, Grok, on this Mac, or an API key", "What a question may include", "Explain a problem", "AI agents: Claude Code, Codex, Grok Build and MCP", "What agents may do"]
        case .advanced: return ["Keep the Mac awake while sharing", "The tunnels command", "Diagnostics for a bug report", "Show the tunnel list in Finder"]
        case .about: return ["Version", "Check for updates", "Check for updates automatically", "Documentation", "Report a problem"]
        }
    }

    /// Pages whose name or settings match `query`; all of them for "".
    public static func search(_ query: String) -> [SettingsPage] {
        allCases.filter { p in FindText.matches(query, [p.title] + p.items) }
    }

    /// Single settings that match, for ⌘K: "Menu bar icon" on Appearance.
    public static func find(_ query: String) -> [(item: String, page: SettingsPage)] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return allCases.flatMap { p -> [(item: String, page: SettingsPage)] in
            let hits = p.items.filter { FindText.matches(query, [$0]) }.map { (item: $0, page: p) }
            return hits.isEmpty && FindText.matches(query, [p.title]) ? [(item: p.title, page: p)] : hits
        }
    }
}

/// Matching for ⌘K and the search fields: every word typed must be in the
/// text, wherever it is.
public enum FindText {
    public static func matches(_ query: String, _ texts: [String]) -> Bool {
        let words = query.lowercased().split(separator: " ")
        let text = texts.joined(separator: " ").lowercased()
        return words.allSatisfy { text.contains($0) }
    }

    /// Best first: names that start with the query, then ones with a word
    /// that does, then the rest, each in the order given.
    public static func ranked<T>(_ list: [T], _ query: String, name: (T) -> String, also: (T) -> [String] = { _ in [] }) -> [T] {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return list }
        func rank(_ t: T) -> Int {
            let n = name(t).lowercased()
            if n.hasPrefix(q) { return 0 }
            if n.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(q) }) { return 1 }
            return n.contains(q) ? 2 : 3
        }
        return list.enumerated()
            .filter { matches(query, [name($0.element)] + also($0.element)) }
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
    }
}

extension Wording {
    /// The day a host was last used: "Today", "Yesterday", "Friday", "Dec 3".
    public static func lastUsed(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return "Today" }
        if days == 1 { return "Yesterday" }
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate(days < 7 ? "EEEE" : "MMM d")
        return f.string(from: date)
    }

    /// The last 24 hours in a sentence. `drops` are the times it went down.
    public static func daySummary(drops: [Date], percentUp: Int?, now: Date, time: (Date) -> String) -> String {
        guard percentUp != nil else { return "No history yet" }
        let recent = drops.filter { now.timeIntervalSince($0) < 86_400 }.sorted()
        guard let last = recent.last else { return "No drops" }
        switch recent.count {
        case 1: return "Reconnected once, at \(time(last))"
        case 2: return "Dropped twice, last at \(time(last))"
        default: return "Dropped \(recent.count) times, last at \(time(last))"
        }
    }

    /// Whether to show how many logins are left. On your own network (10.x,
    /// 192.168.x, nas.lan) nobody is about to ban you, so the count is only
    /// noise. The limit itself stays.
    public static func showsLogins(_ t: Tunnel) -> Bool { !ServerKey(host: t.host, port: t.port).isPrivate }

    /// "Logins left": "2 of 3, for 10 min".
    public static func loginsLeft(used: Int, limit: Int, freesAt: Date?, now: Date) -> String {
        let left = max(0, limit - used)
        guard used > 0, let at = freesAt, at > now else { return "\(left) of \(limit)" }
        return "\(left) of \(limit), for \(duration(at.timeIntervalSince(now)))"
    }

    /// "Home Assistant, Media server": the names in a folded group.
    public static func names(_ list: [String], max n: Int = 3) -> String {
        list.count <= n ? list.joined(separator: ", ") : list.prefix(n).joined(separator: ", ") + " and \(list.count - n) more"
    }
}

extension Wording {
    /// Where to find it: "localhost:5432", "SOCKS proxy at localhost:1080",
    /// and ", 2 more" when it has more forwards.
    public static func place(_ t: Tunnel) -> String {
        guard let f = t.forwards.first else { return shortHost(t.host) }
        return end(f, of: t) + (t.forwards.count > 1 ? ", \(t.forwards.count - 1) more" : "")
    }

    /// The route in a row: "localhost:5432 → db-staging". The far port shows
    /// when it is another one: "localhost:8080 → web-1:80".
    public static func plainRoute(_ t: Tunnel) -> String {
        guard let first = routes(t).first else { return shortHost(t.host) }
        return first + (t.forwards.count > 1 ? ", \(t.forwards.count - 1) more" : "")
    }

    /// Every forward of a tunnel, one line each.
    public static func routes(_ t: Tunnel) -> [String] {
        t.forwards.map { f in
            if f.kind == .dynamic { return end(f, of: t) + " → " + shortHost(t.host) }
            let far = !isLoopbackHost(f.targetHost) ? shortHost(f.targetHost) : f.kind == .local ? shortHost(t.host) : here
            return end(f, of: t) + " → " + far + (f.targetPort == f.listenPort ? "" : ":\(f.targetPort)")
        }
    }

    // MARK: An AI agent asks (the Linux window and its notification)

    /// "Claude Code wants to start a tunnel". The agent says its own name.
    public static func agentTitle(_ r: AgentGate.Request) -> String {
        SafeText.line(r.client, limit: 40) + (r.isSuggestion ? " suggests a new tunnel" : r.canAlwaysAllow ? " wants to start a tunnel" : " wants to share a port")
    }

    public static func agentQuestion(_ r: AgentGate.Request) -> String {
        switch r.action {
        case .start(let n): return "Start “\(SafeText.line(n))”?"
        case .share(let p): return "Share port \(p) to the internet?"
        case .suggest(let s): return "“\(SafeText.line(s.name))”, to reach port \(s.port) on \(shortHost(SafeText.line(s.host)))"
        }
    }

    /// "From ~/code/acme-web. It opens localhost:5432 → db-staging."
    /// `tunnel`: the one it asks for.
    public static func agentDetail(_ r: AgentGate.Request, tunnel: Tunnel?, home: String = NSHomeDirectory()) -> String {
        let from = r.directory.isEmpty ? "" : "From \(folder(r.directory, home: home)). "
        switch r.action {
        case .start:
            let l = tunnel.map(routes) ?? []
            return from + (l.isEmpty ? "" : "It opens \(l.joined(separator: ", ")). ") + "It never sees your key."
        case .share:
            return from + "Anyone with the address can open it for 1 hour, through \(ShareRelay.defaultRelay.name)."
        case .suggest:
            return from + "You check it and choose the key."
        }
    }

    /// "~/code/acme"
    public static func folder(_ d: String, home: String = NSHomeDirectory()) -> String {
        SafeText.line(d == home ? "~" : d.hasPrefix(home + "/") ? "~" + d.dropFirst(home.count) : d)
    }

    /// "Lately", in Settings: what an agent did, and how it was allowed.
    public static func agentDid(_ e: AgentGate.Log.Entry, home: String = NSHomeDirectory()) -> (title: String, detail: String) {
        let who = SafeText.line(e.client, limit: 40)
        let yes = e.outcome == .always || e.outcome == .once
        let what: String
        switch e.action {
        case .start(let n): what = (yes ? "started " : "asked to start ") + SafeText.line(n)
        case .share(let p): what = (yes ? "shared" : "asked to share") + " port \(p)"
        case .suggest(let s): what = "suggested the tunnel " + SafeText.line(s.name)
        }
        let how: String
        switch e.outcome {
        case .always: how = "Always allowed in " + folder(e.directory, home: home)
        case .once: how = e.action.isSuggestion ? "You opened the form" : "You allowed it once"
        case .denied: how = "You said no"
        case .expired: how = "Nobody answered in time"
        case .failed: how = "You allowed it, but it didn’t work"
        }
        return (who + " " + what, how)
    }

    /// "Connected. Last used today, in ~/code/acme."
    public static func agentSeen(_ v: AgentGate.Log.Visit?, now: Date = Date(), home: String = NSHomeDirectory(), calendar: Calendar = .current) -> String {
        guard let v else { return "Connected. Not used yet." }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: v.date), to: calendar.startOfDay(for: now)).day ?? 0
        let when = days <= 0 ? "today" : days == 1 ? "yesterday" : "\(days) days ago"
        return "Connected. Last used \(when)" + (v.directory.isEmpty ? "." : ", in \(folder(v.directory, home: home)).")
    }

    /// "2 tunnels always allowed in ~/code/acme."
    public static func agentsAllowed(_ all: [String: [String]], home: String = NSHomeDirectory()) -> String {
        let some = all.filter { !$0.value.isEmpty }.sorted { $0.key < $1.key }
        guard let first = some.first else { return "Allow once, or always for one project." }
        let n = some.reduce(0) { $0 + $1.value.count }
        return "\(n) tunnel\(n == 1 ? "" : "s") always allowed in " + (some.count == 1 ? folder(first.key, home: home) : "\(some.count) projects") + "."
    }

    private static func end(_ f: Forward, of t: Tunnel) -> String {
        switch f.kind {
        case .local: return "localhost:\(f.listenPort)"
        case .remote: return "\(shortHost(t.host)):\(f.listenPort)"
        case .dynamic: return "SOCKS proxy at localhost:\(f.listenPort)"
        }
    }

    /// The menu's banner for a tunnel that stopped. A refused key gets the
    /// reason Tunnels stopped trying; anything else says what happened.
    public static func stopped(_ t: Tunnel, message m: String) -> String {
        guard m == refusedStop else { return m }
        let key = t.agent != nil ? t.keyDescription : "the key " + ((t.keyPath as NSString).lastPathComponent)
        return "\(shortHost(t.host)) refused \(key) twice. Tunnels stopped trying, so the server won't ban you."
    }
}

/// What the Terminal page's big field means: one of your hosts, an ssh
/// command, or a server that isn't saved yet.
public enum ConnectText: Equatable, Sendable {
    case host(HostList.Host)
    /// From "ssh -J bastion deploy@db -p 2222": to check and save.
    case command(SavedHost)
    /// "user@server": to check and save.
    case new(QuickHost)
    case unknown

    /// It can only be meant as a server: "user@server", "10.0.0.5",
    /// "server:2222" or an ssh command, not a plain word.
    public static func isAddress(_ text: String) -> Bool {
        text.contains { "@.:[".contains($0) } || text.lowercased().hasPrefix("ssh ")
    }

    /// `shown`: the hosts a filter leaves for the text, best first. Only one
    /// of those is picked by part of its name; a whole name or address
    /// finds any host.
    public static func resolve(_ text: String, in list: HostList, shown: [HostList.Host]? = nil) -> ConnectText {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return .unknown }
        let all = list.all
        if let h = all.first(where: { $0.name.lowercased() == t.lowercased() }) { return .host(h) }
        if t.lowercased().hasPrefix("ssh ") {
            // "ssh web-1" is that host too.
            let rest = t.dropFirst(4).trimmingCharacters(in: .whitespaces)
            if let h = all.first(where: { $0.name.lowercased() == rest.lowercased() }) { return .host(h) }
            if let q = QuickHost.parse(t), rest.contains("@"), let h = known(q, all) { return .host(h) }
            return SavedHost.from(command: t).map { .command($0) } ?? .unknown
        }
        if t.contains("@") {
            guard let q = QuickHost.parse(t) else { return .unknown }
            return known(q, all).map { .host($0) } ?? .new(q)
        }
        let found = list.find(t)
        if let h = (shown ?? found).first { return .host(h) }
        // Known, but outside the filter: not a new server.
        if !found.isEmpty { return .unknown }
        return QuickHost.parse(t).map { .new($0) } ?? .unknown
    }

    private static func known(_ q: QuickHost, _ all: [HostList.Host]) -> HostList.Host? {
        all.first { $0.server.host.lowercased() == q.host.lowercased() && $0.server.user == q.user && $0.server.port == q.port }
    }
}

/// The width of the main window's sidebar, which its edge can be dragged to.
public enum SidebarWidth {
    public static let usual: Double = 236
    public static let least: Double = 200
    public static let most: Double = 460
    /// What the page beside it always keeps.
    public static let page: Double = 720

    /// `width` within the limits, for a window this wide. A stored value that
    /// makes no sense gives the usual width.
    public static func fitted(_ width: Double, window: Double) -> Double {
        guard width.isFinite, width > 0 else { return usual }
        return min(max(width, least), max(usual, min(most, window - page)))
    }
}
