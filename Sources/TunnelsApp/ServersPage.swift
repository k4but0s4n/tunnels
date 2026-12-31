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
    @ObservedObject private var hosts = HostsModel.shared

    var body: some View {
        let own = OwnServers.sections(now: model.now, besides: !proxmox.servers.isEmpty), store = proxmox.storage(now: model.now), pve = proxmox.servers.map { ($0, proxmox.sections($0, now: model.now)) }
        let all = own + pve.flatMap(\.1) + [store].compactMap { $0 }
        let filter = health.filter.kept(in: all.map(\.title))
        let shownOwn = own.compactMap { $0.kept(filter) }, shownPve = pve.map { p in (p.0, p.1.compactMap { $0.kept(filter) }) }, shownStore = store?.kept(filter)
        let lines = (shownOwn + shownPve.flatMap(\.1) + [shownStore].compactMap { $0 }).flatMap(\.rows), pick = self.pick(all.flatMap(\.rows), lines, filter.isOn)
        // With a search: the servers over SSH in it, and which containers fit.
        let found = filter.isOn ? lines.map { (line: $0, boxes: filter.found(in: $0.entry)) } : [], onlyBoxes = !found.isEmpty && found.allSatisfy { !$0.boxes.isEmpty }
        // Nodes and machines are servers too; a storage isn't.
        let servers = all.flatMap(\.rows).filter { $0.entry.kind != .storage }
        VStack(spacing: 0) {
            PageBar("Servers", onlyBoxes ? Wording.containersFound(found.reduce(0) { $0 + $1.boxes.count }, on: found.count) : filter.isOn ? "\(lines.count) of \(all.flatMap(\.rows).count) shown" : Wording.serversLine(servers.count, read: servers.filter { $0.entry.states.contains(.on) }.count)) {
                RefreshServers()
                Menu {
                    Button("Over SSH…") { adding = .init() }
                    Button("Proxmox or ESXi…") { proxmox.adding = .init() }
                    Button("From Your Terminal List…") { monitor.picking = true }
                    Divider()
                    Button("Find on Your Network…") { lan.open = true }
                } label: { Tag("New server", .plus) }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.pill(.primary, padding: 14)).fixedSize()
            }
            if proxmox.broken { NoteBar(text: "proxmox.json in Tunnels\u{2019} folder can\u{2019}t be read, so no Proxmox or ESXi server shows. It is left as it is.") { EmptyView() }.padding(.horizontal, 24) }
            if health.servers.isEmpty && proxmox.servers.isEmpty {
                EmptyNote(glyph: .host, title: "How your servers are",
                          text: "Add a server, or a tunnel to one. While something is open to it, you see its disk, memory, load and containers here, and hear about it before a full disk takes a tunnel down.") {
                    Button("New server") { adding = .init() }.buttonStyle(.pill(.primary, 34))
                    Button("From your Terminal list…") { monitor.picking = true }.buttonStyle(.pill(.soft, 34))
                    Button("Find on your network…") { lan.open = true }.buttonStyle(.pill(.soft, 34))
                    Button("New tunnel") { model.show(.editor(EditorTarget())) }.buttonStyle(.pill(.soft, 34))
                    Button("Add Proxmox or ESXi…") { proxmox.adding = .init() }.buttonStyle(.pill(.soft, 34))
                }
            } else {
                ServerSearch(filter: filter, sections: all, matching: lines.count) { choose(found.first { !$0.boxes.isEmpty }.map { ($0.line, $0.boxes) }) }.padding(EdgeInsets(top: 8, leading: 24, bottom: 4, trailing: 12))
                ScrollViewReader { scroll in
                    PageBody(note: filter.isOn ? "" : [health.servers.isEmpty ? "" : Wording.healthNote, proxmox.servers.isEmpty ? "" : Wording.proxmoxNote(Set(proxmox.servers.map(\.kind)))].filter { !$0.isEmpty }.joined(separator: " "), onHover: { HeldRows.shared.on = $0 }) {
                        if filter.isOn, lines.isEmpty {
                            HStack(spacing: 6) {
                                Text("No server fits.").font(.system(size: 13)).foregroundStyle(Tint.dim)
                                LinkButton("Show all") { health.filter = ServerFilter() }
                            }
                            .padding(.horizontal, 4).padding(.top, 14)
                        }
                        ForEach(shownOwn) { s in ServerTable(section: s, selected: pick, first: s.id == shownOwn.first?.id) }
                        if !shownPve.isEmpty { ProxmoxTable(all: shownPve.map { .init(server: $0.0, sections: $0.1) }, storage: shownStore, selected: pick, filtering: filter.isOn, first: shownOwn.isEmpty) }
                    } details: { details(all.flatMap(\.rows).first { $0.id == pick }, filter.isOn) }
                    .onAppear { health.shownAt = Date(); show(health.reveal, scroll, all) }
                    .task(id: Searched(on: filter.isOn, shown: found.compactMap { over($0.line)?.key }, found: found.compactMap { $0.boxes.isEmpty ? nil : over($0.line)?.key })) {
                        // Not for each letter: what containers use costs a server something.
                        try? await Task.sleep(for: .milliseconds(600))
                        guard !Task.isCancelled else { return }
                        health.searched = filter.isOn ? (Set(found.compactMap { over($0.line)?.key }), found.compactMap { $0.boxes.isEmpty ? nil : over($0.line)?.key }) : nil
                    }
                    .onDisappear { health.looking = nil; HeldRows.shared.on = false }
                    .onChange(of: pick, initial: true) { _, k in health.looking = k }
                    .onChange(of: health.reveal) { _, k in show(k, scroll, all) }
                    .onChange(of: all.flatMap(\.rows).map(\.id)) { _, _ in show(health.reveal, scroll, all) }
                }
            }
        }
        .sheet(item: $proxmox.adding) { ProxmoxSheet(draft: $0).foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) }
        .background { Color.clear.sheet(item: $adding) { AddServerSheet(start: $0) { MainNav.shared.show(server: $0) }.foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) } }
        .background { Color.clear.sheet(item: $hosts.serverSheet) { AddServerSheet(start: $0) { MainNav.shared.show(server: $0) }.id($0.id).foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) } }
        .background { Color.clear.sheet(isPresented: $monitor.picking) { MonitorPicker().foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) } }
        .background { Color.clear.sheet(isPresented: $lan.open) { LanSheet().foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) } }
    }

    private struct Searched: Equatable { var on: Bool, shown: [ServerKey], found: [ServerKey] }

    private func over(_ l: ServerLine) -> HealthModel.Server? {
        switch l.what {
        case .own(let s): return s
        case .item: return proxmox.server(l.id, now: model.now)?.server
        }
    }

    /// Return in the search field: the first container that fits.
    private func choose(_ f: (line: ServerLine, boxes: [ServerHealth.Container])?) {
        guard let f, let s = over(f.line), let c = ContainerGroup.of(f.line.entry.boxes, found: f.boxes).first?.list.first else { return }
        switch f.line.what {
        case .own: nav.server = s.key; proxmox.picked = nil
        case .item(let p, let i): proxmox.pick(p, i)
        }
        health.search.fold(s.key, false)
        health.box = .init(server: s.key, id: c.id)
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
        if let c = clicked, let l = shown.first(where: { $0.id == c }) ?? shown.first(where: { proxmox.isRow($0.id, c) }) { return l.id }
        if filtering { return shown.first?.id }
        // It doesn't change by itself under what you read or type.
        if let k = health.looking, Date().timeIntervalSince(health.shownAt) > 15, all.contains(where: { $0.id == k }) { return k }
        let own = all.filter { if case .own = $0.what { return true }; return false }
        return own.first { $0.entry.states.contains(.warns) }?.id ?? own.first?.id ?? proxmox.firstRow.map { $0.item.key($0.server.id) }
    }

    private func show(_ k: ServerKey?, _ scroll: ScrollViewProxy, _ all: [ServerSection]) {
        guard let k, let s = all.first(where: { $0.rows.contains { proxmox.isRow($0.id, k) } }), let l = s.rows.first(where: { proxmox.isRow($0.id, k) }) else { return }
        // A node shows when it is folded, too.
        if s.kind == .storage { health.fold([s.id], true) } else if l.id != s.node?.id { health.unfold(s.id) }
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
    var needsLook: Bool { !entry.states.isDisjoint(with: [.warns, .box]) }
}

/// A table with its title, or the box of a Proxmox node or an ESXi host.
struct ServerSection: Identifiable {
    enum Kind { case servers, node, storage }
    let id: String
    let title: String
    var kind = Kind.servers
    /// The node whose machines these are. It is the box's title.
    var node: ServerLine?
    /// Whether it fits what is typed, and isn't only the title of what does.
    var nodeFits = true
    var lines: [ServerLine]
    var all: Int?

    /// All that can be picked.
    var rows: [ServerLine] { (nodeFits ? [node].compactMap { $0 } : []) + lines }
    var count: String {
        let noun = kind == .node ? "machine" : "server"
        return all.map { kind == .node && lines.isEmpty ? Wording.count($0, noun) : "\(lines.count) of \(Wording.count($0, noun))" } ?? (kind == .node && lines.isEmpty ? "No machines" : Wording.count(lines.count, noun))
    }

    /// With the rows that fit. Nil without any.
    @MainActor func kept(_ f: ServerFilter) -> ServerSection? {
        guard f.isOn else { return self }
        var s = self
        s.lines = lines.filter { f.matches($0.entry) }
        s.all = lines.count
        s.nodeFits = node.map { f.matches($0.entry) } ?? false
        return s.rows.isEmpty ? nil : s
    }
}

@MainActor enum OwnServers {
    /// The servers over SSH, without those that are a row of a Proxmox.
    static func sections(now: Date, besides proxmox: Bool) -> [ServerSection] {
        let health = HealthModel.shared, placed = ProxmoxModel.shared.isPlaced()
        return health.groups.compactMap { g in
            let title = g.title == HostList.noGroup && health.groups.count == 1 ? (proxmox ? "Over SSH" : "All servers") : g.title
            let l = g.servers.filter { !placed($0.key) }.map { ServerLine(id: $0.key, entry: entry($0, title, now: now), what: .own($0)) }
            let id = "ssh " + g.title.lowercased()
            return l.isEmpty ? nil : ServerSection(id: id, title: title, lines: HeldRows.shared.keep(l, id) { $0.id })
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
    /// Its nodes, and the machines of each node.
    func sections(_ s: ProxmoxServer, now: Date) -> [ServerSection] {
        guard let r = states[s.id]?.reading, !r.items.isEmpty else { return [] }
        let nodes = r.all(.node), groups = Dictionary(r.byNode.map { ($0.node, $0.items) }, uniquingKeysWith: +)
        func line(_ i: ProxmoxReading.Item, _ group: String) -> ServerLine { self.line(i, of: s, group, now) }
        // Those that are off come last.
        func lines(_ l: [ProxmoxReading.Item], _ group: String) -> [ServerLine] { HeldRows.shared.keep((l.filter(\.isUp) + l.filter { !$0.isUp }).map { line($0, group) }, "\(s.id) \(group)") { $0.id } }
        let lost = r.byNode.filter { g in !nodes.contains { $0.name == g.node } }.flatMap(\.items)
        return nodes.map { n in ServerSection(id: "\(s.id) on \(n.name)", title: n.name, kind: .node, node: line(n, n.name), lines: lines(groups[n.name] ?? [], n.name)) }
            + (lost.isEmpty ? [] : [ServerSection(id: "\(s.id) machines", title: "Machines", kind: .node, lines: lines(lost, "Machines"))])
    }

    private func line(_ i: ProxmoxReading.Item, of s: ProxmoxServer, _ group: String, _ now: Date) -> ServerLine { ServerLine(id: i.key(s.id), entry: entry(i, of: s, group, now: now), what: .item(s, i)) }

    /// The storage of all of them, in one box.
    func storage(now: Date) -> ServerSection? {
        // Two ESXi hosts with the same datastore: it is one.
        var seen = Set<String>()
        let l = servers.flatMap { s in (states[s.id]?.reading?.all(.storage) ?? []).filter { $0.on == .proxmox || seen.insert($0.id).inserted }.map { line($0, of: s, "Storage", now) } }
        // Folded unless it was opened, so its id says so.
        return l.isEmpty ? nil : ServerSection(id: "storage opened", title: "Storage", kind: .storage, lines: l)
    }

    private func entry(_ i: ProxmoxReading.Item, of s: ProxmoxServer, _ group: String, now: Date) -> ServerFilter.Entry {
        let k = i.key(s.id), over = server(k, now: now), own = placed(k)
        let warns = fresh(s, now: now).contains { $0.id == i.id } && !kinds(book.warnings(k), k, now).isEmpty || over.map { !HealthModel.shared.book.warnings($0.server.key).isEmpty } == true
        var states: Set<ServerFilter.State> = [i.isUp ? .on : .off]
        if warns { states.insert(.warns) }
        if over?.health.containers?.contains(where: \.needsLook) == true { states.insert(.box) }
        let kind: ServerFilter.Kind = switch i.kind { case .node: .node; case .machine: .machine; case .container: .container; case .storage: .storage }
        return .init(name: i.name, also: [i.node, Wording.proxmoxNumber(i), i.kind == .container ? "container" : "", i.system ?? "", s.name] + (own.map(OwnServers.also) ?? []), boxes: over?.health.containers ?? [], group: group, kind: kind, states: states)
    }
}

/// A title that folds its table, and the table.
struct ServerTable: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var health = HealthModel.shared
    let section: ServerSection
    let selected: ServerKey?
    let first: Bool

    var body: some View {
        // What fits always shows.
        let folded = section.all == nil && health.folded.contains(section.id)
        Button { health.fold(section.id) } label: {
            HStack(spacing: 6) {
                GroupTitle(title: section.title, text: section.count, large: !ProxmoxModel.shared.servers.isEmpty)
                if section.all == nil { Icon(folded ? .right : .down, 13).foregroundStyle(Tint.dim) }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(section.all != nil)
        .accessibilityLabel("\(section.title), \(section.count), \(folded ? "folded" : "shown")")
        .padding(.top, first ? 0 : GroupTitle.apart)
        if !folded {
            TableCard(columns: ServersPage.columns) {
                let indent = section.lines.contains { !$0.entry.boxes.isEmpty }
                ForEach(section.lines) { l in if case .own(let s) = l.what { line(l, s, indent).id(l.id) } }
            }
        }
    }

    @ViewBuilder private func line(_ l: ServerLine, _ s: HealthModel.Server, _ indent: Bool) -> some View {
        let pick = { MainNav.shared.server = s.key; ProxmoxModel.shared.picked = nil; health.box = nil }
        ServerRow(server: s, indent: indent, opened: l.entry.boxes.isEmpty ? nil : health.isShown(s.key, l), selected: l.id == selected && health.boxed(s) == nil, toggle: { health.toggle(s.key, l, pick: pick) }, action: pick)
        FoundContainers(line: l, server: s, pick: pick)
    }
}

/// A server's containers under its row when it is opened. While the search is
/// about containers, only those that fit, whether or not it is.
struct FoundContainers: View {
    @ObservedObject private var health = HealthModel.shared
    let line: ServerLine
    let server: HealthModel.Server
    let pick: () -> Void
    var body: some View {
        let all = line.entry.boxes
        if health.isShown(server.key, line), !all.isEmpty {
            ContainerRows(server: server, list: all, found: health.filter.found(in: line.entry)) { c in pick(); health.box = .init(server: server.key, id: c.id) }
        }
    }
}

extension HealthModel {
    /// The arrow of a row: opening it picks the server, so the panel is about
    /// what is looked at. Closing it leaves what is picked, unless that was
    /// one of the containers that go.
    /// What a search found is folded for that search only.
    func toggle(_ k: ServerKey, _ l: ServerLine, pick: () -> Void) {
        let on = !isShown(k, l)
        if on || box?.server == k { pick() }
        if filter.found(in: l.entry).isEmpty { open(k, on) } else { search.fold(k, !on) }
    }

    func isShown(_ k: ServerKey, _ l: ServerLine) -> Bool { filter.found(in: l.entry).isEmpty ? isOpened(k) : !search.isFolded(k) }
}

/// Rows stay where they are while the pointer is over the list, so that a new
/// reading doesn't put another one under a click.
@MainActor final class HeldRows {
    static let shared = HeldRows()
    var on = false
    private var orders: [String: [AnyHashable]] = [:]

    func keep<T, ID: Hashable>(_ l: [T], _ list: String, id: (T) -> ID) -> [T] {
        if on, let old = orders[list] as? [ID] {
            let kept = HeldOrder.keep(l, as: old, id: id)
            orders[list] = kept.map(id)
            return kept
        }
        orders[list] = l.map(id)
        return l
    }
}

/// Reads all now. It turns until they have answered.
struct RefreshServers: View {
    @ObservedObject private var health = HealthModel.shared
    @Environment(\.accessibilityReduceMotion) private var still
    var body: some View {
        Button { health.readAll() } label: {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !health.refreshing || still)) { t in
                Icon(.retry, 16).rotationEffect(.degrees(health.refreshing && !still ? -360 * t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1) : 0))
            }
        }
        .buttonStyle(.round(.ghost, 32)).disabled(health.refreshing)
        .help("Read all now (⌘R)").accessibilityLabel("Read all now").accessibilityValue(health.refreshing ? "reading" : "")
    }
}

/// "Read 8 s ago". A screen reader says it without the seconds.
struct ReadAge: View {
    @EnvironmentObject private var model: AppModel
    let at: Date?
    /// Nothing is open to it, so nothing is wrong when it is old.
    var live = true
    var body: some View {
        if let at {
            Text(Wording.readAgo(at, now: model.now)).font(.system(size: 12)).monospacedDigit()
                .foregroundStyle(live && Wording.isOld(at, now: model.now) ? Tint.amber : Tint.dim)
                .accessibilityLabel(Wording.readAgo(at, now: model.now, spoken: true))
        }
    }
}

/// The field over a page's list, which stays when the list scrolls, with its
/// Filter button.
struct PageSearch<Filters: View>: View {
    @ObservedObject private var nav = MainNav.shared
    let prompt: String
    let help: String
    @Binding var text: String
    /// How many boxes are ticked.
    let count: Int
    let isOn: Bool
    let clear: () -> Void
    /// Return was pressed.
    let choose: () -> Void
    @ViewBuilder let filters: (_ done: @escaping () -> Void) -> Filters
    @State private var open = false
    @FocusState private var typing: Bool

    var body: some View {
        HStack(spacing: 10) {
            Icon(.search, 16).foregroundStyle(Tint.dim)
            TextField("", text: $text, prompt: Text(prompt).foregroundColor(Tint.dim))
                .textFieldStyle(.plain).font(.system(size: 13.5)).focused($typing).onSubmit(choose)
                .help(help).accessibilityLabel(prompt)
                .onExitCommand { text = ""; typing = false }
            if isOn {
                Button(action: clear) { Icon(.close, 14).frame(width: 24, height: 24).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(Tint.dim).help("Show all").accessibilityLabel("Show all")
            } else if !typing { Key("⌘F") }
            Button { open.toggle() } label: { Tag(count > 0 ? "Filter, \(count)" : "Filter", .funnel) }
                .buttonStyle(FilterPill(on: count > 0 || open))
                .accessibilityLabel(count > 0 ? "Filter, \(count) on" : "Filter")
                .popover(isPresented: $open, arrowEdge: .bottom) { filters { open = false } }
        }
        .padding(.leading, 14).padding(.trailing, 6)
        .frame(height: 40)
        .background(Tint.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Tint.edge))
        .onChange(of: nav.searches) { _, _ in typing = true }
        // The window gives its first field the keyboard; the list has it here.
        .onAppear { DispatchQueue.main.async { typing = false } }
    }
}

struct ServerSearch: View {
    @ObservedObject private var health = HealthModel.shared
    let filter: ServerFilter
    let sections: [ServerSection]
    let matching: Int
    let choose: () -> Void

    var body: some View {
        PageSearch(prompt: "Find a server, container or image", help: "By name, address, tag, node, system, container or image", text: $health.filter.text,
                   count: filter.count, isOn: filter.isOn, clear: { health.filter = ServerFilter() }, choose: choose) { done in
            ServerFilterMenu(filter: filter, sections: sections, matching: matching, done: done)
        }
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
                        FilterColumn("How it is", ServerFilter.State.allCases.map { s in (s.title, e.filter { $0.states.contains(s) }.count, filter.states.contains(s), { health.filter.toggle(s) }) }.filter { $0.1 > 0 || $0.2 || $0.0 != ServerFilter.State.box.title })
                        FilterColumn("What it is", ServerFilter.Kind.allCases.map { k in (k.title, e.filter { $0.kind == k }.count, filter.kinds.contains(k), { health.filter.toggle(k) }) }.filter { $0.1 > 0 || $0.2 })
                    }
                    FilterColumn("Group", titles.map { t in (t, e.filter { $0.group.lowercased() == t.lowercased() }.count, filter.has(group: t), { health.filter.toggle(group: t) }) })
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
}

/// Ticked boxes under a title, with how many rows each has.
struct FilterColumn: View {
    typealias Box = (name: String, count: Int, on: Bool, toggle: () -> Void)
    let title: String
    let boxes: [Box]
    init(_ title: String, _ boxes: [Box]) { self.title = title; self.boxes = boxes }

    var body: some View {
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
    /// Room for the arrow, which some row of the table has.
    var indent = false
    /// Nil without containers.
    var opened: Bool?
    let selected: Bool
    var toggle: () -> Void = {}
    let action: () -> Void

    static let arrow: CGFloat = 22

    var body: some View {
        let h = health.fresh(server, now: model.now)
        TableRow(shares: ServersPage.columns.map(\.share), selected: selected, action: action) {
            TwoLines(server.name, under(h), size: 13.5).padding(.leading, indent ? Self.arrow : 0)
            FillCell(percent: h?.disk?.percent, warnOver: HealthBook.diskFull)
            FillCell(percent: h?.memoryPercent)
            LoadCell(load: h?.load)
            ContainersCell(health: h)
        }
        .contextMenu { ServerActions(server: server) }
        .overlay(alignment: .leading) {
            if let opened { ContainersArrow(name: server.name, open: opened, action: toggle).padding(.leading, 6) }
        }
    }

    private func under(_ h: ServerHealth?) -> String {
        guard let h else { return !server.open ? LoginTroubles.shared[server.key]?.short ?? MonitorModel.shared.state(server.host)?.short ?? "Nothing open to it" : health.book[server.key].readAt == nil ? "Asking it…" : "No answer just now" }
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

struct ServerActions: View {
    @EnvironmentObject private var model: AppModel
    let server: HealthModel.Server
    /// Its name in Proxmox, when it is a machine there.
    var machine: String?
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
        ServerEditButtons(host: server.host, machine: machine)
    }
}

/// "Edit…" and "Delete…". A Proxmox machine isn't deleted, only its login here.
struct ServerEditButtons: View {
    let host: HostList.Host
    var machine: String?
    var body: some View {
        Button(machine == nil ? "Edit…" : "Edit its SSH login…") { HostsModel.shared.editInServers(host) }
        Divider()
        Button(machine == nil ? "Delete…" : "Delete its SSH login…", role: .destructive) { HostsModel.shared.askToDelete(server: host, machine: machine) }
    }
}

struct ServerDetails: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var health = HealthModel.shared
    @ObservedObject private var chats = ServerChats.shared
    @ObservedObject private var monitor = MonitorModel.shared
    @ObservedObject private var troubles = LoginTroubles.shared
    let server: HealthModel.Server
    /// Where it runs, when it is a row of a Proxmox.
    var place: (server: ProxmoxServer, item: ProxmoxReading.Item)?

    var body: some View {
        let e = health.book[server.key], now = health.fresh(server, now: model.now)
        let warnings = now == nil ? [] : health.book.warnings(server.key)
        let about = ServerChats.About(key: server.key, host: server.host, health: now ?? e.latest ?? ServerHealth(), kind: place?.item.kind,
                                      trend: health.book.trend(server.key), readAt: now == nil ? e.readAt : nil, name: place?.item.name ?? server.name)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                InfoDot(glyph: warnings.isEmpty ? (now == nil || place != nil ? .host : .check) : .alert, kind: warnings.isEmpty ? (now == nil ? .off : .ok) : .warn, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(server.name).font(.system(size: 16, weight: .bold)).help(server.host.address)
                    Text(status(warnings, now)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(warnings.isEmpty ? (now == nil ? Tint.dim : Tint.green) : Tint.amber)
                    ReadAge(at: e.readAt, live: server.open)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                IconMenu(glyph: .more, label: "More for \(server.name)", size: 30) {
                    ServerActions(server: server, machine: place?.item.name)
                    if let place { Divider(); ProxmoxActions(server: place.server) }
                }
            }
            if let c = chats.chat(about.id) { ServerChatView(chat: c, about: about) } else {
            if let place { ProxmoxPath(server: place.server, item: place.item) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let h = now, warnings.contains(.disk), let d = h.disk { diskBox(d) }
                    if warnings.contains(.container), let t = health.book.troubles(server.key).first { containerBox(t) }
                    if !server.open, !refusedHere { LoginTroubleBox(host: server.host) }
                    if now == nil, !(server.open && advises), let s = monitor.state(server.host) { MonitorNote(host: server.host, state: s) }
                    if let h = now ?? e.latest {
                        if now == nil, !server.open, !monitor.has(server.host) { Note("It is read again when a tunnel or session is open to it.") }
                        WeekBars(title: "Disk", days: health.book.week(server.key, now: model.now), first: e.samples.first?.percent, now: now?.disk?.percent)
                        Rule()
                        facts(h)
                        Rule()
                        if let place, place.item.isUp { TrafficGraph(server: place.server, item: place.item); Rule() }
                        containers(h, now != nil)
                        Rule()
                    } else {
                        if server.open { Note("This server hasn’t said how it is yet. It is asked over the connection that is open.") }
                        else if !monitor.has(server.host) {
                            Note("Its disk, memory and containers show here while a session or a tunnel to it is open, or all the time when you monitor it.")
                            Button { monitor.ask([server.host]) } label: { Tag("Monitor…", .host) }.buttonStyle(.pill(.soft, 30, wide: true))
                        }
                        if !server.open, !advises, troubles[server.key] == nil {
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

    /// The box about its monitoring says that the password was refused.
    private var refusedHere: Bool { if case .listed(.stopped)? = monitor.state(server.host) { return true }; return false }

    /// The box about its monitoring says what to do, and has the buttons.
    private var advises: Bool { if case .listed(let why)? = monitor.state(server.host) { return why.advice != nil }; return false }

    private func status(_ w: [HealthBook.Kind], _ h: ServerHealth?) -> String {
        guard let h else { return server.open ? "Not read yet" : troubles[server.key]?.short ?? monitor.state(server.host)?.short ?? "Nothing open to it" }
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
            if now { VStack(alignment: .leading, spacing: 0) { ForEach(Wording.engines(h).filter { h.refused?.contains($0.engine) != true }, id: \.engine) { e in Fact(e.engine.title, e.text, lines: 2) } } }
            ForEach(h.refused ?? [], id: \.self) { Note(Wording.refused($0), size: 12.5) }
        }
    }

    private func facts(_ h: ServerHealth) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let i = place?.item { Fact("CPU", i.cpuLine) }
            Fact("Memory", Wording.memoryLine(h) ?? "Not known")
            Fact("Load", Wording.loadLine(h) ?? "Not known")
            Fact("System", Wording.systemLine(h) ?? "Not known")
            Fact("Updates", h.restartNeeded.map { $0 ? "Restart needed" : "No restart needed" } ?? "Not known")
            if let place {
                StartedFact(server: place.server, item: place.item)
                AddressFact(server: place.server, item: place.item)
                if place.item.kind == .node {
                    let own = ProxmoxModel.shared.states[place.server.id]?.reading?.byNode.first { $0.node == place.item.name }?.items ?? []
                    Fact("Machines", own.isEmpty ? "None" : own.map(\.name).joined(separator: ", "), lines: 3)
                }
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
        let days = now.map { n in Array(self.days.dropLast()) + [max(n, self.days.last.flatMap { $0 } ?? 0)] } ?? self.days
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
