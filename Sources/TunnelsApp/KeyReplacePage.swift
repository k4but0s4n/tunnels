import AppKit
import SwiftUI
import TunnelsCore

/// An old key replaced on every server, one after another (see `KeyWork`).
@MainActor
final class KeyReplaceModel: ObservableObject {
    static let shared = KeyReplaceModel()

    @Published private(set) var old: SSHKeyFile?
    @Published private(set) var new: SSHKeyFile?
    @Published private(set) var accounts: [KeyAccount] = []
    @Published private(set) var rollout = KeyRollout(count: 0)
    /// What must be settled first, such as a passphrase to type in Terminal.
    @Published private(set) var problem: String?
    @Published private(set) var locked = false
    @Published private(set) var preparing = false
    @Published private(set) var checks: [KeyCheck] = []
    /// The name of a key being made in Terminal, and those made here.
    private var making: String?
    private var made: Set<String> = []
    /// Used nowhere when they were picked.
    private var fresh: Set<String> = []
    /// Everything as it was at the start.
    private var before: KeyUses?

    private init() {}

    var isRunning: Bool { rollout.isRunning || preparing }

    private var uses: KeyUses {
        KeyUses(tunnels: AppModel.shared.tunnels, hosts: HostsModel.shared.hosts, identities: HostsModel.shared.identities, ways: WaysModel.shared.book.servers)
    }

    func count(_ k: SSHKeyFile) -> Int { uses.accounts(of: k.path).count }

    func show(_ k: SSHKeyFile? = nil) {
        if let k, !isRunning, k.path != old?.path { pick(old: k) }
        look()
        MainNav.shared.go(.keyReplace)
    }

    func pick(old k: SSHKeyFile) {
        guard !isRunning else { return }
        old = k
        if new?.path == k.path { new = nil }
        restart()
    }

    func pick(new k: SSHKeyFile) {
        guard !isRunning, k.path != old?.path else { return }
        new = k
        if count(k) == 0 { fresh.insert(k.path) }
        restart()
    }

    private func restart() {
        problem = nil
        locked = false
        before = nil
        accounts = old.map { uses.accounts(of: $0.path) } ?? []
        rollout = KeyRollout(count: accounts.count)
    }

    /// The keys as they are now. Local only.
    func look() {
        let h = HostsModel.shared
        h.reloadKeys()
        let u = uses
        checks = KeyCheck.sorted(h.keys.map { KeyCheck($0, servers: u.accounts(of: $0.path).count, made: Self.date($0).map { $0.formatted(.dateTime.month(.wide).year()) }) })
        if let n = making, let k = h.keys.first(where: { $0.name == n }) {
            making = nil
            made.insert(k.path)
            pick(new: k)
        }
        // As the files are now, such as after a passphrase was added.
        old = old.flatMap { o in h.keys.first { $0.path == o.path } } ?? old
        new = new.flatMap { o in h.keys.first { $0.path == o.path } }
        if old == nil, let c = checks.first(where: { c in c.kind != .fine && u.accounts(of: c.path).count > 0 }), let k = h.keys.first(where: { $0.path == c.path }) { old = k }
        if !rollout.started, !isRunning { restart() }
    }

    static func date(_ k: SSHKeyFile) -> Date? {
        let a = try? FileManager.default.attributesOfItem(atPath: k.path + ".pub")
        return [a?[.creationDate] as? Date, a?[.modificationDate] as? Date].compactMap { $0 }.min()
    }

    /// Those that can take its place: not one on a security key, which would
    /// ask for a touch at each step.
    var choices: [SSHKeyFile] {
        HostsModel.shared.keys.filter { $0.path != old?.path && !$0.isSecurityKey && !KeyFacts(publicKey: $0.publicKey).isWeak }
    }

    /// ssh-keygen asks for the passphrase itself, in Terminal.
    func make() {
        let base = "id_ed25519_\(Calendar.current.component(.year, from: Date()))"
        let name = ([base] + (2...50).map { "\(base)_\($0)" }).first { SSHKeys.nameProblem($0) == nil }
        guard let name else { return AppModel.shared.showToast("Too many keys with that name") }
        making = name
        PassphraseTerminal.make(name)
    }

    func unlock() { if let n = new { PassphraseTerminal.unlock(n.path) } }

    /// Whole words about a key, and its colour.
    func tag(_ k: SSHKeyFile, isNew: Bool) -> (String, InfoDot.Kind) {
        let f = KeyFacts(publicKey: k.publicKey)
        if isNew, made.contains(k.path) || fresh.contains(k.path) { return (f.name + ", new", .ok) }
        let year = Self.date(k).map { ", from \(Calendar.current.component(.year, from: $0))" } ?? ""
        return (f.name + year, f.isWeak ? .warn : .ok)
    }

    func line(_ k: SSHKeyFile) -> String {
        (made.contains(k.path) ? "Made on this Mac" : "On this Mac") + (k.encrypted ? ", with a passphrase" : ", without a passphrase")
    }

    /// Hosts in ~/.ssh/config that name the old key. That file is the
    /// person's own, so they change it.
    var inConfig: [String] {
        guard let o = old else { return [] }
        return TerminalModel.shared.allHosts().all.filter { $0.isFromConfig && $0.saved == nil && SSHKeys.expand($0.server.keyPath) == o.path }.map(\.name)
    }

    // MARK: Doing it

    /// Starts, goes on after a stop or a look, or tries the unlocked key.
    func goOn() {
        guard !isRunning, let new, old != nil, !accounts.isEmpty else { return }
        problem = nil
        preparing = true
        let path = new.path
        // A locked key would only cost logins: found out here, for free.
        Task.detached(priority: .userInitiated) {
            let p = StandardPreflight().check(Tunnel(name: "", host: "", user: "", keyPath: path, forwards: []))
            await MainActor.run {
                let m = KeyReplaceModel.shared
                m.preparing = false
                guard m.new?.path == path else { return }
                m.locked = p != nil && new.encrypted
                m.problem = p.map { new.encrypted ? "Unlock \(new.name) first. You type its passphrase in Terminal, never in Tunnels." : $0 }
                guard p == nil else { return }
                if m.before == nil { m.before = m.uses }
                m.rollout.goOn()
                m.step()
            }
        }
    }

    func stop() { rollout.stop() }

    func again(_ i: Int) {
        guard !preparing, rollout.again(i) else { return }
        start(i)
    }

    private func step() {
        guard let i = rollout.next() else { return }
        start(i)
    }

    private func start(_ i: Int) {
        guard let old, let new else { return }
        let a = accounts[i], next = a.with(key: new.path), sup = AppModel.shared.supervisor
        let logins = sup.logins(a.login), needed = sup.openWay(for: a.login, saved: a.saved) == nil ? 2 : 1
        // Both logins fit, or neither is used.
        guard logins.limit - logins.used >= needed else {
            return got(.failed("\(logins.used) of \(logins.limit) logins used. Try again in 10 minutes"), i)
        }
        Task.detached(priority: .userInitiated) {
            func way(_ p: TerminalPlan) -> KeyWork.Way {
                switch p {
                case .reuse(let args, _, _): return .go(args, [:])
                case .login(let args, _): return .go(args, [:])
                case .refused(let why): return .no(why)
                }
            }
            let end = KeyWork.run(old: old.publicKey, new: new.publicKey,
                                  first: { way(sup.scriptPlan(for: a.login, saved: a.saved, mayLogIn: true, command: $0)) },
                                  second: { way(sup.singleLogin(for: next.tunnel, command: $0, saved: next.saved)) },
                                  checking: { DispatchQueue.main.async { MainActor.assumeIsolated { KeyReplaceModel.shared.rollout.checking(i) } } },
                                  save: { DispatchQueue.main.sync { MainActor.assumeIsolated { KeyReplaceModel.shared.save(a, old.path, new.path) } } })
            await MainActor.run { KeyReplaceModel.shared.got(end, i) }
        }
    }

    /// From here on Tunnels uses the new key there. False when it couldn't be
    /// written down: then the old key stays on the server.
    private func save(_ a: KeyAccount, _ old: String, _ new: String) -> Bool {
        let now = uses, next = now.switched(a, from: old, to: new).relinked(before ?? now, from: old, to: new)
        do {
            try HostsModel.shared.takeKeys(hosts: next.hosts, identities: next.identities)
            let book = try WaysModel.shared.takeKeys(next.ways)
            try AppModel.shared.manager.takeKeys(next.tunnels, ways: book)
            return true
        } catch { return false }
    }

    private func got(_ s: KeyRollout.State, _ i: Int) {
        rollout.finished(i, s)
        look()
        step()
    }
}

struct KeyReplacePage: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = KeyReplaceModel.shared
    @ObservedObject private var hosts = HostsModel.shared

    private static let columns: [(name: String, share: CGFloat)] = [("Server", 28), ("Step", 44), ("Old key", 28)]

    var body: some View {
        VStack(spacing: 0) {
            PageBar("Replace a key", model.rollout.started ? "\(model.rollout.done) of \(model.accounts.count) done" : "") {
                if !model.accounts.isEmpty, !model.rollout.isDone {
                    if model.rollout.started { Button("Stop here") { model.stop() }.buttonStyle(.pill(.soft, 32)).disabled(!model.rollout.isRunning || model.rollout.pause != nil) }
                    Button(model.rollout.started ? "Go on" : "Start") { model.goOn() }.buttonStyle(.pill(.primary, 32))
                        .disabled(model.isRunning || model.new == nil).help(model.new == nil ? "Pick its new key first" : "One server first, then it waits for you")
                }
            }
            PageBody(note: "The old key is taken off a server only after the new one has logged in there. Stop at any point, and every server still lets you in.") {
                keys
                KeyReplaceBox()
                if model.accounts.isEmpty {
                    Note(model.old.map { "No tunnel or host in Tunnels uses \($0.name)." } ?? "Pick the key to replace.").padding(.horizontal, 4)
                } else {
                    TableCard(columns: Self.columns) {
                        ForEach(Array(model.accounts.enumerated()), id: \.element.id) { i, a in row(i, a) }
                    }
                }
            } details: {
                KeyCheckUp()
            }
        }
        .onAppear { model.look() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.look() }
    }

    /// Side by side, or one under the other where both don't fit.
    /// At the end only those that keep the old key.
    private var usedOn: String {
        let all = model.accounts.count, left = model.rollout.started ? all - model.rollout.done : all
        return left == 0 && all > 0 ? "Was used on \(Wording.count(all, "server"))" : "Used on \(Wording.count(left, "server"))"
    }

    private var keys: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 22) {
                oldKey
                Icon(.arrow, 20).foregroundStyle(Tint.dim)
                newKey
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 12) {
                oldKey
                HStack(spacing: 12) {
                    Icon(.arrow, 20).foregroundStyle(Tint.dim)
                    newKey
                    Spacer(minLength: 0)
                }
            }
        }
        .lineLimit(1)
        .padding(.vertical, 14).padding(.horizontal, 16)
        .background(Tint.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var oldKey: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let k = model.old {
                let t = model.tag(k, isNew: false)
                HStack(spacing: 8) { name(k) { ForEach(hosts.keys) { o in Button(o.name) { model.pick(old: o) } } }; WordTag(t.0, t.1) }
                Text(usedOn).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            } else {
                PickMenu("The old key") { ForEach(hosts.keys) { o in Button(o.name) { model.pick(old: o) } } }
            }
        }
    }

    private var newKey: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let k = model.new {
                let t = model.tag(k, isNew: true)
                HStack(spacing: 8) { name(k) { newOnes }; WordTag(t.0, t.1) }
                Text(model.line(k)).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            } else {
                PickMenu("Its new key") { newOnes }.disabled(model.old == nil)
            }
        }
    }

    @ViewBuilder private var newOnes: some View {
        Button("Make a new one in Terminal\u{2026}") { model.make() }
        if !model.choices.isEmpty { Divider() }
        ForEach(model.choices) { k in Button(k.name) { model.pick(new: k) } }
    }

    /// The key's name. Until it has started, a click picks another.
    @ViewBuilder private func name<M: View>(_ k: SSHKeyFile, @ViewBuilder _ menu: () -> M) -> some View {
        let label = Text(k.name).font(.system(size: 15, weight: .bold)).foregroundStyle(Tint.text)
        if model.isRunning || model.rollout.started && !model.rollout.isDone { label } else {
            Menu { menu() } label: { label }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Pick another key")
        }
    }

    private func row(_ i: Int, _ a: KeyAccount) -> some View {
        let s = model.rollout.states[i], l = app.supervisor.logins(a.login)
        let w = Wording.keyStep(s, next: model.rollout.states.firstIndex(of: .waiting) == i, used: l.used, limit: l.limit), d = Self.dot(s)
        let running = s == .adding || s == .checking
        return TableRow(shares: Self.columns.map(\.share), selected: running) {
            TwoLines(a.name, a.user, size: 13.5)
            HStack(spacing: 10) {
                InfoDot(glyph: d.0, kind: d.1, size: 26)
                VStack(alignment: .leading, spacing: 0) {
                    Text(w.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.text)
                    if !w.text.isEmpty { Text(w.text).font(.system(size: 12)).foregroundStyle(Tint.dim).lineLimit(2).fixedSize(horizontal: false, vertical: true).help(w.text) }
                }
            }
            HStack(spacing: 8) {
                switch s {
                case .replaced(.removed): old(w.old, Tint.green)
                case .stays, .replaced: old(w.old, Tint.amber)
                default: Text(w.old).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                }
                if case .failed = s { LinkButton("Try again", size: 13) { model.again(i) }.disabled(model.isRunning) }
            }
            .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    private func old(_ t: String, _ c: Color) -> some View { Text(t).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(c) }

    private static func dot(_ s: KeyRollout.State) -> (Glyph, InfoDot.Kind) {
        switch s {
        case .waiting: return (.pause, .off)
        case .adding, .checking: return (.retry, .blue)
        case .replaced(.removed): return (.check, .ok)
        case .replaced, .stays: return (.alert, .warn)
        case .failed: return (.alert, .bad)
        }
    }
}

/// What happens next, above the servers.
private struct KeyReplaceBox: View {
    @ObservedObject private var model = KeyReplaceModel.shared

    var body: some View {
        if let p = model.problem {
            InfoBox {
                Note(p, color: Tint.text)
                if model.locked { Button("Unlock in Terminal\u{2026}") { model.unlock() }.buttonStyle(.pill(.primary, 28)) }
            }
        } else if let k = model.old, model.new != nil, !model.accounts.isEmpty {
            let r = model.rollout
            if !r.started {
                InfoBox(kind: .blue) {
                    Note("It starts with one server and waits for you. Each server takes one or two logins.", color: Tint.text)
                    Note("Another computer that uses \(k.name) can\u{2019}t log in to these servers afterwards.", color: Tint.text)
                    config
                }
            } else {
                switch r.pause {
                case .first?: InfoBox(kind: .blue) { Note("The first one is done. Look at it if you like, then go on.", color: Tint.text) }
                case .failed(let i)?: InfoBox { Note(model.accounts[i].name + (Self.isFailed(r.states[i]) ? " didn\u{2019}t work, so it stopped there. You can go on with the others." : " worked now. Go on with the others."), color: Tint.text) }
                case .stopped?: InfoBox { Note(r.isRunning ? "It stops after this server." : "Stopped. Every server still lets you in.", color: Tint.text) }
                case nil: if r.isDone, !model.inConfig.isEmpty { InfoBox { config } }
                }
            }
        }
    }

    private static func isFailed(_ s: KeyRollout.State) -> Bool { if case .failed = s { return true }; return false }

    @ViewBuilder private var config: some View {
        let c = model.inConfig
        if !c.isEmpty, let k = model.old {
            Note("~/.ssh/config names \(k.name) for \(c.prefix(3).joined(separator: ", "))\(c.count > 3 ? " and more" : ""). Change it there yourself: Tunnels doesn\u{2019}t touch that file.", color: Tint.text)
        }
    }
}

private struct KeyCheckUp: View {
    @ObservedObject private var model = KeyReplaceModel.shared
    @ObservedObject private var hosts = HostsModel.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Key check-up").font(.system(size: 16, weight: .bold))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(model.checks) { c in
                        Button { if let k = hosts.keys.first(where: { $0.path == c.path }) { model.show(k) } } label: { check(c) }
                            .buttonStyle(.plain).allowsHitTesting(!model.isRunning && (!model.rollout.started || model.rollout.isDone))
                            .help("Replace this key")
                    }
                    if model.checks.isEmpty { Note("No keys in ~/.ssh yet.") }
                    Rule()
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Its place on the server").font(.system(size: 12.5, weight: .semibold))
                        (Text("Tunnels changes only its own line in ") + Text("authorized_keys").font(.system(size: 12.5, design: .monospaced)) + Text(", and keeps a copy of the file."))
                            .font(.system(size: 12.5)).lineSpacing(3).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .detailsPanel()
    }

    private func check(_ c: KeyCheck) -> some View {
        let d: (Glyph, InfoDot.Kind) = c.kind == .fine ? (.check, .ok) : c.kind == .unused ? (.key, .off) : (.alert, .warn)
        return HStack(alignment: .top, spacing: 10) {
            InfoDot(glyph: d.0, kind: d.1, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(c.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.text)
                Text(c.text).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
