import Foundation
import TunnelsCore
import WidgetKit

/// Writes what the desktop widgets show into the folder the app shares with
/// them (the app group named in Info.plist as TunnelsAppGroup), and asks
/// macOS to redraw them when something they show changed. A build without
/// the group (or a Mac that refuses it) simply has no widget data.
@MainActor
final class WidgetBridge {
    static let shared = WidgetBridge()

    private let file: URL?
    private var lastShape: [String] = []
    private var lastWrite = Date.distantPast
    private var lastReload = Date.distantPast
    /// Traffic by the minute over the last hour, per tunnel and in all.
    private var minutes = MinuteHistory(minutes: 60)
    private static let all = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
    /// What happened lately, newest first (the extra large widget's "Recent").
    private var events: [WidgetSnapshot.Event] = []

    private init() {
        if let group = Bundle.main.object(forInfoDictionaryKey: "TunnelsAppGroup") as? String, !group.isEmpty,
           let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            file = dir.appendingPathComponent(WidgetSnapshot.fileName)
        } else {
            file = nil
        }
    }

    /// Takes the traffic readings in (every few seconds).
    func record(_ model: AppModel) {
        let now = Date()
        var total = 0.0
        for t in model.tunnels {
            let r = model.traffic[t.id]
            let v = (r?.down ?? 0) + (r?.up ?? 0)
            if model.state(t.id).isUp { minutes.add(t.id, v, at: now) }
            total += v
        }
        minutes.add(Self.all, total, at: now)
        minutes.forget(except: Set(model.tunnels.map(\.id) + [Self.all]))
    }

    /// Something worth a line in "Recent": a tunnel stopped or came back, a
    /// share started or ended.
    func event(_ text: String) {
        events.insert(WidgetSnapshot.Event(at: Date(), text: text), at: 0)
        if events.count > 12 { events.removeLast(events.count - 12) }
        lastShape = []  // write on the next update
    }

    /// The servers that were read a moment ago, as the Servers page has them,
    /// and how many were not. A machine in a Proxmox or ESXi is part of its host.
    private static func servers(_ now: Date) -> ([WidgetSnapshot.Server], Int) {
        let health = HealthModel.shared, pve = ProxmoxModel.shared
        var out: [WidgetSnapshot.Server] = [], hosts = Set<ServerKey>(), unread = 0
        for s in pve.servers {
            let items = pve.fresh(s, now: now), nodes = items.filter { $0.kind == .node }
            guard !nodes.isEmpty else {
                if pve.states[s.id]?.problem != nil { out.append(.init(id: s.id.uuidString, name: s.name, warns: true, status: "It can\u{2019}t be read", numbers: [])) } else { unread += 1 }
                continue
            }
            for n in nodes {
                let key = n.key(s.id), ssh = pve.server(key, now: now)
                if let ssh { hosts.insert(ssh.server.key) }
                var kinds = pve.kinds(pve.book.warnings(key), key, now)
                for k in ssh.map({ health.book.warnings($0.server.key) }) ?? [] where !kinds.contains(k) { kinds.append(k) }
                // What isn't on a node that is listed, such as shared storage, is told at the first.
                let inside = items.filter { i in i.kind != .node && (i.node == n.name || n.id == nodes[0].id && !nodes.contains { $0.name == i.node }) }
                let told = inside.lazy.compactMap { i -> String? in
                    let k = i.key(s.id)
                    return pve.kinds(pve.book.warnings(k), k, now).first.map { "\(i.name): \(WidgetSnapshot.warning($0).prefix(1).lowercased())\(WidgetSnapshot.warning($0).dropFirst())" }
                }.first
                let machines = inside.filter { $0.kind != .storage }
                out.append(WidgetSnapshot.server(key.host, n.name, ssh?.health ?? n.health, cpu: n.cpu, kinds, told: told, machines: (machines.filter(\.isUp).count, machines.count)))
            }
        }
        for (i, s) in health.servers.enumerated() where !hosts.contains(s.key) {
            guard let h = health.fresh(s, now: now) else { unread += 1; continue }
            out.append(WidgetSnapshot.server("\(i) \(s.name)", s.name, h, health.book.warnings(s.key)))
        }
        return (out.filter(\.warns) + out.filter { !$0.warns }, unread)
    }

    func update(_ model: AppModel) {
        guard let file else { return }
        let now = model.now
        var x = WidgetSnapshot.Extras()
        for t in model.tunnels {
            if let r = model.traffic[t.id] { x.live[t.id] = (r.connections, r.down, r.up) }
            let h = minutes.values(t.id, at: now)
            if !h.isEmpty { x.history[t.id] = h }
            if let i = model.supervisor.inspector(t.id) { x.requests[t.id] = i.inspector.exchanges.count }
            if let f = t.forwards.first(where: { $0.kind == .local }) {
                x.openTitle[t.id] = OpenWith.buttonTitle(for: f, app: model.openApp(f))
            }
        }
        x.totalHistory = minutes.values(Self.all, at: now)
        x.shells = TerminalModel.shared.shellRows(limit: 4).map {
            WidgetSnapshot.Shell(name: $0.host.name, tabs: $0.openTabs, link: "tunnels://terminal")
        }
        x.events = events
        var snap = WidgetSnapshot.make(model.tunnels, state: { model.state($0) }, shareURL: { model.shareAddress($0) },
                                       now: now, extras: x)
        let nets = NetworksModel.shared
        snap.networks = nets.list.map { WidgetSnapshot.network($0, nets.flows[$0.id], now: now) }
            .enumerated().sorted { a, b in
                func rank(_ m: WidgetSnapshot.Mark) -> Int { m == .failed ? 0 : m == .up ? 1 : m == .waiting ? 2 : 3 }
                return (rank(a.element.mark), a.offset) < (rank(b.element.mark), b.offset)
            }.map(\.element)
        (snap.servers, snap.unread) = Self.servers(now)
        // What changes the picture at once: a tunnel's mark, name or button,
        // the shares and shells. Times and traffic move all the time, so
        // they're written at most once a minute and redrawn every 5.
        let shape = snap.rows.map { "\($0.id)|\($0.name)|\($0.mark.rawValue)|\($0.link ?? "")" }
            + snap.shares.map { "s\($0.id)" } + snap.shells.map { "t\($0.name)|\($0.tabs)" }
            + snap.networks.map { "n\($0.id)|\($0.name)|\($0.mark.rawValue)|\($0.action)" } + snap.servers.map { "h\($0.id)|\($0.name)|\($0.warns)" }
        let wall = Date()
        guard shape != lastShape || wall.timeIntervalSince(lastWrite) >= 60 else { return }
        let reload = shape != lastShape || wall.timeIntervalSince(lastReload) >= 300
        lastShape = shape
        lastWrite = wall
        guard let data = try? snap.encoded() else { return }
        try? data.write(to: file, options: .atomic)
        // The widgets run as the same person.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        if reload {
            lastReload = wall
            WidgetCenter.shared.reloadAllTimelines()
        }
    }
}
