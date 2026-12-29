import SwiftUI
import TunnelsCore

/// How the servers are: a table for each group, and the picked one's details.
struct ServersPage: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var nav = MainNav.shared
    @ObservedObject private var health = HealthModel.shared
    @ObservedObject private var proxmox = ProxmoxModel.shared

    static let columns: [(name: String, share: CGFloat)] = [("Server", 28.5), ("Disk", 17.4), ("Memory", 17.4), ("Load", 14), ("Containers", 22.7)]

    /// Without those that are a row of a Proxmox.
    private var own: [HealthModel.Server] { let inside = Set(proxmox.inside.values); return health.servers.filter { !inside.contains($0.key) } }
    private var picked: HealthModel.Server? {
        own.first { $0.key == nav.server } ?? own.first { !health.book.warnings($0.key).isEmpty } ?? own.first
    }

    var body: some View {
        let own = self.own, groups = health.groups.map { g in (title: g.title, servers: g.servers.filter { own.contains($0) }) }.filter { !$0.servers.isEmpty }
        let read = own.filter { health.fresh($0, now: model.now) != nil }.count
        // Nodes and machines are servers too; a storage isn't.
        let inside = proxmox.servers.flatMap { proxmox.states[$0.id]?.reading?.items ?? [] }.filter { $0.kind != .storage }.count
        let insideRead = proxmox.servers.flatMap { proxmox.fresh($0, now: model.now) }.filter { $0.kind != .storage && $0.isUp }.count
        VStack(spacing: 0) {
            PageBar("Servers", Wording.serversLine(own.count + inside, read: read + insideRead)) {
                Menu {
                    Button("Over SSH…") { model.show(.main(.terminal)); HostsModel.shared.newHost() }
                    Button("Proxmox…") { proxmox.adding = .init() }
                } label: { Tag("New server", .plus) }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.pill(.primary, padding: 14)).fixedSize()
            }
            if proxmox.broken { NoteBar(text: "proxmox.json in Tunnels\u{2019} folder can\u{2019}t be read, so no Proxmox server shows. It is left as it is.") { EmptyView() }.padding(.horizontal, 24) }
            if health.servers.isEmpty && proxmox.servers.isEmpty {
                EmptyNote(glyph: .host, title: "How your servers are",
                          text: "Add a server, or a tunnel to one. While something is open to it, you see its disk, memory, load and containers here, and hear about it before a full disk takes a tunnel down.") {
                    Button("New server") { model.show(.main(.terminal)); HostsModel.shared.newHost() }.buttonStyle(.pill(.primary, 34))
                    Button("New tunnel") { model.show(.editor(EditorTarget())) }.buttonStyle(.pill(.soft, 34))
                    Button("Add Proxmox…") { proxmox.adding = .init() }.buttonStyle(.pill(.soft, 34))
                }
            } else {
                PageBody(note: [health.servers.isEmpty ? "" : Wording.healthNote, proxmox.servers.isEmpty ? "" : Wording.proxmoxNote].filter { !$0.isEmpty }.joined(separator: " ")) {
                    ForEach(groups, id: \.title) { g in
                        GroupTitle(title: g.title == HostList.noGroup && groups.count == 1 ? "All servers" : g.title,
                                   text: "\(g.servers.count) server\(g.servers.count == 1 ? "" : "s")")
                            .padding(.top, g.title == groups.first?.title ? 0 : GroupTitle.apart)
                        TableCard(columns: Self.columns) { ForEach(g.servers) { row($0) } }
                    }
                    ForEach(proxmox.servers) { ProxmoxTable(server: $0) }
                } details: {
                    if let p = proxmox.servers.first(where: { $0.id == proxmox.picked }) {
                        if let i = proxmox.item(p) { ProxmoxRowDetails(server: p, item: i) } else { ProxmoxDetails(server: p).id(p.id) }
                    } else if let s = picked { ServerDetails(server: s).id(s.key) }
                    else if let f = proxmox.firstRow { ProxmoxRowDetails(server: f.server, item: f.item) }
                    else if let p = proxmox.servers.first { ProxmoxDetails(server: p).id(p.id) }
                }
            }
        }
        .sheet(item: $proxmox.adding) { ProxmoxSheet(draft: $0).foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) }
    }

    private func row(_ s: HealthModel.Server) -> some View {
        ServerRow(server: s, selected: proxmox.picked == nil && s.key == picked?.key) { nav.server = s.key; proxmox.picked = nil }
    }
}

/// A server's row, from what it says over SSH.
struct ServerRow: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var health = HealthModel.shared
    let server: HealthModel.Server
    /// Proxmox's name for it, when it is a row there, and what runs on a node.
    var name: String?
    var machines: Int?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        let h = health.fresh(server, now: model.now), loops = health.book.loops(server.key)
        TableRow(shares: ServersPage.columns.map(\.share), selected: selected, action: action) {
            TwoLines(name ?? server.name, under(h), size: 13.5)
            FillCell(percent: h?.disk?.percent, warnOver: HealthBook.diskFull)
            FillCell(percent: h?.memoryPercent)
            LoadCell(load: h?.load)
            if let machines, loops.isEmpty, (h?.containers ?? []).isEmpty { MachinesCell(count: machines) } else { Text(h.map { Wording.containersLine($0, loops: loops) } ?? "Not read")
                .font(.system(size: h != nil && !loops.isEmpty ? 12.5 : 13, weight: h != nil && !loops.isEmpty ? .semibold : .regular))
                .foregroundStyle(h == nil ? Tint.dim : !loops.isEmpty ? Tint.amber : (h?.containers ?? []).isEmpty ? Tint.dim : Tint.text)
                .lineLimit(1) }
        }
        .contextMenu { ServerActions(server: server) }
    }

    private func under(_ h: ServerHealth?) -> String {
        guard let h else { return !server.open ? "Nothing open to it" : health.book[server.key].readAt == nil ? "Asking it…" : "No answer just now" }
        return h.restartNeeded == true ? "Restart needed" : Wording.upFor(h) ?? ""
    }
}

/// What runs on a Proxmox node, under Containers.
struct MachinesCell: View {
    let count: Int
    var body: some View {
        Text(count == 0 ? "No machines" : Wording.count(count, "machine")).font(.system(size: 13)).foregroundStyle(count == 0 ? Tint.dim : Tint.text).lineLimit(1)
            .help("Machines that run on this node")
    }
}

struct LoadCell: View {
    let load: Double?
    var body: some View { Text(load.map { String(format: "%.1f", $0) } ?? "–").font(.system(size: 13)).monospacedDigit().foregroundStyle(load == nil ? Tint.dim : Tint.text) }
}

/// "91% full" over its bar, or "Not read".
struct FillCell: View {
    let percent: Int?
    var warnOver: Int?
    var body: some View {
        if let percent {
            let warn = warnOver.map { percent > $0 } ?? false
            VStack(alignment: .leading, spacing: 5) {
                Text("\(percent)%" + (warn ? " full" : "")).font(.system(size: 12.5, weight: warn ? .semibold : .medium)).monospacedDigit()
                    .foregroundStyle(warn ? Tint.amber : Tint.text)
                FillBar(percent: percent, warn: warn)
            }
            .frame(maxWidth: 92)
        } else {
            Text("Not read").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
        }
    }
}

private struct ServerActions: View {
    @EnvironmentObject private var model: AppModel
    let server: HealthModel.Server
    var body: some View {
        Button("Open a terminal") { model.show(.main(nil)); TerminalModel.shared.open(server.host); MainNav.shared.go(.session) }
        Button("Files") { TerminalModel.shared.showFiles(server.host) }
        if let t = server.host.tunnel(in: model.tunnels) {
            Button("What's on this server…") { model.show(.ports(t.id)) }
            Button("Show its tunnel") { model.reveal(t) }
        }
        Divider()
        Button("Copy its address") { model.copy(server.host.address, toast: "Copied \(server.host.address)") }
    }
}

struct ServerDetails: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var health = HealthModel.shared
    let server: HealthModel.Server
    /// Where it runs, when it is a row of a Proxmox.
    var place: (server: ProxmoxServer, item: ProxmoxReading.Item)?

    var body: some View {
        let e = health.book[server.key], now = health.fresh(server, now: model.now)
        let warnings = now == nil ? [] : health.book.warnings(server.key)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                InfoDot(glyph: warnings.isEmpty ? (now == nil ? .host : .check) : .alert, kind: warnings.isEmpty ? (now == nil ? .off : .ok) : .warn, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(server.name).font(.system(size: 16, weight: .bold)).help(server.host.address)
                    Text(status(warnings, now)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(warnings.isEmpty ? (now == nil ? Tint.dim : Tint.green) : Tint.amber)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                IconMenu(glyph: .more, label: "More for \(server.name)", size: 30) {
                    ServerActions(server: server)
                    if let place { Divider(); ProxmoxActions(server: place.server) }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let h = now, warnings.contains(.disk), let d = h.disk { diskBox(d) }
                    if warnings.contains(.container), let c = health.book.loops(server.key).first { containerBox(c) }
                    if let h = now ?? e.latest {
                        if now == nil, let at = e.readAt { Note("Read \(Wording.ago(at, now: model.now)). It is read again when a tunnel or session is open to it.") }
                        WeekBars(title: "Disk", days: health.book.week(server.key, now: model.now), first: e.samples.first?.percent, now: now?.disk?.percent)
                        Rule()
                        facts(h)
                        Rule()
                    } else {
                        Note(server.open ? "This server hasn’t said how it is yet. It is asked over the connection that is open." : "Open a tunnel or a session to it, and its disk, memory and containers show here. Tunnels never logs in just to look.")
                        Rule()
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Tell me when").font(.system(size: 12.5, weight: .semibold))
                        SwitchLine(title: "Disk is over \(HealthBook.diskFull)%", on: health.tells(.disk, server.key))
                        SwitchLine(title: "A container keeps restarting", on: health.tells(.container, server.key))
                        SwitchLine(title: "A restart is needed", on: health.tells(.restart, server.key))
                    }
                }
            }
            .scrollIndicators(.never)
            HStack(spacing: 8) {
                Button { TerminalModel.shared.open(server.host); MainNav.shared.go(.session) } label: { Tag("Terminal", .terminal) }
                    .help(server.open ? "Over the connection that is open: no new login" : "One login")
                Button { TerminalModel.shared.showFiles(server.host) } label: { Tag("Files", .files) }
                AskAboutServer(host: server.host, health: now ?? e.latest ?? ServerHealth())
            }
            .buttonStyle(.pill(padding: 14))
        }
        .detailsPanel()
    }

    private func status(_ w: [HealthBook.Kind], _ h: ServerHealth?) -> String {
        guard let h else { return server.open ? "Not read yet" : "Nothing open to it" }
        switch w.first {
        case .disk: return "Disk almost full"
        case .container: return "A container keeps restarting"
        default: return h.restartNeeded == true ? "Restart needed" : "All well"
        }
    }

    private func diskBox(_ d: ServerHealth.Disk) -> some View {
        InfoBox {
            (Text("\(Wording.gigabytes(d.freeKB)) left of \(Wording.gigabytes(d.totalKB))\(d.mount == "/" ? "" : " on \(SafeText.line(d.mount, limit: 40))").").bold()
                + Text(" " + Wording.diskTrend(health.book.trend(server.key))))
                .font(.system(size: 13)).lineSpacing(3.5).fixedSize(horizontal: false, vertical: true)
            Button { model.openTyping(ServerHealth.spaceCommand(d), on: server.host, asking: Wording.AI.diskQuestion(d, trend: health.book.trend(server.key), user: server.host.server.user)) } label: { Tag("See what takes space", .enter) }
                .buttonStyle(.pill(.primary, 28)).padding(.top, 2)
            Note("Puts a command that only reads at the prompt. You press Return.", size: 12, color: Tint.text)
        }
    }

    private func containerBox(_ name: String) -> some View {
        InfoBox {
            (Text(name).bold() + Text(" starts and stops again. Its log says why.")).font(.system(size: 13)).lineSpacing(3.5).fixedSize(horizontal: false, vertical: true)
            if let c = ServerHealth.logCommand(name) {
                Button { model.openTyping(c, on: server.host, asking: Wording.AI.containerQuestion(name)) } label: { Tag("See its log", .enter) }.buttonStyle(.pill(.primary, 28)).padding(.top, 2)
                Note("Puts a command that only reads at the prompt. You press Return.", size: 12, color: Tint.text)
            }
        }
    }

    private func facts(_ h: ServerHealth) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Fact("Memory", Wording.memoryLine(h) ?? "Not known")
            Fact("Load", Wording.loadLine(h) ?? "Not known")
            Fact("System", Wording.systemLine(h) ?? "Not known")
            Fact("Updates", h.restartNeeded.map { $0 ? "Restart needed" : "No restart needed" } ?? "Not known")
            Fact("Containers", (h.containers ?? []).isEmpty ? "None" : (h.containers ?? []).map(\.name).joined(separator: ", "), lines: 3)
            if let place {
                if place.item.kind == .node {
                    let own = ProxmoxModel.shared.states[place.server.id]?.reading?.byNode.first { $0.node == place.item.name }?.items ?? []
                    Fact("Machines", own.isEmpty ? "None" : own.map(\.name).joined(separator: ", "), lines: 3)
                }
                Fact("Runs as", Wording.proxmoxKind(place.item))
            }
        }
    }
}

/// "Ask", for any server: a session with a command that only looks at the
/// prompt, and the question beside it. Only once an AI is connected, and not
/// for a host that no AI may read.
struct AskAboutServer: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var ai = AIModel.shared
    @ObservedObject private var hosts = HostsModel.shared
    let host: HostList.Host
    let health: ServerHealth
    var body: some View {
        if ai.settings.canUseTerminal, !host.neverAI(hosts.hosts) {
            Button { model.openTyping(ServerHealth.lookCommand(health), on: host, asking: Wording.AI.serverQuestion(health)) } label: { Tag(Wording.AI.ask, .spark) }
                .help("Asks how \(host.name) is doing. Puts a command that only reads at the prompt. You press Return.")
        }
    }
}

/// The last seven days of a disk or a memory, a bar for each.
struct WeekBars: View {
    let title: String
    let days: [Int?]
    /// Where it began, more exactly than the first day's highest.
    let first: Int?
    /// What it is now: the bars have one reading an hour.
    var now: Int?
    /// A disk that is nearly full is amber. Memory isn't: a full one is well used.
    var warns = true

    var body: some View {
        let days = now.map { n in Array(days.dropLast()) + [max(n, days.last.flatMap { $0 } ?? 0)] } ?? self.days
        let known = days.compactMap { $0 }
        if let a = known.first, let b = now ?? known.last {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("\(title), last 7 days").font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                    Text(known.count == 1 ? "\(b)%" : "\(first ?? a)% → \(b)%").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Tint.dim)
                }
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(days.indices, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(days[i].map { warns && $0 > HealthBook.diskFull ? Tint.warnBar : Tint.okBar } ?? Tint.line)
                            .frame(height: days[i].map { max(4, CGFloat($0) * 0.52) } ?? 4)
                    }
                }
                .frame(height: 48, alignment: .bottom)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(title), last 7 days: from \(a)% to \(b)%")
        }
    }
}

/// In the menu: the servers that need a look.
struct HealthBox: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var health = HealthModel.shared
    @ObservedObject private var proxmox = ProxmoxModel.shared

    var body: some View {
        if let w = health.menu(now: model.now) {
            InfoBox {
                HStack(spacing: 8) {
                    Icon(.host, 16).foregroundStyle(Tint.amber)
                    Text(w.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                }
                if !w.body.isEmpty { Note(w.body, color: Tint.text) }
                HStack(spacing: 8) {
                    Button("Open") { if let s = w.servers.first { MainNav.shared.show(server: s) }; model.show(.main(.health)) }.buttonStyle(.pill(.primary, 26))
                    Button("Remind me tomorrow") { health.remindTomorrow(w.servers) }.buttonStyle(.pill(.soft, 26))
                }
            }
        }
    }
}
