import AppKit
import SwiftUI
import TunnelsCore

/// The menu under the menu bar icon: how things are, quick switches, and
/// the way into the window. Everything else is in the window.
struct PanelView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var terminal = TerminalModel.shared
    @ObservedObject private var networks = NetworksModel.shared
    /// The row that shows its buttons.
    @State private var opened: UUID?

    private var needsYou: [Tunnel] { model.tunnels.filter { model.state($0.id).isFailed } }
    private var failedNetworks: [VPNNetworks.Report] { networks.list.filter { $0.state == "failed" } }
    private var noAnswer: [Tunnel] { model.tunnels.filter { model.serviceDown($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            HStack(spacing: 8) {
                MenuTile(glyph: .window, title: "Open", text: "The main window") { model.show(.main(.tunnels)) }
                MenuTile(glyph: .terminal, title: "Terminal", text: terminal.liveCount == 0 ? "Connect to a host"
                         : "\(terminal.liveCount) session\(terminal.liveCount == 1 ? "" : "s") open") { model.show(.terminal(nil)) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    UpdateLine()
                    if let n = model.notice { NoteBar(text: n) { Button("OK") { model.notice = nil }.buttonStyle(.pill(.soft, 28)) } }
                    HealthBox()
                    ForEach(needsYou) { StoppedBox(tunnel: $0) }
                    ForEach(failedNetworks) { FailedNetworkBox(network: $0) }
                    ForEach(noAnswer) { NoAnswerBox(tunnel: $0) }
                    if let t = model.justRemoved {
                        NoteBar(text: "Removed \(t.name)") {
                            Button("Undo") { model.restore(t.id, asItWas: true) }.buttonStyle(.pill(.primary, 28)).keyboardShortcut("z")
                        }
                    }
                    MenuNetworks(opened: $opened)
                    if !model.tunnels.isEmpty { groups } else if networks.list.isEmpty { EmptyMenu() }
                    OpenSessions(rows: terminal.shellRows(limit: 6))
                }
            }
            .scrollIndicators(.never)
            .frame(maxHeight: max(360, (NSScreen.main?.visibleFrame.height ?? 800) - 230))
            .fixedSize(horizontal: false, vertical: true)
            footer
        }
        .padding(14)
        .frame(width: 384)
        .foregroundStyle(Tint.text)
        .tint(Tint.blue)
        .background(Tint.panel)
        .fixedSize(horizontal: false, vertical: true)
        .fitsPanelWindow()
        .onAppear { PanelOpener.menuAppeared() }
        .overlay(alignment: .bottom) { ToastView().padding(.bottom, 40) }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 34, height: 34).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text("Tunnels").font(.system(size: 15, weight: .bold))
                let stuck = needsYou.count + failedNetworks.count
                if stuck == 0 {
                    Text(Wording.menuLine(tunnels: model.upLine, networks: networks.list.map(\.state))).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                } else {
                    Text(stuck == 1 ? "1 needs you" : "\(stuck) need you").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.red)
                }
            }
            Spacer()
        }
    }

    // MARK: Groups

    /// Every group in one card, each under a band with its name. One group
    /// without a name needs no band.
    private var groups: some View {
        // One that stopped is already at the top, with what to do.
        let stopped = Set((needsYou + noAnswer).map(\.id))
        let all = bands.filter { b in b.tunnels.contains { !stopped.contains($0.id) } }
        return VStack(alignment: .leading, spacing: 6) {
            MenuHeading(glyph: .tunnel, title: "Tunnels", text: model.upLine) {
                Button(model.anyRunning ? "Pause all" : "Resume all") { model.anyRunning ? model.pauseAll() : model.resumeAll() }
                    .buttonStyle(.pill(.soft, 24, padding: 10))
            }
            if !all.isEmpty {
                VStack(spacing: 0) {
                    ForEach(all) { b in
                        if b.id != all.first?.id { Rule() }
                        MenuGroup(band: b, named: bands.count > 1 || b.isNamed, hidden: stopped, opened: $opened)
                    }
                }
                .whiteCard(15)
            }
        }
    }

    private var bands: [MenuBand] {
        var out = model.projects.map { MenuBand(title: $0.name, folds: "project " + $0.directory, isNamed: true, tunnels: $0.tunnels) }
        let sections = model.sections
        for s in sections {
            let mine = s.items.filter { !$0.isShare }
            if !mine.isEmpty { out.append(MenuBand(title: s.name ?? "Personal", folds: s.name ?? " personal", isNamed: s.name != nil, tunnels: mine)) }
        }
        let shares = sections.flatMap(\.items).filter(\.isShare)
        if !shares.isEmpty { out.append(MenuBand(title: "Shared links", folds: "shared links", isNamed: true, tunnels: shares)) }
        return out.filter { !$0.tunnels.isEmpty }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button { model.show(.editor(EditorTarget())) } label: { Tag("New tunnel", .plus) }.keyboardShortcut("n")
            Button { model.show(.relayShare) } label: { Tag("Share a port", .share) }
            Spacer()
            Button { model.show(.quickConnect) } label: { Icon(.search, 16) }
                .buttonStyle(.round()).keyboardShortcut("k").help("Connect or find anything (⌘K)").accessibilityLabel("Connect or find anything")
            IconMenu(glyph: .gear, label: "Settings and more") { gear }
                .background(Button("") { model.show(.main(.settings(.general))) }.keyboardShortcut(",").opacity(0).accessibilityHidden(true))
        }
        .buttonStyle(.pill())
    }

    @ViewBuilder private var gear: some View {
        Button("Settings…") { model.show(.main(.settings(.general))) }
        if Updates.shared.isOn {
            if let a = Updates.shared.available {
                Button("Install update \(a.version)…") { PanelOpener.close(); Updates.shared.checkNow() }
            } else {
                Button("Check for Updates…") { PanelOpener.close(); Updates.shared.checkNow() }
            }
        }
        Toggle("Open at login", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
        Divider()
        Button("Quick share a dev server…") { model.show(.quickShare) }
        Button("New tunnel from an ssh command…") { model.show(.editor(EditorTarget(pasteCommand: true))) }
        Button("Add servers from ~/.ssh/config…") { model.show(.onboarding) }
        RecentlyRemovedMenu()
        Divider()
        Button("Log and history") { model.show(.log(opened)) }
        Button("Copy diagnostics") { model.copyDiagnostics() }
        Divider()
        Button("Quit Tunnels") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

/// Tunnels removed in the last 30 days, to put back.
struct RecentlyRemovedMenu: View {
    @ObservedObject private var model = AppModel.shared
    var body: some View {
        if !model.recentlyRemoved.isEmpty {
            Menu("Recently removed") {
                ForEach(model.recentlyRemoved, id: \.tunnel.id) { r in
                    Button("Put back \(r.tunnel.name) · removed \(Wording.ago(r.removedAt, now: model.now))") { model.restore(r.tunnel.id) }
                }
            }
        }
    }
}

private struct MenuTile: View {
    let glyph: Glyph
    let title: String
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Icon(glyph, 23).foregroundStyle(Tint.link)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Tint.text)
                    Text(text).font(.system(size: 12)).foregroundStyle(Tint.dim)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 13).frame(height: 60).contentShape(Rectangle())
        }
        .buttonStyle(HoverRow(radius: 15))
        .whiteCard(15)
    }
}

/// "Tunnels 3.1.0 is available", instead of a window popping up.
private struct UpdateLine: View {
    @ObservedObject private var updates = Updates.shared
    var body: some View {
        if let a = updates.notice {
            NoteBar(text: Wording.updateReady(a.version)) {
                LinkButton("What's new") { updates.openNotes() }
                Button("Install…") { updates.checkNow() }.buttonStyle(.pill(.primary, 28))
            }
        }
    }
}

/// A tunnel that stopped: what happened, and what to do about it.
private struct StoppedBox: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel

    var body: some View {
        if case .failed(let m) = model.state(tunnel.id) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Badge(status: .of(.failed(message: m), now: model.now), size: 28, back: Tint.card)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(tunnel.name) stopped").font(.system(size: 13.5, weight: .semibold))
                        Text(Wording.stopped(tunnel, message: m)).font(.system(size: 12.5)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                FailureFix(tunnel: tunnel)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Tint.redBack, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .contextMenu { TunnelActions(tunnel: tunnel) }
        }
    }
}

/// A tunnel that is up with nothing answering behind it.
private struct NoAnswerBox: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Badge(status: .noAnswer, size: 26, back: .clear)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tunnel.name).font(.system(size: 13.5, weight: .semibold))
                    Text(Wording.upNoAnswer).font(.system(size: 12, weight: .medium)).foregroundStyle(Tint.amber)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                RunSwitch(tunnel: tunnel)
            }
            .padding(.horizontal, 4).padding(.vertical, 6)
            ExplainButtons(tunnel: tunnel, plainLog: true)
        }
        .padding(EdgeInsets(top: 8, leading: 10, bottom: 11, trailing: 10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tint.amberBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contextMenu { TunnelActions(tunnel: tunnel) }
    }
}

/// What a part of the menu has, and how much of it is on.
struct MenuHeading<Action: View>: View {
    let glyph: Glyph, title: String, text: String
    @ViewBuilder let action: Action
    init(glyph: Glyph, title: String, text: String, @ViewBuilder action: () -> Action = { EmptyView() }) {
        self.glyph = glyph
        self.title = title
        self.text = text
        self.action = action()
    }
    var body: some View {
        HStack(spacing: 7) {
            HStack(spacing: 7) {
                Icon(glyph, 16, weight: 1.9).foregroundStyle(Tint.link)
                Text(title).font(.system(size: 13.5, weight: .bold)).foregroundStyle(Tint.text)
                Text(text).font(.system(size: 12)).monospacedDigit().foregroundStyle(Tint.dim)
            }
            .lineLimit(1)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            action
        }
        .padding(.horizontal, 4).frame(minHeight: 26)
    }
}

/// A group of tunnels in the menu.
struct MenuBand: Identifiable {
    let title: String
    /// What the fold is kept under.
    let folds: String
    let isNamed: Bool
    let tunnels: [Tunnel]
    var id: String { folds }
}

/// A band with the group's name, and its rows unless it is folded.
private struct MenuGroup: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let band: MenuBand
    let named: Bool
    let hidden: Set<UUID>
    @Binding var opened: UUID?

    /// Folded here only: the window keeps its own.
    private var key: String { "menu " + band.folds }

    var body: some View {
        let all = band.tunnels, up = all.filter { model.state($0.id).isUp }.count, folded = named && model.isCollapsed(key)
        VStack(spacing: 0) {
            if named {
                Button { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { model.toggleCollapsed(key) } } label: {
                    HStack(spacing: 5) {
                        Icon(folded ? .right : .down, 13, weight: 2).foregroundStyle(Tint.dim)
                        Text(band.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.text)
                        Spacer(minLength: 8)
                        Text("\(up) of \(all.count) up").font(.system(size: 12)).monospacedDigit().foregroundStyle(Tint.dim)
                    }
                    .lineLimit(1).padding(.leading, 10).padding(.trailing, 12).frame(height: 27)
                    .background(Tint.side, in: Rectangle()).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(folded ? "Show the group" : "Fold the group")
                .contextMenu {
                    let running = all.contains { !$0.paused }
                    Button(running ? "Pause group" : "Resume group") { for t in all { running ? model.pause(t.id) : model.resume(t.id) } }
                }
            }
            if !folded {
                let shown = all.filter { !hidden.contains($0.id) }
                ForEach(shown) { t in
                    if named || t.id != shown.first?.id { Rule() }
                    MenuRow(tunnel: t, opened: $opened)
                }
            }
        }
    }
}

private struct MenuRow: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let tunnel: Tunnel
    @Binding var opened: UUID?

    var body: some View {
        let state = model.state(tunnel.id)
        let look = Status.of(state, now: model.now)
        let quiet = state.isUp || state == .paused
        let ports = state.isUp ? model.newPorts(tunnel.id) : []
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { opened = opened == tunnel.id ? nil : tunnel.id }
                } label: {
                    HStack(spacing: 10) {
                        Badge(status: look, size: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(tunnel.name).font(.system(size: 13.5, weight: .semibold))
                            Text(line(state, look)).font(.system(size: 12)).monospacedDigit().foregroundStyle(quiet ? Tint.dim : look.color)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(opened == tunnel.id ? "Hides its buttons" : "Shows its buttons")
                RunSwitch(tunnel: tunnel)
            }
            if opened == tunnel.id {
                HStack(spacing: 6) { buttons(state) }
                    .buttonStyle(.pill(.soft, 28, wide: true, padding: 8))
            }
            ForEach(ports, id: \.port) { NewPortBox(tunnel: tunnel, port: $0) }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .contextMenu {
            Button("Show in the window") { model.reveal(tunnel) }
            TunnelActions(tunnel: tunnel)
        }
    }

    /// "localhost:5432 · up 15 h", or what it is waiting for.
    private func line(_ s: TunnelState, _ look: Status) -> String {
        if tunnel.isShare { return ShareWords.route(tunnel, model.shareAddress(tunnel)) }
        if s.isUp, case .down? = model.health[tunnel.id] { return Wording.place(tunnel) + " · service not answering" }
        guard s.isUp || s == .paused || s == .standby(.onDemand) else { return look.words }
        return Wording.place(tunnel) + " · " + look.words.prefix(1).lowercased() + look.words.dropFirst()
    }

    @ViewBuilder private func buttons(_ s: TunnelState) -> some View {
        if tunnel.isShare {
            let a = model.shareAddress(tunnel)
            Button { if let a { model.copy(a, toast: "Copied \(a)") } } label: { Tag("Copy link", .copy) }.disabled(a == nil)
            Button { model.show(.inspector(tunnel.id)) } label: { Tag("Requests", .log) }
            Button { model.reveal(tunnel) } label: { Tag("QR code", .qr) }
        } else {
            if s.isUp {
                Button { model.openFirst(tunnel) } label: { Tag("Open", .open) }.disabled(!tunnel.forwards.contains { $0.kind == .local })
            } else if tunnel.paused {
                Button { model.resume(tunnel.id) } label: { Tag("Resume", .play) }
            } else {
                Button { model.reconnect(tunnel.id) } label: { Tag("Reconnect", .retry) }
            }
            Button { model.show(.terminal(tunnel.id)) } label: { Tag("Terminal", .terminal) }
                .help(s.isUp ? "Over this tunnel's connection: no new login" : "One login")
            Button { if let f = tunnel.forwards.first { model.copyAddress(f) } } label: { Tag("Copy address", .copy) }
        }
    }
}

/// The servers with a session open, folded to one line until you need to
/// disconnect one.
private struct OpenSessions: View {
    @EnvironmentObject private var model: AppModel
    let rows: [ShellList.Row]
    private let key = "open sessions"

    var body: some View {
        if !rows.isEmpty {
            // Folded at first; `isCollapsed` keeps the opposite.
            let open = model.isCollapsed(key)
            VStack(alignment: .leading, spacing: 6) {
                Button { model.toggleCollapsed(key) } label: {
                    HStack {
                        Text("Open sessions").font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Text("⌃⌥K from any app").font(.system(size: 12))
                    }
                    .foregroundStyle(Tint.dim).padding(.horizontal, 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open {
                    VStack(spacing: 0) {
                        ForEach(rows) { r in
                            SessionLine(row: r)
                            if r.id != rows.last?.id { Rule() }
                        }
                    }
                    .whiteCard(15)
                } else {
                    Button { model.toggleCollapsed(key) } label: {
                        HStack(spacing: 10) {
                            Icon(.terminal, 16).foregroundStyle(Tint.green).frame(width: 28, height: 28).background(Tint.greenBack, in: Circle())
                            Text(Wording.names(rows.map(\.host.name))).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Spacer(minLength: 0)
                            Icon(.right, 15).foregroundStyle(Tint.dim)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9).contentShape(Rectangle())
                    }
                    .buttonStyle(HoverRow(radius: 15))
                    .whiteCard(15)
                }
            }
        }
    }
}

/// One server: "Connected" turns into Disconnect under the pointer.
private struct SessionLine: View {
    @EnvironmentObject private var model: AppModel
    let row: ShellList.Row
    @State private var over = false

    var body: some View {
        HStack(spacing: 10) {
            Button { model.show(.shell(row.host)) } label: {
                HStack(spacing: 10) {
                    Icon(.terminal, 16).foregroundStyle(Tint.green).frame(width: 28, height: 28).background(Tint.greenBack, in: Circle())
                    VStack(alignment: .leading, spacing: 1) {
                        Text(row.host.name).font(.system(size: 13.5, weight: .semibold))
                        Text(row.host.detail).font(.system(size: 12)).foregroundStyle(Tint.dim)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Go to its session")
            Button { TerminalModel.shared.disconnect(hostID: row.host.id) } label: {
                HStack(spacing: 5) {
                    if over { Icon(.close, 12, weight: 2.4) } else { Dot() }
                    Text(over ? "Disconnect" : row.note)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(over ? Tint.red : Tint.green)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(over ? Tint.redBack : .clear, in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .onHover { over = $0 }
            .help("Disconnect: close \(row.openTabs == 1 ? "its session" : "its \(row.openTabs) sessions")")
            .accessibilityLabel("Disconnect \(row.host.name)")
            .accessibilityValue(row.note)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }
}

/// Before the first tunnel.
private struct EmptyMenu: View {
    @EnvironmentObject private var model: AppModel
    private let hosts = SSHConfig.load().hostAliases.count

    var body: some View {
        VStack(spacing: 10) {
            Text("Add your first tunnel").font(.system(size: 14, weight: .semibold))
            Text("Reach a service on your server as if it ran on this Mac. Tunnels keeps it up after sleep and network changes.")
                .font(.system(size: 12.5)).foregroundStyle(Tint.dim).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button("Paste an ssh command you already use") { model.show(.editor(EditorTarget(pasteCommand: true))) }.buttonStyle(.pill(.primary, 30, wide: true))
            if hosts > 0 {
                Button("Add from ~/.ssh/config (\(hosts) host\(hosts == 1 ? "" : "s"))") { model.show(.onboarding) }.buttonStyle(.pill(.soft, 30, wide: true))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .whiteCard(15)
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.text).accessibilityAddTraits(.isHeader)
    }
}

/// Events in plain words.
enum EventWords {
    static func label(_ k: EventKind) -> String {
        switch k {
        case .started: return "Started"
        case .connected: return "Connected"
        case .reconnected: return "Back up"
        case .dropped: return "Dropped"
        case .refused: return "The server refused the key"
        case .failed: return "Stopped"
        case .paused: return "Paused"
        case .resumed: return "Resumed"
        case .waiting: return "Waiting"
        }
    }

    static func symbol(_ k: EventKind) -> (String, Color) {
        switch k {
        case .started, .resumed: return ("play.circle", .secondary)
        case .connected, .reconnected: return ("checkmark.circle.fill", Tint.green)
        case .dropped: return ("bolt.horizontal.circle", Tint.amber)
        case .refused, .failed: return ("exclamationmark.triangle.fill", Tint.red)
        case .paused: return ("pause.circle", .secondary)
        case .waiting: return ("hourglass", Tint.amber)
        }
    }

    /// "Dropped: The connection dropped."
    static func sentence(_ e: TunnelEvent) -> String {
        guard let d = e.detail, !d.isEmpty else { return label(e.kind) }
        if e.whole == true { return d }
        return "\(label(e.kind)): \(d)"
    }
}

/// "4 connections · ↓ 1.2 MB/s · ↑ 40 KB/s" with a sparkline of the last minute.
struct TrafficRow: View {
    let reading: TrafficMeter.Reading

    var body: some View {
        HStack(spacing: 10) {
            if reading.hasBytes, reading.history.count > 1 {
                Sparkline(values: reading.history)
                    .frame(width: 150, height: 32)
                    .accessibilityLabel("Traffic over the last minute")
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(Wording.connections(reading.connections))
                if reading.hasBytes {
                    Text(Wording.traffic(down: reading.down, up: reading.up))
                        .monospacedDigit()
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

struct Sparkline: View {
    let values: [Double]

    var body: some View {
        GeometryReader { g in
            let top = max(values.max() ?? 0, 1)
            let step = values.count > 1 ? g.size.width / CGFloat(values.count - 1) : 0
            let points = values.enumerated().map { i, v in
                CGPoint(x: CGFloat(i) * step, y: g.size.height - 2 - CGFloat(v / top) * (g.size.height - 4))
            }
            ZStack {
                Path { p in
                    guard let first = points.first, let last = points.last else { return }
                    p.move(to: CGPoint(x: first.x, y: g.size.height))
                    points.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: last.x, y: g.size.height))
                    p.closeSubpath()
                }
                .fill(Tint.blueBack)
                Path { p in
                    guard let first = points.first else { return }
                    p.move(to: first)
                    points.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(Tint.blue, lineWidth: 1.6)
            }
        }
    }
}
