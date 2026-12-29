import Foundation

/// One change to the shared setup, here or on another computer.
public struct SetupChange: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var date: Date
    /// The computer it came from. Nil: this one.
    public var by: String?
    public var before: SetupItem?
    public var after: SetupItem?
    public var key: String { (after ?? before)?.key ?? "" }
    public var name: String { (after ?? before)?.value.name ?? "" }
}

/// Another computer, as far as the setup goes.
public struct SetupPeer: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var system = ""
    /// The person turned it on here.
    public var on = false
    /// "Not now": it doesn't ask again by itself.
    public var declined = false
    /// What both had when they last agreed.
    var base: [String: SetupValue] = [:]
    var apart: [String: SetupApart] = [:]
    var chosen: [String: SetupChoice] = [:]
    public var last: Date?
}

/// Everything about the setup that is kept, in `setup.json`: no key and no
/// password, like the lists it is about.
public struct SetupState: Codable, Equatable, Sendable {
    static let current = 1
    static let keepFor: TimeInterval = 30 * 24 * 3600, mostChanges = 300
    var version = SetupState.current
    public var kinds: Set<SetupKind> = [.tunnels, .hosts, .snippets]
    public var peers: [SetupPeer] = []
    /// The newest first.
    public var changes: [SetupChange] = []
    /// The setup here when it was last looked at.
    var seen: [SetupItem]?
}

public struct SetupStore: Sendable {
    public let url: URL
    public init(url: URL = AppPaths.directory.appendingPathComponent("setup.json")) { self.url = url }

    /// Nil when it is there and can't be read. It is left as it is, and
    /// nothing is shared: without it, what changed where would be a guess.
    public func load() -> SetupState? {
        guard FileManager.default.fileExists(atPath: url.path) else { return SetupState() }
        guard let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(SetupState.self, from: d), s.version == SetupState.current else { return nil }
        return s
    }

    public func save(_ s: SetupState) throws {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        try AppPaths.writePrivate(try e.encode(s), to: url)
    }
}

/// Keeps this computer's setup in step with the others'. Used from one
/// thread. It never connects: it uses the connections of Connect.
public final class SetupSync {
    /// This computer, for the engine: its lists, and the ways to change them.
    public struct Here {
        public var name: String, system: String
        /// The setup now, and the keys of what is here and stays here. Nil
        /// when it can't be read.
        public var read: () -> (items: [SetupItem], kept: [String])?
        /// Puts items in place, and removes those with nil. False when it
        /// couldn't be saved.
        public var put: ([String: SetupItem?]) -> Bool
        /// Whether the person looks at this change first, or at a new one.
        public var look: (_ mine: SetupItem?, _ theirs: SetupItem) -> Bool
        public var keys: SetupKeys
        /// Who uses a port here, "" when it isn't known, nil when it is free.
        public var portUser: (Int) -> String?
        public init(name: String, system: String, read: @escaping () -> (items: [SetupItem], kept: [String])?, put: @escaping ([String: SetupItem?]) -> Bool,
                    look: @escaping (SetupItem?, SetupItem) -> Bool, keys: SetupKeys, portUser: @escaping (Int) -> String?) {
            self.name = name
            self.system = system
            self.read = read
            self.put = put
            self.look = look
            self.keys = keys
            self.portUser = portUser
        }
    }

    /// A connection that is open now.
    private struct Link {
        var parts = SetupParts()
        var theirs: SetupMessage?
        var sent: Data?
        var number: UInt32 = 0
        /// How much went each way lately, so that neither is flooded.
        var out = Rate(), into = Rate()
    }

    /// Bytes in the last minute.
    private struct Rate {
        private var list: [(at: Date, bytes: Int)] = []
        mutating func add(_ n: Int, most: Int, now: Date) -> Bool {
            list.removeAll { now.timeIntervalSince($0.at) > 60 || $0.at > now }
            guard list.reduce(n, { $0 + $1.bytes }) <= most else { return false }
            list.append((now, n))
            return true
        }
    }
    static let manyNew = 100
    /// A little less than the receiver takes in a minute, and what is taken.
    var mostOut = 4 << 20, mostIn = 8 << 20

    /// What a computer's row says.
    public enum Status: Equatable, Sendable {
        case off
        /// It is on there, and waits for a yes here.
        case asks
        /// It is on here, and waits for a yes there.
        case waitsForYes
        case inStep
        case toChoose(Int)
        case waiting(Int)
        case notConnected
    }

    public private(set) var state: SetupState
    /// `setup.json` can't be read.
    public let broken: Bool
    public private(set) var questions: [UUID: [SetupMerge.Question]] = [:]
    /// New there, to look at before they are added here.
    public private(set) var arrivals: [UUID: [SetupItem]] = [:]
    /// The last change couldn't be saved.
    public private(set) var problem: String?
    public var onChange: (() -> Void)?

    private let store: SetupStore
    private let here: Here
    private let send: (UUID, [Data]) -> Bool
    private let now: () -> Date
    private var links: [UUID: Link] = [:]

    public init(store: SetupStore = SetupStore(), here: Here, send: @escaping (UUID, [Data]) -> Bool, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.here = here
        self.send = send
        self.now = now
        let s = store.load()
        state = s ?? SetupState()
        broken = s == nil
    }

    public var isOn: Bool { !broken && state.peers.contains(where: \.on) }
    public func isLinked(_ id: UUID) -> Bool { links[id] != nil }
    private func index(_ id: UUID) -> Int? { state.peers.firstIndex { $0.id == id } }
    public func peer(_ id: UUID) -> SetupPeer? { state.peers.first { $0.id == id } }

    public func status(_ id: UUID) -> Status {
        let p = peer(id), theirs = links[id]?.theirs
        guard let p, p.on else { return theirs?.on == true ? .asks : .off }
        if let q = questions[id], !q.isEmpty { return .toChoose(q.count) }
        let n = pending(p)
        if theirs == nil { return n > 0 ? .waiting(n) : .notConnected }
        if theirs?.on != true { return .waitsForYes }
        return n > 0 ? .waiting(n) : .inStep
    }

    /// Changes here that the other computer hasn't taken.
    private func pending(_ p: SetupPeer) -> Int {
        guard let (items, kept) = here.read() else { return 0 }
        let mine = SetupMerge.byKey(items.filter { state.kinds.contains($0.value.kind) }), base = p.base.filter { state.kinds.contains($0.value.kind) }
        return Set(mine.keys).union(base.keys).subtracting(kept).filter { k in
            mine[k]?.value != base[k] && (p.apart[k] == nil || p.apart[k]?.mine != mine[k]?.value) && !(questions[p.id] ?? []).contains { $0.key == k }
        }.count
    }

    // MARK: The connection

    /// A paired computer that can do this is connected.
    public func linked(_ id: UUID, name: String) {
        guard !broken else { return }
        // Said again on a connection that stays: what is known stays too.
        let old = links[id]
        links[id] = Link(theirs: old?.theirs, number: old?.number ?? 0, out: old?.out ?? Rate(), into: old?.into ?? Rate())
        if let i = index(id), state.peers[i].name != name { state.peers[i].name = name; keep() }
        push(id)
        onChange?()
    }

    public func unlinked(_ id: UUID) {
        guard links.removeValue(forKey: id) != nil else { return }
        if peer(id)?.on != true { arrivals[id] = nil }
        onChange?()
    }

    /// No longer paired: nothing of it is kept but the changes it made.
    public func forget(allBut ids: Set<UUID>) {
        let before = state.peers.count
        state.peers.removeAll { !ids.contains($0.id) }
        for id in links.keys where !ids.contains(id) { links[id] = nil }
        for id in Array(arrivals.keys) + Array(questions.keys) where !ids.contains(id) { arrivals[id] = nil; questions[id] = nil }
        if state.peers.count != before { keep(); onChange?() }
    }

    public func got(_ part: Data, from id: UUID, name: String) {
        guard !broken else { return }
        if links[id] == nil { linked(id, name: name) }
        guard var l = links[id] else { return }
        guard l.into.add(part.count, most: mostIn, now: now()) else { return }
        let whole = l.parts.add(part)
        links[id] = l
        guard let whole else { return }
        // One that isn't right in every part is dropped, and the last good
        // one no longer says anything either.
        let m = SetupMessage.read(whole)
        // It connected anew, and has nothing from here yet.
        if m?.fresh == true { l.sent = nil }
        l.theirs = m
        links[id] = l
        if let m = l.theirs, let i = index(id) { state.peers[i].system = m.system; state.peers[i].name = name }
        work(id)
        push(id)
        onChange?()
    }

    private func message(for id: UUID) -> SetupMessage? {
        guard let p = peer(id), p.on else { return SetupMessage(name: here.name, system: here.system, on: false) }
        // What can't be read here must not look like an empty list there.
        guard let (items, kept) = here.read() else { return nil }
        let mine = items.filter { state.kinds.contains($0.value.kind) }
        let good = mine.filter { $0.sent.isGood }
        var m = SetupMessage(name: here.name, system: here.system, on: true, kinds: SetupKind.allCases.filter(state.kinds.contains),
                             items: good, kept: kept + mine.filter { !$0.sent.isGood }.map(\.key))
        m.apart = p.apart
        m.chosen = p.chosen
        return m
    }

    /// Sends the setup, if it is another one than was sent last.
    private func push(_ id: UUID) {
        guard var l = links[id], var m = message(for: id), let same = m.encoded(), same != l.sent else { return }
        m.fresh = l.theirs == nil
        guard let d = m.encoded() else { return }
        // Too much in a minute: `tick` sends what it is by then.
        guard l.out.add(d.count, most: mostOut, now: now()) else { return }
        l.number &+= 1
        guard let parts = SetupParts.cut(d, number: l.number) else { problem = Wording.setupTooBig; return }
        if send(id, parts) { l.sent = same }
        links[id] = l
    }

    // MARK: Working

    /// Brings one computer in step, as far as that goes without the person.
    private func work(_ id: UUID) {
        guard let i = index(id), state.peers[i].on, let m = links[id]?.theirs, m.on, let kinds = m.kinds else {
            questions[id] = nil
            // Shown to the person, who hasn't said yes.
            if let m = links[id]?.theirs, m.on, m.kinds != nil, let mine = here.read() {
                let have = Set(mine.items.map(\.key) + mine.kept)
                arrivals[id] = m.items.filter { !have.contains($0.key) }
            } else { arrivals[id] = nil }
            return
        }
        // Twice at most: what was taken is compared again.
        for _ in 0..<2 {
            guard let (items, kept) = here.read() else { return }
            let mine = SetupMerge.byKey(items), theirs = SetupMerge.byKey(m.items)
            for (k, a) in m.apart where a.theirs == mine[k]?.value && a.mine == theirs[k]?.value { state.peers[i].apart[k] = a.turned }
            let r = SetupMerge(mine: items, theirs: m.items, base: state.peers[i].base, kept: Set(kept + m.kept), apart: state.peers[i].apart,
                               overruled: m.chosen, asked: Set((questions[id] ?? []).map(\.key)), kinds: state.kinds.intersection(kinds), look: { self.here.look($0, $1) })
            state.peers[i].base = r.base
            state.peers[i].last = now()
            // Settled ones need no word any more.
            state.peers[i].apart = state.peers[i].apart.filter { $0.value == SetupApart(mine: mine[$0.key]?.value, theirs: theirs[$0.key]?.value) }
            state.peers[i].chosen = state.peers[i].chosen.filter { $0.value.value == theirs[$0.key]?.value }
            questions[id] = r.questions
            // So many at once are looked at, and not just there.
            let ready = r.arrivals.count > Self.manyNew ? [] : r.arrivals.filter(isReady)
            arrivals[id] = r.arrivals.filter { a in !ready.contains { $0.key == a.key } }
            var take = r.take
            for a in ready { take[a.key] = .some(a) }
            guard !take.isEmpty else { break }
            guard put(take, by: state.peers[i].name) else { break }
        }
        keep()
        push(id)
        // The others hear of it too.
        for other in links.keys where other != id { push(other) }
    }

    /// Nothing about it has to be settled first.
    public func isReady(_ i: SetupItem) -> Bool {
        guard case .tunnel = i.value else { return !needsLook(i) }
        return i.missingKeys(here.keys).isEmpty && portInUse(i) == nil
    }

    /// A new host that would log in with a password saved here.
    public func needsLook(_ i: SetupItem) -> Bool { here.look(nil, i) }

    /// The first port of it that is used here, by whom, and one that is free.
    public func portInUse(_ i: SetupItem) -> (port: Int, by: String, free: Int?)? {
        guard case .tunnel(let t) = i.value else { return nil }
        let ports = t.forwards.filter { $0.kind != .remote }.map(\.listenPort)
        for p in ports {
            if let who = here.portUser(p) { return (p, who, PortOwner.nextFreePort(after: p, taken: Set(ports)) { here.portUser($0) == nil }) }
        }
        return nil
    }

    public func missingKeys(_ i: SetupItem) -> [String] { i.missingKeys(here.keys) }

    /// Changes the lists here, and writes down what changed.
    private func put(_ take: [String: SetupItem?], by: String?) -> Bool {
        note()
        guard let before = here.read(), here.put(take) else { problem = Wording.setupNotSaved; return false }
        problem = nil
        guard let after = here.read() else { return false }
        record(before.items, after.items, by: by)
        state.seen = after.items
        return true
    }

    private func record(_ a: [SetupItem], _ b: [SetupItem], by: String?) {
        let old = SetupMerge.byKey(a), new = SetupMerge.byKey(b), at = now()
        let list = Set(old.keys).union(new.keys).sorted().filter { old[$0]?.value != new[$0]?.value }
            .map { SetupChange(date: at, by: by, before: old[$0], after: new[$0]) }
        state.changes = Array((list + state.changes).filter { at.timeIntervalSince($0.date) < SetupState.keepFor }.prefix(SetupState.mostChanges))
    }

    /// What was changed here since the last look.
    private func note() {
        guard let (items, kept) = here.read() else { return }
        if let seen = state.seen {
            // One that isn't shared any more wasn't removed.
            record(seen.filter { !kept.contains($0.key) }, items, by: nil)
        }
        state.seen = items
    }

    private func keep() {
        guard !broken else { return }
        do { try store.save(state) } catch { problem = Wording.setupNotSaved }
    }

    /// Now and then: sends what had to wait.
    public func tick() { for id in links.keys { push(id) } }

    // MARK: The person

    /// Something in the lists changed here.
    public func changedHere() {
        guard isOn else { return }
        let before = state.changes.first?.id
        note()
        if state.changes.first?.id != before { keep() }
        for id in links.keys { if peer(id)?.on == true, links[id]?.theirs?.on == true { work(id) } else { push(id) } }
        onChange?()
    }

    /// Keeps the same setup with this computer from now on. With `adding`,
    /// what was looked at in the sheet.
    public func turnOn(_ id: UUID, name: String, adding: [SetupItem] = [], asked: [SetupItem] = []) {
        guard !broken else { return }
        if index(id) == nil { state.peers.append(SetupPeer(id: id, name: name)) }
        guard let i = index(id) else { return }
        if !isOn { state.seen = here.read()?.items }
        state.peers[i].on = true
        state.peers[i].declined = false
        state.peers[i].system = links[id]?.theirs?.system ?? state.peers[i].system
        add(adding, asked: asked, from: id)
    }

    public func turnOff(_ id: UUID) {
        guard let i = index(id) else { return }
        state.peers[i].on = false
        state.peers[i].declined = true
        (state.peers[i].base, state.peers[i].apart, state.peers[i].chosen) = ([:], [:], [:])
        questions[id] = nil
        keep()
        push(id)
        work(id)
        onChange?()
    }

    /// "Not now". Nothing is added, and it doesn't ask again by itself.
    public func decline(_ id: UUID, name: String) {
        guard peer(id)?.on != true else { return }
        if index(id) == nil { state.peers.append(SetupPeer(id: id, name: name)) }
        if let i = index(id) { state.peers[i].declined = true }
        keep()
        onChange?()
    }

    /// Adds items as the person settled them. One that got another port here
    /// stays different on purpose.
    public func add(_ items: [SetupItem], asked: [SetupItem], from id: UUID?) {
        guard !broken else { return }
        if !items.isEmpty, put(Dictionary(items.map { ($0.key, .some($0)) }) { a, _ in a }, by: id.flatMap(peer)?.name), let id, let i = index(id) {
            let old = SetupMerge.byKey(asked)
            for n in items { if let o = old[n.key], o.value != n.value { state.peers[i].apart[n.key] = SetupApart(mine: n.value, theirs: o.value) } }
        }
        keep()
        if let id { work(id) } else { changedHere() }
        if let id { push(id) }
        onChange?()
    }

    /// Answers a question for both computers.
    public func choose(_ id: UUID, _ key: String, mine: Bool) {
        guard let i = index(id), let q = questions[id]?.first(where: { $0.key == key }) else { return }
        // Asked about something that has changed since.
        guard here.read()?.items.first(where: { $0.key == key })?.value == q.mine?.value,
              links[id]?.theirs?.items.first(where: { $0.key == key })?.value == q.theirs?.value else { return work(id) }
        if mine {
            state.peers[i].chosen[key] = SetupChoice(q.theirs?.value)
            state.peers[i].base[key] = q.theirs?.value
        } else {
            guard put([key: q.theirs], by: state.peers[i].name) else { return }
        }
        work(id)
        keep()
        onChange?()
    }

    /// Whether a change can still be taken back: nothing changed it since.
    public func canUndo(_ c: SetupChange) -> Bool { undoable([c]).contains(c.id) }
    public func undoable(_ list: [SetupChange]) -> Set<UUID> {
        guard let now = here.read().map({ SetupMerge.byKey($0.items) }) else { return [] }
        return Set(list.filter { now[$0.key]?.value == $0.after?.value }.map(\.id))
    }

    public func undo(_ c: SetupChange) {
        guard !broken, canUndo(c), put([c.key: c.before], by: nil) else { return }
        state.changes.removeAll { $0.id == c.id }
        keep()
        for id in links.keys { work(id); push(id) }
        onChange?()
    }

    public func share(_ k: SetupKind, _ on: Bool) {
        guard !broken else { return }
        if on { state.kinds.insert(k) } else { state.kinds.remove(k) }
        keep()
        for id in links.keys { work(id); push(id) }
        onChange?()
    }

    // MARK: A file

    /// All of it for a file, without keys and passwords.
    public func copy() -> Data? {
        guard let (items, _) = here.read() else { return nil }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? e.encode(SetupMessage(name: here.name, system: here.system, on: false, kinds: SetupKind.allCases, items: items.filter { $0.sent.isGood }))
    }

    /// The new items in a file, checked like everything from elsewhere.
    public func read(_ d: Data) -> (name: String, items: [SetupItem])? {
        guard let m = SetupMessage.read(d), let mine = here.read() else { return nil }
        let have = Set(mine.items.map(\.key) + mine.kept)
        return (m.name, m.items.filter { !have.contains($0.key) })
    }
}

// MARK: - Words

extension Wording {
    static let setupTooBig = "The setup is too big to send."
    static let setupNotSaved = "The change couldn\u{2019}t be saved, so nothing was changed."

    /// "6 tunnels, 14 hosts and 9 snippets"
    public static func setupCount(_ items: [SetupItem]) -> String {
        func n(_ f: (SetupValue) -> Bool) -> Int { items.filter { f($0.value) }.count }
        let parts = [(n { if case .tunnel = $0 { return true }; return false }, "tunnel"), (n { if case .host = $0 { return true }; return false }, "host"),
                     (n { if case .snippet = $0 { return true }; return false }, "snippet")].filter { $0.0 > 0 }.map { count($0.0, $0.1) }
        guard let last = parts.last else { return "Nothing new" }
        return parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
    }

    /// "Port here is now 5432"
    public static func setupChange(_ c: SetupChange) -> String {
        switch (c.before?.value, c.after?.value) {
        case (nil, .tunnel?): return "New tunnel"
        case (nil, .host?): return "New host"
        case (nil, .login?): return "New identity"
        case (nil, .snippet?): return "New snippet"
        case (.tunnel?, nil): return "Tunnel removed"
        case (.host?, nil): return "Host removed"
        case (.login?, nil): return "Identity removed"
        case (.snippet?, nil): return "Snippet removed"
        case (.tunnel(let a)?, .tunnel(let b)?):
            let p = localPorts(a), q = localPorts(b)
            if p != q, let n = q.first(where: { !p.contains($0) }) { return "Port here is now \(n)" }
            if a.host != b.host || a.port != b.port || a.user != b.user { return "Now goes to " + SafeText.line(b.host, limit: 60) }
            if a.jumpChain != b.jumpChain { return "Goes another way" }
            if a.name != b.name { return "Was called " + SafeText.line(a.name, limit: 60) }
            if a.group != b.group { return b.group.map { "Now in " + SafeText.line($0, limit: 40) } ?? "Now in no group" }
            return "Changed"
        case (.host(let a)?, .host(let b)?):
            if a.host != b.host || a.port != b.port || a.user != b.user { return "Address is now " + SafeText.line(b.address, limit: 60) }
            if a.name != b.name { return "Was called " + SafeText.line(a.name, limit: 60) }
            if a.group != b.group { return b.group.map { "Now in " + SafeText.line($0, limit: 40) } ?? "Now in no group" }
            if a.tags != b.tags { return "Tags changed" }
            if a.theme != b.theme { return "Theme changed" }
            return "Changed"
        case (.snippet(let a)?, .snippet(let b)?): return a.command != b.command ? "Command changed" : "Changed"
        default: return "Changed"
        }
    }

    static func localPorts(_ t: Tunnel) -> [Int] { t.forwards.filter { $0.kind != .remote }.map(\.listenPort) }

    /// Everything about one that the other side could differ in, in words.
    private static func setupFacts(_ v: SetupValue) -> [String] {
        func hops(_ l: [JumpHost]) -> String { l.isEmpty ? "Directly" : "Through " + l.map { "\($0.user)@\($0.host):\($0.port)" }.joined(separator: ", ") }
        switch v {
        case .tunnel(let t):
            return [t.forwards.map { f in
                        let here = f.kind == .remote ? (f.bindAddress.map { $0 + ":" } ?? "port ") + "\(f.listenPort) there" : "localhost:\(f.listenPort)"
                        return f.kind == .dynamic ? here : here + " \u{2192} " + (f.targetSocket ?? "\(f.targetHost):\(f.targetPort)")
                    }.joined(separator: ", "),
                    "\(t.user)@\(t.host):\(t.port)", hops(t.jumpChain), t.name, t.group.map { "In " + $0 } ?? "In no group",
                    t.healthCheck.map { $0.kind == .web ? "Asks port \($0.port) for \($0.path)" : "Checks port \($0.port)" } ?? "Not checked"]
        case .host(let h):
            var proxy = "No proxy"
            if case .socks5(let a, let p)? = h.proxy { proxy = "SOCKS proxy \(a):\(p)" }
            if case .http(let a, let p)? = h.proxy { proxy = "HTTP proxy \(a):\(p)" }
            return ["\(h.user.isEmpty ? "" : h.user + "@")\(h.host):\(h.port)", hops(h.jumps), proxy, h.name, h.group.map { "In " + $0 } ?? "In no group",
                    h.tags.isEmpty ? "No tags" : h.tags.joined(separator: ", "), h.neverAI ? "Never shown to AI" : "May be shown to AI"]
        case .login(let i): return [i.name, i.user]
        case .snippet(let s): return [s.command, s.asksFirst ? "Asks first" : "Runs without asking", s.name, s.host.map { "For " + $0 } ?? "For every host"]
        case .settings(let s):
            return ["Text size \(Int(s.textSize ?? TerminalFont.defaultSize))", "\(s.openWith?.rules.count ?? 0) Open with rules",
                    (s.shortcuts ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")]
        }
    }

    /// What the two have, for the question's lines and its buttons:
    /// "localhost:6379" and "Keep 6379". Every difference is named: nobody
    /// says yes to one part and gets another with it.
    public static func setupSide(_ i: SetupItem?, other: SetupItem?) -> (line: String, button: String) {
        guard let i else { return ("Removed", "Remove it") }
        guard let other else {
            if case .snippet(let s) = i.value { return (SafeText.line(s.command, limit: 200), "Keep it") }
            return ("Kept", "Keep it")
        }
        let a = setupFacts(i.value), b = setupFacts(other.value)
        var differ = zip(a, b).filter { $0 != $1 }.map(\.0)
        if case .tunnel(let t) = i.value, case .tunnel(let o) = other.value, differ.count <= 1 {
            // Only the port here differs.
            let p = localPorts(t), q = localPorts(o)
            var same = o
            if p.count == q.count {
                var n = 0
                for f in same.forwards.indices where same.forwards[f].kind != .remote { same.forwards[f].listenPort = p[n]; n += 1 }
                if same.healthCheck != nil { same.healthCheck = t.healthCheck }
            }
            if same == t, let n = p.first(where: { !q.contains($0) }) { return ("localhost:\(n)", "Keep \(n)") }
        }
        if differ.isEmpty { differ = ["Other details"] }
        return (differ.map { SafeText.line($0, limit: 200) }.joined(separator: "\n"), "Keep this")
    }

    /// The question's title, and what it says under the buttons.
    public static func setupQuestion(_ q: SetupMerge.Question, from peer: String) -> (title: String, text: String) {
        switch q.why {
        case .both: return ("\(q.name) was changed on two computers", "Until you choose, each keeps its own.")
        case .look: return ("\(q.name) was changed on \(peer)", "It is on here or uses something saved here, so you look first.")
        case .many: return ("\(q.name) was removed on \(peer)", "Much was removed there at once, so you are asked first.")
        }
    }

    /// "In step, 2 min ago", and whether it needs the person.
    public static func setupStatus(_ s: SetupSync.Status, new: Int, last: Date?, now: Date) -> String {
        switch s {
        case .off: return "Off"
        case .asks: return "Asks for your yes"
        case .waitsForYes: return "Waits for a yes there"
        case .toChoose(let n): return "\(n) to choose"
        case .waiting(let n): return count(n, "change") + " waiting"
        case .notConnected: return "Not connected"
        case .inStep:
            if new > 0 { return "\(new) new to look at" }
            guard let last, now.timeIntervalSince(last) >= 60 else { return "In step" }
            return "In step, " + duration(now.timeIntervalSince(last)) + " ago"
        }
    }
}
