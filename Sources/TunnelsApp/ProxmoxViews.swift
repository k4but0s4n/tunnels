import SwiftUI
import TunnelsCore

/// A Proxmox server's nodes, machines and storage, on the Servers page.
struct ProxmoxTable: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = ProxmoxModel.shared
    let server: ProxmoxServer
    /// The row that was clicked; the details are about the whole server.
    @State private var row: String?

    private static let columns: [(name: String, share: CGFloat)] = [("Proxmox", 34), ("CPU", 13), ("Memory", 18), ("Disk", 18), ("State", 17)]

    var body: some View {
        let st = model.states[server.id], on = model.picked == server.id
        GroupTitle(title: server.name, text: st?.reading.map(Wording.proxmoxLine) ?? (st?.problem == nil ? "Asking it…" : "Not read")).padding(.top, 6)
        if let r = st?.reading, !r.items.isEmpty {
            TableCard(columns: Self.columns) {
                ForEach(r.items) { i in
                    TableRow(shares: Self.columns.map(\.share), selected: on && i.id == row, action: { model.picked = server.id; row = i.id }) {
                        TwoLines(i.name, under(i), size: 13.5)
                        Text(i.isUp ? i.cpu.map { "\($0)%" } ?? "–" : "–").font(.system(size: 13)).monospacedDigit().foregroundStyle(i.isUp ? Tint.text : Tint.dim)
                        fill(i.isUp ? i.memoryPercent : nil)
                        fill(i.diskPercent)
                        Text(i.status.prefix(1).uppercased() + i.status.dropFirst()).font(.system(size: 13, weight: i.isUp ? .semibold : .regular))
                            .foregroundStyle(i.isUp ? Tint.green : i.kind == .node ? Tint.red : Tint.dim).lineLimit(1)
                    }
                }
            }
        } else {
            Button { model.picked = server.id } label: {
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
    }

    private func under(_ i: ProxmoxReading.Item) -> String {
        switch i.kind {
        case .node: return "Node" + (i.uptime.map { ", up \(Wording.duration($0))" } ?? "")
        case .machine: return "VM" + (i.number.map { " \($0)" } ?? "") + " on \(i.node)"
        case .container: return "Container" + (i.number.map { " \($0)" } ?? "") + " on \(i.node)"
        case .storage: return "Storage on \(i.node)"
        }
    }

    @ViewBuilder private func fill(_ p: Int?) -> some View {
        if let p {
            VStack(alignment: .leading, spacing: 5) {
                Text("\(p)%").font(.system(size: 12.5, weight: .medium)).monospacedDigit().foregroundStyle(p > HealthBook.diskFull ? Tint.amber : Tint.text)
                FillBar(percent: p, warn: p > HealthBook.diskFull)
            }
            .frame(maxWidth: 92)
        } else { Text("–").font(.system(size: 13)).foregroundStyle(Tint.dim) }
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
