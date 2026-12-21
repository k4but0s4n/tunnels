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
        return WidgetSnapshot(rows: [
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
    }()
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
    var trailing: String?
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "point.3.connected.trianglepath.dotted").font(.caption.weight(.semibold))
            Text("Tunnels").font(.caption.weight(.semibold))
            Spacer(minLength: 4)
            if let t = trailing { Text(t).font(.caption2).foregroundStyle(Palette.dim).lineLimit(1) }
        }
        .foregroundStyle(Palette.text)
    }
}

/// "✓ 3 up", "❙❙ 1 paused"…: symbol and words, colour only as a tint.
struct Chip: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.16), in: Capsule())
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
    var showConnections = false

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
            if showConnections, let c = row.connectionsText {
                Text(c).font(.caption2.monospacedDigit()).foregroundStyle(Palette.dim).frame(width: 46, alignment: .trailing)
            }
            if let b = button {
                ActionButton(title: b.title, url: b.url)
                    .accessibilityLabel("\(b.title) \(row.name)")
            }
        }
    }

    private var sub: String {
        if showConnections, let d = row.detail { return d }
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
                if let s = snapshot { counts(s) }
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

    private func counts(_ s: WidgetSnapshot) -> some View {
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

// MARK: - Large

struct Chips: View {
    let s: WidgetSnapshot
    var body: some View {
        HStack(spacing: 6) {
            Chip(text: "✓ \(s.up) up", color: Palette.green)
            Chip(text: "❙❙ \(s.paused) paused", color: Palette.amber)
            Chip(text: "↗ \(s.shared) shared", color: Palette.violet)
            Chip(text: "! \(s.failed) failed", color: s.failed > 0 ? Palette.red : Palette.dim)
        }
    }
}

struct TrafficChart: View {
    let s: WidgetSnapshot
    var height: CGFloat = 50
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Traffic, all tunnels · last hour").font(.caption2).foregroundStyle(Palette.dim)
                Spacer()
                Text("↓ \(WidgetSnapshot.speed(s.down))  ↑ \(WidgetSnapshot.speed(s.upload))")
                    .font(.caption2.monospacedDigit()).foregroundStyle(Palette.text)
            }
            Sparkline(values: spark(s.history, count: 40), color: Palette.blue, area: true, lineWidth: 2)
                .frame(height: height)
        }
        .padding(8)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct LargeView: View {
    let snapshot: WidgetSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Title(trailing: snapshot.map { "updated " + ago($0.at) })
            if let s = snapshot, !s.rows.isEmpty {
                Chips(s: s)
                TrafficChart(s: s)
                VStack(spacing: 7) {
                    ForEach(s.rows.prefix(4), id: \.id) { TunnelRow(row: $0, sparkWidth: 0, showConnections: true) }
                }
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    ActionButton(title: "Quick share", url: "tunnels://quick-share", prominent: true)
                    ActionButton(title: "Terminal", url: "tunnels://terminal")
                    ActionButton(title: s.up + s.shared > 0 ? "Pause all" : "Resume all",
                                 url: s.up + s.shared > 0 ? "tunnels://pause-all" : "tunnels://resume-all")
                    Spacer()
                    if s.rows.count > 4 {
                        Text("\(s.rows.count - 4) more").font(.caption2).foregroundStyle(Palette.dim)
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
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Title(trailing: snapshot.map { "updated " + ago($0.at) })
            }
            if let s = snapshot, !s.rows.isEmpty {
                HStack { Chips(s: s); Spacer() }
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 8) {
                        TrafficChart(s: s, height: 56)
                        ForEach(s.rows.prefix(6), id: \.id) { TunnelRow(row: $0, sparkWidth: 90) }
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 10) {
                        panel("↗ Shares") {
                            if s.shares.isEmpty {
                                Text("Nothing shared").font(.caption).foregroundStyle(Palette.dim)
                                ActionButton(title: "Quick share", url: "tunnels://quick-share", prominent: true)
                            }
                            ForEach(s.shares.prefix(2), id: \.id) { sh in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        Text(sh.name).font(.callout.weight(.semibold)).foregroundStyle(Palette.text)
                                        Spacer()
                                        if let n = sh.requests { Text("\(n) requests").font(.caption2).foregroundStyle(Palette.violet) }
                                    }
                                    HStack {
                                        Text(host(sh.url) + (sh.stopsAt.map { " · stops in " + WidgetSnapshot.left($0, now: Date()) } ?? ""))
                                            .font(.caption2).foregroundStyle(Palette.dim).lineLimit(1)
                                        Spacer()
                                        ActionButton(title: "Copy", url: sh.copy)
                                    }
                                }
                            }
                        }
                        panel("Open shells") {
                            if s.shells.isEmpty {
                                Text("No shells open").font(.caption).foregroundStyle(Palette.dim)
                            }
                            ForEach(s.shells.prefix(3), id: \.name) { sh in
                                Link(destination: URL(string: sh.link) ?? URL(string: "tunnels://terminal")!) {
                                    HStack {
                                        Text(sh.name).font(.callout).foregroundStyle(Palette.text)
                                        Spacer()
                                        Text("● \(sh.tabs) tab\(sh.tabs == 1 ? "" : "s")").font(.caption2).foregroundStyle(Palette.green)
                                    }
                                }
                            }
                            ActionButton(title: "Terminal", url: "tunnels://terminal")
                        }
                        panel("Recent") {
                            if s.events.isEmpty { Text("Nothing new").font(.caption).foregroundStyle(Palette.dim) }
                            ForEach(Array(s.events.prefix(4).enumerated()), id: \.offset) { _, e in
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text(clock(e.at)).font(.caption2.monospacedDigit()).foregroundStyle(Palette.dim)
                                    Text(e.text).font(.caption).foregroundStyle(Palette.text).lineLimit(1)
                                }
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(width: 250)
                }
            } else {
                EmptyNote(snapshot: snapshot)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func panel<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(Palette.dim)
            c()
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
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
        .description("Every tunnel with its traffic graph and connections, plus Quick share, Terminal and Pause all.")
        .supportedFamilies([.systemLarge])
    }
}

struct TunnelsOverviewWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TunnelsOverview", provider: Provider()) { entry in
            TunnelsWidgetView(entry: entry)
        }
        .configurationDisplayName("Tunnels overview")
        .description("The dashboard with your shares and their requests, open shells, and what happened lately.")
        .supportedFamilies([.systemExtraLarge])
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
    }
}
