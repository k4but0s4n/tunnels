import AppKit
import SwiftUI
import TunnelsCore

/// "Find on your network": see `LanSearch`. Only this sheet starts it, and
/// what it finds is forgotten when Tunnels quits.
@MainActor
final class LanModel: ObservableObject {
    static let shared = LanModel()

    /// What a machine is in the person's lists.
    struct Known { var ssh: [String: String] = [:]; var proxmox: Set<String> = [] }

    @Published var open = false
    @Published private(set) var places: [LanSearch.Place] = []
    @Published var ticked: Set<String> = []
    @Published private(set) var names: [String: String] = [:]
    @Published private(set) var busy = false
    @Published private(set) var progress: (done: Int, of: Int) = (0, 0)
    @Published private(set) var found: [LanSearch.Machine]?
    @Published private(set) var ending: LanSearch.Ending?
    @Published private(set) var known = Known()
    @Published private(set) var next = Date.distantPast

    var wire = LanSearch.Wire.real
    /// What port 22 said, so that it isn't asked again soon.
    private var asked: [String: (reply: LanSearch.Reply, at: Date)] = [:]
    private var halt = Halt()

    private final class Halt: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        var stopped: Bool { lock.lock(); defer { lock.unlock() }; return on }
        func stop() { lock.lock(); on = true; lock.unlock() }
    }

    func look() {
        guard !busy else { return }
        let new = LanSearch.places(wire.networks())
        names = IncomingModel.networkNames()
        if new != places { (places, ticked) = (new, Set(new.prefix(1).map(\.id))) }
        if found != nil { Task { known = await Self.lists() } }
    }

    func search() {
        let l = places.filter { ticked.contains($0.id) }
        guard !busy, !l.isEmpty, Date() >= next else { return }
        (busy, found, ending, progress, halt) = (true, [], nil, (0, 0), Halt())
        let halt = halt, wire = wire, now = Date()
        asked = asked.filter { now.timeIntervalSince($0.value.at) < 600 }
        let before = asked.mapValues(\.reply)
        Task {
            known = await Self.lists()
            let skip = Set(known.ssh.keys)
            var all: [LanSearch.Machine] = [], end = LanSearch.Ending.done
            for p in l where !halt.stopped {
                let r = await Task.detached(priority: .userInitiated) {
                    LanSearch.run(p, known: skip, asked: before, wire: wire, stop: { halt.stopped }) { d, of, m in
                        if d % 16 == 0 || d == of { Task { @MainActor in LanModel.shared.step(d, of, all + m, halt) } }
                    }
                }.value
                all += r.found
                for (a, x) in r.asked where asked[a] == nil { asked[a] = (x, now) }
                if r.ending != .done { end = r.ending }
            }
            (busy, found, ending, next) = (false, LanSearch.sorted(all), halt.stopped ? .stopped : end, Date().addingTimeInterval(LanSearch.pause))
        }
    }

    private func step(_ d: Int, _ of: Int, _ m: [LanSearch.Machine], _ h: Halt) {
        guard busy, h === halt, d >= progress.done || of != progress.of else { return }
        (progress, found) = ((d, of), m)
    }

    func stop() { halt.stop() }

    /// The addresses of the servers that are listed already. One behind a
    /// jump host may have the same address on another network.
    private static func lists() async -> Known {
        let hosts = TerminalModel.shared.allHosts().all.filter { $0.server.jumpChain.isEmpty && $0.saved?.proxy == nil }.map { ($0.server.host, $0.name) }
        let pve = ProxmoxModel.shared.servers.map(\.host)
        return await withTaskGroup(of: Known.self) { g in
            for (h, n) in hosts { g.addTask { LanSearch.resolve(h).map { Known(ssh: [$0: n]) } ?? Known() } }
            for h in pve { g.addTask { LanSearch.resolve(h).map { Known(proxmox: [$0]) } ?? Known() } }
            var all = Known()
            for await k in g { all.ssh.merge(k.ssh) { a, _ in a }; all.proxmox.formUnion(k.proxmox) }
            return all
        }
    }

    func refresh() { Task { known = await Self.lists() } }
}

struct LanSheet: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = LanModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var all = true
    @State private var adding: AddServerSheet.Start?
    @State private var proxmox: ProxmoxModel.Draft?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Find machines on your network").font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("Only on the Wi-Fi or cable this Mac is on, never over a VPN, and only when you press Search.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            networks
            if model.found == nil {
                Note("Tunnels opens a connection to two ports of each address, 22 for SSH and 8006 for Proxmox, and closes it again. It logs in nowhere and sends nothing. On a network that isn\u{2019}t yours, ask first: a search can look like an attack.")
            }
            if model.busy {
                HStack(spacing: 10) {
                    ProgressView(value: Double(model.progress.done), total: Double(max(1, model.progress.of)))
                    Text("\(model.found?.count ?? 0) found").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Tint.dim)
                }
            }
            if let e = model.ending, let s = Self.words(e) {
                NoteBar(text: s) {
                    if e == .blocked { Button("Open System Settings") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!) }.buttonStyle(.pill(.soft, 28)) }
                }
            }
            if let f = model.found, !f.isEmpty { list(f) }
            else if model.found != nil, model.ending == .done { Text("No machine answered.").font(.system(size: 13)).foregroundStyle(Tint.dim) }
            HStack(spacing: 8) {
                let wait = Int(model.next.timeIntervalSince(app.now).rounded(.up))
                if !model.busy, wait > 0 { Text("Search again in \(wait) s").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Tint.dim) }
                Spacer(minLength: 8)
                Button("Close") { model.stop(); dismiss() }.buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                if model.busy { Button("Stop") { model.stop() }.buttonStyle(.pill(.soft)) }
                else { Button(model.found == nil ? "Search" : "Search again") { model.search() }.buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction).disabled(model.ticked.isEmpty || wait > 0) }
            }
        }
        .padding(24)
        .frame(width: 600)
        .onAppear { model.look() }
        .sheet(item: $adding) { AddServerSheet(start: $0, done: { _ in model.refresh() }, full: { dismiss() }).foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) }
        .sheet(item: $proxmox, onDismiss: { model.refresh() }) { ProxmoxSheet(draft: $0).foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) }
    }

    private static func words(_ e: LanSearch.Ending) -> String? {
        switch e {
        case .done: return nil
        case .stopped: return "Stopped. This is what was found until then."
        case .moved: return "This Mac is on another network now, so the search ended."
        case .blocked: return "macOS may not let Tunnels reach your network. Turn Tunnels on under Privacy & Security, Local Network, and search again."
        }
    }

    @ViewBuilder private var networks: some View {
        if model.places.isEmpty {
            NoteBar(text: "This Mac is on no home or office network now, so there is nothing to search.") { EmptyView() }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(model.places) { p in
                    Toggle(isOn: Binding(get: { model.ticked.contains(p.id) }, set: { if $0 { model.ticked.insert(p.id) } else { model.ticked.remove(p.id) } })) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(model.names[p.interface] ?? p.interface), \(p.range)").font(.system(size: 13, weight: .medium))
                            Text("\(p.addresses.count) addresses" + (p.isPart ? ". Your network is bigger: this is the part around this Mac." : "")).font(.system(size: 12)).foregroundStyle(Tint.dim)
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
            .disabled(model.busy)
        }
    }

    private func list(_ f: [LanSearch.Machine]) -> some View {
        let shown = f.filter { (all || $0.hasSSH || $0.hasProxmox) && FindText.matches(text, [$0.name ?? "", $0.line, $0.address, model.known.ssh[$0.address] ?? ""]) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Icon(.search, 15).foregroundStyle(Tint.dim)
                TextField("", text: $text, prompt: Text("Find in \(Wording.count(f.count, "machine"))").foregroundColor(Tint.dim)).textFieldStyle(.plain).font(.system(size: 13)).accessibilityLabel("Find in the machines")
                Toggle("Those without SSH too", isOn: $all).toggleStyle(.checkbox).font(.system(size: 12.5))
            }
            .padding(.horizontal, 12).frame(height: 36).background(Tint.well, in: Capsule())
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(shown) { m in
                        if m.id != shown.first?.id { Rule() }
                        row(m)
                    }
                    if shown.isEmpty { Text("No machine fits.").font(.system(size: 13)).foregroundStyle(Tint.dim).padding(14) }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(height: min(320, CGFloat(max(1, shown.count)) * 53 + 2))
            .whiteCard()
        }
    }

    private func row(_ m: LanSearch.Machine) -> some View {
        let mine = model.known.ssh[m.address], pve = model.known.proxmox.contains(m.address)
        return HStack(spacing: 10) {
            InfoDot(glyph: m.hasProxmox ? .ports : m.hasSSH || mine != nil ? .host : .laptop, kind: m.hasSSH || m.hasProxmox || mine != nil ? .blue : .off)
            TwoLines(m.name ?? mine ?? m.address, (m.name == nil && mine != nil ? m.address + ", " : "") + (mine != nil && !m.hasSSH && !m.hasProxmox ? (m.name == nil ? "" : m.address + ", ") + "in your list" : m.line), size: 13.5)
            if mine != nil || pve { Text(mine.map { $0 == m.name || m.name == nil ? "In your list" : "In your list as \($0)" } ?? "Proxmox in your list").font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(1) }
            if m.hasProxmox, !pve { Button("Add Proxmox…") { proxmox = .init(found: (m.name ?? "", m.address)) }.buttonStyle(.pill(.soft, 28)) }
            if m.hasSSH, mine == nil { Button("Add…") { adding = .init(name: m.name ?? "", address: m.address) }.buttonStyle(.pill(.soft, 28)).accessibilityLabel("Add \(m.name ?? m.address)") }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(minHeight: 52)
    }
}
