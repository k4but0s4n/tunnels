import AppKit
import SwiftUI
import TunnelsCore

/// The servers that are monitored all the time (see `Monitored`): which, and
/// how the connection to each is. Only the window turns one on.
@MainActor
final class MonitorModel: ObservableObject {
    static let shared = MonitorModel()

    /// For the supervisor, which asks from any thread.
    final class Connections: @unchecked Sendable {
        private let lock = NSLock()
        private var now: [Tunnel] = []
        var list: [Tunnel] { lock.lock(); defer { lock.unlock() }; return now }
        /// False when nothing changed.
        func set(_ l: [Tunnel]) -> Bool { lock.lock(); defer { lock.unlock() }; if now == l { return false }; now = l; return true }
    }
    nonisolated let connections = Connections()

    enum State: Equatable {
        case up, connecting
        /// Tunnels can't log in by itself, and why.
        case listed(Monitored.Reason)
        case waiting(String)
        case stopped(String)

        var short: String {
            switch self {
            case .up: return "Connected"
            case .connecting: return "Connecting…"
            case .listed(let why): return why.short
            case .waiting: return "Waiting to connect"
            case .stopped: return "Monitoring stopped"
            }
        }
    }

    @Published private(set) var book = Monitored()
    /// monitored.json can't be read: nothing is written over it.
    private(set) var broken = false
    /// "From Your Terminal List…" is open.
    @Published var picking = false
    @AppStorage("monitorDontAsk") private var dontAsk = false

    /// Whose identity was accepted. Looked up away from the main thread.
    private var known: Set<ServerKey> = []
    /// Whose password is in the Keychain. Looked up with it.
    private var saved: Set<String> = []
    private let helper = Bundle.main.executablePath ?? ""
    private var lookedAt = Date.distantPast
    private var missing: [UUID: Date] = [:]
    private var lastOpen: [ServerKey: Date] = [:]
    private var hosts: [UUID: HostList.Host] = [:]
    private let store = MonitoredStore()

    private init() { if let b = store.load() { book = b } else { broken = true } }
    func passwordStopped(_ id: UUID, _ why: PasswordLogin.Stop) { change { $0.passwordStopped(id, why) } }

    private func change(_ f: (inout Monitored) -> Void) { var b = book; f(&b); write(b); now() }

    private func problem(_ h: HostList.Host) -> Monitored.Reason? {
        Monitored.problem(h, book.entry(h), hasPassword: { saved.contains($0) }) { known.contains($0) }
    }

    func has(_ h: HostList.Host) -> Bool { book.entry(h) != nil }

    private func write(_ b: Monitored) {
        guard b != book else { return }
        guard !broken else { AppModel.shared.showToast("monitored.json in Tunnels\u{2019} folder can\u{2019}t be read, so nothing is written over it."); return }
        do { try store.save(b) } catch { AppModel.shared.showToast("Couldn\u{2019}t save monitored.json: \(error.localizedDescription)"); return }
        book = b
    }

    // MARK: On and off

    /// Turns it on, after saying what that costs. `then`: it was.
    func ask(_ list: [HostList.Host], then: @escaping () -> Void = {}) {
        let new = list.filter { !has($0) }
        guard !new.isEmpty else { return then() }
        let keys = Set(new.flatMap(\.server.servers)), accounts = Self.accounts(new)
        Task {
            known.formUnion(await Self.accepted(keys))
            saved.formUnion(await Self.inKeychain(accounts))
            if new.count == 1, askOne(new[0], then) { return }
            let why = new.map { ($0, problem($0)) }
            let able = why.filter { $0.1 == nil }.map(\.0.name), passwords = why.filter { $0.1 == .password }.map(\.0)
            let not = why.compactMap { h, w in w.flatMap { $0 == .password ? nil : (name: h.name, why: $0.text) } }
            var yes: [HostList.Host] = []
            if !dontAsk || !not.isEmpty || !passwords.isEmpty {
                let q = Wording.monitorQuestion(able: able, not: not, passwords: passwords.map(\.name))
                NSApp.activate()
                let alert = NSAlert()
                alert.messageText = q.title
                alert.informativeText = q.body
                alert.addButton(withTitle: able.isEmpty && passwords.isEmpty ? "Show in Servers" : "Monitor")
                alert.addButton(withTitle: "Cancel")
                alert.showsSuppressionButton = not.isEmpty && passwords.isEmpty
                let ticks = PasswordTicks(passwords)
                if !passwords.isEmpty { alert.accessoryView = ticks.view }
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                yes = ticks.ticked
                if alert.suppressionButton?.state == .on { dontAsk = true }
            }
            var b = book
            for h in new { b.add(h) }
            for h in yes { b.usePassword(h) }
            write(b)
            now()
            if has(new[0]) {
                AppModel.shared.showToast(new.count == 1 ? "\(new[0].name) is under Servers" : "\(new.count) servers are under Servers")
                then()
            }
        }
    }

    /// One server that can be monitored: its button is the yes, also for its
    /// saved password. False when something else is missing.
    private func askOne(_ h: HostList.Host, _ then: () -> Void) -> Bool {
        let p = h.saved?.auth == .password, unknown = !h.server.servers.allSatisfy(known.contains)
        guard Monitored.whyNot(h) == nil, !p || saved.contains(h.saved?.keychainAccount ?? "") else { return false }
        if !dontAsk || p {
            let q = Wording.monitorQuestion(able: p ? [] : [h.name], not: [], passwords: p ? [h.name] : [], check: unknown)
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = q.title
            alert.informativeText = q.body
            alert.addButton(withTitle: "Monitor")
            alert.addButton(withTitle: "Cancel")
            alert.showsSuppressionButton = !p
            guard alert.runModal() == .alertFirstButtonReturn else { return true }
            if alert.suppressionButton?.state == .on, !p { dontAsk = true }
        }
        start(h)
        if has(h) {
            AppModel.shared.showToast("\(h.name) is under Servers")
            then()
        }
        return true
    }

    /// The person pressed a button that says so: no further question, but for
    /// the identity of a server that this Mac doesn't know.
    func start(_ h: HostList.Host) {
        change { $0.start(h) }
        guard has(h) else { return }
        let keys = Set(h.server.servers), accounts = Self.accounts([h])
        Task {
            known.formUnion(await Self.accepted(keys))
            saved.formUnion(await Self.inKeychain(accounts))
            now()
            if problem(h) == .unknown { checkIdentity(h) }
        }
    }

    /// Whether the person can check it here, without a session.
    func canCheck(_ h: HostList.Host) -> Bool { Monitored.toCheck(h) { known.contains($0) } != nil }
    func checkIdentity(_ h: HostList.Host) {
        guard let k = Monitored.toCheck(h, isKnown: { known.contains($0) }) else { return }
        AppModel.shared.show(.trust(TrustTarget(kind: .unknown, host: k.host, port: k.port, tunnelID: nil)))
    }
    /// The person accepted this server's identity.
    func trusted(_ k: ServerKey) { known.insert(k); now() }

    func stop(_ list: [HostList.Host]) {
        var b = book
        for h in list { b.remove(h) }
        write(b)
        now()
    }

    /// These hosts were deleted: at once, not when they were gone for a while.
    func deleted(_ list: [HostList.Host]) {
        var b = book
        b.deleted(list, left: TerminalModel.shared.hostList().all)
        write(b)
    }

    func tryAgain(_ h: HostList.Host) {
        guard let e = book.entry(h) else { return }
        // A password that was refused: once more, because the person says so.
        if e.stopped != nil { return usePassword(h) }
        for s in h.server.servers { known.remove(s) }
        lookedAt = .distantPast
        if connections.list.contains(where: { $0.id == e.id }) { AppModel.shared.supervisor.reconnect(e.id) }
        now()
    }

    /// The person's yes for this server, also after a refusal.
    func usePassword(_ h: HostList.Host) {
        change { $0.usePassword(h) }
        // Where the one that stopped is still there.
        if let id = book.entry(h)?.id, AppModel.shared.supervisor.info(id)?.state.isFailed == true { AppModel.shared.supervisor.reconnect(id) }
    }
    func forgetPassword(_ h: HostList.Host) { change { $0.forgetPassword(h) } }
    /// Another password was typed for this account.
    func passwordSaved(_ account: String) { saved.insert(account); change { $0.passwordSaved(account) } }

    private static func accounts(_ l: some Sequence<HostList.Host>) -> Set<String> { Set(l.compactMap(\.saved).filter { $0.auth == .password }.map(\.keychainAccount)) }

    /// Only whether it is there: the password isn't read.
    nonisolated private static func inKeychain(_ l: Set<String>) async -> Set<String> {
        await Task.detached(priority: .utility) { l.filter { TerminalKeychain.has($0) } }.value
    }

    private func now() { HealthModel.shared.refreshAll() }

    // MARK: The connections

    nonisolated private static func accepted(_ keys: Set<ServerKey>) async -> Set<ServerKey> {
        await Task.detached(priority: .utility) { keys.filter { !HostKeys.knownFingerprints(host: $0.host, port: $0.port).isEmpty } }.value
    }

    /// `open`: the servers that something else has a connection to.
    func tick(_ now: Date, open: Set<ServerKey>) {
        for k in open { lastOpen[k] = now }
        guard !book.list.isEmpty || !connections.list.isEmpty else { return }
        let all = TerminalModel.shared.hostList().all
        var b = book
        b.follow(all)
        hosts = [:]
        for e in b.list {
            if let h = e.find(in: all) { hosts[e.id] = h; missing[e.id] = nil; continue }
            // Its host was deleted. A file that is being written has it back.
            if now.timeIntervalSince(missing[e.id] ?? now) > 60 { b.remove(e.id); missing[e.id] = nil } else { missing[e.id] = missing[e.id] ?? now }
        }
        write(b)
        look(now)
        let info = AppModel.shared.supervisor, was = connections.list
        let used = Set(TerminalModel.shared.tabs.filter(\.isLive).compactMap(\.controlPath))
        var wanted: [UUID: Tunnel] = [:], l: [Monitored.Candidate] = []
        for e in book.list {
            guard let h = hosts[e.id] else { continue }
            let new = Monitored.connection(e, to: h, helper: helper), can = problem(h) == nil
            // Turned off or changed while a session goes over it: kept for that.
            let t = Monitored.kept(was.first { $0.id == e.id }, wanted: can ? new : nil, isUsed: isUsed(e.id, info, used)) ?? new
            wanted[e.id] = t
            l.append(candidate(t, isWanted: can, was, info, used, now))
        }
        for t in was where wanted[t.id] == nil {
            wanted[t.id] = Monitored.kept(t, wanted: nil, isUsed: isUsed(t.id, info, used)) ?? t
            l.append(candidate(t, isWanted: false, was, info, used, now))
        }
        let on = Monitored.running(l)
        if connections.set(l.compactMap { on.contains($0.id) ? wanted[$0.id] : nil }) {
            let m = AppModel.shared.manager
            DispatchQueue.global(qos: .utility).async { m.applyAll() }
            objectWillChange.send()
        }
    }

    private func isUsed(_ id: UUID, _ info: Supervisor, _ used: Set<String>) -> Bool { info.connectionPath(for: id).map(used.contains) == true }

    private func candidate(_ t: Tunnel, isWanted: Bool, _ was: [Tunnel], _ info: Supervisor, _ used: Set<String>, _ now: Date) -> Monitored.Candidate {
        let k = ServerKey(host: t.host, port: t.port), s = info.info(t.id)?.state
        var c = Monitored.Candidate(id: t.id, server: k)
        c.isWanted = isWanted
        c.isRunning = was.contains { $0.id == t.id }
        c.isUp = s?.isUp == true
        c.hasFailed = s?.isFailed == true
        // A session that comes back in a moment brings its connection.
        c.isOpenElsewhere = lastOpen[k].map { now.timeIntervalSince($0) < 30 } == true
        c.isUsed = isUsed(t.id, info, used)
        return c
    }

    private func look(_ now: Date) {
        let keys = Set(hosts.values.flatMap(\.server.servers)).subtracting(known), accounts = Self.accounts(hosts.values).subtracting(saved)
        guard !keys.isEmpty || !accounts.isEmpty, now.timeIntervalSince(lookedAt) > 30 || now < lookedAt else { return }
        lookedAt = now
        Task {
            let new = await Self.accepted(keys)
            let there = await Self.inKeychain(accounts)
            if !new.isEmpty || !there.isEmpty { known.formUnion(new); saved.formUnion(there); self.now() }
        }
    }

    /// The connections that are up, to read over.
    func ways() -> [ServerKey: (tunnel: Tunnel, path: String)] {
        let s = AppModel.shared.supervisor
        return Dictionary(connections.list.compactMap { t in s.connectionPath(for: t.id).map { (ServerKey(host: t.host, port: t.port), (t, $0)) } }, uniquingKeysWith: { a, _ in a })
    }

    /// How a monitored host is. Nil when it isn't one.
    func state(_ h: HostList.Host) -> State? {
        guard let e = book.entry(h) else { return nil }
        if let w = problem(h) { return .listed(w) }
        let k = ServerKey(host: h.server.host, port: h.server.port)
        // Two names of one server have one connection.
        guard let id = connections.list.first(where: { $0.id == e.id })?.id ?? connections.list.first(where: { ServerKey(host: $0.host, port: $0.port) == k })?.id,
              let i = AppModel.shared.supervisor.info(id) else { return HealthModel.shared.isOpen(k) ? .up : .connecting }
        switch i.state {
        case .up: return .up
        case .failed(let m): return .stopped(m.replacingOccurrences(of: "press Reconnect", with: "press Try again"))
        case .waiting(_, .loginLimit): return .waiting(i.lastProblem ?? "It waits for the login limit.")
        case .waiting, .offline, .standby: return .waiting(i.lastProblem ?? "It is tried again by itself.")
        default: return .connecting
        }
    }
}

// MARK: - Views

/// "Monitor in Servers…" and "Stop monitoring", in a host's menu.
struct MonitorButtons: View {
    let list: [HostList.Host]
    @ObservedObject private var model = MonitorModel.shared
    var body: some View {
        if list.contains(where: { !model.has($0) }) { Button("Monitor in Servers…") { model.ask(list) } }
        if list.contains(where: model.has) { Button("Stop monitoring") { model.stop(list) } }
        let own = list.filter { model.book.entry($0)?.usesPassword == true }
        if !own.isEmpty { Button(own.count == 1 ? "Stop using its password" : "Stop using their passwords") { for h in own { model.forgetPassword(h) } } }
    }
}

/// In a host's panel on the Terminal page.
struct MonitorLine: View {
    let host: HostList.Host
    @ObservedObject private var model = MonitorModel.shared
    var body: some View {
        if model.has(host) {
            HStack(spacing: 6) {
                Icon(.check, 14).foregroundStyle(Tint.green)
                Text("Monitored in Servers").font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
                LinkButton("Show") { MainNav.shared.go(.health); MainNav.shared.show(server: ServerKey(host: host.server.host, port: host.server.port)) }
                LinkButton("Stop") { model.stop([host]) }.accessibilityLabel("Stop monitoring \(host.name)")
            }
        } else {
            Button { model.ask([host]) } label: { Tag("Monitor in Servers…", .host) }.buttonStyle(.pill(.soft, 32, wide: true))
        }
    }
}

/// In a server's panel, when it is monitored and isn't read now.
struct MonitorNote: View {
    let host: HostList.Host
    let state: MonitorModel.State
    var body: some View {
        switch state {
        case .up: EmptyView()
        case .connecting: Note("Tunnels connects to it in a moment.")
        case .listed(let why):
            if let a = why.advice {
                InfoBox(kind: .off) {
                    Text(a.title).font(.system(size: 13, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    Note(a.text, size: 12.5, color: Tint.text)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { buttons(why) }
                        VStack(alignment: .leading, spacing: 8) { buttons(why) }
                    }
                }
            } else { Note("\(why.text) It is read while a session or tunnel to it is open.") }
        case .waiting(let why): Note(why)
        case .stopped(let why):
            InfoBox {
                Text("Monitoring stopped").font(.system(size: 13, weight: .semibold))
                Note(why, size: 12.5, color: Tint.text)
                Button("Try again") { MonitorModel.shared.tryAgain(host) }.buttonStyle(.pill(.primary, 28))
            }
        }
    }
}

extension MonitorNote {
    /// Nothing is logged in to before the person presses the sheet's own button.
    @ViewBuilder private func buttons(_ why: Monitored.Reason) -> some View {
        switch why {
        case .password:
            Button("Use the saved password") { MonitorModel.shared.usePassword(host) }.buttonStyle(.pill(.primary, 28)).help("Tunnels logs in with it by itself, to this server only")
            keySetup(.soft)
        case .noPassword:
            edit("Edit host…", .primary)
            keySetup(.soft)
        case .publicPassword:
            keySetup(.primary)
            session(.soft)
        case .stopped(.more):
            keySetup(.primary)
            again(.soft)
        case .stopped:
            edit("Edit host…", .primary)
            again(.soft)
        case .noKey: edit("Pick a key…", .primary)
        case .unknown where MonitorModel.shared.canCheck(host):
            Button("Check its identity…") { MonitorModel.shared.checkIdentity(host) }.buttonStyle(.pill(.primary, 28)).help("Shows its fingerprint. Nothing is logged in to before you accept it")
        default: session(.primary)
        }
    }

    @ViewBuilder private func keySetup(_ k: Pill.Kind) -> some View {
        if let own = host.saved.flatMap({ HostsModel.shared.host($0.id) }) { Button("Set up a key…") { HostsModel.shared.keySetup = own }.buttonStyle(.pill(k, 28)) }
    }
    private func edit(_ title: String, _ k: Pill.Kind) -> some View { Button(title) { HostsModel.shared.editInServers(host) }.buttonStyle(.pill(k, 28)) }
    private func again(_ k: Pill.Kind) -> some View {
        Button("Try again") { MonitorModel.shared.tryAgain(host) }.buttonStyle(.pill(k, 28)).help("One login with the saved password")
    }

    private func session(_ k: Pill.Kind) -> some View {
        Button("Open a session") { TerminalModel.shared.open(host); MainNav.shared.go(.session) }.buttonStyle(.pill(k, 28)).help("One login")
    }
}

/// In the question: the servers whose saved password Tunnels may use, each
/// with a tick that is off.
@MainActor
private final class PasswordTicks {
    let view: NSView
    private let boxes: [(HostList.Host, NSButton)]
    var ticked: [HostList.Host] { boxes.filter { $0.1.state == .on }.map(\.0) }

    init(_ hosts: [HostList.Host]) {
        boxes = hosts.map { h in
            let b = NSButton(checkboxWithTitle: "Use the saved password for \(h.name)", target: nil, action: nil)
            b.state = .off
            b.toolTip = h.address
            b.lineBreakMode = .byTruncatingMiddle
            return (h, b)
        }
        let row = 24.0, width = 300.0, all = NSView(frame: NSRect(x: 0, y: 0, width: width, height: row * Double(max(1, hosts.count))))
        for (i, b) in boxes.enumerated() {
            b.1.frame = NSRect(x: 0, y: all.frame.height - row * Double(i + 1), width: width, height: row)
            all.addSubview(b.1)
        }
        guard hosts.count > 6 else { view = all; return }
        let s = NSScrollView(frame: NSRect(x: 0, y: 0, width: width + 16, height: row * 6))
        s.documentView = all
        s.hasVerticalScroller = true
        s.drawsBackground = false
        all.scroll(NSPoint(x: 0, y: all.frame.height))
        view = s
    }
}

/// "From Your Terminal List…": pick the hosts to monitor.
struct MonitorPicker: View {
    @ObservedObject private var model = MonitorModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var picked: Set<String> = []

    var body: some View {
        let all = TerminalModel.shared.hostList(), left = all.all.filter { !model.has($0) }
        let shown = all.sections.map { s in (s.title, s.hosts.filter { FindText.matches(text, [$0.name, $0.address, s.title] + $0.tags) }) }.filter { !$0.1.isEmpty }
        let fits = shown.flatMap(\.1).filter { !model.has($0) }
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Monitor servers from your Terminal list").font(.system(size: 17, weight: .bold)).accessibilityAddTraits(.isHeader)
                Text("Pick those you want under Servers all the time. You see what it costs before Tunnels logs in anywhere.").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            HStack(spacing: 10) {
                Icon(.search, 15).foregroundStyle(Tint.dim)
                TextField("", text: $text, prompt: Text("Find in \(Wording.count(all.all.count, "host"))").foregroundColor(Tint.dim)).textFieldStyle(.plain).font(.system(size: 13)).accessibilityLabel("Find a host")
                if !fits.isEmpty {
                    let every = fits.allSatisfy { picked.contains($0.id) }
                    LinkButton(every ? "None" : text.isEmpty ? "All" : "All \(fits.count)") { for h in fits { if every { picked.remove(h.id) } else { picked.insert(h.id) } } }
                }
            }
            .padding(.horizontal, 12).frame(height: 36).background(Tint.well, in: Capsule())
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(shown, id: \.0) { title, hosts in
                        Text(title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tint.dim).padding(EdgeInsets(top: 10, leading: 12, bottom: 4, trailing: 12)).accessibilityAddTraits(.isHeader)
                        ForEach(hosts) { row($0) }
                    }
                    if shown.isEmpty { Text(all.all.isEmpty ? "There is no host in your Terminal list yet." : "No host fits.").font(.system(size: 13)).foregroundStyle(Tint.dim).padding(14) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 340)
            .whiteCard()
            HStack(spacing: 8) {
                Text(picked.isEmpty ? "" : "\(picked.count) picked").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                Spacer(minLength: 8)
                Button("Cancel") { dismiss() }.buttonStyle(.pill()).keyboardShortcut(.cancelAction)
                Button("Monitor…") {
                    let new = left.filter { picked.contains($0.id) }
                    model.ask(new) { dismiss(); if let h = new.first { MainNav.shared.show(server: ServerKey(host: h.server.host, port: h.server.port)) } }
                }.buttonStyle(.pill(.primary)).keyboardShortcut(.defaultAction).disabled(picked.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func row(_ h: HostList.Host) -> some View {
        let on = model.has(h)
        return Toggle(isOn: Binding(get: { on || picked.contains(h.id) }, set: { if $0 { picked.insert(h.id) } else { picked.remove(h.id) } })) {
            HStack(spacing: 8) {
                Text(h.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(h.address).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if on { Text("Monitored").font(.system(size: 12)).foregroundStyle(Tint.dim) }
            }
            .contentShape(Rectangle())
        }
        .toggleStyle(.checkbox).disabled(on)
        .padding(.horizontal, 12).frame(height: 30)
        .accessibilityLabel("\(h.name), \(h.address)")
    }
}
