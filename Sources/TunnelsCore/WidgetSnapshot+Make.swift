import Foundation

extension WidgetSnapshot {
    /// Rows in the order a person cares about: problems, shares, up, the rest.
    /// What the app knows beyond each tunnel's state.
    public struct Extras {
        /// Open connections and bytes per second now, by tunnel.
        public var live: [UUID: (connections: Int, down: Double, up: Double)] = [:]
        /// Bytes per second, one a minute, by tunnel (the last hour).
        public var history: [UUID: [Double]] = [:]
        /// All tunnels together, one a minute.
        public var totalHistory: [Double] = []
        /// Requests a share has had so far.
        public var requests: [UUID: Int] = [:]
        /// The first forward's button ("Open", "Open psql"), by tunnel.
        public var openTitle: [UUID: String] = [:]
        public var shells: [Shell] = []
        public var events: [Event] = []
        public init() {}
    }

    public static func make(_ tunnels: [Tunnel], state: (UUID) -> TunnelState,
                            shareURL: (Tunnel) -> String?, now: Date = Date(), extras: Extras = Extras()) -> WidgetSnapshot {
        var shares: [Share] = []
        var rows: [Row] = []
        var up = 0, paused = 0, shared = 0, failed = 0
        for t in tunnels {
            let s = state(t.id)
            let isShare = t.shareRelay != nil || t.publicURL != nil
            let row: Row
            switch s {
            case .up(let since):
                let url = isShare ? shareURL(t) : nil
                if isShare {
                    shared += 1
                    let status = t.stopsAt.map { Wording.duration($0.timeIntervalSince(now)) + " left" }
                        ?? "Shared · " + Wording.duration(now.timeIntervalSince(since))
                    row = Row(id: t.id, name: t.name, mark: .shared, status: status,
                              action: url == nil ? "Pause" : "Copy link",
                              link: link(url == nil ? "pause" : "copy-link", t.name))
                } else {
                    up += 1
                    row = Row(id: t.id, name: t.name, mark: .up, status: "Up · " + Wording.duration(now.timeIntervalSince(since)),
                              action: "Pause", link: link("pause", t.name))
                }
            case .paused:
                paused += 1
                row = Row(id: t.id, name: t.name, mark: .paused, status: "Paused", action: "Resume", link: link("resume", t.name))
            case .failed:
                failed += 1
                row = Row(id: t.id, name: t.name, mark: .failed, status: "Failed", action: "Reconnect", link: link("reconnect", t.name))
            default:
                row = Row(id: t.id, name: t.name, mark: .waiting, status: Wording.statusLine(s, now: now), action: nil, link: nil)
            }
            var r = row
            let live = extras.live[t.id]
            r.connections = live?.connections
            r.traffic = extras.history[t.id]
            if let f = t.forwards.first(where: { $0.kind == .local }) {
                r.detail = "localhost:\(f.listenPort) → " + (f.targetSocket ?? "\(f.targetHost):\(f.targetPort)")
                if s.isUp { r.open = Link(title: extras.openTitle[t.id] ?? "Open", url: link("open-forward", t.name)) }
            } else if let f = t.forwards.first(where: { $0.kind == .dynamic }) {
                r.detail = "SOCKS on localhost:\(f.listenPort)"
            }
            if isShare {
                let url = shareURL(t)
                r.detail = url.map { $0.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "") } ?? r.detail
                if s.isUp, let u = url {
                    shares.append(Share(id: t.id, name: t.forwards.first { $0.kind == .remote }.map { "localhost:\($0.targetPort)" } ?? t.name,
                                        url: u, requests: extras.requests[t.id], stopsAt: t.stopsAt, copy: link("copy-link", t.name)))
                    if let n = extras.requests[t.id] {
                        r.status = "\(n) req" + (t.stopsAt.map { " · " + left($0, now: now) + " left" } ?? "")
                    }
                }
            } else if t.shareRelay == nil {
                r.shell = Link(title: "Shell", url: link("shell", t.name))
            }
            rows.append(r)
        }
        let order: [Mark: Int] = [.failed: 0, .shared: 1, .up: 2, .waiting: 3, .paused: 4]
        rows = rows.enumerated().sorted { a, b in
            let (x, y) = (order[a.element.mark]!, order[b.element.mark]!)
            return x != y ? x < y : a.offset < b.offset
        }.map(\.element)
        let down = extras.live.values.reduce(0) { $0 + $1.down }
        let upload = extras.live.values.reduce(0) { $0 + $1.up }
        return WidgetSnapshot(rows: rows, up: up, paused: paused, shared: shared, failed: failed, at: now,
                              down: down, upload: upload, history: extras.totalHistory, shares: shares,
                              shells: extras.shells, events: Array(extras.events.prefix(6)))
    }

    /// `tunnels://ACTION/NAME`, the name percent-encoded.
    public static func link(_ action: String, _ name: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return "tunnels://\(action)/" + (name.addingPercentEncoding(withAllowedCharacters: allowed) ?? name)
    }
}

extension WidgetSnapshot {
    /// A network as the widgets show it. Its link has its id, which no web
    /// page knows, and not its name.
    public static func network(_ r: VPNNetworks.Report, _ flow: VPNFlow?, now: Date) -> Network {
        let id = r.id.uuidString
        var n = Network(id: r.id, name: SafeText.line(r.name, limit: 64), mark: .paused, status: Wording.vpnState(r, now: now), action: "Disconnect", link: "tunnels://network-off/\(id)")
        switch r.state {
        case "up": n.mark = .up
        // The seconds until it tries again would be old at once.
        case "connecting", "waiting": (n.mark, n.status) = (.waiting, "Connecting…")
        default:
            if r.state == "failed" { n.mark = .failed }
            (n.action, n.link) = (r.needsLogin ? "Sign in…" : "Connect", "tunnels://network-on/\(id)")
            if r.needsLogin { n.status = r.state == "failed" ? "Sign in again" : "Off" }
        }
        guard r.state == "up" else { return n }
        n.since = r.since
        if let t = r.traffic { (n.amounts, n.downNow, n.upNow) = ("\(Wording.amount(Double(t.down))) in, \(Wording.amount(Double(t.up))) out", t.downRate, t.upRate) }
        if let flow {
            // Thirty points of two minutes each.
            let p = flow.points(.hour, at: now)
            func short(_ v: (VPNFlow.Point) -> Double) -> [Double] {
                stride(from: 0, to: p.count, by: 4).map { i in p[i..<min(i + 4, p.count)].reduce(0) { $0 + v($1) } / 4 }.map { $0.rounded() }
            }
            (n.down, n.up) = (short(\.down), short(\.up))
        }
        return n
    }

    /// A server that was read. `told` is what a machine in it needs, and
    /// `machines` how many of them run.
    public static func server(_ id: String, _ name: String, _ h: ServerHealth, cpu: Int? = nil, _ warnings: [HealthBook.Kind], told: String? = nil,
                              machines: (running: Int, all: Int)? = nil) -> Server {
        var status = h.uptime.map { "Up " + Wording.duration($0) } ?? "Fine"
        if let c = h.containers, !c.isEmpty { status = "\(c.count) container\(c.count == 1 ? "" : "s")" }
        if let m = machines, m.all > 0 { status = "\(m.running) of \(m.all) running" }
        if let t = told { status = t }
        if let w = warnings.first { status = warning(w) }
        var n: [Server.Number] = []
        if let cpu { n.append(.init(name: "CPU", value: "\(cpu)%")) } else if let l = h.load { n.append(.init(name: "Load", value: String(format: "%.1f", l))) }
        if let m = h.memoryPercent { n.append(.init(name: "Mem", value: "\(m)%")) }
        if let d = h.disk?.percent { n.append(.init(name: "Disk", value: "\(d)%", warns: warnings.contains(.disk))) }
        return Server(id: id, name: SafeText.line(name, limit: 64), warns: !warnings.isEmpty || told != nil, status: SafeText.line(status, limit: 80), numbers: n)
    }

    public static func warning(_ k: HealthBook.Kind) -> String {
        switch k {
        case .disk: return "Disk is nearly full"
        case .container: return "A container needs a look"
        case .offline: return "Offline"
        case .stopped: return "Stopped"
        case .restart: return "Needs a restart"
        }
    }
}

/// Traffic by the minute for the widgets' charts: each minute keeps the
/// average of the samples taken in it, and only the last `minutes` stay.
public struct MinuteHistory: Sendable {
    public let minutes: Int
    private var buckets: [UUID: [(minute: Int, sum: Double, count: Int)]] = [:]

    public init(minutes: Int = 60) { self.minutes = minutes }

    public mutating func add(_ id: UUID, _ value: Double, at date: Date) {
        let m = Int(date.timeIntervalSince1970 / 60)
        var list = buckets[id] ?? []
        if let last = list.last, last.minute == m {
            list[list.count - 1] = (m, last.sum + value, last.count + 1)
        } else {
            list.append((m, value, 1))
        }
        list.removeAll { $0.minute <= m - minutes }
        buckets[id] = list
    }

    /// One value a minute, oldest first, with quiet minutes as 0, ending
    /// at `date`'s minute.
    public func values(_ id: UUID, at date: Date) -> [Double] {
        guard let list = buckets[id], !list.isEmpty else { return [] }
        let now = Int(date.timeIntervalSince1970 / 60)
        let first = max(list[0].minute, now - minutes + 1)
        var byMinute: [Int: Double] = [:]
        for b in list { byMinute[b.minute] = b.sum / Double(b.count) }
        return (first...max(first, now)).map { byMinute[$0] ?? 0 }
    }

    public mutating func forget(except ids: Set<UUID>) {
        for id in buckets.keys where !ids.contains(id) { buckets[id] = nil }
    }
}
