import SwiftUI
import TunnelsCore

/// How the servers are: a table for each group, and the picked one's details.
struct ServersPage: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var nav = MainNav.shared
    @ObservedObject private var health = HealthModel.shared
    @ObservedObject private var proxmox = ProxmoxModel.shared
    @ObservedObject private var lan = LanModel.shared

    static let columns: [(name: String, share: CGFloat)] = [("Server", 28.5), ("Disk", 17.4), ("Memory", 17.4), ("Load", 14), ("Containers", 22.7)]

    @State private var adding: AddServerSheet.Start?
    @ObservedObject private var monitor = MonitorModel.shared

    var body: some View {
        let own = OwnServers.sections(now: model.now), pve = proxmox.servers.map { ($0, proxmox.sections($0, now: model.now)) }
        let all = own + pve.flatMap(\.1)
        let filter = health.filter.kept(in: all.map(\.title))
        let shownOwn = own.compactMap { $0.kept(filter) }, shownPve = pve.map { p in (p.0, p.1.compactMap { $0.kept(filter) }) }
        let lines = (shownOwn + shownPve.flatMap(\.1)).flatMap(\.lines), pick = self.pick(all.flatMap(\.lines), lines, filter.isOn)
        // Nodes and machines are servers too; a storage isn't.
        let servers = all.flatMap(\.lines).filter { $0.entry.kind != .storage }
        VStack(spacing: 0) {
            PageBar("Servers", filter.isOn ? "\(lines.count) of \(all.flatMap(\.lines).count) shown" : Wording.serversLine(servers.count, read: servers.filter { $0.entry.states.contains(.on) }.count)) {
                Menu {
                    Button("Over SSH…") { adding = .init() }
                    Button("Proxmox…") { proxmox.adding = .init() }
                    Button("From Your Terminal List…") { monitor.picking = true }
                    Divider()
                    Button("Find on Your Network…") { lan.open = true }
                } label: { Tag("New server", .plus) }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.pill(.primary, padding: 14)).fixedSize()
            }
            if proxmox.broken { NoteBar(text: "proxmox.json in Tunnels\u{2019} folder can\u{2019}t be read, so no Proxmox server shows. It is left as it is.") { EmptyView() }.padding(.horizontal, 24) }
            if health.servers.isEmpty && proxmox.servers.isEmpty {
                EmptyNote(glyph: .host, title: "How your servers are",
                          text: "Add a server, or a tunnel to one. While something is open to it, you see its disk, memory, load and containers here, and hear about it before a full disk takes a tunnel down.") {
                    Button("New server") { adding = .init() }.buttonStyle(.pill(.primary, 34))
                    Button("From your Terminal list…") { monitor.picking = true }.buttonStyle(.pill(.soft, 34))
                    Button("Find on your network…") { lan.open = true }.buttonStyle(.pill(.soft, 34))
                    Button("New tunnel") { model.show(.editor(EditorTarget())) }.buttonStyle(.pill(.soft, 34))
                    Button("Add Proxmox…") { proxmox.adding = .init() }.buttonStyle(.pill(.soft, 34))
                }
            } else {
                ServerSearch(filter: filter, sections: all, matching: lines.count).padding(EdgeInsets(top: 8, leading: 24, bottom: 4, trailing: 12))
                ScrollViewReader { scroll in
                    PageBody(note: filter.isOn ? "" : [health.servers.isEmpty ? "" : Wording.healthNote, proxmox.servers.isEmpty ? "" : Wording.proxmoxNote].filter { !$0.isEmpty }.joined(separator: " ")) {
                        if filter.isOn, lines.isEmpty {
                            HStack(spacing: 6) {
                                Text("No server fits.").font(.system(size: 13)).foregroundStyle(Tint.dim)
                                LinkButton("Show all") { health.filter = ServerFilter() }
                            }
                            .padding(.horizontal, 4).padding(.top, 14)
                        }
                        ForEach(shownOwn) { s in ServerTable(section: s, selected: pick, first: s.id == shownOwn.first?.id) }
                        ForEach(shownPve, id: \.0.id) { ProxmoxTable(server: $0.0, sections: $0.1, selected: pick, filtering: filter.isOn, first: shownOwn.isEmpty ? shownPve.first { !$0.1.isEmpty }?.1.first?.id : nil) }
                    } details: { details(all.flatMap(\.lines).first { $0.id == pick }, filter.isOn) }
                    .onAppear { show(health.reveal, scroll, all) }
                    .onChange(of: health.reveal) { _, k in show(k, scroll, all) }
                    .onChange(of: health.servers) { _, _ in show(health.reveal, scroll, all) }
                }
            }
        }
        .sheet(item: $proxmox.adding) { ProxmoxSheet(draft: $0).foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) }
        .background { Color.clear.sheet(item: $adding) { AddServerSheet(start: $0) { MainNav.shared.show(server: $0) }.foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) } }
        .background { Color.clear.sheet(isPresented: $monitor.picking) { MonitorPicker().foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) } }
        .background { Color.clear.sheet(isPresented: $lan.open) { LanSheet().foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) } }
    }

    @ViewBuilder private func details(_ l: ServerLine?, _ filtering: Bool) -> some View {
        if !filtering, let p = proxmox.servers.first(where: { $0.id == proxmox.picked }), proxmox.item(p) == nil {
            ProxmoxDetails(server: p).id(p.id)
        } else if let l {
            switch l.what {
            case .own(let s): ServerPanel(server: s)
            case .item(let p, let i): ProxmoxRowDetails(server: p, item: i)
            }
        } else if !filtering, let p = proxmox.servers.first { ProxmoxDetails(server: p).id(p.id) }
    }

    /// The row whose details show: the one you clicked, as long as it is
    /// there; else one that needs a look, else the first.
    private func pick(_ all: [ServerLine], _ shown: [ServerLine], _ filtering: Bool) -> ServerKey? {
        var clicked: ServerKey?
        if let p = proxmox.servers.first(where: { $0.id == proxmox.picked }) {
            guard let i = proxmox.item(p) else { return filtering ? shown.first?.id : nil }
            clicked = i.key(p.id)
        } else { clicked = nav.server }
        if let c = clicked, shown.contains(where: { $0.id == c }) { return c }
        if filtering { return shown.first?.id }
        let own = all.filter { if case .own = $0.what { return true }; return false }
        return own.first { $0.entry.states.contains(.warns) }?.id ?? own.first?.id ?? proxmox.firstRow.map { $0.item.key($0.server.id) }
    }

    private func show(_ k: ServerKey?, _ scroll: ScrollViewProxy, _ all: [ServerSection]) {
        guard let k, let s = all.first(where: { $0.lines.contains { $0.id == k || proxmox.inside[$0.id] == k } }),
              let l = s.lines.first(where: { $0.id == k || proxmox.inside[$0.id] == k }) else { return }
        health.unfold(s.id)
        health.reveal = nil
        DispatchQueue.main.async { scroll.scrollTo(l.id, anchor: .center) }
    }
}

// MARK: - The rows, as the filter sees them

struct ServerLine: Identifiable {
    enum What { case own(HealthModel.Server), item(ProxmoxServer, ProxmoxReading.Item) }
    let id: ServerKey
    let entry: ServerFilter.Entry
    let what: What
    /// How many machines run on a node.
    var machines: Int?
}

/// A table with its title.
struct ServerSection: Identifiable {
    let id: String
    let title: String
    let noun: String
    /// ", Home lab" when there is more than one Proxmox.
    var more = ""
    var lines: [ServerLine]
    var all: Int?

    var count: String { (all.map { "\(lines.count) of \($0)" } ?? (noun == "storage" ? "\(lines.count)" : Wording.count(lines.count, noun))) + more }

    /// With the rows that fit. Nil without any.
    @MainActor func kept(_ f: ServerFilter) -> ServerSection? {
        guard f.isOn else { return self }
        var s = self
        s.lines = lines.filter { f.matches($0.entry) }
        s.all = lines.count
        return s.lines.isEmpty ? nil : s
    }
}

@MainActor enum OwnServers {
    /// The servers over SSH, without those that are a row of a Proxmox.
    static func sections(now: Date) -> [ServerSection] {
        let health = HealthModel.shared, inside = Set(ProxmoxModel.shared.inside.values)
        return health.groups.compactMap { g in
            let title = g.title == HostList.noGroup && health.groups.count == 1 ? "All servers" : g.title
            let l = g.servers.filter { !inside.contains($0.key) }.map { ServerLine(id: $0.key, entry: entry($0, title, now: now), what: .own($0)) }
            return l.isEmpty ? nil : ServerSection(id: "ssh " + g.title.lowercased(), title: title, noun: "server", lines: l)
        }
    }

    static func entry(_ s: HealthModel.Server, _ group: String, now: Date) -> ServerFilter.Entry {
        let health = HealthModel.shared, h = health.fresh(s, now: now)
        var states: Set<ServerFilter.State> = [h == nil ? .unread : .on]
        if h != nil, !health.book.warnings(s.key).isEmpty { states.insert(.warns) }
        if h?.containers?.contains(where: \.needsLook) == true { states.insert(.box) }
        return .init(name: s.name, also: also(s) + [h?.system ?? health.book[s.key].latest?.system].compactMap { $0 }, boxes: h?.containers ?? [], group: group, kind: .server, states: states)
    }

    static func also(_ s: HealthModel.Server) -> [String] { [s.host.address, s.host.name] + s.host.tags }
}

extension ProxmoxModel {
    /// Its nodes, the machines of each node, and its storage.
    func sections(_ s: ProxmoxServer, now: Date) -> [ServerSection] {
        guard let r = states[s.id]?.reading, !r.items.isEmpty else { return [] }
        let groups = r.byNode, many = servers.count > 1 ? ", \(s.name)" : ""
        func section(_ id: String, _ title: String, _ noun: String, _ more: String, _ items: [ProxmoxReading.Item]) -> ServerSection? {
            items.isEmpty ? nil : ServerSection(id: "\(s.id) \(id)", title: title, noun: noun, more: more, lines: items.map { i in
                ServerLine(id: i.key(s.id), entry: entry(i, of: s, title, now: now), what: .item(s, i),
                           machines: i.kind == .node ? groups.first { $0.node == i.name }?.items.filter(\.isUp).count ?? 0 : nil)
            })
        }
        return ([section("nodes", s.name, "node", "", r.all(.node))] + groups.map { section("on " + $0.node, $0.node.isEmpty ? "Machines" : "On \($0.node)", "server", many, $0.items) }
            + [section("storage", "Storage", "storage", many, r.all(.storage))]).compactMap { $0 }
    }

    private func entry(_ i: ProxmoxReading.Item, of s: ProxmoxServer, _ group: String, now: Date) -> ServerFilter.Entry {
        let k = i.key(s.id), over = server(k, now: now)
        let warns = fresh(s, now: now).contains { $0.id == i.id } && !kinds(book.warnings(k), k, now).isEmpty || over.map { !HealthModel.shared.book.warnings($0.server.key).isEmpty } == true
        var states: Set<ServerFilter.State> = [i.isUp ? .on : .off]
        if warns { states.insert(.warns) }
        if over?.health.containers?.contains(where: \.needsLook) == true { states.insert(.box) }
        let kind: ServerFilter.Kind = switch i.kind { case .node: .node; case .machine: .machine; case .container: .container; case .storage: .storage }
        return .init(name: i.name, also: [i.node, Wording.proxmoxKind(i), i.system ?? "", s.name] + (over.map { OwnServers.also($0.server) } ?? []), boxes: over?.health.containers ?? [], group: group, kind: kind, states: states)
    }
}

/// A title that folds its table, and the table.
struct ServerTable: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var health = HealthModel.shared
    @ObservedObject private var proxmox = ProxmoxModel.shared
    let section: ServerSection
    let selected: ServerKey?
    let first: Bool

    var body: some View {
        // What fits always shows.
        let folded = section.all == nil && health.folded.contains(section.id)
        Button { health.fold(section.id) } label: {
            HStack(spacing: 6) {
                GroupTitle(title: section.title, text: section.count)
                if section.all == nil { Icon(folded ? .right : .down, 13).foregroundStyle(Tint.dim) }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(section.all != nil)
        .accessibilityLabel("\(section.title), \(section.count), \(folded ? "folded" : "shown")")
        .padding(.top, first ? 0 : GroupTitle.apart)
        if !folded {
            TableCard(columns: section.lines.first?.entry.kind == .storage ? ProxmoxTable.storage : ServersPage.columns) {
                let indent = section.lines.contains { !$0.entry.boxes.isEmpty }
                ForEach(section.lines) { l in line(l, indent).id(l.id) }
            }
        }
    }

    @ViewBuilder private func line(_ l: ServerLine, _ indent: Bool) -> some View {
        switch l.what {
        case .own(let s): row(l, s, nil, indent) { MainNav.shared.server = s.key; proxmox.picked = nil; health.box = nil }
        case .item(let p, let i):
            if let s = proxmox.server(l.id, now: app.now) { row(l, s.server, i.name, indent) { proxmox.pick(p, i) } }
            else { ProxmoxItemRow(server: p, item: i, machines: l.machines, indent: indent, selected: l.id == selected) }
        }
    }

    /// A server's row, and its containers when it is opened, or when the
    /// search field is about one of them.
    @ViewBuilder private func row(_ l: ServerLine, _ s: HealthModel.Server, _ name: String?, _ indent: Bool, _ pick: @escaping () -> Void) -> some View {
        let opened = health.isOpened(s.key), found = opened ? [] : health.filter.found(in: l.entry), shown = opened ? l.entry.boxes : found
        ServerRow(server: s, name: name, machines: l.machines, indent: indent, opened: l.entry.boxes.isEmpty ? nil : opened,
                  selected: l.id == selected && health.boxed(s) == nil, action: pick)
        if !shown.isEmpty {
            ContainerRows(server: s, list: shown, filtered: !found.isEmpty && found.count < l.entry.boxes.count) { c in pick(); health.box = .init(server: s.key, id: c.id) }
        }
    }
}

/// The field over the list, which stays when the list scrolls.
struct ServerSearch: View {
    @ObservedObject private var health = HealthModel.shared
    @ObservedObject private var nav = MainNav.shared
    let filter: ServerFilter
    let sections: [ServerSection]
    let matching: Int
    @State private var open = false
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 10) {
            Icon(.search, 16).foregroundStyle(Tint.dim)
            TextField("", text: $health.filter.text, prompt: Text("Find a server, container or image").foregroundColor(Tint.dim))
                .textFieldStyle(.plain).font(.system(size: 13.5)).focused($typing)
                .help("By name, address, tag, node, system, container or image").accessibilityLabel("Find a server, container or image")
                .onExitCommand { health.filter.text = ""; typing = false }
            if filter.isOn {
                Button { health.filter = ServerFilter() } label: { Icon(.close, 14).frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(Tint.dim).help("Show all").accessibilityLabel("Show all")
            } else if !typing { Key("⌘F") }
            Button { open.toggle() } label: { Tag(filter.count > 0 ? "Filter, \(filter.count)" : "Filter", .funnel) }
                .buttonStyle(FilterPill(on: filter.count > 0 || open))
                .accessibilityLabel(filter.count > 0 ? "Filter, \(filter.count) on" : "Filter")
                .popover(isPresented: $open, arrowEdge: .bottom) { ServerFilterMenu(filter: filter, sections: sections, matching: matching) { open = false } }
        }
        .padding(.leading, 14).padding(.trailing, 6)
        .frame(height: 40)
        .background(Tint.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Tint.edge))
        .onChange(of: nav.searches) { _, _ in typing = true }
    }
}

struct ServerFilterMenu: View {
    @ObservedObject private var health = HealthModel.shared
    let filter: ServerFilter
    let sections: [ServerSection]
    let matching: Int
    let done: () -> Void

    var body: some View {
        let e = sections.flatMap(\.lines).map(\.entry)
        // Two Proxmox may each have a table of the same name.
        let titles = sections.map(\.title).reduce(into: [String]()) { l, t in if !l.contains(where: { $0.lowercased() == t.lowercased() }) { l.append(t) } }
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        column("How it is", ServerFilter.State.allCases.map { s in (s.title, e.filter { $0.states.contains(s) }.count, filter.states.contains(s), { health.filter.toggle(s) }) }.filter { $0.1 > 0 || $0.2 || $0.0 != ServerFilter.State.box.title })
                        column("What it is", ServerFilter.Kind.allCases.map { k in (k.title, e.filter { $0.kind == k }.count, filter.kinds.contains(k), { health.filter.toggle(k) }) }.filter { $0.1 > 0 || $0.2 })
                    }
                    column("Group", titles.map { t in (t, e.filter { $0.group.lowercased() == t.lowercased() }.count, filter.has(group: t), { health.filter.toggle(group: t) }) })
                }
            }
            .frame(maxHeight: 380).fixedSize(horizontal: false, vertical: true)
            Rule().padding(.top, 10).padding(.bottom, 8)
            HStack(spacing: 8) {
                Text(filter.isOn ? "\(matching) of \(e.count)" : "All \(e.count)").font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.leading, 6)
                Spacer()
                if filter.count > 0 { LinkButton("Clear") { health.filter = ServerFilter(text: health.filter.text) } }
                Button("Done", action: done).buttonStyle(.pill(.soft, 28)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(EdgeInsets(top: 14, leading: 12, bottom: 10, trailing: 12))
        .frame(width: 440)
    }

    private func column(_ title: String, _ boxes: [(name: String, count: Int, on: Bool, toggle: () -> Void)]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tint.dim).padding(.horizontal, 6).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            ForEach(boxes, id: \.name) { b in
                Toggle(isOn: Binding(get: { b.on }, set: { _ in b.toggle() })) {
                    HStack(spacing: 4) {
                        Text(b.name).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text("\(b.count)").font(.system(size: 12)).foregroundStyle(Tint.dim)
                    }
                    .contentShape(Rectangle())
                }
                .toggleStyle(.checkbox).tint(Tint.blue).padding(.horizontal, 6).frame(height: 28)
                .accessibilityLabel("\(b.name), \(b.count)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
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
    /// Room for the arrow, which some row of the table has.
    var indent = false
    /// Nil without containers.
    var opened: Bool?
    let selected: Bool
    let action: () -> Void

    static let arrow: CGFloat = 22

    var body: some View {
        let h = health.fresh(server, now: model.now)
        TableRow(shares: ServersPage.columns.map(\.share), selected: selected, action: action) {
            TwoLines(name ?? server.name, under(h), size: 13.5).padding(.leading, indent ? Self.arrow : 0)
            FillCell(percent: h?.disk?.percent, warnOver: HealthBook.diskFull)
            FillCell(percent: h?.memoryPercent)
            LoadCell(load: h?.load)
            if let machines, (h?.containers ?? []).isEmpty { MachinesCell(count: machines) } else { ContainersCell(health: h) }
        }
        .contextMenu { ServerActions(server: server) }
        .overlay(alignment: .leading) {
            if let opened { ContainersArrow(name: name ?? server.name, open: opened) { health.open(server.key, !opened) }.padding(.leading, 6) }
        }
    }

    private func under(_ h: ServerHealth?) -> String {
        guard let h else { return !server.open ? MonitorModel.shared.state(server.host)?.short ?? "Nothing open to it" : health.book[server.key].readAt == nil ? "Asking it…" : "No answer just now" }
        return h.restartNeeded == true ? "Restart needed" : Wording.upFor(h) ?? ""
    }
}

/// "6 running", and "1 needs a look" under it.
struct ContainersCell: View {
    let health: ServerHealth?
    var body: some View {
        if let h = health {
            let c = Wording.containersCell(h), why = Wording.engines(h).filter { h.refused?.contains($0.engine) == true || h.silent?.contains($0.engine) == true }.map { "\($0.engine.title): \($0.text)" }.joined(separator: "\n")
            let parts = c.line.split(separator: ",", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            VStack(alignment: .leading, spacing: 1) {
                if let l = c.look {
                    Text(c.line).font(.system(size: 13)).foregroundStyle(Tint.text)
                    ViewThatFits(in: .horizontal) { Text(l); Text(c.short ?? l) }.font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.amber)
                } else {
                    // On two lines where one is too short.
                    ViewThatFits(in: .horizontal) {
                        Text(c.line)
                        VStack(alignment: .leading, spacing: 1) { ForEach(parts, id: \.self) { Text($0) } }
                    }
                    .font(.system(size: 13)).foregroundStyle((h.containers ?? []).isEmpty ? Tint.dim : Tint.text)
                }
            }
            .lineLimit(1).help(why.isEmpty ? Wording.containerCounts(h.containers ?? []) + (c.look.map { ", " + $0 } ?? "") : why)
        } else { Text("Not read").font(.system(size: 13)).foregroundStyle(Tint.dim).lineLimit(1) }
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
        MonitorButtons(list: [server.host])
        Divider()
        Button("Copy its address") { model.copy(server.host.address, toast: "Copied \(server.host.address)") }
    }
}

struct ServerDetails: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var health = HealthModel.shared
    @ObservedObject private var chats = ServerChats.shared
    @ObservedObject private var monitor = MonitorModel.shared
    let server: HealthModel.Server
    /// Where it runs, when it is a row of a Proxmox.
    var place: (server: ProxmoxServer, item: ProxmoxReading.Item)?

    var body: some View {
        let e = health.book[server.key], now = health.fresh(server, now: model.now)
        let warnings = now == nil ? [] : health.book.warnings(server.key)
        let about = ServerChats.About(key: server.key, host: server.host, health: now ?? e.latest ?? ServerHealth(), kind: place?.item.kind,
                                      trend: health.book.trend(server.key), readAt: now == nil ? e.readAt : nil)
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
            if let c = chats.chat(about.id) { ServerChatView(chat: c, about: about) } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let h = now, warnings.contains(.disk), let d = h.disk { diskBox(d) }
                    if warnings.contains(.container), let t = health.book.troubles(server.key).first { containerBox(t) }
                    if now == nil, let s = monitor.state(server.host) { MonitorNote(host: server.host, state: s) }
                    if let h = now ?? e.latest {
                        if now == nil, let at = e.readAt { Note("Read \(Wording.ago(at, now: model.now))." + (monitor.has(server.host) ? "" : " It is read again when a tunnel or session is open to it.")) }
                        WeekBars(title: "Disk", days: health.book.week(server.key, now: model.now), first: e.samples.first?.percent, now: now?.disk?.percent)
                        Rule()
                        facts(h)
                        Rule()
                        containers(h, now != nil)
                        Rule()
                    } else {
                        if server.open { Note("This server hasn’t said how it is yet. It is asked over the connection that is open.") }
                        else if !monitor.has(server.host) {
                            Note("Its disk, memory and containers show here while a session or a tunnel to it is open, or all the time when you monitor it.")
                            Button { monitor.ask([server.host]) } label: { Tag("Monitor…", .host) }.buttonStyle(.pill(.soft, 30, wide: true))
                        }
                        if !server.open {
                            Button { TerminalModel.shared.open(server.host); MainNav.shared.go(.session) } label: { Tag("Connect in Terminal", .terminal) }
                                .buttonStyle(.pill(.primary, 30)).help("One login")
                        }
                        Rule()
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Notify me when").font(.system(size: 12.5, weight: .semibold))
                        SwitchLine(title: "Its disk is over \(HealthBook.diskFull)%", on: health.tells(.disk, server.key))
                        SwitchLine(title: "A container has a problem", on: health.tells(.container, server.key))
                        SwitchLine(title: "It needs a restart after updates", on: health.tells(.restart, server.key))
                        Note("Only tells you. Tunnels never restarts a server.", size: 12)
                    }
                }
            }
            .scrollIndicators(.never)
            HStack(spacing: 8) {
                Button { TerminalModel.shared.open(server.host); MainNav.shared.go(.session) } label: { Tag("Terminal", .terminal) }
                    .help(server.open ? "Over the connection that is open: no new login" : "One login")
                Button { TerminalModel.shared.showFiles(server.host) } label: { Tag("Files", .files) }
                AskAboutServer(about: about)
            }
            .buttonStyle(.pill(padding: 14))
            }
        }
        .detailsPanel()
    }

    private func status(_ w: [HealthBook.Kind], _ h: ServerHealth?) -> String {
        guard let h else { return server.open ? "Not read yet" : monitor.state(server.host)?.short ?? "Nothing open to it" }
        switch w.first {
        case .disk: return "Disk almost full"
        case .container: return health.book.troubles(server.key).first?.unhealthy == true ? "A container is unhealthy" : "A container keeps restarting"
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
            Note("Opens Terminal, with a command that only reads at the prompt. You press Return.", size: 12, color: Tint.text)
        }
    }

    private func containerBox(_ t: HealthBook.Trouble) -> some View {
        InfoBox {
            (Text(t.name).bold() + Text(t.unhealthy ? " fails its own health check. Its log may say why." : " starts and stops again. Its log says why.")).font(.system(size: 13)).lineSpacing(3.5).fixedSize(horizontal: false, vertical: true)
            if let c = health.fresh(server, now: model.now)?.containers?.first(where: { $0.name == t.name && $0.needsLook }) {
                HStack(spacing: 8) {
                    if let l = c.logCommand { Button { model.openTyping(l, on: server.host, asking: Wording.AI.containerQuestion(c)) } label: { Tag("See its log", .log) }.buttonStyle(.pill(.primary, 28)) }
                    Button("Details") { health.box = .init(server: server.key, id: c.id) }.buttonStyle(.pill(.soft, 28))
                }
                .padding(.top, 2)
                if c.logCommand != nil { Note("Opens Terminal with a command that only reads. You press Return.", size: 12, color: Tint.text) }
            }
        }
    }

    /// How many, and a line for each engine.
    private func containers(_ h: ServerHealth, _ now: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Containers").font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 8)
                Text(Wording.containersCell(h).line).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(1)
            }
            // Kept from before: only names and states.
            if now { VStack(alignment: .leading, spacing: 0) { ForEach(Wording.engines(h), id: \.engine) { e in Fact(e.engine.title, e.text, lines: 2) } } }
        }
    }

    private func facts(_ h: ServerHealth) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Fact("Memory", Wording.memoryLine(h) ?? "Not known")
            Fact("Load", Wording.loadLine(h) ?? "Not known")
            Fact("System", Wording.systemLine(h) ?? "Not known")
            Fact("Updates", h.restartNeeded.map { $0 ? "Restart needed" : "No restart needed" } ?? "Not known")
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
