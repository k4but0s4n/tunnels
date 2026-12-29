import SwiftUI
import TunnelsCore

/// The servers' health for the window and the menu. It reads over what is
/// open already (see `ServerHealth`). Only `MonitorModel` logs in for it, to
/// servers that the person chose.
@MainActor
final class HealthModel: ObservableObject {
    static let shared = HealthModel()

    /// A server on the page: one for each address, whatever leads to it.
    struct Server: Identifiable, Equatable {
        var key: ServerKey
        var name: String
        var group: String
        var host: HostList.Host
        /// A tunnel or a session has a connection to it.
        var open: Bool
        var id: ServerKey { key }
    }

    @Published private(set) var book = HealthStore().load()
    @Published private(set) var servers: [Server] = []
    private var rounds = HealthRounds()
    private var open: [ServerKey: Way] = [:]
    private var lastLook = Date.distantPast, lastSave = Date()
    /// How often each is read now.
    private(set) var pace = HealthPace()
    /// The row whose details show, and since when the page does.
    var looking: ServerKey?
    var shownAt = Date.distantPast
    /// Refresh was pressed, and some aren't read yet.
    @Published private(set) var refreshing = false
    private var refreshedAt = Date.distantPast

    private struct Way { var tunnel: Tunnel; var path: String }

    /// What the Servers page shows, until you quit.
    @Published var filter = ServerFilter() { didSet { if filter != oldValue { search = FoundRows() } } }
    /// How what it found shows.
    @Published var search = FoundRows()
    /// The servers that the search shows, and those of them with containers
    /// that fit; nil without a search.
    var searched: (shown: Set<ServerKey>, found: [ServerKey])?
    /// The row to scroll to.
    @Published var reveal: ServerKey?

    private init() {}

    /// Tables folded shut on the Servers page.
    @Published private(set) var folded = Set(UserDefaults.standard.stringArray(forKey: "foldedServerTables") ?? [])

    func fold(_ id: String) {
        if !folded.insert(id).inserted { folded.remove(id) }
        UserDefaults.standard.set(folded.sorted(), forKey: "foldedServerTables")
    }
    func unfold(_ id: String) { if folded.contains(id) { fold(id) } }
    func fold(_ ids: [String], _ on: Bool) {
        if on { folded.formUnion(ids) } else { folded.subtract(ids) }
        UserDefaults.standard.set(folded.sorted(), forKey: "foldedServerTables")
    }

    // MARK: Containers

    /// The servers whose containers show under their row, remembered.
    @Published private(set) var opened = Set(UserDefaults.standard.stringArray(forKey: "openServerRows") ?? [])
    /// The container whose details show, instead of its server's.
    @Published var box: Box?
    /// What containers use: read only while they are on screen, never saved.
    @Published private(set) var used: [ServerKey: Uses] = [:]
    private var useRounds = HealthRounds()

    struct Box: Equatable { var server: ServerKey; var id: String }
    struct Uses: Equatable {
        var at: Date
        var all: [String: ContainerUse]
        subscript(_ c: ServerHealth.Container) -> ContainerUse? { c.number.isEmpty ? nil : all[c.engine.rawValue + " " + c.number] }
    }

    private static func rowKey(_ k: ServerKey) -> String { "\(k.host):\(k.port)" }
    func isOpened(_ k: ServerKey) -> Bool { opened.contains(Self.rowKey(k)) }
    func open(_ k: ServerKey, _ on: Bool) {
        if on { opened.insert(Self.rowKey(k)) } else { opened.remove(Self.rowKey(k)) }
        UserDefaults.standard.set(opened.sorted(), forKey: "openServerRows")
        if on { readUses(Date()) }
    }

    /// The picked container of this server, while the server lists it.
    func boxed(_ s: Server) -> ServerHealth.Container? {
        guard let b = box, b.server == s.key else { return nil }
        return fresh(s, now: AppModel.shared.now)?.containers?.first { $0.id == b.id }
    }

    /// Old numbers are not shown as today's.
    func uses(_ k: ServerKey) -> Uses? { used[k].flatMap { AppModel.shared.now.timeIntervalSince($0.at) < 300 ? $0 : nil } }

    /// Costs a server more than the list does: only for the rows that are open
    /// and the picked container, and only while the page is on screen.
    private func readUses(_ now: Date) {
        used = used.filter { open[$0.key] != nil && now.timeIntervalSince($0.value.at) < 600 }
        for s in useRounds.due(pace.onScreen ? withUses : [], pace, now: now) {
            guard let w = open[s] else { useRounds.done(s, answered: false, now: now); continue }
            let script = script(w, longest: 131_072, timeout: 50)
            Task.detached(priority: .utility) {
                let u = script.run(ContainerUse.script).flatMap(ContainerUse.parse)
                await MainActor.run {
                    HealthModel.shared.useRounds.done(s, answered: u != nil, now: Date())
                    if let u { HealthModel.shared.used[s] = Uses(at: Date(), all: u) }
                }
            }
        }
    }

    private var withUses: [ServerKey] {
        func has(_ k: ServerKey) -> Bool { open[k] != nil && book[k].latest?.containers?.isEmpty == false }
        return FoundRows.uses(opened: servers.map(\.key).filter { has($0) && (isOpened($0) || box?.server == $0) }, shown: searched?.shown, found: searched?.found.filter { has($0) && !search.isFolded($0) } ?? [])
    }

    private func script(_ w: Way, longest: Int, timeout: TimeInterval) -> RemoteScript {
        var s = RemoteScript(tunnel: w.tunnel, controlPath: w.path, builder: AppModel.shared.supervisor.builder)
        (s.longest, s.timeout) = (longest, timeout)
        return s
    }

    /// At once, after a server was added.
    func refresh() { list() }

    /// What is monitored changed: that is looked at now, too.
    func refreshAll() { lastLook = .distantPast; tick(Date()) }

    // MARK: Reading

    /// Every second, from the app's own clock; which connections are open it
    /// looks at every few.
    func tick(_ now: Date) {
        let on = MainNav.shared.place == .health && MainNav.isOnScreen
        if on, !pace.onScreen { rounds.forgive(); useRounds.forgive() }
        let picked = looking.map { ProxmoxModel.shared.placed($0)?.key ?? $0 }
        pace = HealthPace(onScreen: on, saving: ProcessInfo.processInfo.isLowPowerModeEnabled, picked: picked.flatMap { open[$0] == nil ? nil : $0 }, opened: on ? withUses : [])
        if now.timeIntervalSince(lastLook) >= 4 || now < lastLook { look(now) }
        read(now)
        readUses(now)
        let busy = rounds.isAsking || useRounds.isAsking || ProxmoxModel.shared.isAsking || abs(now.timeIntervalSince(refreshedAt)) < 3
        if refreshing != busy { refreshing = busy }
    }

    /// Refresh: all that can be read now, once. It logs in nowhere, and a
    /// server whose monitoring stopped stays stopped.
    func readAll() {
        guard !refreshing else { return }
        let now = Date()
        (refreshing, refreshedAt) = (true, now)
        rounds.askNow(servers.map(\.key).filter { open[$0] != nil }, now: now)
        useRounds.askNow(withUses, now: now)
        ProxmoxModel.shared.askAll(now)
        read(now)
        readUses(now)
    }

    private func look(_ now: Date) {
        lastLook = now
        MonitorModel.shared.tick(now, open: Set(openWays(monitors: false).keys))
        let ways = openWays()
        for s in ways.keys where open[s] == nil { rounds.forget(s); useRounds.forget(s) }
        open = ways
        list()
        if now.timeIntervalSince(lastSave) > 600 { save() }
    }

    private func read(_ now: Date) {
        for s in rounds.due(servers.map(\.key).filter { open[$0] != nil }, pace, now: now) {
            guard let w = open[s] else { rounds.done(s, answered: false, now: now); continue }
            let script = script(w, longest: 262_144, timeout: 35)
            Task.detached(priority: .utility) {
                let h = script.run(ServerHealth.script).flatMap(ServerHealth.parse)
                await MainActor.run { HealthModel.shared.got(h, from: s) }
            }
        }
    }

    private func got(_ h: ServerHealth?, from s: ServerKey) {
        rounds.done(s, answered: h != nil, now: Date())
        // One that was deleted while it was asked isn't kept.
        guard let h, servers.contains(where: { $0.key == s }) else { return }
        let alerts = book.take(h, from: s, now: Date())
        ProxmoxModel.shared.look()
        for a in alerts { Notifier.shared.post(a, name: name(s), h) }
        if !alerts.isEmpty { save() }
    }

    /// The connections that are open now, by server.
    private func openWays(monitors: Bool = true) -> [ServerKey: Way] {
        var out: [ServerKey: Way] = [:]
        let app = AppModel.shared
        for t in app.tunnels where t.shareRelay == nil && t.receiver == nil && app.state(t.id).isUp {
            let k = ServerKey(host: t.host, port: t.port)
            if out[k] == nil, let p = app.supervisor.connectionPath(for: t.id) { out[k] = Way(tunnel: t, path: p) }
        }
        let own = MonitorModel.shared.ways()
        if monitors { for (k, w) in own where out[k] == nil { out[k] = Way(tunnel: w.tunnel, path: w.path) } }
        let paths = Set(own.values.map(\.path))
        // A session over a monitored server's connection isn't another one.
        for tab in TerminalModel.shared.tabs where tab.phase == .connected && tab.controlPath.map(paths.contains) != true {
            let k = ServerKey(host: tab.host.server.host, port: tab.host.server.port)
            if out[k] == nil, let p = tab.controlPath { out[k] = Way(tunnel: tab.host.server, path: p) }
        }
        return out
    }

    /// Servers that the person deleted: what the page kept of them goes.
    func forget(_ gone: Set<ServerKey>) {
        guard !gone.isEmpty else { return }
        for k in gone {
            book.forget(k)
            rounds.forget(k)
            useRounds.forget(k)
            used[k] = nil
            if isOpened(k) { open(k, false) }
            if box?.server == k { box = nil }
            if reveal == k { reveal = nil }
            if looking == k { looking = nil }
            if MainNav.shared.server == k { MainNav.shared.server = nil }
            Notifier.shared.withdraw(server: k)
        }
        ServerChats.shared.drop { gone.contains($0) }
        refreshAll()
        ProxmoxModel.shared.look()
        save()
    }

    /// Saved hosts and the tunnels' servers. A host that is only in
    /// ~/.ssh/config is listed while something is open to it, or when it is
    /// monitored.
    private func list() {
        let hidden = HostsModel.shared.hidden, monitor = MonitorModel.shared
        var seen = Set<ServerKey>()
        var new: [Server] = []
        let all = TerminalModel.shared.hostList(), by = Dictionary(grouping: all.all) { ServerKey(host: $0.server.host, port: $0.server.port) }
        for s in all.sections {
            for h in s.hosts where !hidden.contains(h.id) || monitor.has(h) {
                let k = ServerKey(host: h.server.host, port: h.server.port)
                // Of several at one address: the monitored one, then your own.
                func rank(_ h: HostList.Host) -> Int { hidden.contains(h.id) && !monitor.has(h) ? 3 : monitor.has(h) ? 0 : h.saved != nil ? 1 : 2 }
                guard rank(h) == by[k]?.map(rank).min(), !h.isFromConfig || open[k] != nil || monitor.has(h), seen.insert(k).inserted else { continue }
                let name = h.saved != nil || h.isFromConfig ? h.name : Wording.shortHost(h.server.host)
                new.append(Server(key: k, name: name, group: s.title, host: h, open: open[k] != nil))
            }
        }
        let place = Dictionary(new.enumerated().map { ($1.key, $0) }, uniquingKeysWith: { a, _ in a })
        // Those with a warning, then those that are read, in the list's order.
        let book = book
        new.sort { a, b in
            func rank(_ s: Server) -> Int { !book.warnings(s.key).filter { $0 == .disk }.isEmpty && s.open ? 0 : s.open ? 1 : 2 }
            return (rank(a), place[a.key] ?? 0) < (rank(b), place[b.key] ?? 0)
        }
        if new != servers {
            let gone = Set(servers.map(\.key)).subtracting(new.map(\.key))
            servers = new
            ProxmoxModel.shared.look()
            ServerChats.shared.drop { gone.contains($0) }
        }
    }

    func save() {
        lastSave = Date()
        book.keep(only: servers.isEmpty ? Array(open.keys) : servers.map(\.key))
        try? HealthStore().save(book)
    }

    // MARK: For the views

    func isOpen(_ k: ServerKey) -> Bool { open[k] != nil }

    func name(_ k: ServerKey) -> String { servers.first { $0.key == k }?.name ?? Wording.shortHost(k.host) }

    /// Read a moment ago; else the table says it isn't read.
    func fresh(_ s: Server, now: Date) -> ServerHealth? {
        let e = book[s.key]
        guard s.open, let at = e.readAt, now.timeIntervalSince(at) < 300 else { return nil }
        return e.latest
    }

    /// Its groups, as on the Terminal page.
    var groups: [(title: String, servers: [Server])] {
        var order: [String] = [], by: [String: [Server]] = [:]
        for s in TerminalModel.shared.hostList().sections.map(\.title) + servers.map(\.group) where !order.contains(s) { order.append(s) }
        for s in servers { by[s.group, default: []].append(s) }
        return order.compactMap { g in by[g].map { (g, $0) } }
    }

    var sidebarHint: String {
        let now = AppModel.shared.now
        let n = servers.filter { fresh($0, now: now) != nil }.map { book.warnings($0.key).count }.reduce(0, +) + ProxmoxModel.shared.warnings(now: now)
        return n == 0 ? "" : "\(n) warning\(n == 1 ? "" : "s")"
    }

    /// What the menu says, and the servers it is about, the title's first.
    func menu(now: Date) -> (title: String, body: String, servers: [ServerKey])? {
        let list = servers.compactMap { s in fresh(s, now: now).map { (s, $0, book.menuWarnings(s.key, now: now)) } }.filter { !$0.2.isEmpty }
        let pve = ProxmoxModel.shared
        let more = pve.menuWarnings(now: now)
        guard let w = Wording.healthMenu(list.map { (name: $0.0.name, kinds: $0.2, health: $0.1, troubles: book.troubles($0.0.key), trend: book.trend($0.0.key)) }
            + more.map { (name: $0.0.name, kinds: $0.2, health: pve.book[$0.1].latest ?? $0.0.health, troubles: [], trend: pve.book.trend($0.1)) }) else { return nil }
        var keys = list.map(\.0.key) + more.map(\.1)
        keys.insert(keys.remove(at: w.first), at: 0)
        return (w.title, w.body, keys)
    }

    func remindTomorrow(_ list: [ServerKey]) {
        for s in list {
            let until = Date().addingTimeInterval(86_400)
            if s.port == 0 { ProxmoxModel.shared.quiet(s, until: until) } else { book.quiet(s, until: until) }
        }
        save()
        ProxmoxModel.shared.saveBook()
    }

    func tells(_ k: HealthBook.Kind, _ s: ServerKey) -> Binding<Bool> {
        Binding(get: { self.book[s].tells(k) }, set: { self.book.setTells($0, k, for: s); self.save() })
    }
}
