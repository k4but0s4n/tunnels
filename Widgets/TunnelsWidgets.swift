import SwiftUI
import WidgetKit

// The desktop and Notification Center widgets. They read the snapshot the
// app writes into the shared app group folder and never touch ssh; their
// buttons are tunnels:// links that the app runs.

struct Entry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

struct Provider: TimelineProvider {
    static var file: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "TunnelsAppGroup") as? String, !group.isEmpty,
              let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        return dir.appendingPathComponent(WidgetSnapshot.fileName)
    }

    static func read() -> WidgetSnapshot? {
        guard let f = file, let d = try? Data(contentsOf: f) else { return nil }
        return WidgetSnapshot.decode(d)
    }

    static let sample = WidgetSnapshot(rows: [
        .init(id: UUID(), name: "Staging DB", mark: .up, status: "Up · 12 min", action: "Pause", link: nil),
        .init(id: UUID(), name: "Share :3000", mark: .shared, status: "48 min left", action: "Copy link", link: nil),
        .init(id: UUID(), name: "Cloud web", mark: .paused, status: "Paused", action: "Resume", link: nil),
    ], up: 1, paused: 1, shared: 1, failed: 0, at: Date())

    func placeholder(in context: Context) -> Entry { Entry(date: Date(), snapshot: Self.sample) }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(date: Date(), snapshot: context.isPreview ? Self.sample : Self.read() ?? Self.sample))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        // The app asks for a new timeline whenever a tunnel changes; this is
        // only so the times ("Up · 12 min") don't go stale.
        let entry = Entry(date: Date(), snapshot: Self.read())
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(5 * 60))))
    }
}

extension WidgetSnapshot.Mark {
    var color: Color {
        switch self {
        case .up: return Color(red: 0.12, green: 0.42, blue: 0.21)
        case .shared: return Color(red: 0.04, green: 0.37, blue: 0.82)
        case .paused: return Color(red: 0.54, green: 0.35, blue: 0.0)
        case .failed: return Color(red: 0.75, green: 0.13, blue: 0.13)
        case .waiting: return .secondary
        }
    }
}

struct Title: View {
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.caption.weight(.semibold))
            Text("Tunnels").font(.caption.weight(.semibold))
        }
        .foregroundStyle(.secondary)
    }
}

struct SmallView: View {
    let snapshot: WidgetSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Title()
            Spacer(minLength: 0)
            if let s = snapshot {
                let h = s.headline
                Text("\(h.count)")
                    .font(.system(size: 40, weight: .bold, design: .rounded))
                    .monospacedDigit()
                Text(h.label)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(s.failed > 0 ? WidgetSnapshot.Mark.failed.color : WidgetSnapshot.Mark.up.color)
                Text(s.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else {
                Text("Open Tunnels once to show your tunnels here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .widgetURL(URL(string: "tunnels://open"))
    }
}

struct ListView: View {
    let snapshot: WidgetSnapshot?
    let limit: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Title()
            if let s = snapshot, !s.rows.isEmpty {
                ForEach(s.rows.prefix(limit), id: \.id) { r in
                    HStack(spacing: 8) {
                        Text(r.mark.symbol)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(r.mark.color)
                            .frame(width: 18)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(r.name).font(.callout.weight(.semibold)).lineLimit(1)
                            Text(r.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                        Spacer(minLength: 4)
                        if let a = r.action, let l = r.link.flatMap(URL.init(string:)) {
                            Link(destination: l) {
                                Text(a)
                                    .font(.caption)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Capsule().strokeBorder(.secondary.opacity(0.5)))
                            }
                            .accessibilityLabel("\(a) \(r.name)")
                        }
                    }
                }
                if s.rows.count > limit {
                    Text("\(s.rows.count - limit) more in the menu bar")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(snapshot == nil ? "Open Tunnels once to show your tunnels here." : "No tunnels yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct TunnelsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        Group {
            switch family {
            case .systemSmall: SmallView(snapshot: entry.snapshot)
            case .systemLarge: ListView(snapshot: entry.snapshot, limit: 8)
            default: ListView(snapshot: entry.snapshot, limit: 3)
            }
        }
        .containerBackground(.background, for: .widget)
    }
}

struct TunnelsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TunnelsStatus", provider: Provider()) { entry in
            TunnelsWidgetView(entry: entry)
        }
        .configurationDisplayName("Tunnels")
        .description("Which tunnels are up, paused or shared, with a button for each.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct TunnelsWidgets: WidgetBundle {
    var body: some Widget { TunnelsWidget() }
}
