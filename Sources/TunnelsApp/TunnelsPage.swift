import AppKit
import SwiftUI
import TunnelsCore

/// What the Tunnels page remembers: the rows that are open, the port that is
/// picked, and the search.
@MainActor final class TunnelRows: ObservableObject {
    static let shared = TunnelRows()
    @Published var filter = TunnelFilter() { didSet { if filter != oldValue { found = [:] } } }
    /// The picked port of the picked tunnel. Nil: the tunnel itself.
    @Published var port: UUID?
    @Published private var opened: [String: Bool] = UserDefaults.standard.dictionary(forKey: "openTunnelRows") as? [String: Bool] ?? [:]
    /// Rows opened or closed during this search only.
    @Published private var found: [UUID: Bool] = [:]

    /// A tunnel with one port has nothing to open. An only tunnel starts open.
    func isOpen(_ t: Tunnel, only: Bool, group: String) -> Bool {
        guard t.forwards.count > 1 else { return false }
        if filter.findsPort(in: t, group: group) { return found[t.id] ?? true }
        return opened[t.id.uuidString] ?? only
    }

    func open(_ t: Tunnel, _ on: Bool, group: String) {
        if filter.findsPort(in: t, group: group) { found[t.id] = on; return }
        opened[t.id.uuidString] = on
        UserDefaults.standard.set(opened, forKey: "openTunnelRows")
    }

    func pick(_ t: Tunnel, _ f: Forward? = nil) { MainNav.shared.tunnel = t.id; port = f?.id }
}

/// A table of tunnels: a group, a project's folder, or those in neither.
private struct TunnelSection: Identifiable {
    let id: String
    let title: String
    var badge: String?
    var help = ""
    /// What the folded groups are kept under; a group's own name, which the
    /// menu folds too.
    let folds: String
    var tunnels: [Tunnel]
    var all: Int?
    /// The variables of a project's tunnels, and its command.
    var env: [UUID: String] = [:]
    var command: String?
    let pause: (Bool) -> Void

    var count: String { all.map { "\(tunnels.count) of \(Wording.count($0, "tunnel"))" } ?? Wording.count(tunnels.count, "tunnel") }
}

/// The Tunnels page: a table for each group, like the Servers page, and the
/// picked tunnel's or port's details on the right.
struct TunnelsPage: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var nav = MainNav.shared
    @ObservedObject private var rows = TunnelRows.shared
    @ObservedObject private var ai = AIModel.shared
    @ObservedObject private var consoles = KeyServersModel.shared
    @State private var addingConsole = false
    @FocusState private var onList: Bool

    static let columns: [(name: String, share: CGFloat)] = [("Tunnel", 28), ("On this Mac", 24), ("State", 19), ("Last 24 hours", 20), ("On", 9)]
    /// Without the last 24 hours, which the panel has too: the addresses need
    /// the room more.
    static let narrow: [(name: String, share: CGFloat)] = [("Tunnel", 32), ("On this Mac", 31), ("State", 22), ("On", 15)]

    private var list: [Tunnel] { model.tunnels.filter { !$0.isShare } }

    var body: some View {
        let all = sections, filter = rows.filter.kept(in: all.map(\.title)), shown = filter.isOn ? all.compactMap { kept($0, filter) } : all
        let lines = shown.flatMap(\.tunnels), picked = pick(lines, filter.isOn)
        VStack(spacing: 0) {
            PageBar("Tunnels", list.isEmpty ? "" : filter.isOn ? "\(lines.count) of \(list.count) shown" : Wording.tunnelsLine(list.count, up: list.filter { model.state($0.id).isUp }.count)) {
                Button("Check a web console\u{2026}") { addingConsole = true }.buttonStyle(.pill(.soft, 32))
                    .help("Whether your browser\u{2019}s traffic to Kibana, Proxmox and the like is encrypted")
                Button { model.show(.editor(EditorTarget())) } label: { Tag("New tunnel", .plus) }
                    .buttonStyle(.pill(.primary, padding: 14))
                    .help("New tunnel (⌘N)")
            }
            if list.isEmpty {
                banners.padding(.horizontal, 24)
                empty
                if !consoles.looseWeb.isEmpty { WebConsoles().padding(EdgeInsets(top: 0, leading: 24, bottom: 18, trailing: 24)) }
            } else {
                PageSearch(prompt: "Find a tunnel, server or port", help: "By name, server, group, port or what listens there", text: $rows.filter.text,
                           count: filter.count, isOn: filter.isOn, clear: { rows.filter = TunnelFilter() }, choose: { if let t = lines.first { rows.pick(t) } }) { done in
                    TunnelFilterMenu(filter: filter, groups: all.map { ($0.title, $0.tunnels) }, matching: lines.count, done: done)
                }
                .padding(EdgeInsets(top: 8, leading: 24, bottom: 4, trailing: 12))
                PageBody(note: filter.isOn ? "" : Wording.portsNote) {
                    banners
                    if filter.isOn, lines.isEmpty {
                        HStack(spacing: 6) {
                            Text("No tunnel fits.").font(.system(size: 13)).foregroundStyle(Tint.dim)
                            LinkButton("Show all") { rows.filter = TunnelFilter() }
                        }
                        .padding(.horizontal, 4).padding(.top, 14)
                    }
                    ForEach(shown) { s in TunnelTable(section: s, picked: picked?.id, only: list.count == 1, first: s.id == shown.first?.id) }
                    if !filter.isOn { WebConsoles().padding(.top, GroupTitle.apart) }
                } details: {
                    if let t = picked {
                        if let k = ai.talks[t.id] { ExplainPanel(tunnel: t, talk: k).id(t.id) }
                        else if let f = port(of: t) { PortDetails(tunnel: t, forward: f).id(f.id) }
                        else { TunnelDetails(tunnel: t).id(t.id) }
                    }
                }
                // The arrow keys are the list's, until the search field has the keyboard.
                .focusable().focusEffectDisabled().focused($onList)
                .onMoveCommand { move($0, shown, picked) }
                .onAppear { DispatchQueue.main.async { onList = true } }
                .onChange(of: nav.tunnel) { _, _ in onList = true }
                .onChange(of: rows.port) { _, _ in onList = true }
            }
        }
        .sheet(item: ai.sheet { !$0.isRequest }) { SendSheet(draft: $0) }
        .background { Color.clear.sheet(isPresented: $addingConsole) { AddWebSheet() } }
    }

    /// The picked tunnel, else the one that needs you, else the first shown.
    private func pick(_ shown: [Tunnel], _ filtering: Bool) -> Tunnel? {
        shown.first { $0.id == nav.tunnel } ?? (filtering ? nil : shown.first { model.state($0.id).isFailed }) ?? shown.first
    }

    private func port(of t: Tunnel) -> Forward? { t.forwards.count > 1 ? t.forwards.first { $0.id == rows.port } : nil }

    private func kept(_ s: TunnelSection, _ f: TunnelFilter) -> TunnelSection? {
        var s = s
        s.all = s.tunnels.count
        s.tunnels = s.tunnels.filter { f.matches($0, group: s.title, state: TunnelFilter.state(of: model.state($0.id))) }
        return s.tunnels.isEmpty ? nil : s
    }

    private var sections: [TunnelSection] {
        let projects = model.projects.compactMap { p -> TunnelSection? in
            let mine = p.tunnels.filter { !$0.isShare }
            return mine.isEmpty ? nil : TunnelSection(id: "project \(p.directory)", title: p.name, badge: ProjectFile.fileName, help: p.directory, folds: "\tproject \(p.directory)", tunnels: mine,
                                                      env: Dictionary(mine.compactMap { t in p.envLine(t).map { (t.id, $0) } }, uniquingKeysWith: { a, _ in a }), command: "tunnels run -- \(p.command)",
                                                      pause: { on in for t in mine { on ? model.pause(t.id) : model.resume(t.id) } })
        }
        let own = model.sections, named = own.contains { $0.name != nil } || !projects.isEmpty
        return projects + own.compactMap { s in
            let mine = s.items.filter { !$0.isShare }
            return mine.isEmpty ? nil : TunnelSection(id: "group \(s.key)", title: s.name ?? (named ? "Personal" : "All tunnels"), folds: s.name ?? "\tpersonal", tunnels: mine,
                                                      pause: { on in
                                                          if let g = s.name { model.setGroupPaused(g, on) } else { for t in mine { on ? model.pause(t.id) : model.resume(t.id) } }
                                                      })
        }
    }

    @ViewBuilder private var banners: some View {
        if let n = model.notice { NoteBar(text: n) { Button("OK") { model.notice = nil }.buttonStyle(.pill(.soft, 28)) } }
        if let t = model.justRemoved {
            NoteBar(text: "Removed \(t.name). It stays in Recently removed for 30 days.") {
                Button("Undo") { model.restore(t.id, asItWas: true) }.buttonStyle(.pill(.primary, 28))
                Button { model.dismissUndo() } label: { Icon(.close, 13) }.buttonStyle(.round(.ghost, 28)).accessibilityLabel("Dismiss")
            }
        }
        if let s = model.justStopped {
            NoteBar(text: s.text) {
                Button("Undo") { model.undoStop() }.buttonStyle(.pill(.primary, 28))
                Button { model.dismissStopped() } label: { Icon(.close, 13) }.buttonStyle(.round(.ghost, 28)).accessibilityLabel("Dismiss")
            }
        }
    }

    /// The arrow keys walk the rows, and the ports of those that are open.
    private func move(_ d: MoveCommandDirection, _ shown: [TunnelSection], _ picked: Tunnel?) {
        guard let picked else { return }
        let order = shown.filter { $0.all != nil || !model.isCollapsed($0.folds) }.flatMap { s in
            s.tunnels.flatMap { t in [(t, nil)] + (rows.isOpen(t, only: list.count == 1, group: s.title) ? t.forwards.map { (t, Optional($0)) } : []) }
        }
        let at = port(of: picked)?.id
        guard let i = order.firstIndex(where: { $0.0.id == picked.id && $0.1?.id == at }) ?? order.firstIndex(where: { $0.0.id == picked.id }) else { return }
        if d == .down, i + 1 < order.count { rows.pick(order[i + 1].0, order[i + 1].1) }
        if d == .up, i > 0 { rows.pick(order[i - 1].0, order[i - 1].1) }
    }

    private var empty: some View {
        let hosts = SSHConfig.load().hostAliases.count
        return EmptyNote(glyph: .tunnel, title: "Add your first tunnel",
                         text: "Reach a service on your server as if it ran on this Mac, or let your server reach this Mac. Tunnels keeps it up after sleep and network changes. It only offers the key you choose, and never more than 3 logins to a server in 10 minutes, so a server's ban rules never lock you out.") {
            Button { model.show(.editor(EditorTarget())) } label: { Tag("New tunnel", .plus) }.buttonStyle(.pill(.primary, 34))
            Button("Paste an ssh command") { model.show(.editor(EditorTarget(pasteCommand: true))) }.buttonStyle(.pill(.soft, 34))
            if hosts > 0 {
                Button("Add from ~/.ssh/config (\(hosts))") { model.show(.onboarding) }.buttonStyle(.pill(.soft, 34))
            }
        }
    }
}

private struct TunnelFilterMenu: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var rows = TunnelRows.shared
    let filter: TunnelFilter
    let groups: [(title: String, tunnels: [Tunnel])]
    let matching: Int
    let done: () -> Void

    var body: some View {
        let all = groups.flatMap(\.tunnels), states = all.map { TunnelFilter.state(of: model.state($0.id)) }
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                HStack(alignment: .top, spacing: 16) {
                    FilterColumn("How it is", TunnelFilter.State.allCases.map { s in (s.title, states.filter { $0 == s }.count, filter.states.contains(s), { rows.filter.toggle(s) }) })
                    FilterColumn("Group", groups.map { g in (g.title, g.tunnels.count, filter.has(group: g.title), { rows.filter.toggle(group: g.title) }) })
                }
            }
            .frame(maxHeight: 380).fixedSize(horizontal: false, vertical: true)
            Rule().padding(.top, 10).padding(.bottom, 8)
            HStack(spacing: 8) {
                Text(filter.isOn ? "\(matching) of \(all.count)" : "All \(all.count)").font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.leading, 6)
                Spacer()
                if filter.count > 0 { LinkButton("Clear") { rows.filter = TunnelFilter(text: rows.filter.text) } }
                Button("Done", action: done).buttonStyle(.pill(.soft, 28)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(EdgeInsets(top: 14, leading: 12, bottom: 10, trailing: 12))
        .frame(width: 440)
    }
}

/// A blue strip with a message and its buttons.
struct NoteBar<Actions: View>: View {
    let text: String
    @ViewBuilder let actions: Actions
    var body: some View {
        HStack(spacing: 8) {
            Icon(.info, 17)
            Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 8)
            actions
        }
        .foregroundStyle(Tint.blueText)
        .padding(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 8))
        .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}


/// A title that folds its table, with Pause group in its menu, and the table.
private struct TunnelTable: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var rows = TunnelRows.shared
    let section: TunnelSection
    let picked: UUID?
    let only: Bool
    let first: Bool
    @State private var narrow = false

    var body: some View {
        let s = section, folded = s.all == nil && model.isCollapsed(s.folds)
        HStack(spacing: 6) {
            Button { model.toggleCollapsed(s.folds) } label: {
                HStack(spacing: 6) {
                    GroupTitle(title: s.title, text: s.count)
                    if let b = s.badge { Key(b) }
                    if s.all == nil { Icon(folded ? .right : .down, 13).foregroundStyle(Tint.dim) }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(s.all != nil).help(s.help)
            .accessibilityLabel("\(s.title), \(s.count), \(folded ? "folded" : "shown")")
            IconMenu(glyph: .more, label: "More for \(s.title)", size: 24) { pause }
        }
        .contextMenu { pause }
        .padding(.top, first ? 0 : GroupTitle.apart)
        if !folded {
            TableCard(columns: narrow ? TunnelsPage.narrow : TunnelsPage.columns) {
                let indent = s.tunnels.contains { $0.forwards.count > 1 }
                ForEach(s.tunnels) { t in
                    let open = rows.isOpen(t, only: only, group: s.title), port = t.id == picked && t.forwards.count > 1 ? t.forwards.first { $0.id == rows.port }?.id : nil
                    TunnelRow(tunnel: t, env: s.env[t.id], indent: indent, narrow: narrow, opened: t.forwards.count > 1 ? open : nil, selected: t.id == picked && port == nil) {
                        // Closing it leaves what is picked, unless that was one of the ports that go.
                        if !open || port != nil { rows.pick(t) }
                        rows.open(t, !open, group: s.title)
                    }
                    if open { PortRows(tunnel: t, picked: port, narrow: narrow) }
                }
                if let c = s.command { Rule(); RunLine(command: c) }
            }
            .onGeometryChange(for: Bool.self) { $0.size.width < 510 } action: { narrow = $0 }
        }
    }

    @ViewBuilder private var pause: some View {
        let running = section.tunnels.contains { !$0.paused }
        Button(running ? "Pause group" : "Resume group") { section.pause(running) }
    }
}

struct TunnelRow: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var ways = WaysModel.shared
    let tunnel: Tunnel
    var env: String?
    /// Room for the arrow, which some row of the table has.
    var indent = false
    var narrow = false
    /// Nil with one port.
    var opened: Bool?
    let selected: Bool
    var toggle: () -> Void = {}

    var body: some View {
        let ports = Wording.portsCell(tunnel)
        TableRow(shares: (narrow ? TunnelsPage.narrow : TunnelsPage.columns).map(\.share), selected: selected, action: { TunnelRows.shared.pick(tunnel) }) {
            VStack(alignment: .leading, spacing: 1) {
                TwoLines(tunnel.name, Wording.shortHost(tunnel.host), size: 13.5)
                if let env { Text(env).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(Tint.dim).lineLimit(1) }
            }
            .padding(.leading, indent ? ServerRow.arrow : 0)
            TwoLines(ports.line, ports.under, size: 13, weight: .regular).help(tunnel.forwards.map(Wording.describe).joined(separator: "\n"))
            state
            if !narrow { DropsCell(id: tunnel.id) }
            Color.clear.frame(width: 1, height: 1)
        }
        .simultaneousGesture(TapGesture(count: 2).onEnded { model.openFirst(tunnel) })
        .contextMenu { TunnelActions(tunnel: tunnel) }
        .overlay(alignment: .leading) {
            if let opened {
                Button(action: toggle) { Icon(opened ? .down : .right, 14, weight: 2.2).frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(Tint.dim).padding(.leading, 6)
                    .help(opened ? "Hide its ports" : "Show its ports")
                    .accessibilityLabel("Ports of \(tunnel.name)").accessibilityValue(opened ? "shown" : "hidden")
            }
        }
        .overlay(alignment: .trailing) { RunSwitch(tunnel: tunnel).padding(.trailing, 12) }
    }

    /// "Up 3 h" and the way it goes, or a new port. What takes two lines has
    /// nothing under it.
    private var state: some View {
        let s = model.state(tunnel.id), look = model.serviceDown(tunnel.id) ? .noAnswer : Status.of(s, now: model.now)
        let new = s.isUp && !model.newPorts(tunnel.id).isEmpty, way = s.isUp && ways.book.ways(for: tunnel) != nil ? model.info[tunnel.id]?.way?.name : nil
        return VStack(alignment: .leading, spacing: 1) {
            Text(look.words).font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(look.color).lineLimit(new || way != nil ? 1 : 2).fixedSize(horizontal: false, vertical: true)
            if new { Text("New port").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.link).lineLimit(1) }
            else if let way { Text(way).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(1) }
        }
        .help(look.words)
    }
}

/// "No drops" over the last 24 hours, small.
private struct DropsCell: View {
    @EnvironmentObject private var model: AppModel
    let id: UUID
    var body: some View {
        let known = model.history.summary(id, now: model.now).percentUp != nil, n = model.history.drops(id, now: model.now).count
        VStack(alignment: .leading, spacing: 5) {
            Text(Wording.dropsCell(n, known: known)).font(.system(size: 12.5, weight: .medium)).foregroundStyle(known ? Tint.text : Tint.dim).lineLimit(1)
            HStack(spacing: 0) {
                ForEach(Array(model.history.segments(id, now: model.now, count: 24).enumerated()), id: \.offset) { _, s in
                    Rectangle().fill(s == .up ? Tint.okBar : s == .down ? Tint.warnBar : Tint.line)
                }
            }
            .frame(height: 6).clipShape(Capsule())
        }
        .frame(maxWidth: 92, alignment: .leading)
    }
}

/// A tunnel's ports under its row, as a server's containers are.
private struct PortRows: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    let picked: UUID?
    let narrow: Bool
    static let least: [CGFloat] = [0, 104, 82, 90]
    static let columns: [(name: String, share: CGFloat)] = [("Port", 30), ("On this Mac", 28), ("On the server", 22), ("In use", 20)]
    private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var body: some View {
        VStack(spacing: 0) {
            Rule()
            VStack(alignment: .leading, spacing: 0) {
                Columns(shares: Self.columns.map(\.share), least: Self.least) {
                    ForEach(Self.columns.indices, id: \.self) { i in Text(Self.columns[i].name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim).lineLimit(1) }
                }
                .padding(.horizontal, 12).padding(.vertical, 6).accessibilityHidden(true)
                Rule()
                VStack(alignment: .leading, spacing: 6) {
                    VStack(spacing: 0) {
                        ForEach(tunnel.forwards) { f in
                            row(f)
                            if f.id != tunnel.forwards.last?.id { Rule() }
                        }
                    }
                    .background(Tint.card).clipShape(Self.shape).overlay(Self.shape.strokeBorder(Tint.edge).allowsHitTesting(false))
                    if tunnel.shareRelay == nil { LinkButton("Add a port…", size: 13) { model.show(.ports(tunnel.id)) }.help("What\u{2019}s on this server") }
                }
                .padding(EdgeInsets(top: 12, leading: 12, bottom: 8, trailing: 12))
            }
            .padding(EdgeInsets(top: 4, leading: narrow ? 0 : 28, bottom: 0, trailing: 0))
            .background(Tint.inset, in: Rectangle())
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Ports of \(tunnel.name)")
    }

    private func row(_ f: Forward) -> some View {
        let use = Wording.portUse(model.portUse(tunnel, f)), busy = (model.portUse(tunnel, f) ?? 0) > 0
        return Button { TunnelRows.shared.pick(tunnel, f) } label: {
            Columns(shares: Self.columns.map(\.share), least: Self.least) {
                Text(Wording.portName(f)).font(.system(size: 13, weight: .medium)).foregroundStyle(Tint.text)
                Text(Wording.portHere(f)).font(.system(size: 13)).foregroundStyle(Tint.text).truncationMode(.middle)
                Text(Wording.portThere(f)).font(.system(size: 13)).foregroundStyle(Tint.text).truncationMode(.middle)
                Text(use ?? "–").font(.system(size: 13)).monospacedDigit().foregroundStyle(busy ? Tint.green : Tint.dim)
            }
            .lineLimit(1).frame(minHeight: 38)
            .background(picked == f.id ? Tint.selected : .clear, in: Rectangle())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Wording.describe(f))
        .simultaneousGesture(TapGesture(count: 2).onEnded { if f.kind == .local, model.state(tunnel.id).isUp { model.openInApp(f) } })
        .contextMenu { PortActions(tunnel: tunnel, forward: f) }
        .accessibilityLabel([Wording.portName(f), Wording.portHere(f), Wording.portThere(f), use].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(picked == f.id ? .isSelected : [])
    }
}

/// All that one port can do.
private struct PortActions: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    let forward: Forward
    var body: some View {
        if forward.kind == .local {
            Section("Open with") { OpenWithItems(forward: forward) }.disabled(!model.state(tunnel.id).isUp)
            Divider()
        }
        if forward.kind != .remote { Button("Copy its address") { model.copyAddress(forward) } }
        Button("Edit this port…") { model.show(.forwardEditor(ForwardTarget(tunnelID: tunnel.id, forwardID: forward.id))) }
        Divider()
        Button("Stop this port") { model.stopForward(tunnel, forward) }.disabled(tunnel.forwards.count < 2)
    }
}

extension AppModel {
    /// The connections open through a port now. Nil when that isn't known:
    /// the tunnel is down, or the port is on the server.
    func portUse(_ t: Tunnel, _ f: Forward) -> Int? {
        guard f.kind != .remote, state(t.id).isUp, let r = traffic[t.id] else { return nil }
        return r.perPort[f.listenPort] ?? 0
    }
}

/// On: Tunnels keeps it up. Off: paused.
struct RunSwitch: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    var body: some View {
        Toggle(tunnel.name, isOn: Binding(get: { !tunnel.paused }, set: { $0 ? model.resume(tunnel.id) : model.pause(tunnel.id) }))
            .toggleStyle(Switch())
            .help(tunnel.paused ? "Resume \(tunnel.name)" : "Pause \(tunnel.name)")
    }
}

/// "tunnels run -- npm run dev   Copy", under a project's tunnels.
struct RunLine: View {
    @EnvironmentObject private var model: AppModel
    let command: String
    var body: some View {
        HStack(spacing: 8) {
            Icon(.terminal, 15).foregroundStyle(Tint.dim)
            Text(command).font(.system(size: 12, design: .monospaced)).foregroundStyle(Tint.dim).lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            LinkButton("Copy") { model.copy(command, toast: "Copied \(command)") }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .help("Starts this project's tunnels, sets their variables for the command, and pauses them again after")
    }
}


// MARK: - Details

/// The panel for one port of a tunnel with several.
private struct PortDetails: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    let forward: Forward

    var body: some View {
        let f = forward, s = model.state(tunnel.id), up = s.isUp, use = model.portUse(tunnel, f)
        let down = up && tunnel.healthCheck?.port == f.listenPort && model.serviceDown(tunnel.id), look = down ? .noAnswer : Status.of(s, now: model.now)
        let app = f.kind == .local ? model.openApp(f) : .copyAddress
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Badge(status: up && !down ? Status(glyph: .open, color: look.color, back: look.back, words: look.words) : look, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(Wording.portName(f)).font(.system(size: 16, weight: .bold)).help(Wording.portName(f))
                    Text(up && !down ? ((use ?? 0) > 0 ? "In use" : "Ready") : look.words).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(look.color)
                    Text(Wording.portHere(f)).font(.system(size: 12)).foregroundStyle(Tint.dim).truncationMode(.middle)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                IconMenu(glyph: .more, label: "More for \(Wording.portName(f))", size: 30) { PortActions(tunnel: tunnel, forward: f) }
            }
            LinkButton("On \(tunnel.name)") { TunnelRows.shared.port = nil }.padding(-4).help("Back to \(tunnel.name)")
            Rule()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if down { ServiceBox(tunnel: tunnel) }
                    VStack(alignment: .leading, spacing: 0) {
                        Fact("On this Mac", Wording.portHere(f))
                        Fact("On the server", f.kind == .dynamic ? "Anywhere it reaches" : Wording.portThere(f), lines: 2)
                        if let u = Wording.portUse(use) { Fact("In use", u) }
                        if let u = f.publicURL { Fact("Its link", u, lines: 2) }
                        if let c = f.container { Fact("Container", c) }
                        Fact("Who can use it", Wording.portUsers(f), lines: 2)
                    }
                }
            }
            .scrollIndicators(.never)
            HStack(spacing: 6) {
                Button { model.copyAddress(f) } label: { Tag("Copy", .copy) }.buttonStyle(.pill(.primary)).help("Copy its address")
                if app != .copyAddress { Button { model.openInApp(f) } label: { Tag("Open", .open) }.disabled(!up).help(TunnelDetails.openTitle(f, app)) }
                Button { model.stopForward(tunnel, f) } label: { Tag("Stop", .close) }.help("Stops this port. The tunnel stays connected.")
            }
            .buttonStyle(.pill())
        }
        .detailsPanel()
    }
}

struct TunnelDetails: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var ways = WaysModel.shared
    let tunnel: Tunnel

    private var state: TunnelState { model.state(tunnel.id) }
    /// The way it goes, when its server has more than one.
    private var way: ServerWay? { model.info[tunnel.id]?.way }

    var body: some View {
        let down = model.serviceDown(tunnel.id), look = down ? .noAnswer : Status.of(state, now: model.now)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Badge(status: state.isUp && !down ? Status(glyph: .tunnel, color: look.color, back: look.back, words: look.words) : look, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tunnel.name).font(.system(size: 16, weight: .bold)).help(tunnel.name)
                    Text(look.words).font(.system(size: 12.5, weight: .semibold)).monospacedDigit().foregroundStyle(look.color).help(look.words)
                    Text(state.isUp ? way?.name ?? Wording.shortHost(tunnel.host) : Wording.shortHost(tunnel.host)).font(.system(size: 12)).foregroundStyle(Tint.dim)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                IconMenu(glyph: .more, label: "More for \(tunnel.name)", size: 30) { TunnelActions(tunnel: tunnel) }
            }
            if tunnel.paused {
                Button { model.resume(tunnel.id) } label: { Tag("Resume", .play) }.buttonStyle(.pill(.primary, 30, wide: true))
            } else if !state.isUp, !isReady {
                Button { model.reconnect(tunnel.id) } label: { Tag("Reconnect now", .retry) }.buttonStyle(.pill(.primary, 30, wide: true))
                    .disabled(state == .offline)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if case .failed(let m) = state { FailureBox(tunnel: tunnel, message: m) }
                    if down { ServiceBox(tunnel: tunnel) }
                    if state.isUp { ForEach(model.newPorts(tunnel.id), id: \.port) { NewPortBox(tunnel: tunnel, port: $0) } }
                    DayBar(id: tunnel.id, height: 48, count: 24)
                    Rule()
                    ports(down)
                    Rule()
                    facts
                    if let w = ways.book.ways(for: tunnel) {
                        Rule()
                        WaysList(tunnel: tunnel, ways: w, now: state.isUp ? way : nil, offline: state == .offline)
                    }
                    recent
                    more
                }
            }
            .scrollIndicators(.never)
            HStack(spacing: 6) {
                Button { model.show(.terminal(tunnel.id)) } label: { Tag("Terminal", .terminal) }
                    .help(state.isUp ? "A shell on \(tunnel.host) over this tunnel's connection: no new login"
                                     : "A shell on \(tunnel.host): one login" + (Wording.showsLogins(tunnel) ? ", \(Wording.countsToward(model.supervisor.loginLimit(for: tunnel)))" : ""))
                Button { model.show(.terminalFiles(tunnel.id)) } label: { Tag("Files", .files) }
                    .help("Browse, upload and edit files on \(tunnel.host)")
                Button { model.show(.share(tunnel.id)) } label: { Tag("Share", .share) }
                    .help("Share a port from this Mac through \(tunnel.host)")
            }
            .buttonStyle(.pill())
        }
        .detailsPanel()
    }

    /// Its ports by name; a click shows one. A tunnel with one port opens it
    /// and copies it from here.
    private func ports(_ down: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Ports").font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 8)
                Text(Wording.count(tunnel.forwards.count, "port")).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            .padding(.bottom, 2)
            ForEach(tunnel.forwards) { f in
                let line = Fact(Wording.portName(f), Wording.portHere(f)).help(Wording.describe(f))
                if tunnel.forwards.count > 1 {
                    Button { TunnelRows.shared.pick(tunnel, f) } label: { line.contentShape(Rectangle()) }.buttonStyle(.plain)
                } else { line }
            }
            if tunnel.forwards.count == 1, let f = tunnel.forwards.first {
                let app = f.kind == .local ? model.openApp(f) : .copyAddress, up = state.isUp || isReady
                Fact("On the server", f.kind == .dynamic ? "Anywhere it reaches" : Wording.portThere(f), lines: 2)
                if let u = Wording.portUse(model.portUse(tunnel, f)) { Fact("In use", u) }
                HStack(spacing: 6) {
                    // Opening it would only show that nothing answers.
                    if app != .copyAddress, up, !down {
                        Button { model.openInApp(f) } label: { Tag(Self.openTitle(f, app), .open) }.buttonStyle(.pill(.primary, 30))
                        Button { model.copyAddress(f) } label: { Tag("Copy", .copy) }.buttonStyle(.pill(.soft, 30)).help("Copy its address")
                    } else {
                        Button { model.copyAddress(f) } label: { Tag("Copy address", .copy) }.buttonStyle(.pill(up ? .primary : .soft, 30))
                    }
                    if f.kind == .local {
                        IconMenu(glyph: .down, label: "Open with another app", kind: .soft, size: 30) {
                            OpenWithItems(forward: f)
                            Divider()
                            Button("Choose for every tunnel…") { MainNav.shared.go(.settings(.openWith)) }
                        }
                    }
                }
                .padding(.top, 6)
            }
        }
    }

    /// On demand: not connected, but it answers as soon as it is used.
    private var isReady: Bool { state == .standby(.onDemand) }

    static func openTitle(_ f: Forward, _ app: OpenWith.App) -> String {
        switch app {
        case .copyAddress: return "Copy address"
        case .browser: return Forward.cleanPath(f.openPath).isEmpty ? "Open in browser" : "Open " + Forward.cleanPath(f.openPath)
        default: return "Open in " + app.buttonTitle
        }
    }

    @ViewBuilder private var facts: some View {
        let budget = model.supervisor.loginBudget(for: ServerKey(host: tunnel.host, port: tunnel.port))
        VStack(alignment: .leading, spacing: 0) {
            Fact("Server", tunnel.host + (tunnel.port == 22 ? "" : ":\(String(tunnel.port))"))
            Fact("Login", tunnel.user)
            Fact("Key", tunnel.keyDescription, lines: 2)
            if !tunnel.jumpChain.isEmpty { Fact("Through", tunnel.jumpChain.map(\.host).joined(separator: " → ")) }
            if let c = KeyServersModel.shared.encryption(tunnel) { Fact("Encryption", c.encryption == .standard ? "Post-quantum" : Wording.serverEncryption(c).title) }
            if Wording.showsLogins(tunnel) { Fact("Logins left", Wording.loginsLeft(used: budget.used, limit: budget.limit, freesAt: budget.freesAt, now: model.now)) }
        }
    }

    @ViewBuilder private var more: some View {
        if state.isUp, let r = model.traffic[tunnel.id] { TrafficRow(reading: r) }
        if let c = tunnel.healthCheck {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Service check").font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    if state.isUp { LinkButton("Check now") { model.checkServiceNow(tunnel.id) } }
                }
                switch model.health[tunnel.id] {
                case .ok? where state.isUp: note("Answers. Every minute: \(c.summary).", Tint.green)
                case .down(let m, let since)? where state.isUp:
                    note("Not answering for \(Wording.duration(model.now.timeIntervalSince(since))). \(m)", Tint.amber)
                default: note("Every minute while it's up: \(c.summary).", Tint.dim)
                }
            }
        }
        if model.watchPorts, state.isUp, !model.newPorts(tunnel.id).isEmpty { note(Wording.portWatchNote, Tint.dim) }
    }

    @ViewBuilder private var recent: some View {
        let mine = model.info[tunnel.id]?.events ?? []
        let last = (way == nil ? mine : mine.filter { $0.kind != .started }).suffix(3)
        // The newest first; what happened within one minute reads in its order.
        let events = last.enumerated().sorted { a, b in
            let x = Int(a.element.date.timeIntervalSince1970 / 60), y = Int(b.element.date.timeIntervalSince1970 / 60)
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
        if !events.isEmpty {
            Rule()
            VStack(alignment: .leading, spacing: 6) {
                Text(way != nil && events.allSatisfy { Calendar.current.isDateInToday($0.date) } ? "Today" : "Recently").font(.system(size: 12.5, weight: .semibold))
                ForEach(events.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(events[i].date.formatted(date: .omitted, time: .shortened)).monospacedDigit()
                            .foregroundStyle(Tint.dim).frame(width: 58, alignment: .leading)
                        Text(EventWords.sentence(events[i])).lineLimit(2)
                    }
                    .font(.system(size: 12))
                }
            }
        }
    }

    private func note(_ t: String, _ c: Color) -> some View {
        Text(t).font(.system(size: 12)).foregroundStyle(c).fixedSize(horizontal: false, vertical: true)
    }
}

private struct OpenWithItems: View {
    @EnvironmentObject private var model: AppModel
    let forward: Forward
    var body: some View {
        let chosen = model.openApp(forward)
        ForEach(OpenWith.choices(for: OpenWith.service(of: forward)).filter { AppModel.installed($0) }, id: \.self) { a in
            Button { model.openInApp(forward, with: a) } label: {
                if a == chosen { Label(TunnelDetails.openTitle(forward, a), systemImage: "checkmark") } else { Text(TunnelDetails.openTitle(forward, a)) }
            }
        }
    }
}

/// The last 24 hours, in bars and a sentence.
struct DayBar: View {
    @EnvironmentObject private var model: AppModel
    let id: UUID
    var height: CGFloat = 26
    var count = 32

    var body: some View {
        let sum = model.history.summary(id, now: model.now)
        let words = Wording.daySummary(drops: model.history.drops(id, now: model.now), percentUp: sum.percentUp, now: model.now) {
            $0.formatted(date: .omitted, time: .shortened)
        }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Last 24 hours").font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Text(words).font(.system(size: 12)).foregroundStyle(Tint.dim).lineLimit(1)
            }
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(Array(model.history.segments(id, now: model.now, count: count).enumerated()), id: \.offset) { _, s in
                    RoundedRectangle(cornerRadius: 2)
                        .fill(s == .up ? Tint.green.opacity(0.75) : s == .down ? Tint.amber : Tint.off.opacity(s == .paused ? 0.9 : 0.4))
                        // Shorter too, so a gap isn't told by colour alone.
                        .frame(height: s == .up ? height : s == .down ? height * 0.46 : 5)
                }
            }
            .frame(height: height, alignment: .bottom)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Last 24 hours: \(words)" + (sum.percentUp.map { ", \($0)% up" } ?? ""))
        .help(sum.percentUp.map { "\($0)% up" } ?? "No history yet")
    }
}

/// Why a tunnel stopped, and the one thing that fixes it.
struct FailureBox: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(message).font(.system(size: 12.5)).lineSpacing(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let path = Wording.lockedKey(of: tunnel, said: message) {
                CodeLine(Wording.keyUnlockCommand(path))
            }
            FailureFix(tunnel: tunnel)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tint.redBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// "Choose a key", "Check its identity" or "Edit", by what went wrong, then
/// Try again and See the log.
struct FailureFix: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var ai = AIModel.shared
    let tunnel: Tunnel

    var body: some View {
        let identity = model.hostKeyProblem(tunnel.id)
        FlowRow(spacing: 6) {
            if let kind = identity {
                Button(kind == .unknown ? "Check its identity" : "What changed") {
                    model.show(.trust(TrustTarget(kind: kind, host: tunnel.host, port: tunnel.port, tunnelID: tunnel.id)))
                }
                .buttonStyle(.pill(.danger, 28))
            } else if model.lockedKey(tunnel.id) != nil {
                Button("Unlock key…") { model.unlockKey(for: tunnel.id) }
                    .buttonStyle(.pill(.danger, 28))
                    .help("Opens Terminal: you type the passphrase there, never in Tunnels. The tunnel starts once the key is unlocked.")
                Button("Try again") { model.reconnect(tunnel.id) }
            } else {
                Button(model.keyRefused(tunnel.id) ? "Choose a key" : "Edit tunnel") { model.show(.editor(EditorTarget(id: tunnel.id))) }
                    .buttonStyle(.pill(.danger, 28))
                Button("Try again") { model.reconnect(tunnel.id) }
            }
            if ai.canExplain { Button { ai.explain(tunnel) } label: { Tag(Wording.AI.explain, .spark) } }
            Button("See the log") { model.show(.log(tunnel.id)) }
        }
        .buttonStyle(.pill(.soft, 28))
    }
}

/// "New on Cloud: 3000 · node", with Forward and Ignore.
struct NewPortBox: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    let port: SeenPort

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Wording.newPortTitle(port, tunnel: tunnel)).font(.system(size: 13, weight: .semibold))
                Text(Wording.newPortDetail(port, now: model.now)).font(.system(size: 12)).lineLimit(1)
            }
            HStack(spacing: 6) {
                Button("Forward") { model.forwardNewPort(tunnel, port) }.buttonStyle(.pill(.primary, 28))
                    .help("Add a forward from this Mac to port \(String(port.port)) on \(tunnel.host)")
                Button("Ignore") { model.ignoreNewPort(tunnel, port) }.buttonStyle(.pill(.soft, 28))
                    .help("Don't offer port \(String(port.port)) again")
            }
        }
        .foregroundStyle(Tint.blueText)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// Lays its views in a row and starts a new row when they don't fit.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, place(subviews, width: bounds.width).points) {
            v.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified)
        }
    }

    private func place(_ views: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in views {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            row = max(row, s.height)
            widest = max(widest, x - spacing)
        }
        return (points, CGSize(width: widest, height: y + row))
    }
}

// MARK: - Everything a tunnel can do

/// The right-click menu of a tunnel, in the window and in the menu bar.
struct TunnelActions: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel

    var body: some View {
        let state = model.state(tunnel.id)
        if tunnel.paused {
            Button("Resume") { model.resume(tunnel.id) }
        } else {
            Button("Pause") { model.pause(tunnel.id) }
        }
        Button("Reconnect now") { model.reconnect(tunnel.id) }.disabled(state == .offline)
        if tunnel.shareRelay == nil {
            Button("Open a terminal on this server") { model.show(.terminal(tunnel.id)) }
            Button("Files on this server") { model.show(.terminalFiles(tunnel.id)) }
            Button("Test connection…") { model.show(.test(tunnel.id)) }
            Button("What's on this server…") { model.show(.ports(tunnel.id)) }
            Button("Forward a Docker container…") {
                model.show(.forwardEditor(ForwardTarget(tunnelID: tunnel.id, forwardID: UUID(), newContainer: true)))
            }
            Button("Share a port from this Mac…") { model.show(.share(tunnel.id)) }
        }
        if tunnel.isShare { Button("Requests to this share…") { model.show(.inspector(tunnel.id)) } }
        let locals = tunnel.forwards.filter { $0.kind != .remote }
        if !locals.isEmpty { Divider() }
        if let f = model.webForward(tunnel), let url = f.localURL {
            Button("Open \(url.absoluteString)") { model.open(f) }.disabled(!state.isUp)
        }
        ForEach(locals) { f in
            Button("Copy \(f.localURL?.absoluteString ?? "localhost:\(f.listenPort)")") { model.copyAddress(f) }
        }
        Divider()
        Button("Edit…") { model.show(.editor(EditorTarget(id: tunnel.id))) }
        if tunnel.shareRelay == nil { Button("Ways to reach \(Wording.shortHost(tunnel.host))…") { model.show(.main(nil)); WaysModel.shared.edit(tunnel) } }
        if tunnel.shareRelay == nil {
            if tunnel.forwards.count == 1, let f = tunnel.forwards.first {
                Button("Edit its forward…") { model.show(.forwardEditor(ForwardTarget(tunnelID: tunnel.id, forwardID: f.id))) }
            } else {
                Menu("Edit a forward") {
                    ForEach(tunnel.forwards) { f in
                        Button(f.label ?? Wording.forwardRoute(f)) { model.show(.forwardEditor(ForwardTarget(tunnelID: tunnel.id, forwardID: f.id))) }
                    }
                }
                Menu("Stop a forward") {
                    ForEach(tunnel.forwards) { f in
                        Button(f.label ?? Wording.forwardRoute(f)) { model.stopForward(tunnel, f) }
                    }
                }
            }
        }
        Button("Copy the command") { model.copyCommand(tunnel.id) }
        Button("Show log") { model.show(.log(tunnel.id)) }
        Menu("Group") {
            ForEach(model.groups, id: \.self) { g in
                Button { model.manager.setGroup(tunnel.id, g) } label: {
                    if tunnel.isIn(group: g) { Label(g, systemImage: "checkmark") } else { Text(g) }
                }
            }
            if !model.groups.isEmpty { Divider() }
            Button("New group…") { model.show(.editor(EditorTarget(id: tunnel.id))) }
            if tunnel.group != nil { Button("No group") { model.manager.setGroup(tunnel.id, nil) } }
        }
        Divider()
        Button("Remove", role: .destructive) { model.remove(tunnel.id) }
    }
}
