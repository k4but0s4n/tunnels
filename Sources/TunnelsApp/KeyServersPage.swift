import AppKit
import SwiftUI
import TunnelsCore

// The Servers half of the Keys page: how each server lets this Mac in and how
// it encrypts, the way from passwords to one key, and what to do about a
// server whose encryption is old.

@MainActor
final class KeyServersModel: ObservableObject {
    static let shared = KeyServersModel()

    enum Tab: String, CaseIterable { case servers = "Servers", web = "Web apps", keys = "Keys" }
    enum Sheet: Identifiable {
        case check, move, web, refuse([KeyServer]), fix(KeyServer), through(KeyServer, KeyServer), remove(ForeignKey), name(ForeignKey)
        var id: String {
            switch self {
            case .check: return "check"
            case .move: return "move"
            case .web: return "web"
            case .refuse: return "refuse"
            case .fix(let s): return "fix" + s.id
            case .through(let s, _): return "through" + s.id
            case .remove(let k): return "remove" + k.id
            case .name(let k): return "name" + k.id
            }
        }
    }
    enum Move: Equatable { case waiting, adding, checking, moved, stays(String) }
    enum Removal: Equatable { case waiting, working, ended(KeyTakeOff.End) }

    @Published var tab = Tab.servers
    @Published var sheet: Sheet?
    @Published var selected: String?
    @Published private(set) var servers: [KeyServer] = []
    @Published private(set) var book = ServerCheckBook.load()
    /// Being checked now.
    @Published private(set) var checking: Set<String> = []
    /// Why the last check of a server found nothing.
    @Published private(set) var problems: [String: String] = [:]
    /// The servers picked in the sheet, and how far each is.
    @Published private(set) var moving: [KeyServer] = []
    @Published private(set) var moves: [String: Move] = [:]
    /// Being read now: who can get in.
    @Published private(set) var reading: Set<String> = []
    @Published private(set) var readProblems: [String: String] = [:]
    /// A key being taken off its servers, and how far each is.
    @Published private(set) var removals: [String: Removal] = [:]
    /// Which servers may only be reached with post-quantum encryption.
    @Published private(set) var rules = EncryptionRules.load()
    @Published var webSelected: String?
    @Published private(set) var webChecking: Set<String> = []
    @Published private(set) var webProblems: [String: String] = [:]
    /// Trying the way through another server.
    @Published private(set) var trying = false
    @Published var problem: String?

    var isMoving: Bool { moves.values.contains { $0 == .waiting || $0 == .adding || $0 == .checking } }
    var withPassword: [KeyServer] { servers.filter { $0.login == .password } }
    var canCheck: [KeyServer] { servers.filter { $0.cantCheck == nil } }

    func facts(_ path: String) -> KeyFacts? {
        let p = SSHKeys.expand(path)
        return HostsModel.shared.keys.first { $0.path == p }.map { KeyFacts(publicKey: $0.publicKey) }
    }

    func look() {
        let h = HostsModel.shared
        let all = KeyServer.all(tunnels: AppModel.shared.tunnels, hosts: h.hosts, identities: h.identities)
        let next = KeyServer.sorted(all, book, weak: { self.facts($0)?.isWeak == true })
        if next != servers { servers = next }
        if !servers.contains(where: { $0.id == selected }) { selected = servers.first?.id }
    }

    func kept(_ s: KeyServer) -> Bool { s.saved.map { HostsModel.shared.hasPassword($0) } ?? false }

    private func write() {
        book.keep(Set(servers.map(\.id)))
        do { try book.save() } catch { AppModel.shared.showToast("The result of the check couldn\u{2019}t be saved") }
    }

    // MARK: Looking

    /// One connection to each, a few at a time. None of them logs in.
    func check(_ list: [KeyServer], readKeys: Bool = false) {
        if readKeys { for s in list where isOpen(s) { read(s, mayLogIn: false) } }
        let list = list.filter { $0.cantCheck == nil && !checking.contains($0.id) }
        guard !list.isEmpty else { return }
        for s in list { checking.insert(s.id); problems[s.id] = nil }
        let sup = AppModel.shared.supervisor
        Task {
            await withTaskGroup(of: Void.self) { g in
                for (i, s) in list.enumerated() {
                    if i >= 4 { _ = await g.next() }
                    g.addTask {
                        let found: Result<ServerCheck, ServerCheck.Problem>?
                        var wait: Date?
                        wait = sup.reserveConnection(to: [ServerKey(host: s.host, port: s.port)])
                        if wait == nil {
                            found = await Task.detached(priority: .userInitiated) { ServerCheck.run(host: s.host, port: s.port, user: s.user) }.value
                        } else { found = nil }
                        let until = wait
                        await MainActor.run { KeyServersModel.shared.got(found, until: until, s) }
                    }
                }
            }
            self.look()
            self.write()
        }
    }

    private func got(_ r: Result<ServerCheck, ServerCheck.Problem>?, until: Date?, _ s: KeyServer) {
        checking.remove(s.id)
        switch r {
        case .success(let c)?: book.add(c, s.id)
        case .failure(let p)?: problems[s.id] = Wording.serverCheck(p)
        case nil: problems[s.id] = "Login limit reached. Try again at \((until ?? Date()).formatted(date: .omitted, time: .shortened))"
        }
    }

    func leave(_ s: KeyServer) {
        book.later[s.id] = Calendar.current.date(byAdding: .day, value: 30, to: Date())
        look()
        write()
    }

    // MARK: Requiring it

    func require(_ on: Bool, _ s: KeyServer? = nil) {
        var r = rules
        if let s { r.set(on, host: s.host, port: s.port) } else { r.all = on }
        do { try r.save(); rules = r } catch { AppModel.shared.showToast("The change couldn\u{2019}t be saved") }
    }

    /// Opens the page at this server.
    func show(_ t: Tunnel) {
        tab = .servers
        selected = ServerCheckBook.id(user: t.user, host: t.host, port: t.port)
        MainNav.shared.go(.keys)
    }

    /// Servers that were looked at and couldn't be reached with it on.
    var wouldStop: [KeyServer] { servers.filter { $0.cantCheck == nil && book.checks[$0.id].map { $0.encryption != .standard } == true } }

    /// How what leaves this Mac for a tunnel's server is encrypted.
    func encryption(_ t: Tunnel) -> ServerCheck? {
        let first = t.jumpChain.first
        return book.checks[first.map { ServerCheckBook.id(user: $0.user, host: $0.host, port: $0.port) } ?? ServerCheckBook.id(user: t.user, host: t.host, port: t.port)]
    }

    // MARK: Web apps

    func add(web a: WebApp) {
        book.apps.removeAll { $0.id == a.id }
        book.apps.append(a)
        webSelected = a.id
        write()
        check(web: [a])
    }

    func remove(web a: WebApp) {
        book.apps.removeAll { $0.id == a.id }
        book.web[a.id] = nil
        webProblems[a.id] = nil
        webSelected = nil
        write()
    }

    func check(web list: [WebApp]) {
        for a in list where !webChecking.contains(a.id) {
            webChecking.insert(a.id)
            webProblems[a.id] = nil
            Task {
                let r = await Task.detached(priority: .userInitiated) { WebLook.run(host: a.host, port: a.port) }.value
                self.webChecking.remove(a.id)
                guard self.book.apps.contains(where: { $0.id == a.id }) else { return }
                switch r {
                case .success(let e): self.book.web[a.id] = WebCheck(found: e); self.write()
                case .failure(.unreachable): self.webProblems[a.id] = "It didn\u{2019}t answer"
                case .failure(.notWeb): self.webProblems[a.id] = "No web server answers there"
                }
            }
        }
    }

    /// The editor, filled in with a server whose encryption is good. The
    /// person looks at it and saves it.
    func makeTunnel(_ a: WebApp) {
        let good = servers.filter { s in
            if case .key = s.login { return s.cantCheck == nil && book.checks[s.id]?.encryption == .standard }
            return false
        }
        // The app's own machine is the best one to end at.
        let s = good.first { $0.host.lowercased() == a.host.lowercased() } ?? good.first
        let used = Set(AppModel.shared.tunnels.flatMap { $0.forwards.map(\.listenPort) })
        let wanted = a.port < 1024 ? a.port + 8000 : a.port
        let port = (wanted...min(65535, wanted + 200)).first { !used.contains($0) } ?? wanted
        let https = book.web[a.id]?.found != WebEncryption.none
        let f = Forward(kind: .local, listenPort: port, targetHost: s?.host.lowercased() == a.host.lowercased() ? "localhost" : a.host, targetPort: a.port, web: https ? .https : .http, label: a.name)
        AppModel.shared.show(.editor(EditorTarget(id: nil, configHost: nil, filled: Tunnel(name: a.name, host: s?.host ?? "", port: s?.port ?? 22, user: s?.user ?? "", keyPath: s?.server.keyPath ?? "", forwards: [f]))))
    }

    // MARK: Who can get in

    /// Tunnels is logged in there already, so reading takes no login.
    func isOpen(_ s: KeyServer) -> Bool { AppModel.shared.supervisor.openWay(for: s.server, saved: s.saved) != nil }

    /// Keys of other computers, on the servers that were read.
    var foreign: [ForeignKey] { ForeignKey.all(servers, book, here: Set(HostsModel.shared.keys.map { AgentKey(socket: "", publicKey: $0.publicKey).blob } + servers.compactMap { $0.server.agent?.blob })) }

    /// The public key that Tunnels logs in with. Nil: a password, or its .pub is missing.
    func mine(_ s: KeyServer) -> String? {
        if let a = s.server.agent { return a.publicKey }
        let p = SSHKeys.expand(s.server.keyPath)
        return HostsModel.shared.keys.first { $0.path == p }?.publicKey ?? (try? String(contentsOfFile: p + ".pub", encoding: .utf8))?.split(whereSeparator: \.isNewline).first.map(String.init)
    }

    nonisolated private static func way(_ p: TerminalPlan, _ env: [String: String]) -> KeyWork.Way {
        switch p {
        case .reuse(let args, _, _): return .go(args, env)
        case .login(let args, _): return .go(args, env)
        case .refused(let why): return .no(why)
        }
    }

    private func environment(_ h: SavedHost?) -> [String: String] { h.map { SSHCommandBuilder.askpassEnvironment(for: $0, helper: Bundle.main.executablePath ?? "") } ?? [:] }

    func read(_ s: KeyServer, mayLogIn: Bool) {
        guard !reading.contains(s.id) else { return }
        reading.insert(s.id)
        readProblems[s.id] = nil
        let sup = AppModel.shared.supervisor, env = environment(s.saved)
        Task {
            let r = await Task.detached(priority: .userInitiated) {
                KeyAccess.read(Self.way(sup.scriptPlan(for: s.server, saved: s.saved, mayLogIn: mayLogIn, command: KeyAccess.command), env))
            }.value
            self.reading.remove(s.id)
            switch r {
            case .success(let a): self.book.access[s.id] = a; self.write()
            case .failure(.elsewhere): self.readProblems[s.id] = "Its keys are kept in another place, which Tunnels can\u{2019}t read"
            case .failure(.login(let why)): self.readProblems[s.id] = why
            }
        }
    }

    func name(_ k: ForeignKey, _ name: String) {
        let n = SafeText.line(name.trimmingCharacters(in: .whitespaces), limit: 60)
        book.names[k.id] = n.isEmpty ? nil : n
        write()
    }

    var isRemoving: Bool { removals.values.contains { $0 == .waiting || $0 == .working } }
    func openRemove(_ k: ForeignKey) { if !isRemoving { removals = [:] }; sheet = .remove(k) }

    /// Each server over a fresh login with the person's own key, one after another.
    func remove(_ k: ForeignKey) {
        guard !isRemoving else { return }
        removals = Dictionary(uniqueKeysWithValues: k.servers.map { ($0.id, Removal.waiting) })
        let sup = AppModel.shared.supervisor
        Task {
            for s in k.servers {
                guard s.login != .password, let mine = self.mine(s) else {
                    self.removals[s.id] = .ended(.stays("Move it to a key of your own first"))
                    continue
                }
                self.removals[s.id] = .working
                let env = self.environment(s.saved), gone = k.key.publicKey
                let end = await Task.detached(priority: .userInitiated) {
                    KeyTakeOff.run(gone: gone, mine: mine) { Self.way(sup.singleLogin(for: s.server, command: $0, saved: s.saved), env) }
                }.value
                self.removals[s.id] = .ended(end)
                if end == .removed || end == .wasGone {
                    self.book.access[s.id]?.keys.removeAll { $0.blob == k.id }
                    self.write()
                }
            }
        }
    }

    // MARK: From passwords to a key

    /// The key that this Mac uses for all of them.
    static let ownKey = "tunnels_ed25519"
    var own: SSHKeyFile? { HostsModel.shared.keys.first { $0.name == Self.ownKey && !$0.isSecurityKey && !KeyFacts(publicKey: $0.publicKey).isWeak } }

    /// The one server that the move was opened from: only that one is ticked.
    private(set) var moveOnly: String?
    func openMove(_ only: KeyServer? = nil) {
        guard !isMoving else { sheet = .move; return }
        moveOnly = only?.id
        moving = []
        moves = [:]
        problem = nil
        sheet = .move
    }

    /// `key` nil: this Mac's own, made when it isn't there. `typed`: the
    /// passwords that aren't in the Keychain.
    func move(_ list: [KeyServer], to key: SSHKeyFile?, typed: [String: String]) {
        guard !isMoving, !list.isEmpty else { return }
        problem = nil
        moving = list
        moves = Dictionary(uniqueKeysWithValues: list.map { ($0.id, Move.waiting) })
        Task {
            guard let key = await self.ready(key) else {
                self.moves = [:]
                self.moving = []
                return
            }
            for s in list { await self.move(s, to: key, typed: typed[s.id] ?? "") }
            HostsModel.shared.reload()
            self.look()
        }
    }

    private func ready(_ key: SSHKeyFile?) async -> SSHKeyFile? {
        if let key = key ?? own {
            // A locked key would only cost logins: found out here, for free.
            let path = key.path
            if !key.isSecurityKey, let p = await Task.detached(operation: { StandardPreflight().check(Tunnel(name: "", host: "", user: "", keyPath: path, forwards: [])) }).value {
                problem = key.encrypted ? "Unlock \(key.name) first, under Keys. You type its passphrase in Terminal, never in Tunnels." : p
                return nil
            }
            return key
        }
        if let p = SSHKeys.nameProblem(Self.ownKey) { problem = p; return nil }
        let args = SSHKeys.generateArguments(name: Self.ownKey, comment: "tunnels@" + (Host.current().localizedName ?? "mac"), securityKey: false)
        try? FileManager.default.createDirectory(atPath: SSHKeys.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let out = await Task.detached { Spawn.run("/usr/bin/ssh-keygen", args) }.value
        HostsModel.shared.reloadKeys()
        guard out?.status == 0, let k = own else { problem = "ssh-keygen couldn\u{2019}t make the key."; return nil }
        return k
    }

    private func move(_ s: KeyServer, to key: SSHKeyFile, typed: String) async {
        guard let saved = s.saved else { moves[s.id] = .stays("It isn\u{2019}t a saved server"); return }
        guard !HostKeys.knownFingerprints(host: s.host, port: s.port).isEmpty else {
            moves[s.id] = .stays("You haven\u{2019}t checked its identity yet. Connect to it once first")
            return
        }
        let sup = AppModel.shared.supervisor
        guard sup.loginsLeft(s.server) >= 2 else { moves[s.id] = .stays("Login limit reached. Try again in 10 minutes"); return }
        // ssh gets a password from the Keychain only. One that was typed for
        // this goes away again if it doesn't work.
        let account = saved.keychainAccount, had = TerminalKeychain.has(account)
        if !had {
            guard !typed.isEmpty, TerminalKeychain.save(typed, account: account) else { moves[s.id] = .stays("Its password is missing"); return }
        }
        var next = saved
        next.identityID = nil
        next.auth = key.isSecurityKey ? .securityKey : .key
        next.identity = key.path
        let withKey = next, id = s.id, pub = key.publicKey
        let env = SSHCommandBuilder.askpassEnvironment(for: saved, helper: Bundle.main.executablePath ?? "")
        let end = await Task.detached(priority: .userInitiated) { () -> KeyMove.End in
            KeyMove.run(publicKey: pub, password: true,
                               first: { Self.way(sup.singleLogin(for: saved.server, command: $0, saved: saved), env) },
                               second: { Self.way(sup.singleLogin(for: withKey.server, command: $0, saved: withKey), [:]) },
                               step: { st in DispatchQueue.main.async { MainActor.assumeIsolated { KeyServersModel.shared.at(st, id) } } },
                               save: { DispatchQueue.main.sync { MainActor.assumeIsolated { HostsModel.shared.switchToKey(saved, key: withKey.identity, forgetPassword: true, auth: withKey.auth) } } })
        }.value
        if end != .moved, !had { TerminalKeychain.delete(account) }
        switch end {
        case .moved: moves[s.id] = .moved
        case .stays(let why): moves[s.id] = .stays(why)
        }
    }

    private func at(_ st: KeyMove.Step, _ id: String) {
        guard let m = moves[id], m == .waiting || m == .adding else { return }
        moves[id] = st == .adding ? .adding : .checking
    }

    // MARK: Through a newer server

    /// Logs in that way once, and uses it from then on only if that worked.
    func use(_ s: KeyServer, through o: KeyServer) {
        guard !trying else { return }
        problem = nil
        let next = s.going(through: o), sup = AppModel.shared.supervisor
        guard s.saved == nil || s.saved?.auth != .password || kept(s) else { problem = "Move it to a key first. Its password isn\u{2019}t in your Keychain."; return }
        guard !HostKeys.knownFingerprints(host: s.host, port: s.port).isEmpty else { problem = "You haven\u{2019}t checked the identity of \(s.name) yet. Connect to it once first."; return }
        trying = true
        let env = next.saved.map { SSHCommandBuilder.askpassEnvironment(for: $0, helper: Bundle.main.executablePath ?? "") } ?? [:]
        Task {
            let why = await Task.detached(priority: .userInitiated) { () -> String? in
                guard case .login(let args, _) = sup.singleLogin(for: next.server, command: "true", saved: next.saved) else { return "Not connecting now. Try again in 10 minutes." }
                guard let p = Spawn.start(SSHCommandBuilder.systemSSH, args, environment: env.mapValues { Optional($0) }) else { return "ssh didn\u{2019}t start." }
                if !p.wait(40) { p.stop() }
                return p.result().status == 0 ? nil : "\(s.name) couldn\u{2019}t be reached through \(o.name). Nothing was changed."
            }.value
            self.trying = false
            if let why { self.problem = why; return }
            if var h = s.saved.flatMap({ HostsModel.shared.host($0.id) }) {
                h.jumps = next.saved?.jumps ?? []
                do { try SavedHostStore().upsert(h) } catch { self.problem = "The change couldn\u{2019}t be saved."; return }
                HostsModel.shared.reload()
            }
            // Its tunnels too: they log in as the same user there.
            for t in AppModel.shared.tunnels where t.shareRelay == nil && t.jumpChain.isEmpty && ServerCheckBook.id(user: t.user, host: t.host, port: t.port) == s.id {
                var t = t
                t.jump = next.server.jump
                AppModel.shared.save(t)
            }
            self.sheet = nil
            self.look()
            AppModel.shared.showToast("\(s.name) is now reached through \(o.name)")
        }
    }
}

// MARK: - The page

struct KeyTabs: View {
    @ObservedObject private var model = KeyServersModel.shared
    var body: some View {
        HStack(spacing: 0) {
            ForEach(KeyServersModel.Tab.allCases, id: \.self) { t in
                let on = model.tab == t
                Button { model.tab = t } label: {
                    Text(t.rawValue).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(on ? Tint.text : Tint.dim)
                        .padding(.horizontal, 13).frame(height: 26)
                        .background(on ? Tint.card : .clear, in: Capsule()).contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(3).background(Tint.well, in: Capsule())
    }
}

struct KeyServersPage: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = KeyServersModel.shared
    @ObservedObject private var hosts = HostsModel.shared

    private static let columns: [(name: String, share: CGFloat)] = [("Server", 23), ("You log in with", 28), ("Encryption", 28), ("Passwords", 21)]

    private var subtitle: String {
        let n = model.withPassword.count
        if model.servers.isEmpty { return "" }
        return n == 0 ? "No server uses a password" : "\(n) of \(Wording.count(model.servers.count, "server")) still \(n == 1 ? "uses" : "use") a password"
    }

    private var note: String {
        guard let last = model.servers.compactMap({ model.book.checks[$0.id]?.at }).max() else { return "Nothing was checked yet. A check connects to each server once and doesn\u{2019}t log in." }
        return "Last checked \(last.formatted(.relative(presentation: .named))), without logging in. The next check is when you ask for it."
    }

    var body: some View {
        VStack(spacing: 0) {
            PageBar("Keys", subtitle) {
                KeyTabs()
                Button("Check servers\u{2026}") { model.sheet = .check }.buttonStyle(.pill(.soft, 32)).disabled(model.canCheck.isEmpty || !model.checking.isEmpty)
                if !model.withPassword.isEmpty {
                    Button(model.withPassword.count == 1 ? "Move 1 to a key\u{2026}" : "Move \(model.withPassword.count) to keys\u{2026}") { model.openMove() }.buttonStyle(.pill(.primary, 32))
                }
            }
            PageBody(note: model.servers.isEmpty ? "" : note) {
                if model.servers.isEmpty {
                    Note("No servers yet. Add one under Servers, and it shows here how you log in to it.").padding(.horizontal, 4)
                } else {
                    TableCard(columns: Self.columns) { ForEach(model.servers) { s in row(s) } }
                    requireAll
                }
            } details: {
                if let s = model.servers.first(where: { $0.id == model.selected }) { KeyServerDetails(server: s) }
            }
        }
        .onAppear { hosts.reloadKeys(); model.look() }
        .onReceive(app.$tunnels) { _ in DispatchQueue.main.async { model.look() } }
        .onReceive(hosts.$hosts) { _ in DispatchQueue.main.async { model.look() } }
    }

    private var requireAll: some View {
        let stop = model.wouldStop.map(\.name)
        return HStack(spacing: 12) {
            InfoDot(glyph: .shield, kind: model.rules.all ? .ok : .blue, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text("Require post-quantum encryption everywhere").font(.system(size: 13.5, weight: .semibold))
                Note(!EncryptionRules.canHere ? "This Mac\u{2019}s ssh can\u{2019}t do it. Update macOS first."
                    : stop.isEmpty ? "Tunnels then refuses any server that can\u{2019}t do it. Connections that are open stay as they are."
                    : "\(Wording.and(Array(stop.prefix(3)) + (stop.count > 3 ? ["\(stop.count - 3) more"] : []))) \(model.rules.all ? "can\u{2019}t be reached now" : "couldn\u{2019}t be reached anymore").")
            }
            Toggle("Require post-quantum encryption everywhere", isOn: Binding(get: { model.rules.all }, set: { model.require($0) })).toggleStyle(Switch())
                .disabled(!EncryptionRules.canHere && !model.rules.all)
        }
        .padding(.horizontal, 14).padding(.vertical, 11).whiteCard()
    }

    private func row(_ s: KeyServer) -> some View {
        let login = Wording.serverLogin(s, kept: model.kept(s), facts: { if case .key(let p) = s.login { return model.facts(p) }; return nil }())
        let c = model.book.checks[s.id]
        return TableRow(shares: Self.columns.map(\.share), selected: model.selected == s.id, action: { model.selected = s.id }) {
            TwoLines(s.name, s.user, size: 13.5)
            coloured(login.title, login.text, login.wrong ? Tint.amber : Tint.text)
            encryption(s, c)
            Group {
                if let c { Text(c.takesPasswords ? "Accepted" : "Refused").fontWeight(c.takesPasswords ? .regular : .semibold).foregroundStyle(c.takesPasswords ? Tint.dim : Tint.green) } else { Text("\u{2013}").foregroundStyle(Tint.dim).accessibilityLabel("Not checked") }
            }
            .font(.system(size: 13))
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func encryption(_ s: KeyServer, _ c: ServerCheck?) -> some View {
        if model.checking.contains(s.id) {
            HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Checking").font(.system(size: 12.5)).foregroundStyle(Tint.dim) }
        } else if let p = model.problems[s.id] {
            coloured("Couldn\u{2019}t check", p, Tint.amber)
        } else if let c {
            let w = Wording.serverEncryption(c)
            coloured(w.title, w.text, w.wrong ? Tint.amber : Tint.green)
        } else {
            coloured("Not checked", s.cantCheck ?? "", Tint.dim)
        }
    }

    private func coloured(_ a: String, _ b: String, _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(a).font(.system(size: 13, weight: .semibold)).foregroundStyle(c).lineLimit(2)
            if !b.isEmpty { Text(b).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(1).truncationMode(.middle).help(b) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct KeyServerDetails: View {
    let server: KeyServer
    @ObservedObject private var model = KeyServersModel.shared

    var body: some View {
        let s = server, c = model.book.checks[s.id]
        let login = Wording.serverLogin(s, kept: model.kept(s), facts: { if case .key(let p) = s.login { return model.facts(p) }; return nil }())
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    InfoDot(glyph: s.login == .password ? .key : .host, kind: login.wrong ? .warn : .blue, size: 32)
                    TwoLines(s.name, s.login == .password ? "Logs in with a password" : s.login == .securityKey ? "Logs in with a security key" : "Logs in with a key", size: 16)
                }
                if s.login == .password {
                    InfoBox {
                        Text("Let your Mac log in for you").font(.system(size: 13.5, weight: .semibold))
                        Note("Tunnels makes a key, puts it on the server and checks it. After that nobody types a password.", color: Tint.text)
                        Button("Move to a key\u{2026}") { model.openMove(s) }.buttonStyle(.pill(.primary, 30))
                    }
                } else if case .key(let p) = s.login, let f = model.facts(p), f.isWeak, let k = HostsModel.shared.keys.first(where: { $0.path == SSHKeys.expand(p) }) {
                    InfoBox {
                        Text("\(k.name) is an old key").font(.system(size: 13.5, weight: .semibold))
                        Note("\(f.name) is too short or too old. Tunnels can put a new one in its place on each server.", color: Tint.text)
                        Button("Replace it\u{2026}") { KeyReplaceModel.shared.show(k) }.buttonStyle(.pill(.primary, 30))
                    }
                }
                if let c {
                    if c.identity == .changed {
                        InfoBox(kind: .bad) {
                            Text("Its identity changed").font(.system(size: 13.5, weight: .semibold))
                            Note("It isn\u{2019}t the one this Mac knows. Find out why before you log in there.", color: Tint.text)
                            Button("Compare\u{2026}") { AppModel.shared.show(.trust(TrustTarget(kind: .changed, host: s.host, port: s.port, tunnelID: nil))) }.buttonStyle(.pill(.soft, 30))
                        }
                    }
                    if c.encryption != .standard {
                        InfoBox {
                            Text(c.heldBackHere ? "This Mac\u{2019}s ssh is too old" : c.encryption == .other ? "Its encryption isn\u{2019}t the NIST standard" : "Its encryption is old").font(.system(size: 13.5, weight: .semibold))
                            Note(c.encryption == .other ? "It does protect against quantum computers, with an older method that NIST didn\u{2019}t choose. Update it if you have to follow NIST."
                                : "Someone who records this traffic now could read it once quantum computers are strong enough.", color: Tint.text)
                            Button("See what helps\u{2026}") { model.problem = nil; model.sheet = .fix(s) }.buttonStyle(.pill(s.login == .password ? .soft : .primary, 30))
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("What the check found").font(.system(size: 13, weight: .semibold))
                        Fact("Ways to log in", Wording.serverLogins(c))
                        Fact("Encryption", Wording.serverEncryption(c).title)
                        Fact("Method", KeyExchange.words(c.exchange), lines: 2)
                        Fact("Server", c.software.name)
                        Fact("Its identity", KeyFacts.named(c.hostKey) + (c.identity == .known ? ", known" : c.identity == .new ? ", not known yet" : ", changed"))
                    }
                } else {
                    Note(model.problems[s.id] ?? s.cantCheck ?? "Not checked yet. A check shows how it lets you in and how it encrypts.")
                }
                if !model.rules.all, EncryptionRules.canHere || model.rules.requires(host: s.host, port: s.port) {
                    SwitchLine(title: "Require post-quantum encryption", on: Binding(get: { model.rules.requires(host: s.host, port: s.port) }, set: { model.require($0, s) }))
                    if let c, c.encryption != .standard, s.behind.isEmpty { Note(model.rules.requires(host: s.host, port: s.port) ? "It can\u{2019}t do the NIST standard, so Tunnels doesn\u{2019}t connect to it." : "It can\u{2019}t do the NIST standard now. With this on, Tunnels wouldn\u{2019}t connect to it.") }
                    else if model.rules.requires(host: s.host, port: s.port) { Note("A tunnel that is connected now keeps its connection. Terminals and files open a new one that follows this.") }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Who can get in").font(.system(size: 13, weight: .semibold))
                    who
                }
                if s.cantCheck == nil {
                    Button(c == nil ? "Check it" : "Check again") { model.check([s]) }.buttonStyle(.pill(.soft, 30)).disabled(model.checking.contains(s.id))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .detailsPanel()
    }

    @ViewBuilder private var who: some View {
        let open = model.isOpen(server), busy = model.reading.contains(server.id)
        if let a = model.book.access[server.id] {
            let here = Set(HostsModel.shared.keys.map { AgentKey(socket: "", publicKey: $0.publicKey).blob })
            if a.keys.isEmpty { Note("No key is in its list.") }
            ForEach(a.keys, id: \.blob) { k in
                let mine = HostsModel.shared.keys.first { AgentKey(socket: "", publicKey: $0.publicKey).blob == k.blob }?.name
                Fact(KeyFacts(publicKey: k.publicKey).name, mine.map { "\($0), on this Mac" } ?? model.book.names[k.blob] ?? (k.comment.isEmpty ? "No name" : k.comment))
            }
            if a.keys.contains(where: { !here.contains($0.blob) }) { LinkButton("See them under Keys") { model.tab = .keys } }
        } else if let p = model.readProblems[server.id] {
            Note(p + ".", color: Tint.amber)
        } else {
            Note(open ? "Not read yet." : "Not read yet. Reading it takes one login, because Tunnels isn\u{2019}t logged in there now.")
        }
        Button(busy ? "Reading\u{2026}" : model.book.access[server.id] == nil ? "Read its keys" : "Read them again") { model.read(server, mayLogIn: true) }.buttonStyle(.pill(.soft, 30)).disabled(busy)
    }
}

/// A key that is on servers and not on this Mac.
struct ForeignKeyDetail: View {
    let key: ForeignKey
    @ObservedObject private var model = KeyServersModel.shared
    @State private var fingerprint = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    InfoDot(glyph: key.name == nil ? .alert : .laptop, kind: key.name == nil ? .warn : .blue, size: 32)
                    TwoLines(key.title, "Not on this Mac", size: 16)
                }
                Note("Whoever has this key can log in to the servers below." + (key.name == nil && !key.key.comment.isEmpty ? " The name is only a note that somebody wrote." : ""))
                if key.key.vouches { InfoBox { Note("It vouches for other keys, so more than one computer can get in with it. Take it off on the server by hand.", color: Tint.text) } }
                Rule()
                Text("It opens").font(.system(size: 13, weight: .semibold))
                ForEach(key.servers) { s in Fact(s.name, "as \(s.user)") }
                Rule()
                Text("Fingerprint").font(.system(size: 13, weight: .semibold))
                Text(fingerprint).font(.system(size: 12, design: .monospaced)).foregroundStyle(Tint.dim).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Button(key.name == nil ? "It\u{2019}s mine, name it\u{2026}" : "Change its name\u{2026}") { model.sheet = .name(key) }.buttonStyle(.pill(.soft, 30))
                if !key.key.vouches {
                    Button("Remove from \(Wording.count(key.servers.count, "server"))\u{2026}") { model.openRemove(key) }.buttonStyle(.pill(.soft, 30)).foregroundStyle(Tint.red)
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 18).frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: key.id) {
            let k = key.key
            fingerprint = await Task.detached { k.fingerprint() }.value
        }
    }
}

// MARK: - Sheets

struct KeyServerSheets: ViewModifier {
    @ObservedObject private var model = KeyServersModel.shared
    func body(content: Content) -> some View {
        content.sheet(item: $model.sheet) { s in
            switch s {
            case .check: CheckSheet()
            case .move: MoveSheet()
            case .web: AddWebSheet()
            case .refuse(let l): RefuseSheet(servers: l)
            case .fix(let s): FixSheet(server: s)
            case .through(let s, let o): ThroughSheet(server: s, other: o)
            case .remove(let k): RemoveKeySheet(key: k)
            case .name(let k): NameKeySheet(key: k)
            }
        }
    }
}

/// Lines in one white card, with a thin line between them.
private struct Lines<C: View>: View {
    @ViewBuilder let content: C
    var body: some View { VStack(spacing: 0) { content }.whiteCard() }
}

private struct Line<Trailing: View>: View {
    let glyph: Glyph, kind: InfoDot.Kind, title: String, text: String
    var first = false
    @ViewBuilder let trailing: Trailing
    var body: some View {
        VStack(spacing: 0) {
            if !first { Rule() }
            HStack(spacing: 11) {
                InfoDot(glyph: glyph, kind: kind, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    if !text.isEmpty { Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.dim).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: 8)
                trailing
            }
            .padding(.horizontal, 13).padding(.vertical, 9)
        }
        .accessibilityElement(children: .contain)
    }
}

/// A line to pick, with a round or a square mark.
private struct PickLine<Trailing: View>: View {
    let title: String, text: String
    let on: Bool
    var round = true
    var first = false
    let pick: () -> Void
    @ViewBuilder let trailing: Trailing
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        VStack(spacing: 0) {
            if !first { Rule() }
            HStack(spacing: 11) {
                Button(action: pick) {
                    HStack(spacing: 11) {
                        Image(systemName: round ? (on ? "largecircle.fill.circle" : "circle") : (on ? "checkmark.square.fill" : "square"))
                            .font(.system(size: 16)).foregroundStyle(on ? Tint.link : Tint.dim).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                            if !text.isEmpty { Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.dim).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true) }
                        }
                        Spacer(minLength: 8)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                trailing
            }
            .padding(.horizontal, 13).padding(.vertical, 9)
            .opacity(enabled ? 1 : 0.5)
        }
    }
}

private struct Small: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.dim) }
}

private struct Wrong: View {
    let text: String?
    var body: some View {
        if let text { InfoBox(kind: .bad) { Note(text, size: 13, color: Tint.text) } }
    }
}

private struct CheckSheet: View {
    @ObservedObject private var model = KeyServersModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var keys = true
    var body: some View {
        let n = model.canCheck.count, left = model.servers.count - n, open = model.servers.filter(model.isOpen).count
        SheetFrame(title: "Check your servers", saysProblem: false) {
            Note("See how each one lets you in, before you change anything.", size: 13)
            Lines {
                Line(glyph: .key, kind: .blue, title: "Ways to log in", text: "Keys, passwords or both", first: true) {}
                Line(glyph: .shield, kind: .blue, title: "Encryption", text: "Post-quantum or classical, and what to update") {}
                Line(glyph: .host, kind: .blue, title: "Server software", text: "Its version, and whether its identity is the one you know") {}
            }
            Lines {
                PickLine(title: "Also read who can get in", text: open == 0 ? "Tunnels isn\u{2019}t logged in to any of them now" : "The keys on servers where Tunnels is logged in already: \(open) of \(model.servers.count)", on: keys && open > 0, round: false, first: true, pick: { keys.toggle() }) {}
            }
            .disabled(open == 0)
            InfoBox(kind: .off) {
                Text("It never tries a password or a key").font(.system(size: 13.5, weight: .semibold))
                Note("Each server gets one connection, which counts toward your login limit. Its log shows a connection that closed before logging in.", color: Tint.text)
            }
            if left > 0 { Note("\(Wording.count(left, "server")) can\u{2019}t be checked, because \(left == 1 ? "it is" : "they are") reached through another one.") }
        } foot: {
            Spacer()
            Button("Cancel") { dismiss() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button("Check \(Wording.count(n, "server"))") { dismiss(); model.check(model.servers, readKeys: keys) }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction).disabled(n == 0)
        }
    }
}

private struct MoveSheet: View {
    private enum With: Hashable { case own, file(String), touch(String) }

    @ObservedObject private var model = KeyServersModel.shared
    @ObservedObject private var hosts = HostsModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var off: Set<String> = {
        let m = KeyServersModel.shared
        return m.moveOnly.map { id in Set(m.withPassword.map(\.id).filter { $0 != id }) } ?? []
    }()
    @State private var typed: [String: String] = [:]
    @State private var with = With.own

    private var picked: [KeyServer] { model.withPassword.filter { !off.contains($0.id) } }
    private var files: [SSHKeyFile] { hosts.keys.filter { !$0.isSecurityKey && $0.name != KeyServersModel.ownKey && !KeyFacts(publicKey: $0.publicKey).isWeak } }
    private var touch: [SSHKeyFile] { hosts.keys.filter(\.isSecurityKey) }
    private var ready: Bool { !picked.isEmpty && picked.allSatisfy { model.kept($0) || !(typed[$0.id] ?? "").isEmpty } }

    var body: some View {
        if model.moving.isEmpty { ask } else if model.isMoving { working } else { done }
    }

    private var ask: some View {
        SheetFrame(title: "Stop using passwords", saysProblem: false) {
            Note("Your Mac logs in for you, with a key. Tunnels does the setup.", size: 13)
            Small("Servers")
            ScrollView {
                Lines {
                    ForEach(Array(model.withPassword.enumerated()), id: \.element.id) { i, s in
                        let on = !off.contains(s.id), kept = model.kept(s)
                        PickLine(title: s.name, text: kept ? "Password from your Keychain" : "Type its password once more", on: on, round: false, first: i == 0, pick: { if on { off.insert(s.id) } else { off.remove(s.id) } }) {
                            if on, !kept {
                                SecureField("Password", text: Binding(get: { typed[s.id] ?? "" }, set: { typed[s.id] = $0 })).textFieldStyle(.roundedBorder).frame(width: 150).accessibilityLabel("Password for \(s.name)")
                            }
                        }
                    }
                }
            }
            .frame(height: min(210, CGFloat(model.withPassword.count) * 54))
            Small("Key")
            Lines {
                PickLine(title: "One key for this Mac (recommended)", text: (model.own == nil ? "New, Ed25519" : "\(KeyServersModel.ownKey), Ed25519") + ". It stays in ~/.ssh, readable only by you.", on: with == .own, first: true, pick: { with = .own }) {}
                PickLine(title: "A key I already have", text: files.isEmpty ? "There is no other good one on this Mac" : "Pick one from this Mac", on: isFile, pick: { if let f = files.first { with = .file(f.path) } }) {
                    if case .file(let p) = with { PickMenu(name(p)) { ForEach(files) { f in Button(f.name) { with = .file(f.path) } } } }
                }
                .disabled(files.isEmpty)
                PickLine(title: "A security key", text: touch.isEmpty ? "Make one under Keys first" : "You touch it at each login", on: isTouch, pick: { if let f = touch.first { with = .touch(f.path) } }) {
                    if case .touch(let p) = with, touch.count > 1 { PickMenu(name(p)) { ForEach(touch) { f in Button(f.name) { with = .touch(f.path) } } } }
                }
                .disabled(touch.isEmpty)
            }
            InfoBox(kind: .off) {
                Text("Your password stays until the key works").font(.system(size: 13.5, weight: .semibold))
                Note("Tunnels forgets it only after the key has logged in by itself. If anything fails, nothing changes for you.", color: Tint.text)
            }
            Wrong(text: model.problem)
        } foot: {
            Text("2 logins on each server").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            Spacer()
            Button("Not now") { dismiss() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button("Move \(Wording.count(picked.count, "server"))") {
                let key: SSHKeyFile?
                switch with {
                case .own: key = nil
                case .file(let p), .touch(let p): key = hosts.keys.first { $0.path == p }
                }
                model.move(picked, to: key, typed: typed)
                typed = [:]
            }
            .buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction).disabled(!ready)
        }
    }

    private var isFile: Bool { if case .file = with { return true }; return false }
    private var isTouch: Bool { if case .touch = with { return true }; return false }
    private func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    private var list: some View {
        ScrollView {
            Lines {
                ForEach(Array(model.moving.enumerated()), id: \.element.id) { i, s in
                    let w = Self.words(model.moves[s.id] ?? .waiting, touch: isTouch)
                    Line(glyph: w.0, kind: w.1, title: s.name, text: w.2, first: i == 0) {
                        if w.3 { ProgressView().controlSize(.small) }
                    }
                }
            }
        }
        .frame(height: min(330, CGFloat(model.moving.count) * 56))
    }

    private static func words(_ m: KeyServersModel.Move, touch: Bool) -> (Glyph, InfoDot.Kind, String, Bool) {
        switch m {
        case .waiting: return (.clock, .off, "Next", false)
        case .adding: return (.key, .blue, "Adding the key", true)
        case .checking: return (.key, .blue, touch ? "Checking the key. Touch it when it blinks" : "Checking the key with a fresh login", true)
        case .moved: return (.check, .ok, "Checked with a fresh login. Password forgotten.", false)
        case .stays(let why): return (.warning, .warn, why + ".", false)
        }
    }

    private var working: some View {
        SheetFrame(title: "Moving \(Wording.count(model.moving.count, "server")) to your key", saysProblem: false) {
            list
        } foot: {
            Spacer()
            Button("Hide") { dismiss() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction).help("It goes on")
        }
    }

    private var done: some View {
        let ok = model.moving.filter { model.moves[$0.id] == .moved }, all = model.moving.count
        let open = ok.filter { model.book.checks[$0.id]?.takesPasswords != false }
        return SheetFrame(title: ok.isEmpty ? "No server was changed" : ok.count == all ? (all == 1 ? "\(ok[0].name) uses your key now" : "All \(all) servers use your key now") : "\(ok.count) of \(all) servers use your key now", saysProblem: false) {
            if !ok.isEmpty { Note("You don\u{2019}t need a password for \(ok.count == 1 ? "it" : "them") anymore.", size: 13) }
            list
            if !ok.isEmpty {
                InfoBox(kind: .off) {
                    Text("If you lose this Mac").font(.system(size: 13.5, weight: .semibold))
                    Note("Put the key of a second computer, or a security key, on these servers too. Then one lost computer doesn\u{2019}t lock you out.", color: Tint.text)
                    Button("Open your keys") { model.sheet = nil; model.tab = .keys }.buttonStyle(.pill(.soft, 30))
                }
            }
            if !open.isEmpty {
                InfoBox(kind: .off) {
                    Text("Refuse passwords on the server").font(.system(size: 13.5, weight: .semibold))
                    Note("\(Wording.and(open.map(\.name))) still \(open.count == 1 ? "accepts" : "accept") a password from anyone who guesses it. Turn that off when everyone who logs in there has a key.", color: Tint.text)
                    Button("Show me how\u{2026}") { model.sheet = .refuse(open) }.buttonStyle(.pill(.soft, 30))
                }
            }
        } foot: {
            Spacer()
            Button("Done") { dismiss() }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
        }
    }
}

private struct RefuseSheet: View {
    let servers: [KeyServer]
    @ObservedObject private var model = KeyServersModel.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        // Old servers need other lines than new ones.
        let groups = Dictionary(grouping: servers) { RefusePasswords.commands(model.book.checks[$0.id]?.software) }.sorted { $0.value[0].name < $1.value[0].name }
        SheetFrame(title: "Refuse passwords on the server", saysProblem: false) {
            Note("Run these lines on the server. They need an administrator there.", size: 13)
            ForEach(groups, id: \.key) { g in
                VStack(alignment: .leading, spacing: 7) {
                    Small(g.value.map(\.name).joined(separator: ", "))
                    Text(g.key).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Tint.well, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Button("Copy") { AppModel.shared.copy(g.key) }.buttonStyle(.pill(.soft, 28))
                }
            }
            InfoBox {
                Text("Keep a session open while you do this").font(.system(size: 13.5, weight: .semibold))
                Note("Then log in once more in a new one. If that fails, you can still undo it in the first. Everyone else who logs in there needs a key before this.", color: Tint.text)
            }
        } foot: {
            Spacer()
            Button("Done") { dismiss() }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
        }
    }
}

private struct NameKeySheet: View {
    let key: ForeignKey
    @ObservedObject private var model = KeyServersModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    var body: some View {
        SheetFrame(title: "Name this key", width: 420, saysProblem: false) {
            Note("Call it after the computer that has it, so you know it next time. The name stays on this Mac.", size: 13)
            TextField("Old laptop", text: $name).textFieldStyle(.roundedBorder).accessibilityLabel("Name")
        } foot: {
            Spacer()
            Button("Cancel") { dismiss() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
            Button("Save") { model.name(key, name); dismiss() }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
        }
        .onAppear { name = key.name ?? "" }
    }
}

private struct RemoveKeySheet: View {
    let key: ForeignKey
    @ObservedObject private var model = KeyServersModel.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let started = !model.removals.isEmpty, gone = key.servers.filter { Self.isGone(model.removals[$0.id]) }.count
        SheetFrame(title: !started ? "Remove \(key.title) from \(Wording.count(key.servers.count, "server"))?" : model.isRemoving ? "Removing \(key.title)" : "Removed from \(gone) of \(Wording.count(key.servers.count, "server"))", saysProblem: false) {
            if !started { Note("Use this for a computer you lost, sold or don\u{2019}t recognize.", size: 13) }
            ScrollView {
                Lines {
                    ForEach(Array(key.servers.enumerated()), id: \.element.id) { i, s in
                        let w = words(s)
                        Line(glyph: w.0, kind: w.1, title: s.name, text: w.2, first: i == 0) { if model.removals[s.id] == .working { ProgressView().controlSize(.small) } }
                    }
                }
            }
            .frame(height: min(280, CGFloat(key.servers.count) * 56))
            if !started {
                InfoBox(kind: .off) {
                    Text("First Tunnels logs in with your key, then it removes this one").font(.system(size: 13.5, weight: .semibold))
                    Note("It keeps a copy of the file on each server, so you can put the key back. One login each.", color: Tint.text)
                }
                InfoBox {
                    Text("Someone who is logged in now stays logged in").font(.system(size: 13.5, weight: .semibold))
                    Note("Sessions that are open end by themselves, or when you end them on the server.", color: Tint.text)
                }
            }
        } foot: {
            Spacer()
            if started {
                Button(model.isRemoving ? "Hide" : "Done") { dismiss() }.buttonStyle(.pill(model.isRemoving ? .soft : .primary, 32)).keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel") { dismiss() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
                Button("Remove the key") { model.remove(key) }.buttonStyle(.pill(.danger, 32))
                    .disabled(!key.servers.contains { $0.login != .password && model.mine($0) != nil })
            }
        }
    }

    private static func isGone(_ r: KeyServersModel.Removal?) -> Bool { r == .ended(.removed) || r == .ended(.wasGone) }

    private func words(_ s: KeyServer) -> (Glyph, InfoDot.Kind, String) {
        switch model.removals[s.id] {
        case nil:
            guard s.login != .password, let m = model.mine(s) else { return (.warning, .warn, "You log in with a password there. Move it to a key first.") }
            let own = AgentKey(socket: "", publicKey: m).blob
            return model.book.access[s.id]?.keys.contains { $0.blob == own } == true ? (.host, .blue, "Your own key is there too") : (.warning, .warn, "Your own key wasn\u{2019}t in its list")
        case .waiting?: return (.clock, .off, "Next")
        case .working?: return (.key, .blue, "Logging in with your key")
        case .ended(.removed)?: return (.check, .ok, "Removed")
        case .ended(.wasGone)?: return (.check, .ok, "It was gone already")
        case .ended(.alsoElsewhere)?: return (.warning, .warn, "Removed, but it is in authorized_keys2 there as well. Take it out by hand.")
        case .ended(.stays(let why))?: return (.warning, .warn, why + ".")
        }
    }
}

private struct FixSheet: View {
    let server: KeyServer
    @ObservedObject private var model = KeyServersModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var pick = 0

    var body: some View {
        let others = Array(server.through(model.servers, model.book).prefix(3))
        if let c = model.book.checks[server.id] {
            let ways = ServerRemedy.ways(c, newer: others.map(\.name))
            SheetFrame(title: c.heldBackHere ? "This Mac is what holds \(server.name) back" : c.encryption == .other ? "\(server.name) doesn\u{2019}t use the NIST standard" : "\(server.name) uses old encryption", saysProblem: false) {
                Note(Self.about(c), size: 13)
                Small("Ways to fix it, best first")
                Lines {
                    ForEach(Array(ways.enumerated()), id: \.offset) { i, r in
                        let w = Wording.remedy(r, networks: NetworksModel.shared.list.map(\.name))
                        PickLine(title: w.title, text: w.text, on: pick == i, first: i == 0, pick: { pick = i }) { if let t = w.tag { WordTag(t, t == "Works today" ? .blue : .ok) } }
                    }
                    PickLine(title: "Leave it for now", text: "Tunnels reminds you in 30 days", on: pick == ways.count, pick: { pick = ways.count }) {}
                }
                if pick < ways.count, let n = Self.note(ways[pick], c) {
                    InfoBox(kind: .off) { Note(n, size: 13, color: Tint.text) }
                }
            } foot: {
                Text("Tunnels never upgrades a server itself").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                Spacer()
                Button("Close") { dismiss() }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction)
                Button(pick < ways.count && ways[pick].guide != nil ? "Open the guide" : "Go on") { go(pick < ways.count ? ways[pick] : nil, others) }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction)
            }
        }
    }

    private static func about(_ c: ServerCheck) -> String {
        if c.heldBackHere { return "The server can do post-quantum encryption. The ssh that comes with this macOS can\u{2019}t." }
        let on = (c.software.system.map { $0.name + " with " } ?? "") + c.software.name
        if c.encryption == .other { return "\(on). Its post-quantum encryption isn\u{2019}t the one NIST made a standard." }
        return c.best == .classical && c.software.isAtLeast(9, 9) != true ? "\(on). It can\u{2019}t do post-quantum encryption with the NIST standard." : "\(on). It encrypts in the classical way."
    }

    private static func note(_ r: ServerRemedy, _ c: ServerCheck) -> String? {
        switch r {
        case .upgradeSystem where c.encryption == .other, .updateSSH where c.encryption == .other:
            return "Why this is the better fix: every program that logs in there then gets the NIST standard, not only Tunnels."
        case .upgradeSystem, .updateSSH: return "Why this is the better fix: an old server misses other security updates as well. Going through another one doesn\u{2019}t change that."
        case .setting: return "Find the line on the server with: sudo grep -ri kexalgorithms /etc/ssh. Remove it, or add mlkem768x25519-sha256 at its start, and reload ssh."
        case .through, .vpn, .updateHere: return nil
        }
    }

    private func go(_ r: ServerRemedy?, _ others: [KeyServer]) {
        guard let r else { model.leave(server); dismiss(); return }
        if let u = r.guide { NSWorkspace.shared.open(u); return }
        switch r {
        case .through(let n): if let o = others.first(where: { $0.name == n }) { model.problem = nil; model.sheet = .through(server, o) }
        case .vpn: dismiss(); MainNav.shared.go(.connect)
        case .updateHere: if let u = URL(string: "x-apple.systempreferences:com.apple.Software-Update-Settings.extension") { NSWorkspace.shared.open(u) }
        default: break
        }
    }
}

private struct ThroughSheet: View {
    let server: KeyServer, other: KeyServer
    @ObservedObject private var model = KeyServersModel.shared

    var body: some View {
        let a = model.book.checks[other.id], b = model.book.checks[server.id]
        SheetFrame(title: "Reach \(server.name) through \(other.name)", saysProblem: false) {
            Note("What you send to it is then post-quantum when it leaves your Mac.", size: 13)
            VStack(alignment: .leading, spacing: 0) {
                stop(.laptop, "Your Mac", "")
                way("Post-quantum", .ok, a.map { KeyExchange.words($0.exchange) } ?? "")
                stop(.host, other.name, a?.software.name ?? "")
                way(b?.encryption == .other ? "Not NIST" : "Classical", .warn, "Only between these two servers")
                stop(.host, server.name, (b.map { $0.software.name + ", " } ?? "") + "unchanged")
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Tint.well, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            InfoBox(kind: .off) {
                Text("What stays the same").font(.system(size: 13.5, weight: .semibold))
                Note("\(other.name) can\u{2019}t read your session: it is still encrypted from your Mac to \(server.name). How you log in and the check of its identity don\u{2019}t change.", color: Tint.text)
            }
            Note("If \(other.name) is down, or doesn\u{2019}t reach \(server.name), this way doesn\u{2019}t work. Tunnels tries it once before it uses it.")
            Wrong(text: model.problem)
        } foot: {
            Spacer()
            Button("Back") { model.problem = nil; model.sheet = .fix(server) }.buttonStyle(.pill(.soft, 32)).keyboardShortcut(.cancelAction).disabled(model.trying)
            Button(model.trying ? "Testing\u{2026}" : "Test and use it") { model.use(server, through: other) }.buttonStyle(.pill(.primary, 32)).keyboardShortcut(.defaultAction).disabled(model.trying)
        }
    }

    private func stop(_ g: Glyph, _ a: String, _ b: String) -> some View {
        HStack(spacing: 11) { InfoDot(glyph: g, kind: .blue, size: 30); TwoLines(a, b, size: 13.5) }
    }

    private func way(_ t: String, _ k: InfoDot.Kind, _ b: String) -> some View {
        HStack(spacing: 11) {
            Rectangle().fill(InfoDot.colours(k).front).frame(width: 2, height: 32).frame(width: 30)
            WordTag(t, k)
            Text(b).font(.system(size: 12.5)).foregroundStyle(Tint.dim).lineLimit(1)
        }
    }
}
