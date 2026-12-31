import SwiftUI
import TunnelsCore

/// The Proxmox servers and ESXi hosts on the Servers page, as one: a box for
/// each node or host, whose rows are its machines, then all their storage.
struct ProxmoxTable: View {
    struct Part: Identifiable { let server: ProxmoxServer, sections: [ServerSection]; var id: UUID { server.id } }
    @ObservedObject private var model = ProxmoxModel.shared
    @ObservedObject private var health = HealthModel.shared
    let all: [Part]
    let storage: ServerSection?
    let selected: ServerKey?
    /// While filtering, only what fits shows.
    let filtering: Bool
    /// The page's first, close to the search field.
    let first: Bool
    @State private var size = ProxmoxColumns.wide

    var body: some View {
        let nodes = all.flatMap(\.sections).map(\.id), folded = nodes.allSatisfy(health.folded.contains)
        // While filtering, nothing is left of those that don't fit.
        if !filtering || !nodes.isEmpty || storage != nil {
            HStack(spacing: 8) {
                GroupTitle(title: "Virtualization", text: count, large: true)
                Spacer(minLength: 0)
                if !filtering, !nodes.isEmpty { LinkButton(folded ? "Open all" : "Fold all") { health.fold(nodes, !folded) }.help(folded ? "Show the machines of all hosts" : "Show only the hosts") }
            }
            .padding(.top, first ? 0 : GroupTitle.apart)
            if !nodes.isEmpty { ProxmoxColumns.Titles(size: size).padding(.vertical, -2).onGeometryChange(for: ProxmoxColumns.self) { .fitting($0.size.width) } action: { size = $0 } }
            ForEach(all) { p in
                let st = model.states[p.server.id]
                // An ESXi host that shows as offline says why in its details.
                let off = p.server.kind == .esxi && st?.reading?.all(.node).first?.isUp == false
                if !filtering, (st?.problem != nil && !off) || st?.reading?.items.isEmpty != false { status(p.server, st) }
                ForEach(p.sections) { ProxmoxNode(section: $0, server: p.server, selected: selected, size: size) }
            }
            if let storage { ProxmoxStorage(section: storage, selected: selected) }
        }
    }

    private var count: String {
        let read = all.compactMap { model.states[$0.id]?.reading }
        if filtering { return "\(all.flatMap(\.sections).flatMap(\.rows).count + (storage?.lines.count ?? 0)) of \(read.reduce(0) { $0 + $1.items.count }) shown" }
        if read.isEmpty { return all.contains { model.states[$0.id]?.problem == nil } ? "asking\u{2026}" : "not read" }
        return Wording.count(read.reduce(0) { $0 + $1.all(.node).count }, "host") + ", " + Wording.count(read.reduce(0) { $0 + $1.all(.machine, .container).count }, "machine")
    }

    private func status(_ server: ProxmoxServer, _ st: ProxmoxModel.State?) -> some View {
        Button { model.pick(server, nil) } label: {
            HStack(spacing: 12) {
                InfoDot(glyph: st?.problem == nil ? .retry : .alert, kind: st?.problem == nil ? .off : .warn)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 7) {
                        Text(server.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tint.text).lineLimit(1)
                        ProxmoxBadge(kind: server.kind)
                    }
                    Text(st?.problem.map { Wording.proxmox($0, server.kind) } ?? "\(server.host):\(server.port)").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
        }
        .buttonStyle(.plain).whiteCard()
    }
}

/// "ESXi", beside a name.
struct ProxmoxBadge: View {
    let kind: ProxmoxServer.Kind
    var body: some View {
        Text(kind.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Tint.dim).fixedSize()
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(Tint.card, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Tint.switchOff))
    }
}

/// The columns that nodes and machines share, by how much room there is.
enum ProxmoxColumns {
    case wide, medium, narrow
    static func fitting(_ w: CGFloat) -> Self { w >= 600 ? .wide : w >= 470 ? .medium : .narrow }

    var gap: CGFloat { self == .wide ? 12 : 8 }
    /// Only the dot when it is narrow.
    var state: CGFloat { switch self { case .wide: 92; case .medium: 84; case .narrow: 10 } }
    var cpu: CGFloat { switch self { case .wide: 88; case .medium: 44; case .narrow: 36 } }
    var memory: CGFloat { switch self { case .wide: 104; case .medium: 78; case .narrow: 50 } }
    var disk: CGFloat { switch self { case .wide: 104; case .medium: 78; case .narrow: 36 } }

    struct Titles: View {
        let size: ProxmoxColumns
        var body: some View {
            HStack(spacing: size.gap) {
                Text("Name").frame(maxWidth: .infinity, alignment: .leading)
                Text(size == .narrow ? "" : "State").frame(width: size.state, alignment: .leading)
                Text("CPU").frame(width: size.cpu, alignment: .leading)
                Text("Memory").frame(width: size.memory, alignment: .leading)
                Text("Disk").frame(width: size.disk, alignment: .leading)
            }
            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim).lineLimit(1)
            .padding(.horizontal, 14).frame(height: 20).accessibilityHidden(true)
        }
    }

    /// The cells beside a name, for a node (bold) or a machine.
    struct Cells: View {
        let size: ProxmoxColumns
        let item: ProxmoxReading.Item
        /// What it says over SSH, when it is read.
        let inside: ServerHealth?
        var bold = false

        var body: some View {
            let h = inside ?? item.health, on = item.isUp, disk = h.disk?.percent, off = item.kind == .node && !on
            HStack(spacing: 7) {
                Circle().fill(on ? Tint.okBar : off ? Tint.warnBar : .clear).overlay(Circle().strokeBorder(on || off ? .clear : Tint.switchOff, lineWidth: 2)).frame(width: 8, height: 8)
                if size != .narrow { text(Wording.proxmoxStatus(item), off ? Tint.amber : on ? Tint.text : Tint.dim, strong: off) }
            }
            .frame(width: size.state, alignment: .leading)
            number(on ? item.cpu : nil).frame(width: size.cpu, alignment: .leading)
            fill(on ? h.memoryPercent : nil, warn: false).frame(width: size.memory, alignment: .leading)
            fill(on ? disk : nil, warn: (disk ?? 0) > HealthBook.diskFull).frame(width: size.disk, alignment: .leading)
        }

        private func text(_ s: String, _ c: Color, strong: Bool = false) -> some View {
            Text(s).font(.system(size: 12.5, weight: bold || strong ? .semibold : .regular)).monospacedDigit().foregroundStyle(c).lineLimit(1)
        }
        private func number(_ p: Int?, warn: Bool = false) -> some View { text(p.map { "\($0)%" } ?? "–", p == nil ? Tint.dim : warn ? Tint.amber : Tint.text, strong: warn) }
        @ViewBuilder private func fill(_ p: Int?, warn: Bool) -> some View {
            if let p, size != .narrow {
                HStack(spacing: 8) { number(p, warn: warn).frame(minWidth: 30, alignment: .leading).fixedSize(); FillBar(percent: p, warn: warn) }
            } else { number(p, warn: warn) }
        }
    }

    /// The same, read aloud.
    static func spoken(_ i: ProxmoxReading.Item, _ inside: ServerHealth?) -> [String] {
        let h = inside ?? i.health
        return [Wording.proxmoxStatus(i)] + (i.isUp ? [i.cpu.map { "CPU \($0)%" }, h.memoryPercent.map { "Memory \($0)%" }, h.disk.map { "Disk \($0.percent)%" + ($0.percent > HealthBook.diskFull ? ", almost full" : "") }].compactMap { $0 } : [])
    }
}

/// A box whose title bar is the node, with its machines.
private struct ProxmoxNode: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = ProxmoxModel.shared
    @ObservedObject private var health = HealthModel.shared
    let section: ServerSection
    let server: ProxmoxServer
    let selected: ServerKey?
    let size: ProxmoxColumns
    private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var body: some View {
        // What fits always shows.
        let folded = section.all == nil && health.folded.contains(section.id)
        VStack(spacing: 0) {
            bar(folded)
            if !folded {
                if let n = section.node, let own = model.server(n.id, now: app.now)?.server, !n.entry.boxes.isEmpty, case .item(let p, let i) = n.what {
                    Rectangle().fill(Tint.edge).frame(height: 1)
                    nodeBoxes(n, own) { model.pick(p, i) }
                }
                ForEach(section.lines) { l in
                    Rectangle().fill(l.id == section.lines.first?.id ? Tint.edge : Tint.line).frame(height: 1)
                    if case .item(let p, let i) = l.what { ProxmoxMachine(line: l, server: p, item: i, selected: selected, size: size).id(l.id) }
                }
            }
        }
        .background(Tint.card, in: Self.shape).clipShape(Self.shape).overlay(Self.shape.strokeBorder(Tint.edge).allowsHitTesting(false))
        .accessibilityElement(children: .contain).accessibilityLabel(section.title)
    }

    @ViewBuilder private func bar(_ folded: Bool) -> some View {
        let looks = section.lines.filter(\.needsLook).count
        if let n = section.node, case .item(let p, let i) = n.what {
            let inside = model.server(n.id, now: app.now)?.health, picked = n.id == selected && health.box == nil
            let under = [server.kind == .proxmox && server.name != i.name ? server.name : nil, section.count, folded && looks > 0 ? nil : i.isUp ? i.uptime.map { "up \(Wording.duration($0))" } : nil].compactMap { $0 }.joined(separator: ", ")
            Button { model.pick(p, i) } label: {
                HStack(spacing: size.gap) {
                    title(i.name, under, folded ? looks : 0).frame(maxWidth: .infinity, alignment: .leading)
                    ProxmoxColumns.Cells(size: size, item: i, inside: inside, bold: true)
                }
                .padding(EdgeInsets(top: 0, leading: 35, bottom: 0, trailing: 14)).frame(height: 52)
                .background(picked ? Tint.selected : Tint.side, in: Rectangle()).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(i.name)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(([i.name, "\(server.kind.title) \(server.kind.host)", under, folded && looks > 0 ? Self.look(looks) : ""].filter { !$0.isEmpty } + ProxmoxColumns.spoken(i, inside)).joined(separator: ", "))
            .accessibilityAddTraits(picked ? [.isButton, .isSelected, .isHeader] : [.isButton, .isHeader]).accessibilityAction { model.pick(p, i) }
            .overlay(alignment: .leading) { arrow(folded) }
            .id(n.id)
        } else {
            Button { health.fold(section.id) } label: {
                title(section.title, section.count, folded ? looks : 0).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(EdgeInsets(top: 0, leading: 35, bottom: 0, trailing: 14)).frame(height: 52).background(Tint.side, in: Rectangle()).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(section.all != nil).accessibilityAddTraits(.isHeader)
            .overlay(alignment: .leading) { arrow(folded) }
        }
    }

    private static func look(_ n: Int) -> String { n == 1 ? "1 needs a look" : "\(n) need a look" }

    private func title(_ name: String, _ under: String, _ looks: Int) -> some View {
        HStack(spacing: 9) {
            if size != .narrow { Icon(.host, 17).foregroundStyle(section.node == nil ? Tint.dim : Tint.blueText) }
            // Where the badge would cut the name, the line below says what it is.
            ViewThatFits(in: .horizontal) {
                if size != .narrow { words(name, under, looks, badge: true) }
                words(name, "\(server.kind.title), \(under)", looks, badge: false)
            }
            .lineLimit(1)
        }
    }

    private func words(_ name: String, _ under: String, _ looks: Int, badge: Bool) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 7) {
                Text(name).font(.system(size: 14.5, weight: .bold)).foregroundStyle(Tint.text)
                if badge { ProxmoxBadge(kind: server.kind) }
            }
            Group {
                if looks > 0 {
                    ViewThatFits(in: .horizontal) {
                        (Text(under + ", ").foregroundStyle(Tint.dim) + Text(Self.look(looks)).foregroundStyle(Tint.amber).fontWeight(.semibold)).font(.system(size: 12))
                        Text(Self.look(looks)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.amber)
                    }
                } else { Text(under).font(.system(size: 12)).foregroundStyle(Tint.dim) }
            }
            // Only the name and the badge decide whether both fit.
            .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Folds the box, whatever is picked.
    @ViewBuilder private func arrow(_ folded: Bool) -> some View {
        if section.all == nil {
            Button { health.fold(section.id) } label: { Icon(folded ? .right : .down, 14, weight: 2.4).frame(width: 28, height: 52).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(Tint.text).padding(.leading, 5)
                .help(folded ? "Show its machines" : "Hide its machines")
                .accessibilityLabel("Machines of \(section.title)").accessibilityValue(folded ? "hidden" : "shown")
        }
    }

    /// Containers that run on the node itself.
    @ViewBuilder private func nodeBoxes(_ n: ServerLine, _ own: HealthModel.Server, _ pick: @escaping () -> Void) -> some View {
        let opened = health.isShown(own.key, n)
        Button { health.toggle(own.key, n, pick: pick) } label: {
            HStack(spacing: 7) {
                Icon(opened ? .down : .right, 13, weight: 2.2).foregroundStyle(Tint.dim)
                Text((Wording.proxmoxBoxes(n.entry.boxes) ?? "") + " on the node itself").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                if let l = Wording.containersToLookAt(n.entry.boxes) { Text(l.text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.amber) }
                Spacer(minLength: 0)
            }
            .lineLimit(1).padding(.leading, size == .narrow ? 14 : 33).padding(.trailing, 14).frame(height: 34).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityValue(opened ? "shown" : "hidden")
        FoundContainers(line: n, server: own, pick: pick)
    }
}

/// A machine's row, and its containers under it.
private struct ProxmoxMachine: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = ProxmoxModel.shared
    @ObservedObject private var health = HealthModel.shared
    @ObservedObject private var monitor = MonitorModel.shared
    let line: ServerLine
    let server: ProxmoxServer
    let item: ProxmoxReading.Item
    let selected: ServerKey?
    let size: ProxmoxColumns

    var body: some View {
        let own = model.server(line.id, now: app.now), placed = own?.server ?? model.placed(line.id), boxes = line.entry.boxes
        let picked = line.id == selected && own.flatMap { health.boxed($0.server) } == nil, indent: CGFloat = size == .narrow ? 12 : 33
        let looks = Wording.containersToLookAt(boxes), look = looks?.text, under = under(boxes, own == nil ? placed : nil)
        Button { model.pick(server, item) } label: {
            HStack(spacing: size.gap) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(.system(size: 13, weight: .medium)).foregroundStyle(item.isUp ? Tint.text : Tint.dim)
                    if let looks {
                        // The number of containers gives way, not the problem.
                        ViewThatFits(in: .horizontal) {
                            words(under, looks.text)
                            words(Wording.proxmoxNumber(item), looks.text)
                            words(Wording.proxmoxNumber(item), looks.short)
                            Text(looks.short).fontWeight(.semibold).foregroundStyle(Tint.amber)
                        }
                        .font(.system(size: 12))
                    } else { Text(under).font(.system(size: 12)).foregroundStyle(Tint.dim) }
                }
                .lineLimit(1).padding(.leading, 20).frame(maxWidth: .infinity, alignment: .leading)
                ProxmoxColumns.Cells(size: size, item: item, inside: own?.health)
            }
            .padding(EdgeInsets(top: 0, leading: indent, bottom: 0, trailing: 14)).frame(height: 44)
            .background(picked ? Tint.selected : .clear, in: Rectangle()).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(item.name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([item.name, under, look].compactMap { $0 } + ProxmoxColumns.spoken(item, own?.health)).joined(separator: ", "))
        .accessibilityAddTraits(picked ? [.isButton, .isSelected] : .isButton).accessibilityAction { model.pick(server, item) }
        .contextMenu { if let placed { ServerActions(server: placed, machine: item.name) } }
        .overlay(alignment: .leading) {
            if let s = own?.server, !boxes.isEmpty {
                ContainersArrow(name: item.name, open: health.isShown(s.key, line)) { health.toggle(s.key, line) { model.pick(server, item) } }.padding(.leading, indent - 6)
            }
        }
        if let s = own?.server { FoundContainers(line: line, server: s) { model.pick(server, item) } }
    }

    private func words(_ a: String, _ look: String) -> Text { Text(a + ", ").foregroundStyle(Tint.dim) + Text(look).fontWeight(.semibold).foregroundStyle(Tint.amber) }

    /// "VM 106, 6 Docker containers", or how far reading it over SSH is.
    private func under(_ boxes: [ServerHealth.Container], _ unread: HealthModel.Server?) -> String {
        let state = size == .narrow && !item.isUp ? Wording.proxmoxStatus(item) : nil
        return [state, Wording.proxmoxNumber(item), Wording.proxmoxBoxes(boxes), unread.flatMap(why)].compactMap { $0 }.joined(separator: ", ")
    }

    private func why(_ s: HealthModel.Server) -> String? {
        switch monitor.state(s.host) {
        case .waiting?: return "waiting to connect"
        case .stopped?: return "monitoring stopped"
        case .connecting?: return "reading over SSH…"
        case .up?: return health.book[s.key].readAt == nil ? "reading over SSH…" : "no answer over SSH"
        case .listed(let r)? where !s.open && r.advice != nil: return r.short.prefix(1).lowercased() + r.short.dropFirst()
        case .listed?, nil: return s.open ? (health.book[s.key].readAt == nil ? "reading over SSH…" : "no answer over SSH") : nil
        }
    }
}

/// One box for all storage, folded until it is opened.
private struct ProxmoxStorage: View {
    @ObservedObject private var health = HealthModel.shared
    @ObservedObject private var model = ProxmoxModel.shared
    let section: ServerSection
    let selected: ServerKey?
    static let columns: [(name: String, share: CGFloat)] = [("Storage", 28.5), ("Disk", 17.4), ("Used", 31.4), ("State", 22.7)]
    private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var body: some View {
        let open = section.all != nil || health.folded.contains(section.id)
        let items = section.lines.compactMap { l -> ProxmoxReading.Item? in if case .item(_, let i) = l.what { return i }; return nil }
        let full = items.contains { ($0.diskPercent ?? 0) > HealthBook.diskFull }
        VStack(spacing: 0) {
            Button { health.fold(section.id) } label: {
                HStack(spacing: 9) {
                    Icon(open ? .down : .right, 14, weight: 2.4).foregroundStyle(Tint.text)
                    Icon(.disk, 16).foregroundStyle(Tint.text)
                    Text("Storage").font(.system(size: 14, weight: .bold)).foregroundStyle(Tint.text)
                    Spacer(minLength: 0)
                    Text(Wording.proxmoxStorage(items)).font(.system(size: 12.5, weight: full ? .semibold : .regular)).foregroundStyle(full ? Tint.amber : Tint.dim)
                }
                .lineLimit(1).padding(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 14)).frame(height: 42).contentShape(Rectangle())
            }
            .buttonStyle(.plain).disabled(section.all != nil).accessibilityAddTraits(.isHeader).accessibilityValue(open ? "shown" : "hidden")
            if open {
                Rectangle().fill(Tint.edge).frame(height: 1)
                Columns(shares: Self.columns.map(\.share)) {
                    ForEach(Self.columns.indices, id: \.self) { i in Text(Self.columns[i].name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim).lineLimit(1) }
                }
                .padding(.vertical, 7).accessibilityHidden(true)
                ForEach(section.lines) { l in if case .item(let p, let i) = l.what { row(p, i, l.id == selected).id(l.id) } }
            }
        }
        .background(Tint.card, in: Self.shape).clipShape(Self.shape).overlay(Self.shape.strokeBorder(Tint.edge).allowsHitTesting(false))
    }

    private func row(_ p: ProxmoxServer, _ item: ProxmoxReading.Item, _ selected: Bool) -> some View {
        let h = item.health
        return TableRow(shares: Self.columns.map(\.share), selected: selected, action: { model.pick(p, item) }) {
            TwoLines(item.name, Wording.proxmoxUnder(item), size: 13, sub: 12, weight: .medium)
            FillCell(percent: h.disk?.percent, warnOver: HealthBook.diskFull)
            Text(h.disk.map { "\(Wording.gigabytes($0.usedKB)) of \(Wording.gigabytes($0.totalKB))" } ?? "Not read").font(.system(size: 13)).foregroundStyle(h.disk == nil ? Tint.dim : Tint.text).lineLimit(1)
            Text(Wording.proxmoxStatus(item)).font(.system(size: 13)).foregroundStyle(item.isUp ? Tint.text : Tint.dim).lineLimit(1)
        }
    }
}

/// "Proxmox › pve › VM 102" or "ESXi › esxi-1 › VM", under a name in the panel.
struct ProxmoxPath: View {
    @ObservedObject private var model = ProxmoxModel.shared
    let server: ProxmoxServer
    let item: ProxmoxReading.Item
    var body: some View {
        HStack(spacing: 2) {
            link(server.kind == .proxmox && model.servers.filter { $0.kind == .proxmox }.count > 1 ? server.name : server.kind.title, help: "The connection to \(server.name)") { model.pick(server, nil) }
            if item.kind != .node, !item.node.isEmpty {
                next
                if let n = model.states[server.id]?.reading?.all(.node).first(where: { $0.name == item.node }) { link(n.name, help: "The \(server.kind.host) \(n.name)") { model.pick(server, n) } }
                else { Text(item.node).padding(4) }
            }
            next
            Text(Wording.proxmoxNumber(item)).padding(4).fixedSize()
        }
        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.text).lineLimit(1).padding(.horizontal, -4).padding(.vertical, -4)
    }
    private var next: some View { Icon(.right, 11).foregroundStyle(Tint.dim).accessibilityHidden(true) }
    private func link(_ s: String, help: String, _ go: @escaping () -> Void) -> some View { LinkButton(s, action: go).lineLimit(1).help(help) }
}

extension ProxmoxReading.Item {
    /// "3%, on 4 cores"
    var cpuLine: String {
        let s = [isUp ? cpu.map { "\($0)%" } : nil, cores.map { Wording.count($0, "core") }].compactMap { $0 }.joined(separator: ", on ")
        return s.isEmpty ? "Not known" : s
    }
}

/// The panel for a row: the server's own when it is read over SSH.
struct ProxmoxRowDetails: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = ProxmoxModel.shared
    let server: ProxmoxServer
    let item: ProxmoxReading.Item
    var body: some View {
        if let s = model.server(item.key(server.id), now: app.now) { ServerPanel(server: s.server, place: (server, item)) }
        else { ProxmoxItemDetails(server: server, item: item).id(item.key(server.id)) }
    }
}

/// The whole Proxmox server's own menu.
struct ProxmoxActions: View {
    @ObservedObject private var model = ProxmoxModel.shared
    let server: ProxmoxServer
    var body: some View {
        Button("\(server.kind.title) connection and agents…") { model.pick(server, nil) }
        Button("Read \(server.kind.title) now") { model.read(server) }.disabled(model.states[server.id]?.busy == true)
        Button("Change the connection…") { model.adding = .init(old: server) }
        Button("Remove \(server.name)…", role: .destructive) { model.askToRemove(server) }
    }
}

/// The picked node, machine or storage.
struct ProxmoxItemDetails: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = ProxmoxModel.shared
    let server: ProxmoxServer
    let item: ProxmoxReading.Item
    @ObservedObject private var chats = ServerChats.shared
    /// The person's own Terminal host of the same name.
    @State private var host: HostList.Host?
    @State private var looked = false
    @ObservedObject private var hosts = HostsModel.shared
    @ObservedObject private var monitor = MonitorModel.shared
    @State private var adding: AddServerSheet.Start?

    var body: some View {
        let key = item.key(server.id), e = model.book[key], h = item.health
        let w = model.book.warnings(key)
        let about = ServerChats.About(key: key, host: host, item: item, health: h, kind: item.kind, trend: model.book.trend(key),
                                      readAt: model.fresh(server, now: app.now).isEmpty ? model.states[server.id]?.readAt : nil, name: item.name)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                InfoDot(glyph: !w.isEmpty ? .alert : item.kind == .storage ? .disk : .host, kind: !w.isEmpty ? .warn : item.isUp ? .ok : .off, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(.system(size: 16, weight: .bold)).help(item.name)
                    Text(Wording.proxmoxState(item, w)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(!w.isEmpty ? Tint.amber : item.isUp ? Tint.green : Tint.dim)
                    ReadAge(at: model.states[server.id]?.readAt)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                IconMenu(glyph: .more, label: "More for \(item.name)", size: 30) {
                    if let host { MonitorButtons(list: [host]); ServerEditButtons(host: host, machine: item.name); Divider() }
                    ProxmoxActions(server: server)
                }
            }
            if let c = chats.chat(about.id) { ServerChatView(chat: c, about: about) } else {
            ProxmoxPath(server: server, item: item)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if w.contains(.offline) {
                        InfoBox { Note(server.kind == .esxi ? "\(model.states[server.id]?.problem.map { Wording.proxmox($0, .esxi) } ?? "Your Mac can\u{2019}t reach this host.") How its machines are isn\u{2019}t known." : "Proxmox says this node doesn\u{2019}t answer. Its machines show as they were last known.", size: 13, color: Tint.text) }
                    }
                    if w.contains(.disk), let d = h.disk { diskBox(d, key) }
                    if let host, !HealthModel.shared.isOpen(ServerKey(host: host.server.host, port: host.server.port)) { LoginTroubleBox(host: host) }
                    if model.fresh(server, now: app.now).isEmpty { Note("\(server.name) can\u{2019}t be read now.") }
                    facts(h)
                    Rule()
                    if h.disk != nil || h.memoryPercent != nil {
                        let memory = model.book.weekIsMemory(key)
                        WeekBars(title: memory ? "Memory" : "Disk", days: model.book.week(key, now: app.now), first: e.samples.first?.percent, now: memory ? h.memoryPercent : h.disk?.percent, warns: !memory)
                        Rule()
                    }
                    if item.kind != .storage, item.isUp { TrafficGraph(server: server, item: item); Rule() }
                    if item.kind == .machine || item.kind == .container, item.isUp { containers; Rule() }
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Notify me when").font(.system(size: 12.5, weight: .semibold))
                        if item.kind != .machine || h.disk != nil { SwitchLine(title: "\(item.kind == .storage ? "It" : "Its disk") is over \(HealthBook.diskFull)%", on: model.tells(.disk, key)) }
                        if item.kind == .node { SwitchLine(title: server.kind == .esxi ? "Your Mac can\u{2019}t reach it" : "It is offline", on: model.tells(.offline, key)) }
                        if item.kind == .machine || item.kind == .container { SwitchLine(title: "It stops", on: model.tells(.stopped, key)) }
                    }
                }
            }
            .scrollIndicators(.never)
            if let host {
                HStack(spacing: 8) {
                    Button { TerminalModel.shared.open(host); MainNav.shared.go(.session) } label: { Tag("Terminal", .terminal) }
                        .help("Opens \(host.name) from your Terminal list: \(host.address)")
                    Button { TerminalModel.shared.showFiles(host) } label: { Tag("Files", .files) }
                        .help("The files of \(host.name) in your Terminal list: \(host.address)")
                    if item.isUp { AskAboutServer(about: about) }
                }
                .buttonStyle(.pill(padding: 14))
            } else if item.kind != .storage {
                if item.isUp, looked { AskAboutServer(about: about).buttonStyle(.pill(padding: 14)) }
                if item.kind == .node || !item.isUp { Note("Terminal and Files show here when a server in your Terminal list has the same name.") }
            }
            }
        }
        .detailsPanel()
        .onAppear(perform: look)
        .onChange(of: hosts.hosts) { _, _ in look() }
        .sheet(item: $adding) { AddServerSheet(start: $0) { MainNav.shared.show(server: $0) }.foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) }
    }

    private func look() { (host, looked) = (item.host(in: TerminalModel.shared.hostList().all), true) }

    /// Nobody read it over SSH: what that would show, and the way there.
    private var containers: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Containers").font(.system(size: 12.5, weight: .semibold))
            if let host, monitor.has(host) {
                if let s = monitor.state(host), s != .up { MonitorNote(host: host, state: s) } else { Note("It is read over SSH in a moment.") }
            } else if host.map({ HealthModel.shared.isOpen(ServerKey(host: $0.server.host, port: $0.server.port)) }) == true {
                Note("It is read over SSH in a moment.")
            } else {
                Note("\(server.kind.title) can\u{2019}t see inside this machine. Open a session, or monitor it, to see its containers here.")
                if let host { Button { monitor.ask([host]) } label: { Tag("Monitor over SSH", .eye) }.buttonStyle(.pill(.soft, 28)).help("\(host.name) from your Terminal list: \(host.address)") }
                else if looked { Button { let l = item.addresses(near: server.host); adding = .init(name: item.name, address: l.first?.ip ?? "", addresses: l, from: server.kind.title) } label: { Tag("Add it over SSH…", .plus) }.buttonStyle(.pill(.soft, 28)).help("Saves it in your Terminal list, under this name") }
            }
        }
    }

    private func diskBox(_ d: ServerHealth.Disk, _ key: ServerKey) -> some View {
        InfoBox {
            (Text("\(Wording.gigabytes(d.freeKB)) left of \(Wording.gigabytes(d.totalKB))\(d.mount == "/" ? "" : " on \(SafeText.line(d.mount, limit: 40))").").bold() + Text(" " + Wording.diskTrend(model.book.trend(key))))
                .font(.system(size: 13)).lineSpacing(3.5).fixedSize(horizontal: false, vertical: true)
            // An ESXi host has other commands, and its disk is a datastore.
            if let host, server.kind == .proxmox || item.kind != .node {
                Button { app.openTyping(ServerHealth.spaceCommand(d), on: host, asking: Wording.AI.diskQuestion(d, trend: model.book.trend(key), user: host.server.user)) } label: { Tag("See what takes space", .enter) }.buttonStyle(.pill(.primary, 28)).padding(.top, 2)
                    .help("On \(host.name) from your Terminal list: \(host.address)")
                Note("Opens Terminal, with a command that only reads at the prompt. You press Return.", size: 12, color: Tint.text)
            }
        }
    }

    private func facts(_ h: ServerHealth) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if item.kind == .storage {
                Fact("Used", h.disk.map { "\(Wording.gigabytes($0.usedKB)) of \(Wording.gigabytes($0.totalKB))" } ?? "Not known")
                Fact("Where", Wording.proxmoxUnder(item))
            } else {
                let unknown = item.status == "unknown" || (item.on == .esxi && item.kind == .node && !item.isUp)
                Fact("CPU", item.cpuLine)
                Fact("Memory", Wording.memoryLine(h) ?? item.memoryOf.map { "\(Wording.gigabytes($0 / 1024))" + (unknown ? ", use not known" : ", not in use") } ?? "Not known")
                if h.load != nil { Fact("Load", Wording.loadLine(h) ?? "Not known") }
                Fact("Disk", h.disk.map { "\(Wording.gigabytes($0.usedKB)) of \(Wording.gigabytes($0.totalKB))" } ?? item.diskOf.flatMap { $0 > 0 ? "\(Wording.gigabytes($0 / 1024)), use not known" : nil } ?? "Not known", lines: 2)
                Fact("System", unknown ? "Not known" : item.isUp ? item.system?.replacingOccurrences(of: " GNU/Linux", with: "") ?? "Not known" : "Not running", lines: 2)
                StartedFact(server: server, item: item)
                AddressFact(server: server, item: item)
                if item.kind == .node {
                    let own = model.states[server.id]?.reading?.byNode.first { $0.node == item.name }?.items ?? []
                    Fact("Machines", own.isEmpty ? "None" : own.map(\.name).joined(separator: ", "), lines: 3)
                }
                if item.kind == .machine, item.isUp, h.disk == nil || item.addresses.isEmpty {
                    Note("Its \(h.disk != nil ? "address shows" : item.addresses.isEmpty ? "address and disk show" : "disk shows") when \(server.kind == .esxi ? "VMware Tools runs in it." : "the QEMU guest agent runs in it, and the token may ask it (Proxmox 9).")").padding(.top, 6)
                }
            }
        }
    }
}

/// When it started, with the way to restart it.
struct StartedFact: View {
    let server: ProxmoxServer
    let item: ProxmoxReading.Item
    var body: some View {
        if item.isUp, item.uptime != nil || item.restartCommand(user: "") != nil {
            HStack(spacing: 0) {
                Fact("Started", item.uptime.map { Wording.duration($0) + " ago" } ?? "Not known")
                if item.restartCommand(user: "") != nil { RestartButton(server: server, item: item) }
            }
        }
    }
}

/// Opens a terminal on the host the machine runs on, with the command at the
/// prompt. The login that reads can't restart anything.
struct RestartButton: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = ProxmoxModel.shared
    let server: ProxmoxServer
    let item: ProxmoxReading.Item
    @State private var adding: AddServerSheet.Start?

    var body: some View {
        Button(action: go) { Tag("Restart…", .retry) }.buttonStyle(.pill(.soft, 24, padding: 8)).fixedSize()
            .help("Opens a terminal on \(item.node) with the command at the prompt. You press Return.")
            .sheet(item: $adding) { AddServerSheet(start: $0, done: added).foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) }
    }

    private func go() {
        guard let r = model.states[server.id]?.reading else { return }
        if let h = r.host(ofNode: item.node, at: server.host, in: TerminalModel.shared.hostList().all) { return app.openRestart(item, on: h) }
        let nodes = r.all(.node), node = nodes.first { $0.name == item.node }
        // The address of the connection is this host's when there is no other.
        var l = node?.addresses(near: server.host) ?? []
        if nodes.count == 1 { l = [l.first { $0.ip == server.host } ?? .init(ip: server.host)] + l.filter { $0.ip != server.host } }
        adding = .init(name: item.node, address: l.first?.ip ?? "", addresses: l, from: server.kind.title, user: "root", restarts: item.name)
    }

    private func added(_ k: ServerKey) {
        guard let h = TerminalModel.shared.hostList().all.first(where: { ServerKey(host: $0.server.host, port: $0.server.port) == k }) else { return }
        app.openRestart(item, on: h)
    }
}

/// Where it can be reached.
struct AddressFact: View {
    @EnvironmentObject private var app: AppModel
    let server: ProxmoxServer
    let item: ProxmoxReading.Item
    private static let most = 4

    var body: some View {
        let l = item.addresses(near: server.host)
        if l.isEmpty {
            if item.isUp { Fact("IP address", "Not known") }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(l.count == 1 ? "IP address" : "IP addresses").foregroundStyle(Tint.dim).frame(width: 96, alignment: .leading)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(l.prefix(Self.most), id: \.self) { a in
                        HStack(spacing: 6) {
                            Text(a.ip).fontWeight(.medium).textSelection(.enabled).truncationMode(.middle).help(a.ip).layoutPriority(1)
                            if let on = a.on { Text(on).foregroundStyle(Tint.dim).truncationMode(.tail).help(on) }
                        }
                        .lineLimit(1).accessibilityElement(children: .combine)
                    }
                    if l.count > Self.most { Text("and \(l.count - Self.most) more").foregroundStyle(Tint.dim).help(l.dropFirst(Self.most).map(\.ip).joined(separator: "\n")) }
                }
                Spacer(minLength: 0)
                if l.count == 1 {
                    Button { copy(l[0].ip) } label: { Icon(.copy, 13) }.buttonStyle(.plain).foregroundStyle(Tint.dim).help("Copy the address").accessibilityLabel("Copy the address")
                } else {
                    Menu { ForEach(l, id: \.self) { a in Button("Copy \(a.ip)") { copy(a.ip) } } } label: { Icon(.copy, 13) }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().foregroundStyle(Tint.dim).help("Copy an address").accessibilityLabel("Copy an address")
                }
            }
            .font(.system(size: 12.5)).padding(.vertical, 4)
        }
    }

    private func copy(_ ip: String) { app.copy(ip, toast: "Copied \(ip)") }
}

/// The last hour: what came in above the line, what went out below it, both
/// to the same scale. The only number is the highest.
struct TrafficGraph: View {
    @ObservedObject private var model = ProxmoxModel.shared
    let server: ProxmoxServer
    let item: ProxmoxReading.Item

    var body: some View {
        let key = item.key(server.id), t = model.traffic[key]
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Network, last hour").font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 0)
                if case .some(.some) = t { legend("In", Tint.blue); legend("Out", Tint.violet) }
            }
            if case .some(.some(let t)) = t { graph(t) }
            else if t == nil { Color.clear.frame(height: 76) }
            else { Note("\(server.kind.title) has no numbers for it yet.") }
        }
        .task(id: key) { await model.followTraffic(server, item) }
    }

    private func legend(_ s: String, _ c: Color) -> some View {
        HStack(spacing: 5) { RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 8, height: 8); Text(s).font(.system(size: 12)).foregroundStyle(Tint.dim) }.accessibilityHidden(true)
    }

    private func graph(_ t: ProxmoxReading.Traffic) -> some View {
        let all = t.topInto + t.topOut, up = all > 0 ? t.topInto / all : 0.5
        return VStack(spacing: 5) {
            ZStack {
                TrafficShape(values: t.points.map(\.into), top: all, line: up, up: true).fill(Tint.blue)
                TrafficShape(values: t.points.map(\.out), top: all, line: up, up: false).fill(Tint.violet)
                GeometryReader { g in Rectangle().fill(Tint.edge).frame(height: 1).offset(y: g.size.height * up) }
            }
            .frame(height: 56)
            HStack {
                Text(Wording.trafficStart(t)); Spacer(); Text(all > 0 ? "Peak \(Wording.bits(t.top))" : "No traffic").monospacedDigit(); Spacer(); Text("Now")
            }
            .font(.system(size: 11.5)).foregroundStyle(Tint.dim)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(all > 0 ? "Network since \(Wording.trafficStart(t)): at most \(Wording.bits(t.topInto)) in and \(Wording.bits(t.topOut)) out" : "No network traffic since \(Wording.trafficStart(t))")
    }
}

private struct TrafficShape: Shape {
    let values: [Double], top: Double
    /// Where nothing is, from the top, 0 to 1.
    let line: Double
    let up: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        guard values.count > 1, top > 0 else { return p }
        let y = r.minY + r.height * line, step = r.width / CGFloat(values.count - 1)
        p.move(to: .init(x: r.minX, y: y))
        for (n, v) in values.enumerated() { p.addLine(to: .init(x: r.minX + CGFloat(n) * step, y: y + (up ? -1 : 1) * r.height * v / top)) }
        p.addLine(to: .init(x: r.maxX, y: y))
        p.closeSubpath()
        return p
    }
}

struct ProxmoxDetails: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = ProxmoxModel.shared
    let server: ProxmoxServer

    /// Eight pairs on each line, so no line starts with a colon.
    private static func inLines(_ pin: String) -> String {
        let pairs = Proxmox.fingerprint(pin).split(separator: ":")
        return stride(from: 0, to: pairs.count, by: 8).map { pairs[$0..<min($0 + 8, pairs.count)].joined(separator: ":") }.joined(separator: ":\n")
    }

    var body: some View {
        let st = model.states[server.id], p = st?.problem
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                InfoDot(glyph: p != nil ? .alert : st?.reading == nil ? .host : .check, kind: p != nil ? .warn : st?.reading == nil ? .off : .ok, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 7) { Text(server.name).font(.system(size: 16, weight: .bold)); ProxmoxBadge(kind: server.kind) }
                    Text(p != nil ? "Not read" : st?.readAt.map { Wording.readAgo($0, now: app.now) } ?? "Asking it…")
                        .font(.system(size: 12.5, weight: .semibold)).monospacedDigit().accessibilityLabel(p != nil ? "Not read" : st?.readAt.map { Wording.readAgo($0, now: app.now, spoken: true) } ?? "Asking it…").foregroundStyle(p != nil ? Tint.amber : st?.reading == nil ? Tint.dim : Tint.green)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                IconMenu(glyph: .more, label: "More for \(server.name)", size: 30) {
                    Button("Change…") { model.adding = .init(old: server) }
                    Divider()
                    Button("Remove…", role: .destructive) { model.askToRemove(server) }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let p {
                        InfoBox {
                            Note(Wording.proxmox(p, server.kind), size: 13, color: Tint.text)
                            HStack(spacing: 8) {
                                if p == .certificate { Button("Look at the new one…") { model.adding = .init(old: server) } }
                                else { Button("Try again") { model.read(server) }.disabled(st?.busy == true) }
                            }
                            .buttonStyle(.pill(.primary, 28))
                        }
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Fact("Address", "\(server.host):\(server.port)")
                        Fact(server.kind == .esxi ? "User" : "Token", server.token, lines: 2)
                        if let pin = server.pin { Fact("Certificate", Self.inLines(pin), lines: 4).padding(.top, 4) } else { Fact("Certificate", "Trusted by this Mac") }
                    }
                    Rule()
                    SwitchLine(title: "Agents may read it", on: Binding(get: { server.agents }, set: { model.setAgents(server, $0) }))
                    Note("With this on, an AI agent that uses Tunnels (MCP) sees these names and numbers. It can\u{2019}t change anything.")
                    Rule()
                    Note("Read every 30 seconds while Servers is on screen, and else every minute, with a \(server.kind == .esxi ? "user that can only read. The password" : "token that can only read. Its secret") is in your Keychain.")
                }
            }
            .scrollIndicators(.never)
            Button("Read it now") { model.read(server) }.buttonStyle(.pill(.soft, 32, wide: true)).disabled(st?.busy == true)
        }
        .detailsPanel()
    }
}

struct ProxmoxSheet: View {
    @ObservedObject private var model = ProxmoxModel.shared
    @Environment(\.dismiss) private var dismiss
    let draft: ProxmoxModel.Draft
    @State private var kind = ProxmoxServer.Kind.proxmox
    @State private var name = ""
    @State private var address = ""
    @State private var token = ""
    @State private var secret = ""
    @State private var agents = false
    @State private var busy = false
    @State private var problem: String?
    /// Seen, and not trusted by the system: the person compares it.
    @State private var seen: (server: ProxmoxServer, pin: String)?
    @State private var work: Task<Void, Never>?
    /// The Terminal hosts to start from, and whether SSH reaches the picked
    /// one only by a detour.
    @State private var hosts: [HostList.Host] = []
    @State private var detour = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(draft.old == nil ? "Add a Proxmox or ESXi server" : "Change \(draft.old!.name)").font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("Tunnels reads its hosts, machines and storage. It can\u{2019}t change anything.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            if let seen {
                Note(kind == .esxi ? "It shows a certificate that your Mac doesn\u{2019}t know, which is usual for ESXi. Compare it before the password is sent. In the ESXi Shell of the host, run:" : "It shows a certificate that your Mac doesn\u{2019}t know, which is usual for Proxmox. Compare it before the token is sent. In Proxmox, click the node, then System, Certificates, and open pveproxy-ssl.pem, or pve-ssl.pem if that is the only one.", size: 13, color: Tint.text)
                if kind == .esxi { code("openssl x509 -noout -fingerprint -sha256 -in /etc/vmware/ssl/rui.crt") }
                code(Proxmox.fingerprint(seen.pin))
            } else {
                if draft.old == nil {
                    Picker("What it is", selection: $kind) { ForEach(ProxmoxServer.Kind.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
                }
                if kind == .esxi { Note("On the ESXi host, make a user for Tunnels with a password of its own, and give it the role Read-only under Host, Actions, Permissions. Tunnels refuses a user that can do more.") }
                else { Note("In Proxmox, under Datacenter, Permissions: make a user such as monitor@pve, and an API token for it. Then add the role PVEAuditor on / twice, once for the user and once for the token. Tunnels refuses a token that can do more. Of a cluster, add one server.") }
                if !hosts.isEmpty {
                    line("Start from") {
                        Menu("A server in Terminal") { ForEach(hosts) { h in Button("\(h.name) (\(h.server.host))") { fill(h) } } }.fixedSize()
                        Spacer(minLength: 0)
                    }
                }
                line("Name") { TextField(kind == .esxi ? "esxi-1" : "Home lab", text: $name) }
                line("Address") { TextField(kind == .esxi ? "192.168.1.20" : "192.168.1.10 or 127.0.0.1:8006", text: $address) }
                if detour { Note("SSH reaches this server through another one, so this address may not answer your Mac. If so, make a tunnel to its port \(kind.port), and enter 127.0.0.1 with the tunnel\u{2019}s port here.") }
                line(kind == .esxi ? "User" : "Token ID") { TextField(kind == .esxi ? "tunnels" : "monitor@pve!tunnels", text: $token) }
                line(kind == .esxi ? "Password" : "Secret") { SecureField(draft.old != nil ? "Only for a new address or \(kind == .esxi ? "user" : "token")" : kind == .esxi ? "Kept in your Keychain" : "Shown once by Proxmox", text: $secret) }
                if kind == .esxi { Note("Needs ESXi \(ESXi.least) or newer. Add each host by itself: a vCenter isn\u{2019}t read.") }
                Toggle("AI agents that use Tunnels may read it", isOn: $agents).toggleStyle(.checkbox).font(.system(size: 13))
            }
            if let problem { Text(problem).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                if busy { ProgressView().controlSize(.small) }
                Spacer(minLength: 8)
                Button(seen == nil ? "Cancel" : "It is another one") { if seen == nil { dismiss() } else { seen = nil; problem = "Nothing was sent. Check the address, or whether something sits between you and the server." } }
                    .buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                Button(seen == nil ? "Go on" : "It is the same", action: next).buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(busy || seen == nil && (address.isEmpty || token.isEmpty || secret.isEmpty && draft.old == nil))
            }
        }
        .textFieldStyle(.roundedBorder)
        .disabled(busy)
        .padding(24)
        .frame(width: 540)
        .onAppear {
            kind = draft.old?.kind ?? draft.kind
            guard let o = draft.old else {
                var seen = Set<String>()
                hosts = TerminalModel.shared.hostList().all.filter { ProxmoxServer.start(from: $0) != nil && seen.insert($0.id).inserted }
                if let h = draft.from { fill(h) }
                if let f = draft.found { (name, address) = (f.name, f.address) }
                return
            }
            (name, token, agents) = (o.name, o.token, o.agents)
            address = o.host.contains(":") ? "[\(o.host)]:\(o.port)" : "\(o.host):\(o.port)"
        }
        .onChange(of: kind) { _, _ in if draft.old == nil { (token, secret, problem) = ("", "", nil) } }
        .onDisappear { work?.cancel(); secret = "" }
    }

    private func code(_ s: String) -> some View {
        Text(s).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Tint.side, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func line<C: View>(_ n: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 12) {
            Text(n).font(.system(size: 13)).foregroundStyle(Tint.dim).frame(width: 72, alignment: .leading)
            c().accessibilityLabel(n)
        }
    }

    /// Only the name and the address: the login is its own.
    private func fill(_ h: HostList.Host) {
        guard let s = ProxmoxServer.start(from: h) else { return }
        (name, address, detour, problem) = (s.name, s.address, !s.direct, nil)
    }

    private func next() {
        problem = nil
        // A password may end in a space, a token's secret can't.
        let secret = kind == .esxi ? self.secret : self.secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if let seen {
            var s = seen.server
            s.pin = seen.pin
            return go { problem = await model.add(s, secret: secret); self.seen = nil; if problem == nil { dismiss() } }
        }
        guard let (host, port) = ProxmoxServer.place(address, kind) else { problem = "Enter its address, such as 192.168.1.10 or pve.example.com."; return }
        let n = name.trimmingCharacters(in: .whitespaces)
        let s = ProxmoxServer(id: draft.old?.id ?? UUID(), kind: kind, name: n.isEmpty ? Wording.shortHost(host) : n, host: host, port: port,
                              token: token.trimmingCharacters(in: .whitespaces), agents: agents)
        if let p = s.problem { problem = p; return }
        if let o = draft.old, secret.isEmpty {
            var same = s
            same.pin = o.pin
            // Nothing is asked, and the saved secret goes nowhere new.
            guard same.isSameTarget(as: o) else { problem = "Type the \(kind == .esxi ? "password" : "secret") again, as the address or the \(kind == .esxi ? "user" : "token") changed. The saved one only goes where it went before."; return }
            problem = model.rename(same)
            if problem == nil { dismiss() }
            return
        }
        go {
            switch await ProxmoxWire.look(s) {
            case .failure(let p): problem = Wording.proxmox(p, kind)
            case .success(let c):
                if c.trusted { problem = await model.add(s, secret: secret); if problem == nil { dismiss() } }
                else if let o = draft.old, o.pin == c.sha256, o.host == s.host, o.port == s.port {
                    var same = s
                    same.pin = o.pin
                    problem = await model.add(same, secret: secret)
                    if problem == nil { dismiss() }
                } else { seen = (s, c.sha256) }
            }
        }
    }

    private func go(_ f: @escaping @MainActor () async -> Void) {
        busy = true
        work = Task { @MainActor in await f(); busy = false }
    }
}
