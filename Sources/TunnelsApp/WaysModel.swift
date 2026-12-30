import SwiftUI
import TunnelsCore

/// More than one way to a server: the saved ways, and which can be used now.
@MainActor
final class WaysModel: ObservableObject {
    static let shared = WaysModel()

    /// The ways being edited, a copy until they are saved.
    struct Draft: Identifiable {
        var server: ServerKey
        var tunnel: Tunnel
        var ways: [ServerWay]
        var isNew: Bool
        var id: ServerKey { server }
    }

    @Published private(set) var book: WaysBook
    /// The file is there and can't be read: nothing is written over it.
    private let broken: Bool
    @Published var draft: Draft?
    @Published private(set) var vpnOn: Set<UUID> = []
    /// Published, so the pages follow the network.
    @Published private(set) var wifi: MacWiFi.Seen = .none
    private var supervisor: Supervisor?
    private var looking = false

    private init() {
        let b = WaysStore().load()
        book = b ?? WaysBook()
        broken = b == nil
    }

    func start(_ s: Supervisor) {
        supervisor = s
        s.setWays(book)
        s.onWayWorked = { id, at in
            Task { @MainActor in
                let m = WaysModel.shared
                m.book.worked[id] = at
                m.write()
            }
        }
        lookForVPN()
    }

    var usesWiFi: Bool {
        book.servers.flatMap(\.ways).contains { if case .wifi = $0.when { return true }; return false }
    }

    func saw(_ s: MacWiFi.Seen) { if wifi != s { wifi = s } }

    /// Why a way for a Wi-Fi isn't used now.
    var otherWiFi: String {
        switch wifi {
        case .on: return "Other Wi-Fi"
        case .none: return "Not on Wi-Fi"
        case .notAsked, .notAllowed: return "Wi-Fi not known"
        }
    }

    /// The same in the sheet, with the network's name when it is known. Others
    /// choose that name, so it is shown as text and kept short.
    var nowOn: String {
        if case .on(let name) = wifi { return "Now on \(Self.quoted(name, 14))" }
        return otherWiFi
    }

    static func quoted(_ name: String, _ limit: Int = 20) -> String { "\u{201C}\(SafeText.line(name, limit: limit))\u{201D}" }

    var hidesWiFi: Bool { wifi == .notAsked || wifi == .notAllowed }

    /// Which ways go through a VPN that is on. The names are looked up, so
    /// not here on the main thread.
    func lookForVPN() {
        guard !looking, let supervisor else { return }
        let list = book.servers
        guard list.flatMap(\.ways).contains(where: { $0.when == .vpn }) else { return }
        looking = true
        Task.detached(priority: .utility) {
            let on = VPNRoute.on(list)
            supervisor.setVPN(on: on)
            await MainActor.run {
                WaysModel.shared.looking = false
                if WaysModel.shared.vpnOn != on { WaysModel.shared.vpnOn = on }
            }
        }
    }

    // MARK: Words

    /// "VPN" on a tunnel's row, when it doesn't go the first way.
    func tag(_ t: Tunnel, _ way: ServerWay?) -> String? {
        guard let way, let w = book.ways(for: t), w.ways.count > 1, w.ways.first?.id != way.id else { return nil }
        return way.name
    }

    static func glyph(_ w: ServerWay) -> Glyph {
        switch w.kind {
        case .home: return .home
        case .vpn: return .share
        case .jump: return .hop
        case .direct: return .host
        }
    }

    /// "Home Assistant, Media server and the terminal host"
    func usedBy(_ s: ServerKey) -> String {
        var names = AppModel.shared.tunnels.filter { ServerKey(host: $0.host, port: $0.port) == s && !$0.isShare }.map(\.name)
        if names.count > 3 { names = Array(names.prefix(2)) + ["\(names.count - 2) more"] }
        if HostsModel.shared.hosts.contains(where: { ServerKey(host: $0.host, port: $0.port) == s }) { names.append("the terminal host") }
        guard let last = names.last else { return "Used by nothing yet" }
        return "Used by " + (names.count == 1 ? last : names.dropLast().joined(separator: ", ") + " and " + last)
    }

    // MARK: Changing them

    func edit(_ t: Tunnel) {
        guard !broken else { AppModel.shared.showToast("ways.json can't be read. Move it away first, so nothing in it is lost."); return }
        let s = ServerKey(host: t.host, port: t.port)
        let now = book.ways(of: s)
        draft = Draft(server: s, tunnel: t, ways: now?.ways ?? [ServerWays.first(for: t)], isNew: now == nil)
    }

    /// Saves the draft. Returns what is wrong, in words.
    func save(_ d: Draft) -> String? {
        let w = ServerWays(server: d.server, ways: d.ways)
        if let p = w.problem { return p }
        var next = book
        // One way that goes as the tunnel does is no choice at all.
        if d.ways.count == 1, d.ways[0].when == .always, ServerKey(host: d.ways[0].host, port: d.ways[0].port) == d.server, d.ways[0].jumps == d.tunnel.jumpChain {
            next.remove(d.server)
        } else { next.set(w) }
        do { try WaysStore().save(next) } catch { return "Couldn't save the ways: \(error.localizedDescription)" }
        book = next
        supervisor?.setWays(next)
        lookForVPN()
        AppModel.shared.readWiFi()
        return nil
    }

    /// The ways with a new key for a server in between, after it was checked.
    /// The supervisor gets them with the tunnels, so nothing starts again.
    func takeKeys(_ servers: [ServerWays]) throws -> WaysBook {
        var next = book
        next.servers = servers
        if next != book {
            try WaysStore().save(next)
            book = next
        }
        return next
    }

    private func write() { if !broken { try? WaysStore().save(book) } }

    /// Servers a way can go through, with the key each logs in with.
    func jumpChoices(except s: ServerKey) -> [(name: String, jumps: [JumpHost])] {
        TerminalModel.shared.hostList().all.compactMap { h in
            guard ServerKey(host: h.server.host, port: h.server.port) != s, h.saved?.auth != .password, h.server.agent == nil, !h.server.keyPath.isEmpty else { return nil }
            return (h.name, h.server.jumpChain + [JumpHost(host: h.server.host, port: h.server.port, user: h.server.user, keyPath: h.server.keyPath)])
        }
    }
}

struct WaysSheetHost: ViewModifier {
    @ObservedObject private var ways = WaysModel.shared
    func body(content: Content) -> some View {
        content.sheet(item: $ways.draft) { d in WaysSheet(draft: d).foregroundStyle(Tint.text).background(Tint.card).tint(Tint.blue) }
    }
}

/// "Ways to reach media-1", in the tunnel's details.
struct WaysList: View {
    @ObservedObject private var model = WaysModel.shared
    let tunnel: Tunnel
    let ways: ServerWays
    /// The way in use. Nil until the tunnel is up: this view is drawn again
    /// only when what it is given changes.
    let now: ServerWay?
    let offline: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Ways to reach \(Wording.shortHost(tunnel.host))").font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 6)
                LinkButton("Edit", size: 13) { model.edit(tunnel) }
            }
            ForEach(ways.ways) { w in
                let on = w.id == now?.id
                HStack(spacing: 8) {
                    InfoDot(glyph: WaysModel.glyph(w), kind: on ? .ok : .off, size: 24)
                    Text(w.name).font(.system(size: 13, weight: on ? .semibold : .regular)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(word(w, on)).font(.system(size: 12.5, weight: on ? .semibold : .regular)).foregroundStyle(on ? Tint.green : Tint.dim)
                }
                .help(Wording.wayAddress(w))
                .accessibilityElement(children: .combine)
            }
            WiFiBox(ways: ways.ways)
        }
    }

    private func word(_ w: ServerWay, _ on: Bool) -> String {
        if on { return "In use" }
        if offline { return "No network" }
        if AppModel.shared.supervisor.fits(w) { return "Ready" }
        switch w.when {
        case .wifi: return model.otherWiFi
        case .vpn: return "VPN is off"
        case .always: return "Ready"
        }
    }
}

/// macOS doesn't tell Tunnels the Wi-Fi's name: a way for one is never used
/// until it does, so say so, with the button that changes it.
private struct WiFiBox: View {
    @ObservedObject private var model = WaysModel.shared
    let needed: Bool

    init(needed: Bool) { self.needed = needed }
    init(ways: [ServerWay]) { needed = ways.contains { if case .wifi = $0.when { return true }; return false } }

    var body: some View {
        if needed, model.hidesWiFi {
            InfoBox {
                Note("Tunnels can\u{2019}t see which Wi-Fi this Mac is on, so it skips the ways for a Wi-Fi. macOS counts the name as your location: allow Tunnels in Location Services. It keeps no location.", color: Tint.text)
                Button("Open Location Services") {
                    MacWiFi.shared.askIfNeeded()
                    MacWiFi.shared.openSettings()
                }.buttonStyle(.pill(.primary, 28))
            }
        }
    }
}

/// The sheet: the ways in their order, drag to change it.
struct WaysSheet: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = WaysModel.shared
    @Environment(\.dismiss) private var dismiss
    @State var draft: WaysModel.Draft
    @State private var editing: ServerWay?
    @State private var problem: String?

    var body: some View {
        if let w = editing {
            WayForm(way: w, server: draft.server, isNew: !draft.ways.contains { $0.id == w.id }) { done in
                if let done {
                    if let i = draft.ways.firstIndex(where: { $0.id == done.id }) { draft.ways[i] = done } else { draft.ways.append(done) }
                }
                problem = nil
                editing = nil
            }
        } else { list }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ways to reach \(Wording.shortHost(draft.server.host))").font(.system(size: 17, weight: .bold))
                    Text(Wording.waysIntro).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                }
                Spacer(minLength: 8)
                Button { editing = ServerWay(name: "", host: "", when: .vpn) } label: { Tag("Add a way", .plus) }
                    .buttonStyle(.pill()).disabled(draft.ways.count >= ServerWays.most)
            }
            VStack(spacing: 0) {
                ForEach(Array(draft.ways.enumerated()), id: \.element.id) { i, w in
                    row(i, w)
                    if i + 1 < draft.ways.count { Rule() }
                }
            }
            .whiteCard()
            WiFiBox(ways: draft.ways)
            HStack(alignment: .top, spacing: 12) {
                promise(.shield, "Same server, whichever way", Wording.waysIdentity)
                promise(.lock, "One login limit for all of them", Wording.waysLimit(draft.ways.count))
            }
            .fixedSize(horizontal: false, vertical: true)
            if let problem { Text(problem).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.red) }
            HStack(spacing: 8) {
                Text(model.usedBy(draft.server)).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(1)
                Spacer(minLength: 8)
                Button("Cancel") { dismiss() }.buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                Button("Save") { problem = model.save(draft); if problem == nil { dismiss() } }.buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 720)
    }

    private func row(_ i: Int, _ w: ServerWay) -> some View {
        let s = status(w)
        return HStack(spacing: 12) {
            Icon(.grip, 16, weight: 2.4).foregroundStyle(Tint.dim)
            Text("\(i + 1)").font(.system(size: 14, weight: .bold)).foregroundStyle(Tint.dim).frame(width: 12, alignment: .leading)
            InfoDot(glyph: WaysModel.glyph(w), kind: .blue)
            TwoLines(w.name, Wording.wayAddress(w))
            VStack(alignment: .leading, spacing: 1) {
                Text(s.text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(s.good ? Tint.green : Tint.dim)
                Text(Wording.wayWhen(w, isLast: i + 1 == draft.ways.count && i > 0)).font(.system(size: 12)).foregroundStyle(Tint.dim)
            }
            .lineLimit(1)
            .frame(width: 176, alignment: .leading)
            IconMenu(glyph: .more, label: "More for \(w.name)") {
                Button("Edit…") { editing = w }
                Button("Move up") { move(i, to: i - 1) }.disabled(i == 0)
                Button("Move down") { move(i, to: i + 1) }.disabled(i + 1 == draft.ways.count)
                Divider()
                Button("Remove", role: .destructive) { draft.ways.removeAll { $0.id == w.id } }.disabled(draft.ways.count == 1)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 13)
        .contentShape(Rectangle())
        .draggable(w.id.uuidString)
        .dropDestination(for: String.self) { ids, _ in
            guard let from = draft.ways.firstIndex(where: { $0.id.uuidString == ids.first }) else { return false }
            move(from, to: i)
            return true
        }
    }

    private func move(_ from: Int, to: Int) {
        guard draft.ways.indices.contains(from), draft.ways.indices.contains(to), from != to else { return }
        draft.ways.insert(draft.ways.remove(at: from), at: to)
    }

    private func status(_ w: ServerWay) -> (text: String, good: Bool) {
        if app.tunnels.contains(where: { ServerKey(host: $0.host, port: $0.port) == draft.server && app.state($0.id).isUp && app.info[$0.id]?.way?.id == w.id }) { return ("In use now", true) }
        if !app.supervisor.fits(w), model.book.servers.contains(where: { $0.ways.contains(w) }) {
            switch w.when {
            case .wifi: return (model.nowOn, false)
            case .vpn: return ("The VPN is off", false)
            case .always: break
            }
        }
        if let at = model.book.worked[w.id] { return ("Checked " + Wording.agoLong(at, now: app.now), true) }
        return ("Not used yet", false)
    }

    private func promise(_ g: Glyph, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Icon(g, 17).foregroundStyle(Tint.green)
                Text(title).font(.system(size: 13, weight: .semibold))
            }
            Note(text)
            Spacer(minLength: 0)
        }
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Tint.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// One way: where it goes, and when.
private struct WayForm: View {
    @ObservedObject private var model = WaysModel.shared
    @State var way: ServerWay
    let server: ServerKey
    let isNew: Bool
    let done: (ServerWay?) -> Void
    @State private var kind: Kind = .vpn
    @State private var networks = ""
    @State private var port = "22"
    @State private var problem: String?

    private enum Kind: String, CaseIterable, Identifiable {
        case wifi = "On a Wi-Fi", vpn = "Over a VPN", jump = "Through a server", other = "Anywhere"
        var id: String { rawValue }
    }

    var body: some View {
        let choices = model.jumpChoices(except: server)
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "Add a way" : "Edit \(way.name)").font(.system(size: 17, weight: .bold))
            Picker("When", selection: $kind) { ForEach(Kind.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            line("Name") { TextField(placeholder, text: $way.name) }
            if kind == .jump {
                line("Through") {
                    PickMenu(way.jumps.isEmpty ? "Choose a server" : way.jumps.map { Wording.shortHost($0.host) }.joined(separator: ", then ")) {
                        ForEach(choices.indices, id: \.self) { i in Button(choices[i].name) { way.jumps = choices[i].jumps } }
                    }
                }
            }
            line("Address") {
                HStack(spacing: 8) {
                    TextField(kind == .jump ? "As that server knows it: media-1.lan" : "192.168.1.20 or a name", text: $way.host)
                    Text("Port").foregroundStyle(Tint.dim)
                    TextField("22", text: $port).frame(width: 64)
                }
            }
            if kind == .wifi {
                line("Wi-Fi") {
                    HStack(spacing: 8) {
                        TextField("Home", text: $networks)
                        if let now = MacWiFi.shared.current() { Button("Use \(WaysModel.quoted(now))") { networks = now }.buttonStyle(.pill(.soft, 26)) }
                    }
                }
                WiFiBox(needed: true)
                Note("Several names: put a comma between them.")
            }
            if kind == .vpn { Note("Used while this Mac reaches that address through a VPN, such as Tailscale or WireGuard.") }
            if kind == .jump { Note("The server in between has its own login and its own limit, with the key you use for it.") }
            Note("The server there has to show the identity you trusted for \(Wording.shortHost(server.host)).")
            if let problem { Text(problem).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Tint.red) }
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }.buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Done", action: finish).buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction)
            }
        }
        .textFieldStyle(.roundedBorder)
        .font(.system(size: 13))
        .padding(24)
        .frame(width: 560)
        .onAppear {
            port = String(way.port)
            if case .wifi(let n) = way.when { kind = .wifi; networks = n.joined(separator: ", ") } else if !way.jumps.isEmpty { kind = .jump } else { kind = way.when == .vpn ? .vpn : .other }
            model.saw(MacWiFi.shared.seen())
        }
        .onReceive(NotificationCenter.default.publisher(for: MacWiFi.permissionChanged)) { _ in model.saw(MacWiFi.shared.seen()) }
    }

    private var placeholder: String {
        switch kind {
        case .wifi: return "At home"
        case .vpn: return "VPN"
        case .jump: return "Through " + (way.jumps.last.map { Wording.shortHost($0.host) } ?? "bastion")
        case .other: return "Direct"
        }
    }

    private func finish() {
        var w = way
        w.name = w.name.trimmingCharacters(in: .whitespaces)
        if w.name.isEmpty { w.name = placeholder }
        w.host = w.host.trimmingCharacters(in: .whitespaces)
        w.port = Int(port.trimmingCharacters(in: .whitespaces)) ?? 0
        if kind != .jump { w.jumps = [] } else if w.jumps.isEmpty { problem = "Choose the server it goes through."; return }
        switch kind {
        case .wifi: w.when = .wifi(networks.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
        case .vpn: w.when = .vpn
        case .jump, .other: w.when = .always
        }
        if let p = w.problem { problem = p; return }
        done(w)
    }

    private func line<C: View>(_ name: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 12) {
            Text(name).foregroundStyle(Tint.dim).frame(width: 72, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }
}
