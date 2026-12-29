import SwiftUI
import TunnelsCore

/// A Proxmox server on the Servers page: its nodes, then the machines of each
/// node, then its storage, each in a table like the other servers'.
struct ProxmoxTable: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = ProxmoxModel.shared
    let server: ProxmoxServer

    private static func columns(_ first: String, _ last: String) -> [(name: String, share: CGFloat)] {
        [(first, 30), ("Disk", 17), ("Memory", 17), ("CPU", 13), (last, 23)]
    }
    private static let storage: [(name: String, share: CGFloat)] = [("Storage", 30), ("Disk", 17), ("Used", 30), ("State", 23)]

    var body: some View {
        let st = model.states[server.id]
        HStack(spacing: 6) {
            GroupTitle(title: server.name, text: st?.reading.map(Wording.proxmoxLine) ?? (st?.problem == nil ? "Asking it…" : "Not read"))
            IconMenu(glyph: .more, label: "More for \(server.name)", size: 24) { ProxmoxActions(server: server) }
        }
        .padding(.top, 6)
        if st?.problem != nil || st?.reading?.items.isEmpty != false { status(st) }
        if let r = st?.reading, !r.items.isEmpty {
            let groups = r.byNode, nodes = r.all(.node), stores = r.all(.storage)
            if !nodes.isEmpty {
                TableCard(columns: Self.columns("Node", "Machines")) {
                    ForEach(nodes) { n in
                        let own = groups.first { $0.node == n.name }?.items ?? []
                        row(n, last: n.isUp ? (own.isEmpty ? "None" : "\(own.filter(\.isUp).count) running") : nil)
                    }
                }
            }
            ForEach(groups, id: \.node) { g in
                GroupTitle(title: g.node.isEmpty ? "Machines" : "On \(g.node)", text: Wording.count(g.items.count, "machine") + (model.servers.count > 1 ? ", \(server.name)" : "")).padding(.top, 6)
                TableCard(columns: Self.columns("Machine", "State")) { ForEach(g.items) { row($0, last: nil) } }
            }
            if !stores.isEmpty {
                GroupTitle(title: "Storage", text: "\(stores.count)" + (model.servers.count > 1 ? ", \(server.name)" : "")).padding(.top, 6)
                TableCard(columns: Self.storage) {
                    ForEach(stores) { i in
                        TableRow(shares: Self.storage.map(\.share), selected: picked(i), action: { model.pick(server, i) }) {
                            TwoLines(i.name, Wording.proxmoxUnder(i), size: 13.5)
                            fill(i.health.disk?.percent, warns: true)
                            Text(i.health.disk.map { "\(Wording.gigabytes($0.usedKB)) of \(Wording.gigabytes($0.totalKB))" } ?? "Not read").font(.system(size: 13))
                                .foregroundStyle(i.health.disk == nil ? Tint.dim : Tint.text).lineLimit(1)
                            state(i)
                        }
                    }
                }
            }
        }
    }

    private func picked(_ i: ProxmoxReading.Item) -> Bool {
        if model.picked == nil, HealthModel.shared.servers.isEmpty, let f = model.firstRow { return f.server.id == server.id && f.item.id == i.id }
        return model.item(server)?.id == i.id
    }

    private func row(_ i: ProxmoxReading.Item, last: String?) -> some View {
        let h = i.health
        return TableRow(shares: Self.columns("", "").map(\.share), selected: picked(i), action: { model.pick(server, i) }) {
            TwoLines(i.name, Wording.proxmoxUnder(i), size: 13.5)
            fill(h.disk?.percent, warns: true)
            fill(h.memoryPercent, warns: false)
            Text(i.isUp ? i.cpu.map { "\($0)%" } ?? "–" : "–").font(.system(size: 13)).monospacedDigit().foregroundStyle(i.isUp ? Tint.text : Tint.dim)
            if let last { Text(last).font(.system(size: 13)).foregroundStyle(last == "None" ? Tint.dim : Tint.text).lineLimit(1) } else { state(i) }
        }
    }

    private func state(_ i: ProxmoxReading.Item) -> some View {
        let off = i.kind == .node && !i.isUp
        return Text(i.status.prefix(1).uppercased() + i.status.dropFirst()).font(.system(size: 13, weight: off ? .semibold : .regular))
            .foregroundStyle(off ? Tint.amber : i.isUp ? Tint.text : Tint.dim).lineLimit(1)
    }

    private func status(_ st: ProxmoxModel.State?) -> some View {
        Button { model.pick(server, nil) } label: {
            HStack(spacing: 12) {
                InfoDot(glyph: st?.problem == nil ? .retry : .alert, kind: st?.problem == nil ? .off : .warn)
                VStack(alignment: .leading, spacing: 1) {
                    Text(server.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tint.text).lineLimit(1)
                    Text(st?.problem.map(Wording.proxmox) ?? "\(server.host):\(server.port)").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
        }
        .buttonStyle(.plain).whiteCard()
    }

    @ViewBuilder private func fill(_ p: Int?, warns: Bool) -> some View {
        if let p {
            let warn = warns && p > HealthBook.diskFull
            VStack(alignment: .leading, spacing: 5) {
                Text("\(p)%" + (warn ? " full" : "")).font(.system(size: 12.5, weight: warn ? .semibold : .medium)).monospacedDigit().foregroundStyle(warn ? Tint.amber : Tint.text)
                FillBar(percent: p, warn: warn)
            }
            .frame(maxWidth: 92)
        } else { Text("Not read").font(.system(size: 12.5)).foregroundStyle(Tint.dim) }
    }
}

/// The whole Proxmox server's own menu.
private struct ProxmoxActions: View {
    @ObservedObject private var model = ProxmoxModel.shared
    let server: ProxmoxServer
    var body: some View {
        Button("Connection and agents") { model.pick(server, nil) }
        Button("Read it now") { model.read(server) }.disabled(model.states[server.id]?.busy == true)
        Button("Change…") { model.adding = .init(old: server) }
        Divider()
        Button("Remove \(server.name)…", role: .destructive) { model.askToRemove(server) }
    }
}

/// The picked node, machine or storage.
struct ProxmoxItemDetails: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = ProxmoxModel.shared
    let server: ProxmoxServer
    let item: ProxmoxReading.Item
    /// The person's own Terminal host of the same name.
    @State private var host: HostList.Host?

    var body: some View {
        let key = item.key(server.id), e = model.book[key], h = item.health
        let w = model.book.warnings(key)
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                InfoDot(glyph: !w.isEmpty ? .alert : item.isUp ? .check : .host, kind: !w.isEmpty ? .warn : item.isUp ? .ok : .off, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).font(.system(size: 16, weight: .bold)).help(item.name)
                    Text(Wording.proxmoxState(item, w)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(!w.isEmpty ? Tint.amber : item.isUp ? Tint.green : Tint.dim)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                IconMenu(glyph: .more, label: "More for \(item.name)", size: 30) { ProxmoxActions(server: server) }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if w.contains(.offline) {
                        InfoBox { Note("Proxmox says this node doesn\u{2019}t answer. Its machines show as they were last known.", size: 13, color: Tint.text) }
                    }
                    if w.contains(.disk), let d = h.disk { diskBox(d, key) }
                    if model.fresh(server, now: app.now).isEmpty, let at = model.states[server.id]?.readAt { Note("Read \(Wording.ago(at, now: app.now)). \(server.name) can\u{2019}t be read now.") }
                    if h.disk != nil || h.memoryPercent != nil {
                        WeekBars(title: h.disk == nil ? "Memory" : "Disk", days: model.book.week(key, now: app.now), first: e.samples.first?.percent, warns: h.disk != nil)
                        Rule()
                    }
                    facts(h)
                    Rule()
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Tell me when").font(.system(size: 12.5, weight: .semibold))
                        if item.kind != .machine { SwitchLine(title: "\(item.kind == .storage ? "It" : "Disk") is over \(HealthBook.diskFull)%", on: model.tells(.disk, key)) }
                        if item.kind == .node { SwitchLine(title: "It is offline", on: model.tells(.offline, key)) }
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
                }
                .buttonStyle(.pill())
            } else if item.kind != .storage {
                Note("Terminal and Files show here when a server in your Terminal list has the same name.")
            }
        }
        .detailsPanel()
        .onAppear { host = item.host(in: TerminalModel.shared.allHosts().all) }
    }

    private func diskBox(_ d: ServerHealth.Disk, _ key: ServerKey) -> some View {
        InfoBox {
            (Text("\(Wording.gigabytes(d.freeKB)) left of \(Wording.gigabytes(d.totalKB)).").bold() + Text(" " + Wording.diskTrend(model.book.trend(key))))
                .font(.system(size: 13)).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            if let host {
                Button { app.openTyping(ServerHealth.spaceCommand(d), on: host) } label: { Tag("See what takes space", .enter) }.buttonStyle(.pill(.primary, 28))
                    .help("On \(host.name) from your Terminal list: \(host.address)")
                Note("Puts a command that only reads at the prompt. You press Return.", size: 12, color: Tint.text)
            }
        }
    }

    private func facts(_ h: ServerHealth) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if item.kind == .storage {
                Fact("Used", h.disk.map { "\(Wording.gigabytes($0.usedKB)) of \(Wording.gigabytes($0.totalKB))" } ?? "Not known")
                Fact("Where", Wording.proxmoxUnder(item))
            } else {
                let unknown = item.status == "unknown"
                Fact("Memory", Wording.memoryLine(h) ?? item.memoryOf.map { "\(Wording.gigabytes($0 / 1024))" + (unknown ? ", use not known" : ", not in use") } ?? "Not known")
                let cpu = [item.isUp ? item.cpu.map { "\($0)%" } : nil, item.cores.map { "\($0) core\($0 == 1 ? "" : "s")" }].compactMap { $0 }.joined(separator: ", on ")
                Fact("CPU", cpu.isEmpty ? "Not known" : cpu)
                if item.kind == .machine { Fact("Disk", item.diskOf.flatMap { $0 > 0 ? "\(Wording.gigabytes($0 / 1024)), use not known" : nil } ?? "Not known", lines: 2) }
                else { Fact("Disk", h.disk.map { "\(Wording.gigabytes($0.usedKB)) of \(Wording.gigabytes($0.totalKB))" } ?? "Not known") }
                Fact("Running", unknown ? "Not known" : h.uptime.map { "For \(Wording.duration($0))" } ?? (item.isUp ? "Yes" : "No"))
                if item.kind == .node {
                    let own = model.states[server.id]?.reading?.byNode.first { $0.node == item.name }?.items ?? []
                    Fact("Machines", own.isEmpty ? "None" : own.map(\.name).joined(separator: ", "), lines: 3)
                } else {
                    Fact("Kind", (item.kind == .machine ? "VM" : "Container") + (item.number.map { " \($0)" } ?? ""))
                    Fact("Node", item.node.isEmpty ? "Not known" : item.node)
                }
            }
        }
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
                    Text(server.name).font(.system(size: 16, weight: .bold))
                    Text(p != nil ? "Not read" : st?.readAt.map { "Read \(Wording.ago($0, now: app.now))" } ?? "Asking it…")
                        .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(p != nil ? Tint.amber : st?.reading == nil ? Tint.dim : Tint.green)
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
                            Note(Wording.proxmox(p), size: 13, color: Tint.text)
                            HStack(spacing: 8) {
                                if p == .certificate { Button("Look at the new one…") { model.adding = .init(old: server) } }
                                else { Button("Try again") { model.read(server) }.disabled(st?.busy == true) }
                            }
                            .buttonStyle(.pill(.primary, 28))
                        }
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Fact("Address", "\(server.host):\(server.port)")
                        Fact("Token", server.token, lines: 2)
                        if let pin = server.pin { Fact("Certificate", Self.inLines(pin), lines: 4).padding(.top, 4) } else { Fact("Certificate", "Trusted by this Mac") }
                    }
                    Rule()
                    SwitchLine(title: "Agents may read it", on: Binding(get: { server.agents }, set: { model.setAgents(server, $0) }))
                    Note("With this on, an AI agent that uses Tunnels (MCP) sees these names and numbers. It can\u{2019}t change anything.")
                    Rule()
                    Note("Read every minute with a token that can only read. Its secret is in your Keychain.")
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
                Text(draft.old == nil ? "Add a Proxmox server" : "Change \(draft.old!.name)").font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("Tunnels reads its nodes, machines and storage. It can\u{2019}t change anything.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            if let seen {
                Note("It shows a certificate that your Mac doesn\u{2019}t know, which is usual for Proxmox. Compare it before the token is sent. In Proxmox, click the node, then System, Certificates, and open pveproxy-ssl.pem, or pve-ssl.pem if that is the only one.", size: 13, color: Tint.text)
                Text(Proxmox.fingerprint(seen.pin)).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Tint.side, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Note("In Proxmox, under Datacenter, Permissions: make a user such as monitor@pve, and an API token for it. Then add the role PVEAuditor on / twice, once for the user and once for the token. Tunnels refuses a token that can do more.")
                if !hosts.isEmpty {
                    line("Start from") {
                        Menu("A server in Terminal") { ForEach(hosts) { h in Button("\(h.name) (\(h.server.host))") { fill(h) } } }.fixedSize()
                        Spacer(minLength: 0)
                    }
                }
                line("Name") { TextField("Home lab", text: $name) }
                line("Address") { TextField("192.168.1.10 or 127.0.0.1:8006", text: $address) }
                if detour { Note("SSH reaches this server through another one, so this address may not answer your Mac. If so, make a tunnel to its port 8006, and enter 127.0.0.1 with the tunnel\u{2019}s port here.") }
                line("Token ID") { TextField("monitor@pve!tunnels", text: $token) }
                line("Secret") { SecureField(draft.old == nil ? "Shown once by Proxmox" : "Type it again", text: $secret) }
                Toggle("AI agents that use Tunnels may read it", isOn: $agents).toggleStyle(.checkbox).font(.system(size: 13))
            }
            if let problem { Text(problem).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.red).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                if busy { ProgressView().controlSize(.small) }
                Spacer(minLength: 8)
                Button(seen == nil ? "Cancel" : "It is another one") { if seen == nil { dismiss() } else { seen = nil; problem = "Nothing was sent. Check the address, or whether something sits between you and the server." } }
                    .buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                Button(seen == nil ? "Go on" : "It is the same", action: next).buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction)
                    .disabled(busy || seen == nil && (address.isEmpty || token.isEmpty || secret.isEmpty))
            }
        }
        .textFieldStyle(.roundedBorder)
        .disabled(busy)
        .padding(24)
        .frame(width: 540)
        .onAppear {
            guard let o = draft.old else {
                var seen = Set<String>()
                hosts = TerminalModel.shared.hostList().all.filter { ProxmoxServer.start(from: $0) != nil && seen.insert($0.id).inserted }
                if let h = draft.from { fill(h) }
                return
            }
            (name, token, agents) = (o.name, o.token, o.agents)
            address = o.host.contains(":") ? "[\(o.host)]:\(o.port)" : "\(o.host):\(o.port)"
        }
        .onDisappear { work?.cancel(); secret = "" }
    }

    private func line<C: View>(_ n: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(spacing: 12) {
            Text(n).font(.system(size: 13)).foregroundStyle(Tint.dim).frame(width: 72, alignment: .leading)
            c().accessibilityLabel(n)
        }
    }

    /// Only the name and the address: the token is Proxmox's own.
    private func fill(_ h: HostList.Host) {
        guard let s = ProxmoxServer.start(from: h) else { return }
        (name, address, detour, problem) = (s.name, s.address, !s.direct, nil)
    }

    private func next() {
        problem = nil
        let secret = self.secret.trimmingCharacters(in: .whitespacesAndNewlines)
        if let seen {
            var s = seen.server
            s.pin = seen.pin
            return go { problem = await model.add(s, secret: secret); self.seen = nil; if problem == nil { dismiss() } }
        }
        guard let (host, port) = ProxmoxServer.place(address) else { problem = "Enter its address, such as 192.168.1.10 or pve.example.com."; return }
        let n = name.trimmingCharacters(in: .whitespaces)
        let s = ProxmoxServer(id: draft.old?.id ?? UUID(), name: n.isEmpty ? Wording.shortHost(host) : n, host: host, port: port,
                              token: token.trimmingCharacters(in: .whitespaces), agents: agents)
        if let p = s.problem { problem = p; return }
        go {
            switch await ProxmoxWire.look(s) {
            case .failure(let p): problem = Wording.proxmox(p)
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
