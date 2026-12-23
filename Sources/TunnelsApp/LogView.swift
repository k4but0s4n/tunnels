import AppKit
import SwiftUI
import TunnelsCore
import UniformTypeIdentifiers

/// "Log and history": each tunnel's last 24 hours, what happened in plain
/// words, and ssh's own output.
struct LogView: View {
    @EnvironmentObject private var model: AppModel
    @State var selection: UUID?

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.tunnels) { t in
                        LogRow(tunnel: t, on: t.id == selection) { selection = t.id }
                    }
                }
                .padding(10)
            }
            .frame(width: 236)
            .background(Tint.side)
            .overlay(alignment: .trailing) { Tint.line.frame(width: 1) }
            if let id = selection, let t = model.tunnels.first(where: { $0.id == id }) {
                LogDetail(tunnel: t).id(t.id)
            } else {
                Text(model.tunnels.isEmpty ? "No tunnels yet." : "Pick a tunnel.")
                    .foregroundStyle(Tint.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 820, minHeight: 480)
        .navigationTitle("Log and history")
        .onAppear {
            if selection == nil || !model.tunnels.contains(where: { $0.id == selection }) {
                selection = model.tunnels.first?.id
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

private struct LogRow: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    let on: Bool
    let pick: () -> Void

    var body: some View {
        let look = Status.of(model.state(tunnel.id), now: model.now)
        Button(action: pick) {
            HStack(spacing: 10) {
                Badge(status: look, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tunnel.name).font(.system(size: 13, weight: on ? .semibold : .medium))
                    Text(look.words).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Tint.dim)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 44)
            .background(on ? Tint.selected : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct LogDetail: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    @State private var search = ""

    var body: some View {
        let info = model.info[tunnel.id]
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tunnel.name).font(.title2.weight(.semibold))
                        Text("\(Route.line(tunnel)) · \(Route.kind(tunnel).lowercased())")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    let look = Status.of(model.state(tunnel.id), now: model.now)
                    HStack(spacing: 6) { Icon(look.glyph, 13, weight: 2.4); Text(look.words).monospacedDigit() }
                        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(look.color)
                        .padding(.horizontal, 10).frame(height: 26).background(look.back, in: Capsule())
                }
                if let p = info?.lastProblem, !model.state(tunnel.id).isUp {
                    Text(p).font(.callout).textSelection(.enabled).padding(10).card()
                }

                history
                timeline(info?.events ?? [])
                output(info?.log ?? [])
            }
            .padding(24)
        }
    }

    private var history: some View {
        let sum = model.history.summary(tunnel.id, now: model.now)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle("Last 24 hours")
                Spacer()
                Text(summaryText(sum)).font(.callout.weight(.medium))
            }
            UptimeBar(segments: model.history.segments(tunnel.id, now: model.now, count: 96), height: 22)
            HStack {
                ForEach(axis, id: \.self) { label in
                    Text(label)
                    if label != axis.last { Spacer() }
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            HStack(spacing: 14) {
                legend(.up, "Up"); legend(.down, "Down"); legend(.paused, "Paused"); legend(.unknown, "Tunnels not running")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .card()
    }

    private var axis: [String] {
        let f = Date.FormatStyle(date: .omitted, time: .shortened)
        return [-24, -18, -12, -6].map { model.now.addingTimeInterval(Double($0) * 3600).formatted(f) } + ["Now"]
    }

    private func legend(_ s: UptimeSegment, _ text: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2).fill(s.color).frame(width: 10, height: 10)
            Text(text)
        }
    }

    private func summaryText(_ s: UptimeHistory.Summary) -> String {
        guard let p = s.percentUp else { return "No history yet" }
        var parts = ["\(p)% up", "\(s.drops) drop\(s.drops == 1 ? "" : "s")"]
        if s.longestDown >= 60 { parts.append("longest \(Wording.duration(s.longestDown))") }
        return parts.joined(separator: " · ")
    }

    private func timeline(_ events: [TunnelEvent]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("What happened")
            if events.isEmpty {
                Text("Nothing yet since Tunnels started.").foregroundStyle(.secondary).font(.callout)
            }
            ForEach(Array(events.reversed().prefix(60).enumerated()), id: \.offset) { _, e in
                let (symbol, color) = EventWords.symbol(e.kind)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(e.date.formatted(date: Calendar.current.isDateInToday(e.date) ? .omitted : .abbreviated, time: .shortened))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 92, alignment: .leading)
                    Image(systemName: symbol).foregroundStyle(color)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(EventWords.label(e.kind)).font(.callout.weight(.semibold))
                        if let d = e.detail, !d.isEmpty {
                            Text(d).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func output(_ lines: [String]) -> some View {
        let shown = search.isEmpty ? lines : lines.filter { $0.localizedCaseInsensitiveContains(search) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle("ssh output · last 500 lines")
                Spacer()
                TextField("Search the output", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 200)
                Button("Copy") { model.copy(lines.joined(separator: "\n"), toast: "Copied the ssh output") }
                Button("Save as…") { saveAs(lines) }
            }
            .buttonStyle(.pill(.soft, 28))
            ScrollView {
                Text(shown.isEmpty ? (lines.isEmpty ? "No output yet." : "Nothing matches.") : shown.joined(separator: "\n"))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 220)
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 8).fill(Tint.well))
            Text("The output names your servers and users. Check it before you share it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .card()
    }

    private func saveAs(_ lines: [String]) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "\(tunnel.name) ssh log.txt"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            try? (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
