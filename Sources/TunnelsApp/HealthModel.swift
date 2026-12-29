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

    private struct Way { var tunnel: Tunnel; var path: String }

    /// What the Servers page shows, until you quit.
    @Published var filter = ServerFilter()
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

    /// At once, after a server was added.
    func refresh() { list() }

    /// What is monitored changed: that is looked at now, too.
    func refreshAll() { lastLook = .distantPast; tick(Date()) }

    // MARK: Reading

    /// Every second, from the app's own clock; it looks every few.
    func tick(_ now: Date) {
        guard now.timeIntervalSince(lastLook) >= 4 || now < lastLook else { return }
        lastLook = now
        MonitorModel.shared.tick(now, open: Set(openWays(monitors: false).keys))
        let ways = openWays()
        for s in ways.keys where open[s] == nil { rounds.forget(s) }
        open = ways
        list()
        let order = servers.map(\.key).filter { ways[$0] != nil }
        for s in rounds.due(order, now: now) {
            guard let w = ways[s] else { rounds.done(s, answered: false); continue }
            let script = RemoteScript(tunnel: w.tunnel, controlPath: w.path, builder: AppModel.shared.supervisor.builder)
            Task.detached(priority: .utility) {
                let h = script.run(ServerHealth.script).flatMap(ServerHealth.parse)
                await MainActor.run { HealthModel.shared.got(h, from: s) }
            }
        }
        if now.timeIntervalSince(lastSave) > 600 { save() }
    }

    private func got(_ h: ServerHealth?, from s: ServerKey) {
        rounds.done(s, answered: h != nil)
        guard let h else { return }
        let alerts = book.take(h, from: s, now: Date())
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

    /// Saved hosts and the tunnels' servers. A host that is only in
    /// ~/.ssh/config is listed while something is open to it, or when it is
    /// monitored.
    private func list() {
        let hidden = HostsModel.shared.hidden, monitor = MonitorModel.shared
        var seen = Set<ServerKey>()
        var new: [Server] = []
        for s in TerminalModel.shared.allHosts().sections {
            for h in s.hosts where !hidden.contains(h.id) || monitor.has(h) {
                let k = ServerKey(host: h.server.host, port: h.server.port)
                guard !h.isFromConfig || open[k] != nil || monitor.has(h), seen.insert(k).inserted else { continue }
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
        for s in TerminalModel.shared.allHosts().sections.map(\.title) + servers.map(\.group) where !order.contains(s) { order.append(s) }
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
        guard let w = Wording.healthMenu(list.map { (name: $0.0.name, kinds: $0.2, health: $0.1, loops: book.loops($0.0.key), trend: book.trend($0.0.key)) }
            + more.map { (name: $0.0.name, kinds: $0.2, health: pve.book[$0.1].latest ?? $0.0.health, loops: [], trend: pve.book.trend($0.1)) }) else { return nil }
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
