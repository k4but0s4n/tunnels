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
    /// Other networks that the person typed, kept until they remove them.
    @Published private(set) var typed: [String] = (UserDefaults.standard.stringArray(forKey: "searchNetworks") ?? []).filter { LanSearch.range($0).range == $0 }
    /// Those of servers in their lists, and which.
    @Published private(set) var suggested: [(range: String, names: [String])] = []
    /// Asked in the last search, and those where nothing answered.
    @Published private(set) var searched: [LanSearch.Place] = []
    @Published private(set) var silent: [LanSearch.Place] = []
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
        // Another network is never ticked by itself, also not one from before.
        if new != places { (places, ticked) = (new, Set(new.prefix(1).map(\.id))) }
        refresh()
    }

    func other(_ range: String) -> LanSearch.Place? { LanSearch.routed(range, over: places) }

    /// All that can be ticked, in the sheet's order.
    var choices: [LanSearch.Place] { places + (typed + suggested.map(\.range)).compactMap(other) }
    var chosen: [LanSearch.Place] { choices.filter { ticked.contains($0.id) } }

    /// Adds what was typed, ticked. Else says why not.
    func add(_ text: String) -> String? {
        let r = LanSearch.range(text)
        guard let range = r.range else { return r.problem }
        guard !places.isEmpty else { return "This Mac is on no home or office network now." }
        guard let p = other(range) else { return "This Mac is on that network itself: it is in the list above." }
        if !typed.contains(range) {
            guard typed.count < LanSearch.most else { return "\(LanSearch.most) networks are enough. Remove one first." }
            keep(typed + [range])
        }
        ticked.insert(p.id)
        return nil
    }

    func remove(_ range: String) {
        if let p = other(range) { ticked.remove(p.id) }
        keep(typed.filter { $0 != range })
    }

    private func keep(_ l: [String]) {
        typed = l
        UserDefaults.standard.set(l, forKey: "searchNetworks")
        refresh()
    }

    func search() {
        let l = chosen
        guard !busy, !l.isEmpty, l.count <= LanSearch.most, Date() >= next else { return }
        (busy, found, ending, progress, halt, searched, silent) = (true, [], nil, (0, 0), Halt(), l, [])
        let halt = halt, wire = wire, now = Date()
        asked = asked.filter { now.timeIntervalSince($0.value.at) < 600 }
        let before = asked.mapValues(\.reply)
        Task {
            await take(Self.lists())
            let skip = Set(known.ssh.keys), old = Set(before.keys)
            let sizes = l.map { LanSearch.count($0, known: skip, asked: old) }, total = sizes.reduce(0, +)
            var all: [LanSearch.Machine] = [], end = LanSearch.Ending.done
            for (n, p) in l.enumerated() where !halt.stopped {
                let past = sizes[..<n].reduce(0, +), sofar = all
                let r = await Task.detached(priority: .userInitiated) {
                    LanSearch.run(p, known: skip, asked: before, wire: wire, stop: { halt.stopped }) { d, of, m in
                        if d % 16 == 0 || d == of { Task { @MainActor in LanModel.shared.step(past + d, total, sofar + m, halt) } }
                    }
                }.value
                all += r.found
                for (a, x) in r.asked where asked[a] == nil { asked[a] = (x, now) }
                if r.ending == .nothing { silent.append(p) } else if r.ending != .done { end = r.ending }
                // Not on that network any more, or macOS lets nothing out: the
                // rest would only say the same.
                if r.ending == .moved || r.ending == .blocked { break }
            }
            (busy, found, ending, next) = (false, LanSearch.sorted(all), halt.stopped ? .stopped : end, Date().addingTimeInterval(LanSearch.pause))
        }
    }

    private func step(_ d: Int, _ of: Int, _ m: [LanSearch.Machine], _ h: Halt) {
        guard busy, h === halt, d >= progress.done else { return }
        (progress, found) = ((d, of), m)
    }

    func stop() { halt.stop() }

    /// The addresses of the servers that are listed already. One behind a
    /// jump host may have the same address on another network.
    private static func lists() async -> Known {
        let hosts = TerminalModel.shared.hostList().all.filter { $0.server.jumpChain.isEmpty && $0.saved?.proxy == nil }.map { ($0.server.host, $0.name) }
        let pve = ProxmoxModel.shared.servers.map(\.host)
        return await withTaskGroup(of: Known.self) { g in
            for (h, n) in hosts { g.addTask { LanSearch.resolve(h).map { Known(ssh: [$0: n]) } ?? Known() } }
            for h in pve { g.addTask { LanSearch.resolve(h).map { Known(proxmox: [$0]) } ?? Known() } }
            var all = Known()
            for await k in g { all.ssh.merge(k.ssh) { a, _ in a }; all.proxmox.formUnion(k.proxmox) }
            return all
        }
    }

    func refresh() { Task { await take(Self.lists()) } }

    private func take(_ k: Known) {
        known = k
        let l = k.ssh.map { (address: $0.key, name: $0.value) } + k.proxmox.map { a in (address: a, name: k.ssh[a] ?? "a virtualization host") }
        // One that is ticked stays where it is.
        suggested = LanSearch.suggested(l, here: places, typed: typed)
    }
}

struct LanSheet: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = LanModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var all = true
    @State private var adding: AddServerSheet.Start?
    @State private var proxmox: ProxmoxModel.Draft?
    @State private var typing = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Find machines on your network").font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("Only through your Wi-Fi or cable, never over a VPN, and only when you press Search.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            networks
            if model.found == nil {
                Note("Tunnels opens a connection to three ports of each address, 22 for SSH, 8006 for Proxmox and 902 for ESXi, and closes it again. It logs in nowhere and sends nothing. On a network that isn\u{2019}t yours, ask first: a search can look like an attack.")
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
            else if model.found != nil, model.ending == .done, model.silent.isEmpty { Text("No machine answered.").font(.system(size: 13)).foregroundStyle(Tint.dim) }
            if !model.busy, !model.silent.isEmpty {
                NoteBar(text: "Nothing at all answered in \(model.silent.map(\.range).joined(separator: ", ")). A firewall between your networks may not let this Mac in there, or there is no such network.") { EmptyView() }
            }
            HStack(spacing: 8) {
                let wait = Int(model.next.timeIntervalSince(app.now).rounded(.up))
                if !model.busy, wait > 0 { Text("Search again in \(wait) s").font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Tint.dim) }
                else if !model.busy, model.found == nil, !model.chosen.isEmpty { Text(cost(model.chosen)).font(.system(size: 12.5)).foregroundStyle(Tint.dim) }
                Spacer(minLength: 8)
                Button("Close") { model.stop(); dismiss() }.buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                if model.busy { Button("Stop") { model.stop() }.buttonStyle(.pill(.soft)) }
                else { Button(model.found == nil ? "Search" : "Search again") { model.search() }.buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction).disabled(model.chosen.isEmpty || model.chosen.count > LanSearch.most || wait > 0) }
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
        case .done, .nothing: return nil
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
                    tick(p, "\(model.names[p.interface] ?? p.interface), \(p.range)", "\(p.addresses.count) addresses" + (p.isPart ? ". Your network is bigger: this is the part around this Mac." : ""))
                }
                let others = model.typed.compactMap(model.other), more = model.suggested.compactMap { s in model.other(s.range).map { ($0, s.names) } }
                if !others.isEmpty || !more.isEmpty {
                    Text("Other networks, through your router").font(.system(size: 12, weight: .semibold)).foregroundStyle(Tint.dim).padding(.top, 4).accessibilityAddTraits(.isHeader)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(others) { p in
                                HStack(spacing: 8) {
                                    tick(p, p.range, "\(p.addresses.count) addresses")
                                    Spacer(minLength: 0)
                                    Button { model.remove(p.range) } label: { Icon(.close, 13) }.buttonStyle(.round(.ghost, 22)).help("Remove \(p.range)").accessibilityLabel("Remove \(p.range)")
                                }
                            }
                            ForEach(more, id: \.0.id) { p, names in tick(p, p.range, "From your lists: " + Wording.names(names)) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: min(116, CGFloat(others.count + more.count) * 41))
                }
                HStack(spacing: 8) {
                    TextField("Add a network, such as 10.40.20.0/24", text: $typing).textFieldStyle(.roundedBorder).font(.system(size: 13)).frame(width: 270).onSubmit(add).accessibilityLabel("Add a network")
                    Button("Add", action: add).buttonStyle(.pill(.soft, 28)).disabled(typing.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(.top, 2)
                if let problem { Text(problem).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.red).fixedSize(horizontal: false, vertical: true) }
                if model.chosen.contains(where: \.isRouted) { Note("In another network only machines that answer on one of the three ports show. A firewall between your networks can hide them.", size: 12) }
                if model.chosen.count > LanSearch.most { Text("Pick at most \(LanSearch.most) networks at a time.").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.amber) }
            }
            .disabled(model.busy)
        }
    }

    private func add() {
        problem = model.add(typing)
        if problem == nil { typing = "" }
    }

    private func tick(_ p: LanSearch.Place, _ title: String, _ under: String) -> some View {
        Toggle(isOn: Binding(get: { model.ticked.contains(p.id) }, set: { if $0 { model.ticked.insert(p.id) } else { model.ticked.remove(p.id) } })) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(under).font(.system(size: 12)).foregroundStyle(Tint.dim).lineLimit(1)
            }
        }
        .toggleStyle(.checkbox)
    }

    private func cost(_ l: [LanSearch.Place]) -> String {
        "\(Wording.count(l.count, "network")), \(l.map(\.addresses.count).reduce(0, +)) addresses"
    }

    private func list(_ f: [LanSearch.Machine]) -> some View {
        let shown = f.filter { (all || $0.isKnown) && FindText.matches(text, [$0.name ?? "", $0.line, $0.address, model.known.ssh[$0.address] ?? ""]) }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Icon(.search, 15).foregroundStyle(Tint.dim)
                TextField("", text: $text, prompt: Text("Find in \(Wording.count(f.count, "machine"))").foregroundColor(Tint.dim)).textFieldStyle(.plain).font(.system(size: 13)).accessibilityLabel("Find in the machines")
                Toggle("Those without SSH too", isOn: $all).toggleStyle(.checkbox).font(.system(size: 12.5))
            }
            .padding(.horizontal, 12).frame(height: 36).background(Tint.well, in: Capsule())
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(groups(shown), id: \.title) { g in
                        if !g.title.isEmpty {
                            Text("\(g.title), \(g.list.count)").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tint.dim)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(EdgeInsets(top: 10, leading: 12, bottom: 2, trailing: 12)).accessibilityAddTraits(.isHeader)
                        }
                        ForEach(g.list) { m in
                            if m.id != g.list.first?.id { Rule() }
                            row(m)
                        }
                    }
                    if shown.isEmpty { Text("No machine fits.").font(.system(size: 13)).foregroundStyle(Tint.dim).padding(14) }
                }
                .frame(maxWidth: .infinity)
            }
            .frame(height: min(model.typed.isEmpty && model.suggested.isEmpty ? 320 : 200, CGFloat(max(1, shown.count)) * 53 + (model.searched.count > 1 ? CGFloat(groups(shown).count) * 26 : 0) + 2))
            .whiteCard()
        }
    }

    /// By network, when several were searched.
    private func groups(_ l: [LanSearch.Machine]) -> [(title: String, list: [LanSearch.Machine])] {
        guard model.searched.count > 1 else { return l.isEmpty ? [] : [("", l)] }
        return model.searched.map { p in (p.range, l.filter { p.may($0.address) }) }.filter { !$0.1.isEmpty }
    }

    private func row(_ m: LanSearch.Machine) -> some View {
        let mine = model.known.ssh[m.address], pve = model.known.proxmox.contains(m.address)
        return HStack(spacing: 10) {
            InfoDot(glyph: m.hasProxmox || m.hasESXi ? .ports : m.hasSSH || mine != nil ? .host : .laptop, kind: m.isKnown || mine != nil ? .blue : .off)
            TwoLines(m.name ?? mine ?? m.address, (m.name == nil && mine != nil ? m.address + ", " : "") + (mine != nil && !m.isKnown ? (m.name == nil ? "" : m.address + ", ") + "in your list" : m.line), size: 13.5)
            if mine != nil || pve { Text(mine.map { $0 == m.name || m.name == nil ? "In your list" : "In your list as \($0)" } ?? "\(m.hasESXi ? "ESXi" : "Proxmox") in your list").font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(1) }
            if m.hasProxmox || m.hasESXi, !pve { Button(m.hasESXi ? "Add ESXi…" : "Add Proxmox…") { proxmox = .init(found: (m.name ?? "", m.address), kind: m.hasESXi ? .esxi : .proxmox) }.buttonStyle(.pill(.soft, 28)) }
            if m.hasSSH, mine == nil { Button("Add…") { adding = .init(name: m.name ?? "", address: m.address) }.buttonStyle(.pill(.soft, 28)).accessibilityLabel("Add \(m.name ?? m.address)") }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .frame(minHeight: 52)
    }
}
