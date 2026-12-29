import Foundation

// The same setup on all of a person's computers. It travels over Connect,
// from one paired computer to the other, and only once the person said so on
// both. What arrives is another computer's word, so:
//
// - never a key, a password, or where one is kept: only a key's file name, as
//   a hint. Each computer logs in with its own;
// - nothing that runs here by itself: no proxy command, no snippet to type at
//   the start, no variables, no agent forwarding, no share;
// - a tunnel arrives paused, and one that is on is never led elsewhere from
//   afar: the person looks at such a change first (`SetupMerge.look`);
// - everything is checked before it is used, and a message that isn't right
//   in every part is dropped as a whole.

// MARK: - What is shared

public enum SetupKind: String, Codable, CaseIterable, Sendable { case tunnels, hosts, snippets, settings }

public struct SetupSettings: Codable, Equatable, Sendable {
    public var openWith: OpenWith.Settings?
    public var textSize: Double?
    /// The name of a shortcut's setting, and its value.
    public var shortcuts: [String: String]?
    public init(openWith: OpenWith.Settings? = nil, textSize: Double? = nil, shortcuts: [String: String]? = nil) {
        self.openWith = openWith
        self.textSize = textSize
        self.shortcuts = shortcuts
    }
}

public enum SetupValue: Codable, Equatable, Sendable {
    case tunnel(Tunnel), host(SavedHost), login(SavedIdentity), snippet(Snippet), settings(SetupSettings)

    public var key: String {
        switch self {
        case .tunnel(let t): return "tunnel:" + t.id.uuidString
        case .host(let h): return "host:" + h.id.uuidString
        case .login(let i): return "login:" + i.id.uuidString
        case .snippet(let s): return "snippet:" + s.id.uuidString
        case .settings: return "settings"
        }
    }

    public var kind: SetupKind {
        switch self {
        case .tunnel: return .tunnels
        case .host, .login: return .hosts
        case .snippet: return .snippets
        case .settings: return .settings
        }
    }

    public var name: String {
        switch self {
        case .tunnel(let t): return SafeText.line(t.name, limit: 60)
        case .host(let h): return SafeText.line(h.name, limit: 60)
        case .login(let i): return SafeText.line(i.name, limit: 60)
        case .snippet(let s): return SafeText.line(s.name, limit: 60)
        case .settings: return "Settings"
        }
    }
}

/// How it logs in where it comes from: only a hint for the other computer.
public struct SetupLogin: Codable, Equatable, Sendable {
    public var auth: SavedHost.Auth
    /// The key's file. Its name only, when it is sent.
    public var key: String
    public init(auth: SavedHost.Auth = .key, key: String) { self.auth = auth; self.key = key }
}

/// One thing that is shared. Two are the same when their values are: each
/// computer has its own keys.
public struct SetupItem: Codable, Equatable, Sendable {
    public private(set) var value: SetupValue
    /// Its own login, then one for each server in between.
    public private(set) var logins: [SetupLogin]

    public var key: String { value.key }

    // MARK: From here

    /// Nil for one that stays on this computer: a share, one of a project,
    /// or a connection to a paired computer.
    public init?(_ t: Tunnel) {
        guard !t.isShare, t.shareRelay == nil, t.receiver == nil, t.project == nil, t.stopsAt == nil else { return nil }
        logins = [SetupLogin(auth: t.agent == nil ? .key : .agent, key: t.keyPath)] + t.jumpChain.map { SetupLogin(key: $0.keyPath) }
        value = .tunnel(Self.clean(t))
    }

    /// Nil for one with a proxy command, which is a program that runs here.
    public init?(_ h: SavedHost) {
        if case .command? = h.proxy { return nil }
        logins = [SetupLogin(auth: h.auth, key: h.identity)] + h.jumps.map { SetupLogin(key: $0.keyPath) }
        value = .host(Self.clean(h))
    }

    public init(_ i: SavedIdentity) {
        logins = [SetupLogin(auth: i.auth, key: i.identity)]
        value = .login(Self.clean(i))
    }

    public init?(_ s: Snippet) {
        guard s.project == nil else { return nil }
        logins = []
        value = .snippet(Self.clean(s))
    }

    public init(_ s: SetupSettings) { logins = []; value = .settings(s) }

    /// What leaves this computer: a key's name, never its folder.
    var sent: SetupItem {
        var i = self
        for n in i.logins.indices { i.logins[n].key = i.logins[n].auth == .key || i.logins[n].auth == .securityKey ? (i.logins[n].key as NSString).lastPathComponent : "" }
        return i
    }

    static func clean(_ t: Tunnel) -> Tunnel {
        var c = Tunnel(id: t.id, name: t.name, host: t.host, port: t.port, user: t.user, keyPath: "", forwards: t.forwards, jump: t.jump,
                       paused: true, healthCheck: t.healthCheck, group: t.group, networkRule: t.networkRule, onDemand: t.onDemand)
        c.jump?.keyPath = ""
        c.viaJumps = t.viaJumps.map { $0.map { var j = $0; j.keyPath = ""; return j } }
        if c.jump == nil || c.viaJumps?.isEmpty == true { c.viaJumps = nil }
        for i in c.forwards.indices {
            c.forwards[i].publicURL = nil
            // Only a port on the server may be open to more than the server.
            if c.forwards[i].kind != .remote { c.forwards[i].bindAddress = nil }
        }
        return c
    }

    static func clean(_ h: SavedHost) -> SavedHost {
        var c = SavedHost(id: h.id, label: h.label, host: h.host, port: h.port, user: h.user, group: h.group, tags: h.tags,
                          jumps: h.jumps.map { var j = $0; j.keyPath = ""; return j }, proxy: h.proxy, reattach: h.reattachMode,
                          theme: h.theme, font: h.font, fontSize: h.fontSize, keepAlive: h.keepAlive, backspace: h.backspace, charset: h.charset)
        c.identityID = h.identityID
        c.neverAI = h.neverAI
        if case .command? = c.proxy { c.proxy = nil }
        return c
    }

    static func clean(_ i: SavedIdentity) -> SavedIdentity { SavedIdentity(id: i.id, name: i.name, user: i.user) }

    static func clean(_ s: Snippet) -> Snippet {
        // One that looks risky asks first, whatever the other computer says.
        Snippet(id: s.id, name: s.name, command: s.command, asksFirst: s.asksFirst || Snippet.looksRisky(s.command), host: s.host)
    }

    // MARK: From another computer

    /// It is exactly what this Tunnels could have sent, with nothing hidden.
    var isGood: Bool {
        guard logins.count <= 20, logins.allSatisfy({ Self.isKeyName($0.key) }) else { return false }
        switch value {
        case .tunnel(let t):
            let hops = t.jumpChain
            return Self.clean(t) == t && logins.count == 1 + hops.count && t.forwards.count <= 100
                && Self.plain([t.name, t.host, t.user, t.group ?? "", t.healthCheck?.path ?? ""] + hops.flatMap { [$0.host, $0.user] } + (t.networkRule?.networks ?? []))
                && t.forwards.allSatisfy { f in Self.plain([f.targetHost, f.bindAddress ?? "", f.service ?? "", f.container ?? "", f.openPath ?? "", f.label ?? "", f.localName ?? "", f.targetSocket ?? ""]) }
                && hops.allSatisfy { (1...65535).contains($0.port) && !$0.host.isEmpty }
                && TunnelValidator.validate(t, checkSystem: false).allSatisfy(\.isWarning)
        case .host(let h):
            var full = h
            full.auth = .password // the login is chosen here
            return Self.clean(h) == h && logins.count == 1 + h.jumps.count && h.tags.count <= 100 && h.problemless(full)
                && Self.plain([h.label, h.host, h.user, h.group ?? "", h.theme ?? "", h.font ?? "", h.charset] + h.tags + h.jumps.flatMap { [$0.host, $0.user] })
                && TunnelValidator.loginProblem(h.server) == nil && h.jumps.allSatisfy { (1...65535).contains($0.port) && !$0.host.isEmpty }
                && (h.fontSize.map { (6...72).contains($0) } ?? true) && Self.isPlainProxy(h.proxy)
        case .login(let i):
            return Self.clean(i) == i && logins.count == 1 && Self.plain([i.name, i.user]) && !i.user.hasPrefix("-") && !i.name.isEmpty
        case .snippet(let s):
            // Lines and tabs are fine, and what a terminal would act on isn't.
            return Self.clean(s) == s && logins.isEmpty && Self.plain([s.name, s.host ?? ""]) && s.command.utf8.count <= 20_000
                && !SafeText.hasInvisible(String(s.command.filter { !$0.isNewline && $0 != "\t" })) && !s.command.contains("\r")
        case .settings(let s):
            return logins.isEmpty && (s.textSize.map { (6...72).contains($0) } ?? true) && (s.shortcuts ?? [:]).count <= 50
                && Self.plain((s.shortcuts ?? [:]).flatMap { [$0.key, $0.value] }) && (s.openWith?.rules.count ?? 0) <= 200
                && Self.plain((s.openWith?.rules ?? []).map { $0.process ?? "" })
        }
    }

    private static func plain(_ s: [String]) -> Bool { s.allSatisfy { $0.utf8.count <= 1000 && !SafeText.hasInvisible($0) } }
    /// A file's name, that leads nowhere else.
    static func isKeyName(_ s: String) -> Bool { s.utf8.count <= 200 && !s.contains("/") && !s.hasPrefix(".") && !s.hasPrefix("-") && !SafeText.hasInvisible(s) }
    private static func isPlainProxy(_ p: SavedHost.Proxy?) -> Bool {
        // It becomes part of a command line for nc.
        switch p {
        case nil: return true
        case .socks5(let h, let port)?, .http(let h, let port)?: return ConnectService.isHost(h) && (1...65535).contains(port)
        case .command?: return false
        }
    }
}

private extension SavedHost {
    func problemless(_ full: SavedHost) -> Bool { full.problem == nil || (identityID != nil && user.isEmpty) }
}

// MARK: - Into this computer's own

/// The keys of this computer, by the name another one gave them.
public struct SetupKeys: Sendable {
    public var named: @Sendable (String) -> String?
    public init(_ named: @escaping @Sendable (String) -> String?) { self.named = named }

    public static func inFolder(_ dir: String = SSHKeys.directory) -> SetupKeys {
        SetupKeys { n in
            guard !n.isEmpty, SetupItem.isKeyName(n) else { return nil }
            let p = dir + "/" + n
            return TunnelValidator.keyProblem(p) == nil ? p : nil
        }
    }
}

extension SetupItem {
    /// The keys it needs that aren't here, by name.
    public func missingKeys(_ keys: SetupKeys) -> [String] {
        var out: [String] = []
        for l in logins where l.auth != .password && !Self.isChosen(l.key) && keys.named(l.key) == nil { if !out.contains(l.key) { out.append(l.key) } }
        return out
    }

    /// With another key of this computer for those named `name`.
    public func using(key path: String, for name: String) -> SetupItem {
        var i = self
        for n in i.logins.indices where i.logins[n].key == name && i.logins[n].auth != .password { i.logins[n] = SetupLogin(key: path) }
        return i
    }

    public func using(port: Int, for old: Int) -> SetupItem {
        guard case .tunnel(var t) = value else { return self }
        for n in t.forwards.indices where t.forwards[n].kind != .remote && t.forwards[n].listenPort == old { t.forwards[n].listenPort = port }
        if t.healthCheck?.port == old { t.healthCheck?.port = port }
        var i = self
        i.value = .tunnel(t)
        return i
    }

    /// The path of a login's key here: one that was chosen, or by its name.
    private func path(_ n: Int, _ keys: SetupKeys) -> String {
        guard logins.indices.contains(n) else { return "" }
        let k = logins[n].key
        return Self.isChosen(k) ? k : keys.named(k) ?? ""
    }

    /// One the person picked here: what arrives is a name without a folder.
    private static func isChosen(_ k: String) -> Bool { k.hasPrefix("/") || k.hasPrefix("~/") }

    /// Keeps the keys of the hops that stay.
    private func hops(_ new: [JumpHost], _ old: [JumpHost], _ keys: SetupKeys) -> [JumpHost] {
        new.enumerated().map { n, j in
            var j = j
            j.keyPath = old.first { KeyAccount.place($0) == KeyAccount.place(j) }?.keyPath ?? path(n + 1, keys)
            return j
        }
    }

    /// The tunnel as it is here afterwards: whether it is on, its key and
    /// what belongs to this computer stay. A new one is paused.
    public func tunnel(over old: Tunnel?, _ keys: SetupKeys) -> Tunnel? {
        guard case .tunnel(var t) = value else { return nil }
        let chain = hops(t.jumpChain, old?.jumpChain ?? [], keys)
        t.jump = chain.last
        t.viaJumps = chain.count > 1 ? Array(chain.dropLast()) : nil
        t.keyPath = old?.keyPath ?? path(0, keys)
        t.agent = old?.agent
        t.paused = old?.paused ?? true
        t.ignoredPorts = old?.ignoredPorts
        t.sshConfigHost = old?.sshConfigHost
        return t
    }

    public func host(over old: SavedHost?, _ keys: SetupKeys) -> SavedHost? {
        guard case .host(var h) = value else { return nil }
        h.jumps = hops(h.jumps, old?.jumps ?? [], keys)
        if let old {
            (h.auth, h.identity, h.agent) = (old.auth, old.identity, old.agent)
            h.agentForwarding = old.agentForwarding
            h.startupSnippet = old.startupSnippet
            h.environment = old.environment
            h.configAlias = old.configAlias
        } else { (h.auth, h.identity) = login(keys) }
        return h
    }

    public func identity(over old: SavedIdentity?, _ keys: SetupKeys) -> SavedIdentity? {
        guard case .login(var i) = value else { return nil }
        if let old { (i.auth, i.identity, i.agent) = (old.auth, old.identity, old.agent) } else { (i.auth, i.identity) = login(keys) }
        return i
    }

    /// An agent's key is on the computer that agent runs on.
    private func login(_ keys: SetupKeys) -> (SavedHost.Auth, String) {
        guard let l = logins.first, l.auth != .password else { return (.password, "") }
        return (l.auth == .securityKey ? .securityKey : .key, path(0, keys))
    }
}

// MARK: - Merging

/// What two computers have, and what they had when they last agreed.
public struct SetupMerge: Equatable, Sendable {
    public enum Why: String, Codable, Sendable {
        /// Changed on both.
        case both
        /// It would lead something elsewhere that is on, or is typed or
        /// logged in to by itself, or loosen something: looked at first.
        case look
        /// Much was removed there at once.
        case many
    }
    public struct Question: Equatable, Sendable, Identifiable {
        public var key: String
        public var mine: SetupItem?
        public var theirs: SetupItem?
        public var why: Why
        public var id: String { key }
        public var name: String { (mine ?? theirs)?.value.name ?? "" }
    }

    /// To change here: the new item, or nil to remove it.
    public var take: [String: SetupItem?] = [:]
    /// New here, to add once its key and ports are right.
    public var arrivals: [SetupItem] = []
    public var questions: [Question] = []
    /// What both have now.
    public var base: [String: SetupValue] = [:]
    /// Mine that the other computer hasn't taken yet.
    public var waiting = 0

    /// Removing this many at once is asked about.
    static let many = 5

    public init(mine: [SetupItem], theirs: [SetupItem], base old: [String: SetupValue], kept: Set<String> = [], apart: [String: SetupApart] = [:],
                overruled: [String: SetupChoice] = [:], asked: Set<String> = [], kinds: Set<SetupKind>, look: (_ mine: SetupItem, _ theirs: SetupItem) -> Bool) {
        let m = Self.byKey(mine), t = Self.byKey(theirs)
        base = old.filter { !kinds.contains($0.value.kind) }
        var gone: [SetupItem] = []
        for key in Set(m.keys).union(t.keys).union(old.keys).sorted() {
            let a = m[key], b = t[key], o = old[key]
            guard let kind = (a ?? b)?.value.kind ?? o?.kind, kinds.contains(kind) else { continue }
            if a?.value == b?.value { if !kept.contains(key) { base[key] = a?.value } else { base[key] = o }; continue }
            if let o { base[key] = o }
            // One of the two has it and doesn't share it any more.
            if kept.contains(key), a == nil || b == nil { continue }
            if apart[key] == SetupApart(mine: a?.value, theirs: b?.value) { continue }
            // They looked at mine and kept theirs.
            let chosen = overruled[key].map { $0.value == a?.value } ?? false
            if b?.value == o, !chosen { waiting += 1; continue }
            if a?.value == o || chosen {
                guard let b else { if let a { gone.append(a) }; continue }
                guard let a else { arrivals.append(b); continue }
                // Also when they chose theirs there: that yes was given on the
                // other computer, whose word doesn't lead anything that is
                // in use here elsewhere.
                if look(a, b) { questions.append(Question(key: key, mine: a, theirs: b, why: .look)) } else { take[key] = .some(b) }
                continue
            }
            questions.append(Question(key: key, mine: a, theirs: b, why: .both))
        }
        // A list that couldn't be read there looks like an empty one.
        for (kind, list) in Dictionary(grouping: gone, by: \.value.kind) {
            let all = list.count > 1 && !theirs.contains { $0.value.kind == kind }
            // One that was asked about stays a question until it is answered.
            if list.count >= Self.many || all || list.contains(where: { asked.contains($0.key) }) { questions += list.map { Question(key: $0.key, mine: $0, theirs: nil, why: .many) } } else { for i in list { take[i.key] = .some(nil) } }
        }
        questions.sort { $0.key < $1.key }
    }

    static func byKey(_ l: [SetupItem]) -> [String: SetupItem] { Dictionary(l.map { ($0.key, $0) }) { a, _ in a } }

    /// Changes that a person looks at before they are used here. `secret`:
    /// this computer sends something there by itself, such as a saved
    /// password, variables or the agent.
    public static func look(_ mine: SetupItem, _ theirs: SetupItem, on: Bool, secret: Bool, typed: Bool) -> Bool {
        switch (mine.value, theirs.value) {
        case (.tunnel(let a), .tunnel(let b)):
            return on && (a.configurationOnly != b.configurationOnly || a.healthCheck != b.healthCheck)
        case (.host(let a), .host(let b)):
            let moved = a.host.lowercased() != b.host.lowercased() || a.port != b.port || a.jumps != b.jumps || a.proxy != b.proxy || a.identityID != b.identityID
            return secret && moved || a.neverAI && !b.neverAI
        case (.snippet(let a), .snippet(let b)):
            return typed && a.command != b.command || a.asksFirst && !b.asksFirst
        default: return false
        }
    }
}

/// A difference both agreed to keep, such as a port that is taken on one.
public struct SetupApart: Codable, Equatable, Sendable {
    public var mine: SetupValue?, theirs: SetupValue?
    public init(mine: SetupValue?, theirs: SetupValue?) { self.mine = mine; self.theirs = theirs }
    var turned: SetupApart { SetupApart(mine: theirs, theirs: mine) }
}

/// The other computer's version that lost.
public struct SetupChoice: Codable, Equatable, Sendable {
    public var value: SetupValue?
    public init(_ v: SetupValue?) { value = v }
}

// MARK: - Between two computers

public struct SetupMessage: Codable, Equatable, Sendable {
    static let current = 1
    public var version = SetupMessage.current
    public var name: String
    /// "Mac" or "Linux"
    public var system: String
    /// The person there turned it on for this computer.
    public var on: Bool
    /// It has nothing from the computer it is sent to, and asks for it.
    public var fresh = false
    /// With the setup. Nil in one that only says hello.
    public var kinds: [SetupKind]?
    public var items: [SetupItem] = []
    /// Those that are there and aren't shared: not removed.
    public var kept: [String] = []
    public var apart: [String: SetupApart] = [:]
    public var chosen: [String: SetupChoice] = [:]

    public init(name: String, system: String, on: Bool, kinds: [SetupKind]? = nil, items: [SetupItem] = [], kept: [String] = []) {
        self.name = name
        self.system = system
        self.on = on
        self.kinds = kinds
        self.items = items.map(\.sent)
        self.kept = kept
    }

    static let mostItems = 3000

    func encoded() -> Data? {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return try? e.encode(self)
    }

    /// Nil unless every part of it is right.
    static func read(_ d: Data) -> SetupMessage? {
        guard d.count <= SetupParts.most, let m = try? JSONDecoder().decode(SetupMessage.self, from: d), m.version == current,
              ConnectService.isLabel(m.name, max: 64), ["Mac", "Linux"].contains(m.system),
              m.items.count <= mostItems, m.apart.count <= mostItems, m.chosen.count <= mostItems, m.kept.count <= mostItems,
              Set(m.items.map(\.key)).count == m.items.count, m.items.allSatisfy(\.isGood) else { return nil }
        let kinds = Set(m.kinds ?? [])
        guard m.items.allSatisfy({ kinds.contains($0.value.kind) }) else { return nil }
        return m
    }
}

/// Cuts a message into parts for the connection, and puts it together again.
public struct SetupParts: Sendable {
    /// Fewer parts than the receiver keeps for one computer.
    static let size = 6000, most = size * 240
    private static let head = 8

    /// Each: 4 bytes the message's number, 2 which part, 2 how many.
    public static func cut(_ d: Data, number: UInt32) -> [Data]? {
        guard !d.isEmpty, d.count <= most else { return nil }
        let count = (d.count + size - 1) / size
        return (0..<count).map { i in
            var p = Data()
            for b in stride(from: 24, through: 0, by: -8) { p.append(UInt8(truncatingIfNeeded: number >> UInt32(b))) }
            for v in [i, count] { p.append(UInt8(v >> 8)); p.append(UInt8(v & 255)) }
            return p + d[(d.startIndex + i * size)..<min(d.endIndex, d.startIndex + (i + 1) * size)]
        }
    }

    private var number: UInt32 = 0, next = 0, count = 0, whole = Data()
    public init() {}

    /// The whole message with its last part. One with a gap is dropped.
    public mutating func add(_ p: Data) -> Data? {
        let b = [UInt8](p.prefix(Self.head))
        guard b.count == Self.head, p.count > Self.head, p.count <= Self.head + Self.size else { self = SetupParts(); return nil }
        let n = b[0..<4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }, i = Int(b[4]) << 8 | Int(b[5]), of = Int(b[6]) << 8 | Int(b[7])
        if i == 0 { self = SetupParts(); number = n; count = of }
        guard n == number, of == count, i == next, i < of, of * Self.size <= Self.most else { self = SetupParts(); return nil }
        whole += p.dropFirst(Self.head)
        next += 1
        guard next == count else { return nil }
        defer { self = SetupParts() }
        return whole
    }
}
