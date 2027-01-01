import AppIntents
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import WidgetKit

// The desktop and Notification Center widgets ("Widgets, redesigned"
// mockup). They read the snapshot the app writes into the shared app group
// folder and never touch ssh; their buttons are tunnels:// links that the
// app runs through the same rules as everything else. Status always has a
// symbol (✓ ↗ ❙❙ !) next to its colour.

// MARK: - Data

struct Entry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

enum Store {
    static var file: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "TunnelsAppGroup") as? String, !group.isEmpty,
              let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return dir.appendingPathComponent(WidgetSnapshot.fileName)
    }

    static func read() -> WidgetSnapshot? {
        guard let f = file, let d = try? Data(contentsOf: f) else { return nil }
        return WidgetSnapshot.decode(d)
    }

    static func wave(_ seed: Double, _ n: Int = 60) -> [Double] {
        var out: [Double] = []
        for i in 0..<n {
            let x = Double(i)
            let wave: Double = 300_000 * sin(x / 5 + seed)
            out.append(400_000 + wave + x * 20_000)
        }
        return out
    }

    static let sample: WidgetSnapshot = {
        let now = Date()
        var s = WidgetSnapshot(rows: [
            .init(id: UUID(), name: "localhost:3000", mark: .shared, status: "42 req · 1 h 12 min left", action: "Copy link",
                  link: nil, detail: "4f2a9c.lhr.life", connections: 1, traffic: wave(1)),
            .init(id: UUID(), name: "Staging DB", mark: .up, status: "Up · 2 h 14 min", action: "Pause", link: nil,
                  detail: "localhost:5433 → db:5432", connections: 3, traffic: wave(0),
                  open: .init(title: "Open psql", url: "tunnels://open"), shell: .init(title: "Shell", url: "tunnels://open")),
            .init(id: UUID(), name: "Home lab Grafana", mark: .up, status: "Up · 3 d", action: "Pause", link: nil,
                  detail: "grafana.localhost", connections: 0, traffic: wave(2),
                  open: .init(title: "Open", url: "tunnels://open")),
            .init(id: UUID(), name: "Cloud web", mark: .paused, status: "Paused", action: "Resume", link: nil,
                  detail: "localhost:8080 → localhost:80"),
        ], up: 2, paused: 1, shared: 1, failed: 0, at: now, down: 2_400_000, upload: 180_000, history: wave(0.5),
        shares: [.init(id: UUID(), name: "localhost:3000", url: "https://4f2a9c.lhr.life", requests: 42,
                       stopsAt: now.addingTimeInterval(72 * 60), copy: "tunnels://open")],
        shells: [.init(name: "staging", tabs: 2, link: "tunnels://terminal"), .init(name: "home-lab", tabs: 1, link: "tunnels://terminal")],
        events: [.init(at: now.addingTimeInterval(-600), text: "Staging DB is back up"),
                 .init(at: now.addingTimeInterval(-1500), text: "Shared localhost:3000 for 2 h")])
        s.networks = [
            .init(id: UUID(), name: "Office", mark: .up, status: "Connected", since: now.addingTimeInterval(-134 * 60), action: "Disconnect", link: "tunnels://networks",
                  amounts: "48.2 MB in, 3.1 MB out", downNow: 1_400_000, upNow: 84_000, down: wave(2, 30), up: wave(2, 30).map { $0 / 5 }),
            .init(id: UUID(), name: "Workshop", mark: .paused, status: "Off", action: "Connect", link: "tunnels://networks")]
        s.servers = [
            .init(id: "1", name: "web-1", warns: true, status: "Disk is nearly full", numbers: numbers("Load", "0.4", 48, 91, true)),
            .init(id: "2", name: "pve-1", warns: false, status: "9 of 12 running", numbers: numbers("CPU", "23%", 72, 61, false)),
            .init(id: "3", name: "db-1", warns: false, status: "7 containers", numbers: numbers("Load", "0.1", 55, 44, false)),
            .init(id: "4", name: "nas", warns: false, status: "Up 41 days", numbers: numbers("Load", "0.2", 31, 58, false))]
        return s
    }()

    private static func numbers(_ first: String, _ value: String, _ memory: Int, _ disk: Int, _ full: Bool) -> [WidgetSnapshot.Server.Number] {
        [.init(name: first, value: value), .init(name: "Mem", value: "\(memory)%"), .init(name: "Disk", value: "\(disk)%", warns: full)]
    }
}

struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(date: Date(), snapshot: Store.sample) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: Date(), snapshot: context.isPreview ? Store.sample : Store.read() ?? Store.sample))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        // The app asks for a new timeline whenever a tunnel changes; this is
        // only so the times and charts don't go stale.
        completion(Timeline(entries: [Entry(date: Date(), snapshot: Store.read())],
                            policy: .after(Date().addingTimeInterval(5 * 60))))
    }
}

// MARK: - Look

enum Palette {
    static let green = Color(red: 0.49, green: 0.89, blue: 0.63)
    static let amber = Color(red: 0.91, green: 0.77, blue: 0.42)
    static let violet = Color(red: 0.78, green: 0.71, blue: 1.0)
    static let red = Color(red: 1.0, green: 0.54, blue: 0.50)
    static let blue = Color(red: 0.48, green: 0.70, blue: 1.0)
    static let text = Color(red: 0.95, green: 0.95, blue: 0.96)
    static let dim = Color(red: 0.65, green: 0.67, blue: 0.71)
    static let chip = Color(red: 0.17, green: 0.18, blue: 0.21)

    static let card = LinearGradient(colors: [Color(red: 0.14, green: 0.15, blue: 0.18), Color(red: 0.07, green: 0.07, blue: 0.09)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing)
    static let share = LinearGradient(colors: [Color(red: 0.16, green: 0.14, blue: 0.25), Color(red: 0.08, green: 0.07, blue: 0.12)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
    static let one = LinearGradient(colors: [Color(red: 0.12, green: 0.16, blue: 0.24), Color(red: 0.06, green: 0.08, blue: 0.12)],
                                    startPoint: .topLeading, endPoint: .bottomTrailing)
}

extension WidgetSnapshot.Mark {
    var color: Color {
        switch self {
        case .up: return Palette.green
        case .shared: return Palette.violet
        case .paused: return Palette.amber
        case .failed: return Palette.red
        case .waiting: return Palette.dim
        }
    }
}

struct Title: View {
    var name = "Tunnels"
    var symbol = "point.3.connected.trianglepath.dotted"
    var trailing: String?
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.caption.weight(.semibold))
            Text(name).font(.caption.weight(.semibold))
            Spacer(minLength: 4)
            if let t = trailing { Text(t).font(.caption2).foregroundStyle(Palette.dim).lineLimit(1) }
        }
        .foregroundStyle(Palette.text)
    }
}

struct ActionButton: View {
    let title: String
    let url: String?
    var prominent = false
    var body: some View {
        if let u = url.flatMap(URL.init(string:)) {
            Link(destination: u) { label }
        } else {
            label
        }
    }

    private var label: some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(prominent ? Color.white : Palette.text)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(prominent ? Color(red: 0.18, green: 0.44, blue: 0.87) : Palette.chip, in: Capsule())
    }
}

/// A line through 0…1 points; filled below when `area`.
struct Sparkline: View {
    let values: [Double]
    var color: Color = Palette.green
    var area = false
    var lineWidth: CGFloat = 1.5

    var body: some View {
        GeometryReader { g in
            let pts = points(in: g.size)
            ZStack {
                if area, pts.count > 1 {
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: g.size.height))
                        for pt in pts { p.addLine(to: pt) }
                        p.addLine(to: CGPoint(x: g.size.width, y: g.size.height))
                        p.closeSubpath()
                    }
                    .fill(LinearGradient(colors: [color.opacity(0.35), color.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                }
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: first)
                    for pt in pts.dropFirst() { p.addLine(to: pt) }
                }
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }

    private func points(in s: CGSize) -> [CGPoint] {
        guard values.count > 1 else { return [] }
        return values.enumerated().map { i, v in
            CGPoint(x: s.width * CGFloat(i) / CGFloat(values.count - 1), y: s.height - 1 - CGFloat(v) * (s.height - 2))
        }
    }
}

func spark(_ v: [Double]?, count: Int = 20) -> [Double] { WidgetSnapshot.normalized(v ?? [], count: count) }

struct EmptyNote: View {
    let snapshot: WidgetSnapshot?
    var body: some View {
        Text(snapshot == nil ? "Open Tunnels once to show your tunnels here." : "No tunnels yet. Add one from the menu bar.")
            .font(.caption)
            .foregroundStyle(Palette.dim)
    }
}

// MARK: - Networks and servers

/// "2 h 14 min", "3 days"
func lasted(_ since: Date) -> String {
    let s = Date().timeIntervalSince(since)
    return s >= 48 * 3600 ? "\(Int(s / 86_400)) days" : WidgetSnapshot.left(Date(), now: since)
}

/// Received as an area and sent as a line, to one scale.
struct FlowLines: View {
    let down: [Double], up: [Double]
    var area = false
    var body: some View {
        let p = WidgetSnapshot.normalized(down, up)
        ZStack {
            Sparkline(values: p.down, color: Palette.blue, area: area)
            Sparkline(values: p.up, color: Palette.green)
        }
    }
}

extension WidgetSnapshot.Network {
    /// One that is off needs nothing.
    var color: Color { mark == .paused ? Palette.dim : mark.color }
    var line: String { mark == .up ? amounts ?? since.map { "Connected · " + lasted($0) } ?? status : status }
}

struct NetworkRow: View {
    let network: WidgetSnapshot.Network
    var sparkWidth: CGFloat = 56
    /// In a narrow panel, which has the traffic above the rows.
    var tight = false

    var body: some View {
        let n = network
        HStack(spacing: 8) {
            Text(n.mark.symbol).font(.caption.weight(.bold)).foregroundStyle(n.color).frame(width: 18).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(n.name).font(.callout.weight(.semibold)).foregroundStyle(Palette.text).lineLimit(1)
                Text(tight && n.mark == .up ? n.since.map { "For " + lasted($0) } ?? n.status : n.line).font(.caption2.monospacedDigit()).foregroundStyle(Palette.dim).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            if sparkWidth > 0, n.mark == .up, let d = n.down, let u = n.up { FlowLines(down: d, up: u).frame(width: sparkWidth, height: 20) }
            ActionButton(title: n.action, url: n.link).fixedSize().accessibilityLabel("\(n.action) \(n.name)")
        }
    }
}

struct ServerRow: View {
    let server: WidgetSnapshot.Server
    /// In a narrow panel: fewer numbers, so that what is wrong can be read.
    var tight = false

    var body: some View {
        let s = server
        HStack(spacing: 8) {
            Text(s.warns ? "!" : "✓").font(.caption.weight(.bold)).foregroundStyle(s.warns ? Palette.amber : Palette.green).frame(width: 18)
                .accessibilityLabel(s.warns ? "Needs a look" : "Fine")
            VStack(alignment: .leading, spacing: 0) {
                Text(s.name).font(.callout.weight(.semibold)).foregroundStyle(Palette.text).lineLimit(1)
                Text(s.status).font(.caption2).foregroundStyle(Palette.dim).lineLimit(1)
            }
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                ForEach(tight ? s.numbers.suffix(s.warns ? 1 : 2) : s.numbers[...], id: \.name) { n in
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(n.value).font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(n.warns ? Palette.amber : Palette.text)
                        Text(n.name).font(.system(size: 9)).foregroundStyle(Palette.dim)
                    }
                    .frame(width: 32, alignment: .trailing)
                }
            }
            .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }
}

/// "✓ 1 of 2", "✓ 4 fine  ! 1"
struct NetworkCounts: View {
    let s: WidgetSnapshot
    var body: some View {
        Text("✓ \(s.connected) of \(s.networks.count)").foregroundStyle(s.connected > 0 ? Palette.green : Palette.dim)
            .font(.caption2.weight(.semibold)).fixedSize().accessibilityLabel("\(s.connected) of \(s.networks.count) connected")
    }
}

struct ServerCounts: View {
    let s: WidgetSnapshot
    var body: some View {
        HStack(spacing: 6) {
            if s.servers.count > s.warnings { Text("✓ \(s.servers.count - s.warnings) fine").foregroundStyle(Palette.green) }
            if s.warnings > 0 { Text("! \(s.warnings)").foregroundStyle(Palette.amber) }
        }
        .font(.caption2.weight(.semibold)).fixedSize()
    }
}

struct Hint: View {
    let text: String
    var body: some View { Text(text).font(.caption).foregroundStyle(Palette.dim) }
}

private let openOnce = "Open Tunnels once to show this here."
private let noNetworks = "No networks yet. Add one under Connect."

func noServers(_ s: WidgetSnapshot) -> String {
    s.unread > 0 ? "Nothing is read right now. Open a connection to a server, or monitor it." : "No servers yet. Add one under Servers."
}

struct ConnectView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: WidgetSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Title(name: "Connect", symbol: "network")
                if let s = snapshot, !s.networks.isEmpty { NetworkCounts(s: s) }
            }
            if let s = snapshot, let n = s.networks.first(where: { $0.mark == .up }) ?? s.networks.first {
                if family == .systemSmall { small(n) } else {
                    ForEach(s.networks.prefix(3), id: \.id) { NetworkRow(network: $0) }
                    Spacer(minLength: 0)
                }
            } else {
                Hint(text: snapshot == nil ? openOnce : noNetworks)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(URL(string: "tunnels://networks"))
        .environment(\.colorScheme, .dark)
        .containerBackground(Palette.one, for: .widget)
    }

    @ViewBuilder private func small(_ n: WidgetSnapshot.Network) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(n.name).font(.headline).foregroundStyle(Palette.text).lineLimit(1)
            Text("\(n.mark.symbol) " + (n.mark == .up ? n.since.map { "Connected · " + lasted($0) } ?? n.status : n.status))
                .font(.caption2).foregroundStyle(n.color).lineLimit(1).minimumScaleFactor(0.85)
        }
        .accessibilityElement(children: .combine)
        if n.mark == .up {
            FlowLines(down: n.down ?? [], up: n.up ?? [], area: true).frame(maxHeight: .infinity)
            Text(n.amounts ?? "No traffic yet").font(.caption2.monospacedDigit()).foregroundStyle(Palette.dim).lineLimit(1).minimumScaleFactor(0.8)
        } else {
            Spacer(minLength: 0)
            // A small widget is one link, so this says what a click opens.
            Hint(text: "Click to open Connect")
        }
    }
}

struct ServersView: View {
    @Environment(\.widgetFamily) private var family
    let snapshot: WidgetSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Title(name: "Servers", symbol: "server.rack", trailing: family == .systemSmall ? snapshot.flatMap { $0.servers.isEmpty ? nil : "\($0.servers.count)" } : nil)
                if family != .systemSmall, let s = snapshot { ServerCounts(s: s) }
            }
            if let s = snapshot, !s.servers.isEmpty {
                if family == .systemSmall { small(s) } else {
                    ForEach(s.servers.prefix(3), id: \.id) { ServerRow(server: $0) }
                    Spacer(minLength: 0)
                }
            } else {
                Hint(text: snapshot.map(noServers) ?? openOnce)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(URL(string: "tunnels://servers"))
        .environment(\.colorScheme, .dark)
        .containerBackground(Palette.card, for: .widget)
    }

    @ViewBuilder private func small(_ s: WidgetSnapshot) -> some View {
        let fine = s.servers.count - s.warnings
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text("\(fine)").font(.system(size: 30, weight: .bold, design: .rounded)).foregroundStyle(Palette.text)
            Text("✓ fine").font(.caption.weight(.semibold)).foregroundStyle(Palette.green)
        }
        .accessibilityElement(children: .combine)
        if let w = s.servers.first(where: \.warns) {
            VStack(alignment: .leading, spacing: 1) {
                Text("! \(w.name)" + (s.warnings > 1 ? " and \(s.warnings - 1) more" : "")).font(.caption2.weight(.semibold)).foregroundStyle(Palette.amber).lineLimit(1)
                Text(w.status).font(.caption2).foregroundStyle(Palette.dim).lineLimit(2)
            }
            .accessibilityElement(children: .combine)
        }
        Spacer(minLength: 0)
        Text(s.unread > 0 ? "\(s.unread) not read now" : "Read " + ago(s.at)).font(.caption2).foregroundStyle(Palette.dim).lineLimit(1)
    }
}

// MARK: - Small: ring

struct SmallView: View {
    let snapshot: WidgetSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Title(trailing: snapshot.map { $0.failed > 0 ? "! \($0.failed)" : "● live" })
            if let s = snapshot, !s.rows.isEmpty {
                HStack(spacing: 10) {
                    ring(s)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("✓ up").font(.caption.weight(.semibold)).foregroundStyle(Palette.green)
                        if s.paused > 0 { Text("❙❙ \(s.paused) paused").font(.caption2).foregroundStyle(Palette.amber) }
                        if s.shared > 0 { Text("↗ \(s.shared) shared").font(.caption2).foregroundStyle(Palette.violet) }
                        if s.failed > 0 { Text("! \(s.failed) failed").font(.caption2).foregroundStyle(Palette.red) }
                    }
                }
                Spacer(minLength: 0)
                Sparkline(values: spark(s.history), color: Palette.green, area: true)
                    .frame(height: 24)
                Text("↓ \(WidgetSnapshot.speed(s.down)) · ↑ \(WidgetSnapshot.speed(s.upload))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(Palette.dim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                Spacer(minLength: 0)
                EmptyNote(snapshot: snapshot)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(URL(string: "tunnels://open"))
    }

    private func ring(_ s: WidgetSnapshot) -> some View {
        let total = max(s.total, 1)
        let frac = Double(s.up) / Double(total)
        return ZStack {
            Circle().stroke(Palette.chip, lineWidth: 6)
            Circle().trim(from: 0, to: frac)
                .stroke(s.failed > 0 ? Palette.red : Palette.green, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("\(s.up)").font(.system(size: 22, weight: .bold, design: .rounded)).foregroundStyle(Palette.text)
                Text("/\(s.total)").font(.caption2).foregroundStyle(Palette.dim)
            }
            .monospacedDigit()
        }
        .frame(width: 58, height: 58)
        .accessibilityElement()
        .accessibilityLabel("\(s.up) of \(s.total) tunnels up")
    }
}

// MARK: - Medium: three tunnels

struct TunnelRow: View {
    let row: WidgetSnapshot.Row
    var sparkWidth: CGFloat = 80
    /// What it connects, rather than since when it is up.
    var details = false

    var body: some View {
        HStack(spacing: 8) {
            Text(row.mark.symbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(row.mark.color)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(row.name).font(.callout.weight(.semibold)).foregroundStyle(Palette.text).lineLimit(1)
                Text(sub).font(.caption2).foregroundStyle(Palette.dim).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            if sparkWidth > 0 {
                Sparkline(values: spark(row.mark == .paused ? [] : row.traffic), color: row.mark.color)
                    .frame(width: sparkWidth, height: 20)
                    .opacity(row.mark == .paused || row.mark == .failed ? 0.5 : 1)
            }
            if let b = button {
                ActionButton(title: b.title, url: b.url)
                    .accessibilityLabel("\(b.title) \(row.name)")
            }
        }
    }

    private var sub: String {
        if details, row.mark != .shared, let d = row.detail { return d }
        if let c = row.connectionsText, row.mark == .up { return c + " · " + row.status.replacingOccurrences(of: "Up · ", with: "") }
        return row.status
    }

    /// Open (for a tunnel that's up and has something to open), else the
    /// state's own button.
    private var button: (title: String, url: String?)? {
        if row.mark == .up, let o = row.open { return (o.title, o.url) }
        guard let a = row.action else { return nil }
        return (a == "Copy link" ? "Copy" : a, row.link)
    }
}

struct MediumView: View {
    let snapshot: WidgetSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Title()
                if let s = snapshot { TunnelCounts(s: s) }
            }
            if let s = snapshot, !s.rows.isEmpty {
                ForEach(s.rows.prefix(3), id: \.id) { TunnelRow(row: $0) }
                Spacer(minLength: 0)
            } else {
                EmptyNote(snapshot: snapshot)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Large

/// A part of the large widget: a line, its name and counts, and its rows.
struct Part<Counts: View, Rows: View>: View {
    let name: String, page: String
    @ViewBuilder let counts: Counts
    @ViewBuilder let rows: Rows
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
            HStack {
                Link(destination: URL(string: page)!) { Text(name).font(.caption2.weight(.semibold)).foregroundStyle(Palette.text) }
                Spacer(minLength: 4)
                counts
            }
            rows
        }
    }
}

struct TunnelCounts: View {
    let s: WidgetSnapshot
    var body: some View {
        HStack(spacing: 6) {
            Text("✓ \(s.up) up").foregroundStyle(Palette.green)
            if s.paused > 0 { Text("❙❙ \(s.paused)").foregroundStyle(Palette.amber) }
            if s.shared > 0 { Text("↗ \(s.shared)").foregroundStyle(Palette.violet) }
            if s.failed > 0 { Text("! \(s.failed)").foregroundStyle(Palette.red) }
        }
        .font(.caption2.weight(.semibold))
        .fixedSize()
    }
}

struct LargeView: View {
    let snapshot: WidgetSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Title(trailing: snapshot.map { "updated " + ago($0.at) })
            if let s = snapshot, !s.isEmpty {
                // Each part that isn't there leaves room for one more row.
                let counts = [s.rows.count, s.servers.count, s.networks.count]
                let n = WidgetSnapshot.divide(counts, room: 8 - counts.filter { $0 > 0 }.count)
                if n[0] > 0 {
                    Part(name: "Tunnels", page: "tunnels://open") { TunnelCounts(s: s) } rows: {
                        ForEach(s.rows.prefix(n[0]), id: \.id) { TunnelRow(row: $0, sparkWidth: 56, details: true) }
                    }
                }
                if n[2] > 0 {
                    Part(name: "Connect", page: "tunnels://networks") { NetworkCounts(s: s) } rows: {
                        ForEach(s.networks.prefix(n[2]), id: \.id) { NetworkRow(network: $0) }
                    }
                }
                if n[1] > 0 {
                    Part(name: "Servers", page: "tunnels://servers") { ServerCounts(s: s) } rows: {
                        ForEach(s.servers.prefix(n[1]), id: \.id) { ServerRow(server: $0) }
                    }
                }
                if n == [0, 0, 0] { Hint(text: noServers(s)) }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    ActionButton(title: "Quick share", url: "tunnels://quick-share", prominent: true)
                    ActionButton(title: "Terminal", url: "tunnels://terminal")
                    if !s.rows.isEmpty {
                        ActionButton(title: s.up + s.shared > 0 ? "Pause all tunnels" : "Resume all tunnels",
                                     url: s.up + s.shared > 0 ? "tunnels://pause-all" : "tunnels://resume-all")
                    }
                }
            } else {
                EmptyNote(snapshot: snapshot)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

func ago(_ d: Date) -> String {
    let s = Date().timeIntervalSince(d)
    if s < 90 { return "just now" }
    if s < 3600 { return "\(Int(s / 60)) min ago" }
    return "\(Int(s / 3600)) h ago"
}

func clock(_ d: Date) -> String {
    let f = DateFormatter()
    f.dateStyle = .none
    f.timeStyle = .short
    return f.string(from: d)
}

// MARK: - Extra large: dashboard

struct ExtraLargeView: View {
    let snapshot: WidgetSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Title(trailing: snapshot.map { "updated " + ago($0.at) })
            if let s = snapshot, !s.isEmpty {
                HStack(spacing: 10) {
                    panel("Tunnels", "tunnels://open") { TunnelCounts(s: s) } rows: { tunnels(s) }
                    panel("Connect", "tunnels://networks") { if !s.networks.isEmpty { NetworkCounts(s: s) } } rows: { networks(s) }
                    panel("Servers", "tunnels://servers") { ServerCounts(s: s) } rows: { servers(s) }
                }
                .frame(maxHeight: .infinity)
                HStack(spacing: 10) {
                    panel("Shared", nil) { if let n = s.shares.first?.requests { Text("\(n) requests").font(.caption2).foregroundStyle(Palette.violet) } } rows: { shares(s) }
                    panel("Open shells", "tunnels://terminal") {} rows: { shells(s) }
                    panel("Recent", nil) {} rows: { recent(s) }
                }
                .frame(height: 90)
            } else {
                EmptyNote(snapshot: snapshot)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    @ViewBuilder private func tunnels(_ s: WidgetSnapshot) -> some View {
        if s.rows.isEmpty { Hint(text: "No tunnels yet. Add one from the menu bar.") } else {
            Sparkline(values: spark(s.history, count: 40), color: Palette.green, area: true).frame(height: 32)
            speeds(s.down, s.upload)
            ForEach(s.rows.prefix(3), id: \.id) { TunnelRow(row: $0, sparkWidth: 0) }
        }
    }

    @ViewBuilder private func networks(_ s: WidgetSnapshot) -> some View {
        if s.networks.isEmpty { Hint(text: noNetworks) } else {
            let t = s.networkTraffic
            FlowLines(down: t.down, up: t.up, area: true).frame(height: 32)
            speeds(s.networks.reduce(0) { $0 + ($1.downNow ?? 0) }, s.networks.reduce(0) { $0 + ($1.upNow ?? 0) })
            ForEach(s.networks.prefix(3), id: \.id) { NetworkRow(network: $0, sparkWidth: 0, tight: true) }
        }
    }

    @ViewBuilder private func servers(_ s: WidgetSnapshot) -> some View {
        if s.servers.isEmpty { Hint(text: noServers(s)) } else {
            ForEach(s.servers.prefix(4), id: \.id) { ServerRow(server: $0, tight: true) }
            let more = s.servers.count - min(4, s.servers.count)
            if more + s.unread > 0 {
                Text([more > 0 ? "\(more) more" : nil, s.unread > 0 ? "\(s.unread) not read now" : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2).foregroundStyle(Palette.dim).padding(.leading, 26)
            }
        }
    }

    private func speeds(_ down: Double, _ up: Double) -> some View {
        HStack {
            Text("Last hour").foregroundStyle(Palette.dim)
            Spacer(minLength: 2)
            Text("↓ \(WidgetSnapshot.speed(down)) ↑ \(WidgetSnapshot.speed(up))").foregroundStyle(Palette.text)
        }
        .font(.caption2.monospacedDigit()).lineLimit(1)
    }

    @ViewBuilder private func shares(_ s: WidgetSnapshot) -> some View {
        if let sh = s.shares.first {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Text(sh.name).font(.callout.weight(.semibold)).foregroundStyle(Palette.text).lineLimit(1)
                    Text(sh.stopsAt.map { "Stops in " + WidgetSnapshot.left($0, now: Date()) } ?? host(sh.url)).font(.caption2).foregroundStyle(Palette.dim).lineLimit(1)
                }
                Spacer(minLength: 2)
                ActionButton(title: "Copy", url: sh.copy).accessibilityLabel("Copy \(sh.url)")
            }
            if s.shares.count > 1 { Text("\(s.shares.count - 1) more").font(.caption2).foregroundStyle(Palette.dim) }
        } else {
            HStack {
                Hint(text: "Nothing shared")
                Spacer(minLength: 2)
                ActionButton(title: "Quick share", url: "tunnels://quick-share", prominent: true)
            }
        }
    }

    @ViewBuilder private func shells(_ s: WidgetSnapshot) -> some View {
        if s.shells.isEmpty { Hint(text: "No shells open") }
        ForEach(s.shells.prefix(3), id: \.name) { sh in
            Link(destination: URL(string: sh.link) ?? URL(string: "tunnels://terminal")!) {
                HStack {
                    Text(sh.name).font(.caption).foregroundStyle(Palette.text).lineLimit(1)
                    Spacer(minLength: 2)
                    Text("● \(sh.tabs) tab\(sh.tabs == 1 ? "" : "s")").font(.caption2).foregroundStyle(Palette.green)
                }
            }
        }
    }

    @ViewBuilder private func recent(_ s: WidgetSnapshot) -> some View {
        if s.events.isEmpty { Hint(text: "Nothing new") }
        ForEach(Array(s.events.prefix(3).enumerated()), id: \.offset) { _, e in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(clock(e.at)).font(.caption2.monospacedDigit()).foregroundStyle(Palette.dim)
                Text(e.text).font(.caption).foregroundStyle(Palette.text).lineLimit(1)
            }
        }
    }

    private func panel<C: View, R: View>(_ title: String, _ page: String?, @ViewBuilder _ counts: () -> C, @ViewBuilder rows: () -> R) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                let t = Text(title).font(.caption.weight(.semibold)).foregroundStyle(Palette.text)
                if let u = page.flatMap(URL.init(string:)) { Link(destination: u) { t } } else { t }
                Spacer(minLength: 2)
                counts()
            }
            rows()
            Spacer(minLength: 0)
        }
        .padding(9)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
    }
}

func host(_ url: String) -> String {
    url.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
}

// MARK: - The status widget

struct TunnelsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        Group {
            switch family {
            case .systemSmall: SmallView(snapshot: entry.snapshot)
            case .systemLarge: LargeView(snapshot: entry.snapshot)
            case .systemExtraLarge: ExtraLargeView(snapshot: entry.snapshot)
            default: MediumView(snapshot: entry.snapshot)
            }
        }
        .environment(\.colorScheme, .dark)
        .containerBackground(Palette.card, for: .widget)
    }
}

// One widget per size, so each has its own name and description in the
// widget gallery. "TunnelsStatus" was the all-sizes kind: it stays the
// small one, so widgets already placed at that size keep working.

struct TunnelsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TunnelsStatus", provider: Provider()) { entry in
            TunnelsWidgetView(entry: entry)
        }
        .configurationDisplayName("Tunnels at a glance")
        .description("How many tunnels are up, paused or shared, with this hour's traffic.")
        .supportedFamilies([.systemSmall])
    }
}

struct TunnelsListWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TunnelsList", provider: Provider()) { entry in
            TunnelsWidgetView(entry: entry)
        }
        .configurationDisplayName("Tunnels list")
        .description("Your busiest tunnels with live traffic, and Open or Copy for each.")
        .supportedFamilies([.systemMedium])
    }
}

struct TunnelsDashboardWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TunnelsDashboard", provider: Provider()) { entry in
            TunnelsWidgetView(entry: entry)
        }
        .configurationDisplayName("Tunnels dashboard")
        .description("Your tunnels, networks and servers in one place, plus Quick share, Terminal and Pause all.")
        .supportedFamilies([.systemLarge])
    }
}

struct TunnelsOverviewWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TunnelsOverview", provider: Provider()) { entry in
            TunnelsWidgetView(entry: entry)
        }
        .configurationDisplayName("Tunnels overview")
        .description("Tunnels, networks with their traffic, and servers, with your shares, open shells and what happened lately.")
        .supportedFamilies([.systemExtraLarge])
    }
}

struct ConnectWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TunnelsConnect", provider: Provider()) { ConnectView(snapshot: $0.snapshot) }
            .configurationDisplayName("Connect")
            .description("The networks you connect to, with your traffic of the last hour.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct ServersWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TunnelsServers", provider: Provider()) { ServersView(snapshot: $0.snapshot) }
            .configurationDisplayName("Servers")
            .description("How your servers are, with those that need a look first.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - Shared (small, with a QR code)

enum QR {
    static func image(_ text: String) -> CGImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(text.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 6, y: 6)) else { return nil }
        return CIContext().createCGImage(out, from: out.extent)
    }
}

struct SharedView: View {
    let snapshot: WidgetSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("↗ Shared").font(.caption.weight(.semibold)).foregroundStyle(Palette.violet)
            if let sh = snapshot?.shares.first {
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sh.name).font(.callout.weight(.semibold)).foregroundStyle(Palette.text).lineLimit(1)
                        Text(host(sh.url)).font(.caption2).foregroundStyle(Palette.dim).lineLimit(2)
                        if let n = sh.requests {
                            Text("\(n) requests").font(.caption2.weight(.semibold)).foregroundStyle(Palette.violet)
                        }
                    }
                    Spacer(minLength: 0)
                    if let img = QR.image(sh.url) {
                        Image(decorative: img, scale: 1)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 50, height: 50)
                            .padding(3)
                            .background(Color.white, in: RoundedRectangle(cornerRadius: 4))
                            .accessibilityLabel("QR code for \(sh.url)")
                    }
                }
                Spacer(minLength: 0)
                HStack {
                    Text(sh.stopsAt.map { "Stops in " + WidgetSnapshot.left($0, now: Date()) } ?? "Until you stop it")
                        .font(.caption2).foregroundStyle(Palette.dim).lineLimit(1)
                    Spacer(minLength: 2)
                    ActionButton(title: "Copy", url: sh.copy, prominent: true)
                        .accessibilityLabel("Copy \(sh.url)")
                }
            } else {
                Text("Nothing shared right now.").font(.caption).foregroundStyle(Palette.dim)
                Spacer(minLength: 0)
                ActionButton(title: "Quick share", url: "tunnels://quick-share", prominent: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
        .containerBackground(Palette.share, for: .widget)
    }
}

struct SharedWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TunnelsShared", provider: Provider()) { entry in
            SharedView(snapshot: entry.snapshot)
        }
        .configurationDisplayName("Shared")
        .description("Your share's address as a QR code, its requests and time left, with Copy.")
        .supportedFamilies([.systemSmall])
    }
}

// MARK: - One tunnel (picked in Edit Widget)

struct TunnelEntity: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Tunnel"
    static var defaultQuery = TunnelQuery()
    var id: String
    var name: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }
}

struct TunnelQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [TunnelEntity] {
        all().filter { identifiers.contains($0.id) }
    }
    func suggestedEntities() async throws -> [TunnelEntity] { all() }
    func defaultResult() async -> TunnelEntity? { all().first }

    private func all() -> [TunnelEntity] {
        (Store.read()?.rows ?? []).map { TunnelEntity(id: $0.id.uuidString, name: $0.name) }
    }
}

struct PickTunnel: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "Tunnel"
    static var description = IntentDescription("The tunnel this widget shows.")
    @Parameter(title: "Tunnel") var tunnel: TunnelEntity?
    init() {}
}

struct OneEntry: TimelineEntry {
    let date: Date
    let row: WidgetSnapshot.Row?
    let empty: Bool
}

struct OneProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> OneEntry { OneEntry(date: Date(), row: Store.sample.rows[1], empty: false) }

    func snapshot(for configuration: PickTunnel, in context: Context) async -> OneEntry {
        context.isPreview ? placeholder(in: context) : entry(configuration)
    }

    func timeline(for configuration: PickTunnel, in context: Context) async -> Timeline<OneEntry> {
        Timeline(entries: [entry(configuration)], policy: .after(Date().addingTimeInterval(5 * 60)))
    }

    private func entry(_ c: PickTunnel) -> OneEntry {
        guard let s = Store.read() else { return OneEntry(date: Date(), row: nil, empty: false) }
        let row = c.tunnel.flatMap { t in s.rows.first { $0.id.uuidString == t.id } }
            ?? s.rows.first { $0.mark == .up } ?? s.rows.first
        return OneEntry(date: Date(), row: row, empty: s.rows.isEmpty)
    }
}

struct OneView: View {
    @Environment(\.widgetFamily) private var family
    let entry: OneEntry

    var body: some View {
        Group {
            if let r = entry.row {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(family == .systemSmall ? "One tunnel" : "One tunnel · picked in Edit Widget")
                            .font(.caption2).foregroundStyle(Palette.dim)
                        Spacer(minLength: 2)
                        Text("\(r.mark.symbol) \(r.status)").font(.caption2.weight(.semibold)).foregroundStyle(r.mark.color).lineLimit(1)
                    }
                    Text(r.name).font(.headline).foregroundStyle(Palette.text).lineLimit(1)
                    if let d = r.detail { Text(d).font(.caption).foregroundStyle(Palette.dim).lineLimit(1) }
                    Sparkline(values: spark(r.mark == .up || r.mark == .shared ? r.traffic : [], count: 30),
                              color: r.mark == .up ? Palette.blue : r.mark.color, area: true, lineWidth: 2)
                        .frame(maxHeight: .infinity)
                    HStack(spacing: 6) {
                        Text([r.connections.map { "\($0) connection\($0 == 1 ? "" : "s")" }, "last hour"]
                            .compactMap { $0 }.joined(separator: " · "))
                            .font(.caption2).foregroundStyle(Palette.dim).lineLimit(1)
                        Spacer(minLength: 2)
                        if let o = r.open { ActionButton(title: o.title, url: o.url, prominent: true) }
                        else if let a = r.action { ActionButton(title: a == "Copy link" ? "Copy" : a, url: r.link, prominent: true) }
                        if family != .systemSmall, let sh = r.shell { ActionButton(title: sh.title, url: sh.url) }
                    }
                }
            } else {
                Text(entry.empty ? "No tunnels yet. Add one from the menu bar." : "Open Tunnels once to show your tunnels here.")
                    .font(.caption).foregroundStyle(Palette.dim)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, .dark)
        .containerBackground(Palette.one, for: .widget)
    }
}

struct OneTunnelWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "TunnelsOne", intent: PickTunnel.self, provider: OneProvider()) { entry in
            OneView(entry: entry)
        }
        .configurationDisplayName("One tunnel")
        .description("One tunnel's traffic and connections, with Open and Shell. Pick it in Edit Widget.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

@main
struct TunnelsWidgets: WidgetBundle {
    var body: some Widget {
        TunnelsWidget()
        TunnelsListWidget()
        TunnelsDashboardWidget()
        TunnelsOverviewWidget()
        OneTunnelWidget()
        SharedWidget()
        ConnectWidget()
        ServersWidget()
    }
}
