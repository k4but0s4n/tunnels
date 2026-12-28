import CTunnelsGTK
import Foundation
import TunnelsCore

// The sessions of the window. Each is /usr/bin/ssh with Tunnels' own rules,
// started with what the service answers: over a tunnel's connection when
// there is one, else one login that the service counts. They belong to the
// app, not to a page: they run on while another page is shown.

/// The hosts, saved ones and those from tunnels and ~/.ssh/config.
final class Hosts {
    static let shared = Hosts()
    private(set) var saved: [SavedHost] = []
    private(set) var identities: [SavedIdentity] = []
    let recents = TerminalRecents()

    init() { reload() }
    func reload() {
        saved = SavedHostStore().load()
        identities = SavedIdentityStore().load()
    }
    func file(_ id: UUID?) -> SavedHost? { id.flatMap { i in saved.first { $0.id == i } } }

    func list() -> HostList {
        let s = Service.shared
        let config = SSHConfig.load()
        return HostList.make(tunnels: s.tunnels, config: config.hostAliases.map { config.tunnel(from: $0).0 },
                             up: Set(s.list.filter { $0.state == "up" }.map(\.id)), recents: recents.load(), saved: saved.map { $0.resolved(identities) })
    }

    @discardableResult func save(_ h: SavedHost) -> Bool {
        do { try SavedHostStore().upsert(h) } catch {
            MainWindow.shared.toast("Couldn't save the host: \(error)")
            return false
        }
        reload()
        return true
    }

    func reattach(_ h: HostList.Host) -> Reattach {
        h.saved.map(\.reattachMode).flatMap { $0 == .off ? nil : $0 } ?? Reattach(rawValue: WindowSettings.shared.reattach) ?? .off
    }

    /// A theme for one host only, also in its open sessions; nil goes back
    /// to the one in Settings.
    func setTheme(_ theme: String?, for host: HostList.Host) {
        guard let new = host.themed(theme), let shown = new.saved else { return }
        var f = file(shown.id) ?? shown
        f.theme = theme
        guard save(f) else { return }
        recents.rename(host.id, to: new.id)
        Sessions.shared.adopt(host.id, id: new.id) { h in
            if h.saved == nil { h.saved = shown } else { h.saved?.theme = theme }
        }
    }
}

final class Session {
    enum Phase: Equatable { case connecting, connected, ended(Int32?), refused(String) }
    let id: UUID
    var host: HostList.Host
    var phase = Phase.connecting
    var note = ""
    var offers: [Int] = []
    var term: Term?
    var says = SessionTitle()
    var watch = SessionWatch()
    var mark: SessionWatch.Mark?
    var controlPath: String?
    var logins: LoginBudget?
    /// Its own ssh logged in, and others on that server go over it.
    var sharesLogin = false
    var fromSplit = false
    var typing: String?
    /// "Ask" or an explanation, under its terminal.
    var ai: SessionAI?
    /// "Ubuntu 24.04", once "Ask" looked.
    var serverKind: String?
    /// Whether an AI, by its id, reads this session with each question. Nobody
    /// was asked about one that isn't here.
    var aiReads: [String: Bool] = [:]
    /// Words that looked like a password: those to hide, and those that aren't.
    var aiHides: [String] = [], aiFine: Set<String> = []
    /// No AI reads this host.
    var neverAI: Bool { host.neverAI(Hosts.shared.saved) }
    var everConnected = false
    /// Why ssh gave up before the shell: only its own words, never a server's.
    var stopped: ExitReason?
    var tries = 0
    var connectedAt: Date?
    var wasRaw = false
    /// The keyring's item to take out once the login is over.
    var forgets: String?
    /// Its files, once they were opened. They stay when the panel closes: an
    /// upload goes on, and a file in an editor still saves back.
    var files: FilesPanel?
    /// The panel is beside it.
    var showsFiles = false
    /// sftp over its connection; nil when it has none to share.
    var remoteFiles: RemoteFiles? {
        guard phase == .connected, let cp = controlPath else { return nil }
        return RemoteFiles(tunnel: host.server, controlPath: cp, builder: SSHCommandBuilder(controlDirectory: AppPaths.controlDirectory))
    }
    /// Asked the service, and it hasn't answered yet.
    var asking = false

    init(_ h: HostList.Host, id: UUID = UUID()) { host = h; self.id = id }
    var isLive: Bool { phase == .connected || phase == .connecting }
    var tone: String { phase == .connected ? "ok" : phase == .connecting ? "warn" : "off" }
    var line: String {
        switch phase {
        case .connecting: return "Connecting…"
        case .ended: return "Ended"
        case .refused: return "Not connected"
        case .connected:
            let l = says.line(fallback: "")
            return l.isEmpty ? host.address : l
        }
    }
}

final class Sessions {
    static let shared = Sessions()
    struct Row: Equatable { var id: UUID, title: String, sub: String, tone: String, mark: String? }

    private(set) var all: [Session] = []
    /// What is shown together: every session is in exactly one of these.
    private(set) var views: [PaneLayout] = []
    private(set) var together: TypeTogether?
    private var passwords: [UUID: PasswordWatch] = [:]
    private var retries = TabRetryBook()
    private var online = true
    private var lastLook = Date()
    var onChange: [() -> Void] = []

    private init() {
        online = tg_online() != 0
        let changed: @convention(c) (gpointer?, gboolean, gpointer?) -> Void = { _, up, _ in Sessions.shared.network(up != 0) }
        g_signal_connect_data(tg_network(), "network-changed", unsafeBitCast(changed, to: GCallback.self), nil, nil, GConnectFlags(rawValue: 0))
        every(0.3) { [self] in look(); return true }
        Style.shared.onChange.append { [self] in restyle() }
    }

    private var telling = false
    /// Once for many changes together.
    func changed() {
        guard !telling else { return }
        telling = true
        onMain { [self] in telling = false; onChange.forEach { $0() } }
    }

    // MARK: What there is

    var count: Int { all.count }
    var running: Int { all.filter(\.isLive).count }
    func get(_ id: UUID?) -> Session? { id.flatMap { i in all.first { $0.id == i } } }
    func has(_ id: UUID) -> Bool { views.contains { $0.contains(id) } }
    private func index(_ s: UUID) -> Int? { views.firstIndex { $0.contains(s) } }
    func view(_ s: UUID) -> PaneLayout? { index(s).map { views[$0] } }
    /// The session on the page, with the keyboard.
    var current: Session? { if case .session(let id) = MainWindow.shared.page { return get(view(id)?.focus) }; return nil }
    private var last: UUID?
    func visited(_ id: UUID) { last = id }
    /// Where a snippet runs: the session you were in last, while it is up.
    var lastUsed: Session? {
        guard let s = get(last.flatMap { view($0)?.focus }), s.phase == .connected else { return nil }
        return s
    }
    func live(on host: String) -> Session? { all.first { $0.host.id == host && $0.isLive } }

    /// One row for each session, those of a split after each other.
    var rows: [Row] {
        views.flatMap { v in
            v.inReadingOrder.compactMap { get($0) }.map { s in
                Row(id: s.id, title: s.host.name, sub: s.line, tone: s.tone, mark: s.mark.map { $0 == .done ? Wording.markDone : Wording.markNeedsYou })
            }
        }
    }

    func menu(_ id: UUID) -> [MenuItem] {
        guard let s = get(id), let v = view(id) else { return [] }
        var m: [MenuItem] = [.item("Show") { MainWindow.shared.show(.session(id)) },
                             .item("Split", hint: "Ctrl Shift D", enabled: s.phase == .connected && !v.isFull) { [self] in split(s) }]
        if let c = current, c.id != id, !v.contains(c.id) { m.append(.item("Show beside \(c.host.name)") { [self] in _ = show(s, beside: c) }) }
        if v.isSplit { m.append(.item("Take out of the split") { [self] in takeOut(s) }) }
        m.append(.item("Files", hint: "Ctrl Shift O", enabled: s.remoteFiles != nil) { [self] in openFiles(s) })
        m += [.item("Connect again") { [self] in reconnect(s, byHand: true) }, .line, .item("Edit host…") { editHost(s.host) }, .item("Theme…") { pickTheme(for: s.host) }]
        if WindowSettings.shared.noMarks.contains(s.host.id) { m.append(.item("Mark commands on \(s.host.name)…") { askMarks(s) }) }
        if s.term?.heard == true { m.append(.item("Remove the command marks") { removeMarks(s) }) }
        m += editorItems(s.host)
        m += [.line, .item("Close", hint: "Ctrl Shift W", danger: true) { [self] in close(s) }]
        return m
    }

    // MARK: Opening

    /// `typing`: a command an AI suggested, for the first prompt of a new
    /// session. It is put there and never run.
    func open(tunnel t: Tunnel, typing: String? = nil) {
        let list = Hosts.shared.list().all
        // The tunnel's own host, by where it goes and as whom.
        let want = t.connectionIdentity()
        let h = list.first { $0.server.connectionIdentity(saved: $0.saved) == want } ?? list.first { $0.server.id == t.id }
            ?? HostList.Host(id: t.id.uuidString, name: Wording.shortHost(t.host), detail: t.name, tunnelUp: t.name, server: t)
        open(h).typing = typing.flatMap(AICommand.init).flatMap { $0.canBeTyped ? $0.text : nil }
    }

    @discardableResult func open(_ h: HostList.Host, split: Bool = false) -> Session {
        Hosts.shared.recents.add(h.id)
        let s = Session(h)
        all.append(s)
        if split, let now = current, show(s, beside: now) {} else {
            views.append(PaneLayout(s.id))
            MainWindow.shared.show(.session(s.id))
        }
        start(s)
        changed()
        return s
    }

    /// Goes to its open session, or opens one.
    func reopen(_ h: HostList.Host) { if let s = live(on: h.id) { reveal(s.id) } else { open(h) } }

    func reveal(_ id: UUID) {
        guard has(id) else { return }
        MainWindow.shared.present()
        focus(id)
        MainWindow.shared.show(.session(id))
    }

    /// Another session on the same server beside it, over the same
    /// connection: no second login.
    func split(_ s: Session, edge: PaneLayout.Edge? = nil) {
        guard s.phase == .connected else { return }
        let n = Session(s.host)
        n.fromSplit = true
        all.append(n)
        guard show(n, beside: s, edge: edge) else { all.removeAll { $0 === n }; return }
        start(n)
    }

    @discardableResult func show(_ s: Session, beside other: Session, edge: PaneLayout.Edge? = nil) -> Bool {
        guard s !== other, let to = index(other.id) else { return false }
        let target = views[to].id
        var next = views[to]
        guard next.insert(s.id, beside: other.id, edge: edge ?? SessionPage.roomiest(other.id, in: views[to])) else {
            MainWindow.shared.toast("Four sessions fit in one view. Take one out first.")
            return false
        }
        if let from = index(s.id), views[from].id != target { leave(s.id) }
        if let i = views.firstIndex(where: { $0.id == target }) { views[i] = next }
        checkTyping()
        MainWindow.shared.show(.session(s.id))
        changed()
        return true
    }

    private func leave(_ id: UUID) {
        guard let i = index(id) else { return }
        if !views[i].remove(id) { views.remove(at: i) }
    }

    func takeOut(_ s: Session) {
        guard let i = index(s.id), views[i].isSplit else { return }
        views[i].remove(s.id)
        let rest = views[i].focus
        views.insert(PaneLayout(s.id), at: i + 1)
        checkTyping()
        if case .session(let p) = MainWindow.shared.page, p == s.id { MainWindow.shared.show(.session(rest)) }
        changed()
    }

    func focus(_ id: UUID) {
        guard let i = index(id), views[i].focus != id else { return }
        views[i].focus(on: id)
        lookedAt()
        MainWindow.shared.focused(id)
        changed()
    }
    func change(_ view: UUID, _ f: (inout PaneLayout) -> Void) {
        guard let i = views.firstIndex(where: { $0.id == view }) else { return }
        f(&views[i])
    }

    // MARK: Logins
    //
    // One login for each server at a time. Several sessions on a server that
    // open together would each find no connection to go over and each log
    // in: the first one leads, and the others wait for its connection. When
    // its login fails, they don't try too.

    private var leading: [String: UUID] = [:]
    private var waiting: [UUID] = []
    /// Terminals of closed sessions whose ssh holds the connection others
    /// still go over, by its path.
    private var holders: [String: Term] = [:]

    private func key(_ s: Session) -> String { "\(s.host.server.user)@\(s.host.server.host.lowercased()):\(s.host.server.port)" }

    private func start(_ s: Session) {
        settle(key(s))
        if let l = leading[key(s)], l != s.id {
            s.note = "Waiting for another session's login to this server"
            waiting.append(s.id)
        } else {
            leading[key(s)] = s.id
            plan(s)
        }
        changed()
    }

    private func settle(_ k: String) {
        guard let id = leading[k] else { return }
        var works = true
        if let s = get(id) {
            switch s.phase {
            case .connecting, .connected:
                guard !s.asking else { return }
                // It goes over a connection that is there, or its own is up now.
                let there = !s.sharesLogin && s.controlPath != nil || s.controlPath.map(Self.isSocket) ?? false
                let never = s.phase == .connected && -(s.connectedAt ?? Date()).timeIntervalSinceNow > 3
                guard there || never else { return }
            case .ended:
                if retries.pending[id] != nil { return }
                works = false
            case .refused: works = false
            }
        }
        leading[k] = nil
        let mine = waiting.compactMap { get($0) }.filter { key($0) == k }
        waiting.removeAll { id in mine.contains { $0.id == id } }
        for s in mine {
            if works { start(s) } else { s.phase = .refused("Another session's login to \(s.host.server.host) didn't work, so this one didn't try."); changed() }
        }
    }
    private static func isSocket(_ p: String) -> Bool { (try? FileManager.default.attributesOfItem(atPath: p)[.type] as? FileAttributeType) == .typeSocket }

    /// Asks the service how it may connect, then starts ssh with that.
    private func plan(_ s: Session) {
        let saved = s.host.saved
        s.asking = true
        s.note = ""
        s.term = make(s)
        let password = saved?.auth == .password
        let ask = { [self] in
            Service.shared.ask(ControlRequest(command: "session", tunnel: s.host.server, reattach: Hosts.shared.reattach(s.host).rawValue, saved: saved)) { [self] r in
                s.asking = false
                defer { changed() }
                guard all.contains(where: { $0 === s }), s.phase == .connecting else { return }
                s.logins = r?.logins
                guard let r, r.ok, let args = r.arguments else {
                    s.phase = .refused(r?.message ?? Service.notRunning)
                    return
                }
                s.note = r.message ?? ""
                s.controlPath = r.controlPath
                s.sharesLogin = r.login == true && r.controlPath != nil
                launch(s, args, password: password && r.login == true)
            }
        }
        // A password only from the keyring, and asked for before a login is
        // counted. Without a keyring ssh asks in the terminal.
        guard password, let h = saved else { return ask() }
        background({ Keyring.has(h.keychainAccount) }) { [self] has in
            guard all.contains(where: { $0 === s }) else { return }
            switch has {
            case .yes, .noKeyring: ask()
            case .no:
                askPassword(h) { given, keep in
                    s.forgets = keep ? nil : h.keychainAccount
                    if given { ask() } else { s.asking = false; s.phase = .refused("Not connected: no password was given."); Sessions.shared.changed() }
                }
            }
        }
    }

    private func launch(_ s: Session, _ args: [String], password: Bool) {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["LANG"] = env["LANG"] ?? "C.UTF-8"
        if let h = s.host.saved {
            if h.charset != "UTF-8" { env["LANG"] = "en_US." + h.charset; env["LC_CTYPE"] = "en_US." + h.charset }
            if password, Keyring.isThere {
                let me = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? CommandLine.arguments[0]
                for (k, v) in SSHCommandBuilder.askpassEnvironment(for: h, helper: me) where k != "DISPLAY" || env["DISPLAY"] == nil { env[k] = v }
            }
        }
        s.term?.start(SSHCommandBuilder.systemSSH, args, env)
    }

    private func make(_ s: Session) -> Term {
        let t = Term()
        style(t, s.host.saved)
        var sniffer = PortSniffer()
        t.onOutput = { [weak self, weak s] text in
            guard let self, let s else { return }
            isUp(s)
            lookForPasswords()
            let tunnel = s.host.tunnel(in: Service.shared.tunnels)
            for p in sniffer.feed(text) where tunnel != nil && !s.offers.contains(p) && ServerPorts.existingForward(in: tunnel!, to: p) == nil {
                s.offers = (s.offers + [p]).suffix(PortSniffer.shown)
                changed()
            }
        }
        t.onEnd = { [weak self, weak s] c in if let self, let s { finished(s, code: c) } }
        t.onSignal = { [weak self, weak s] g in if let self, let s { signal(g, s) } }
        t.onTitle = { [weak self, weak s] x in s?.says.title(x); self?.changed() }
        t.onFolder = { [weak self, weak s] d in s?.says.directory(d, home: s?.host.server.user ?? ""); self?.changed() }
        t.onFocusIn = { [weak self, weak s] in
            guard let self, let s else { return }
            if let v = view(s.id) { filesSession(in: v)?.files?.lostKeyboard() }
            focus(s.id)
        }
        t.onTyped = { [weak self, weak s] b in if let s { self?.typed(b, s) } }
        t.onPaste = { [weak self, weak s] x in s.flatMap { self?.paste(x, $0) } ?? false }
        t.onMenu = { [weak self, weak s, weak t] x, y in
            guard let self, let s, let t else { return }
            let picked = AI.shared.settings.canUseTerminal ? t.selection : nil
            openMenu(t.vte, [.item("Copy", hint: "Ctrl Shift C") { _ = t.copySelection() }] + ((s.neverAI ? nil : picked).map { p in [.item(Wording.AI.explainLines) { SessionAI.explain(p, s) }] } ?? []) + [.item("Paste", hint: "Ctrl Shift V") { t.pasteFromClipboard() },
                             .item("Select all") { tg_terminal_select_all(t.vte) }, .item("Find…", hint: "Ctrl Shift F") { SessionPage.current?.startFinding() }, .line] + menu(s.id), at: (x, y))
        }
        t.onHeard = { [weak self] in self?.changed() }
        return t
    }

    /// Words alone don't mean it is connected: "Permission denied" is words
    /// too, and a login that never worked must not be tried again by itself.
    private func isUp(_ s: Session) {
        guard s.phase == .connecting, let t = s.term, t.isRaw == true else { return }
        s.phase = .connected
        s.files?.connect()
        s.connectedAt = Date()
        forget(s)
        if !s.everConnected, !s.fromSplit { after(0.6) { [weak self] in self?.startup(s) } }
        s.everConnected = true
        s.tries = 0
        changed()
    }

    private func forget(_ s: Session) {
        guard let a = s.forgets else { return }
        s.forgets = nil
        background({ Keyring.forget(a) }) {}
    }

    private func startup(_ s: Session) {
        defer {
            // Without Return: the person reads it, and runs it or not.
            if s.phase == .connected, let c = s.typing { s.term?.sendAlone(c); s.term?.focus() }
            s.typing = nil
        }
        guard s.phase == .connected, let id = s.host.saved?.startupSnippet, let n = SnippetStore().load().first(where: { $0.id == id }) else { return }
        send(n, to: s)
    }

    /// Puts a command that an AI suggested at the prompt of this session
    /// alone, and never runs it. False when there is no prompt to put it at.
    func put(_ c: AICommand, _ s: Session) -> Bool {
        guard c.canBeTyped, s.phase == .connected, let t = s.term else { return false }
        if t.stream.alternate { MainWindow.shared.toast(Wording.AI.noPrompt); return false }
        if asksForPassword(s) { MainWindow.shared.toast(Wording.AI.passwordAsked); return false }
        t.sendAlone(c.text)
        t.focus()
        return true
    }

    /// Runs a snippet; a risky one, or one from a project, is shown first.
    func send(_ n: Snippet, to s: Session) {
        let go = { s.term?.sendAlone(n.typed); s.term?.focus() }
        guard n.asksFirst else { return go() }
        let d = Dialog("Run “\(n.name)” on \(s.host.name)?", width: 480)
        d.add(codeLine(n.command), n.project.map { note("From \($0)'s \(ProjectFile.fileName), not written by you.", .warn) })
        d.foot(button("Cancel") { d.close() }, button("Run", nil, .primary) { d.close(); if s.phase == .connected { go() } })
        d.open()
    }

    // MARK: Watching

    private func look() {
        // A long gap: the computer slept. What dropped waits for the network.
        let gap = -lastLook.timeIntervalSinceNow
        lastLook = Date()
        if gap > 20 {
            retries.willSleep()
            after(4) { [self] in networkBack() }
        }
        for k in Array(leading.keys) { settle(k) }
        checkTyping()
        for s in all { isUp(s); s.term?.fit() }
        for s in all where s.sharesLogin && s.phase == .connected {
            guard let raw = s.term?.isRaw else { continue }
            if raw { s.wasRaw = true } else if s.wasRaw, isShared(s) {
                // Its shell exited, but ssh stays for the sessions that go over it.
                s.wasRaw = false
                hold(s)
                finished(s, code: 0)
            }
        }
        lookedAt()
    }

    private func isShared(_ s: Session) -> Bool {
        guard s.sharesLogin, let cp = s.controlPath else { return false }
        return all.contains { $0 !== s && $0.isLive && $0.controlPath == cp }
    }
    private func hold(_ s: Session) {
        guard let t = s.term, let cp = s.controlPath else { return }
        (t.onOutput, t.onSignal, t.onTitle, t.onFolder, t.onTyped, t.onFocusIn) = (nil, nil, nil, nil, nil, nil)
        t.onEnd = { [weak self, weak t] _ in if let self, holders[cp] === t { holders[cp] = nil } }
        holders[cp] = t
    }
    /// Ends its ssh, unless others go over its connection: then it stays out
    /// of sight until the last of them is gone.
    private func letGo(_ s: Session) {
        guard let t = s.term, !holders.values.contains(where: { $0 === t }) else { return }
        if isShared(s), t.running { return hold(s) }
        t.onEnd = nil
        t.terminate()
    }
    private func sweep() {
        for (cp, t) in holders where !all.contains(where: { $0.isLive && $0.controlPath == cp }) {
            holders[cp] = nil
            t.onEnd = nil
            t.terminate()
        }
    }

    // MARK: Files

    /// The session of this view whose files are open.
    func filesSession(in v: PaneLayout) -> Session? { v.sessions.lazy.compactMap { self.get($0) }.first { $0.showsFiles } }

    func toggleFiles(_ s: Session) { if s.showsFiles { closeFiles(s) } else { openFiles(s) } }

    func closeFiles(_ s: Session) {
        s.showsFiles = false
        changed()
        onMain { s.term?.focus() }
    }

    /// Opens the panel beside a session. A view has one at a time.
    func openFiles(_ s: Session) {
        guard let v = view(s.id) else { return }
        for id in v.sessions { get(id)?.showsFiles = false }
        s.showsFiles = true
        let p = s.files ?? FilesPanel(s)
        s.files = p
        p.connect()
        if case .session(let id) = MainWindow.shared.page, v.contains(id) {} else { MainWindow.shared.show(.session(s.id)) }
        changed()
        onMain { p.focus() }
    }

    // MARK: Ending, and opening again

    private func finished(_ s: Session, code: Int32?) {
        if s.fromSplit, s.phase == .connected, code != 255, view(s.id)?.isSplit == true { close(s) } else { ended(s, code) }
        sweep()
    }

    private func ended(_ s: Session, _ code: Int32?) {
        guard all.contains(where: { $0 === s }) else { return }
        s.stopped = nil
        if s.phase != .connected, code == 255, let lines = s.term?.lastLines {
            switch FailureClassifier.classify(lines: lines, authenticated: false, exitCode: 255) {
            case let r where r == .hostKeyChanged || r == .hostKeyUnknown || r == .loginRefused: s.stopped = r
            default: break
            }
        }
        s.phase = .ended(code)
        s.files?.session.ended()
        forget(s)
        s.wasRaw = false
        s.watch.ended()
        checkTyping()
        let attempt = retries.dropped(tab: s.id, decision: TabReconnect.decide(exitCode: code, wasConnected: s.everConnected && s.stopped == nil, tries: s.tries, online: online))
        s.note = ""
        if retries.isWaitingForNetwork(s.id) { s.note = "The connection was lost. It opens again when the network is back." } else if let attempt {
            s.note = "The connection was lost. Opening it again…"
            after(3) { [self] in if retries.pauseOver(tab: s.id, attempt: attempt), case .ended = s.phase { reconnect(s) } }
        }
        changed()
    }

    private func network(_ up: Bool) {
        let back = up && !online
        online = up
        if back { networkBack() }
    }
    private func networkBack() {
        guard online else { return }
        let due = Set(retries.networkBack(open: all.map(\.id)))
        for s in all where due.contains(s.id) { reconnect(s) }
    }

    func reconnect(_ s: Session, byHand: Bool = false) {
        guard let i = all.firstIndex(where: { $0 === s }), !s.asking else { return }
        retries.forget(tab: s.id)
        letGo(s)
        // The same place and name, a new terminal.
        let n = Session(s.host)
        // Its files stay, with what didn't finish and what is being edited.
        (n.files, n.showsFiles) = (s.files, s.showsFiles)
        (s.files, s.showsFiles) = (nil, false)
        n.files?.move(to: n)
        (n.fromSplit, n.everConnected, n.tries) = (s.fromSplit, s.everConnected, byHand ? 0 : s.tries + 1)
        waiting.removeAll { $0 == s.id }
        for (k, v) in leading where v == s.id { leading[k] = nil }
        all[i] = n
        if let v = index(s.id) { views[v].replace(s.id, with: n.id) }
        start(n)
        if case .session(let p) = MainWindow.shared.page, p == s.id || view(n.id)?.contains(p) == true { MainWindow.shared.show(.session(n.id)) }
        changed()
    }

    func close(_ s: Session) {
        guard all.contains(where: { $0 === s }) else { return }
        retries.forget(tab: s.id)
        letGo(s)
        forget(s)
        waiting.removeAll { $0 == s.id }
        s.files?.session.close()
        s.files = nil
        s.ai?.close()
        let v = view(s.id)?.id
        leave(s.id)
        all.removeAll { $0 === s }
        sweep()
        checkTyping()
        if case .session(let p) = MainWindow.shared.page, !has(p) || p == s.id {
            let next = views.first { $0.id == v }?.focus ?? views.last?.focus
            MainWindow.shared.show(next.map { .session($0) } ?? .terminal)
        }
        changed()
        // The keyboard goes back to the session that is open, not to nothing.
        if case .session = MainWindow.shared.page { MainWindow.shared.pane.focus() }
    }

    func endAll() { for s in all { close(s) } }

    // MARK: Done, and needs you

    private func isWatched(_ s: Session) -> Bool {
        guard MainWindow.shared.isActive, case .session(let p) = MainWindow.shared.page else { return false }
        return view(p)?.contains(s.id) == true
    }
    private func signal(_ g: SessionSignal, _ s: Session) {
        let notice = s.watch.take(g, at: Date(), watching: isWatched(s), settings: WindowSettings.shared.watch)
        if s.mark != s.watch.mark { s.mark = s.watch.mark; changed() }
        if let notice {
            let w = Wording.session(notice, host: s.host.name)
            tg_notify(theApp, "session-" + s.id.uuidString, w.title, w.body, "session:" + s.id.uuidString)
        }
    }
    private func lookedAt() {
        for s in all where s.mark != nil && isWatched(s) {
            s.watch.seen()
            s.mark = nil
            g_application_withdraw_notification(theApp, "session-" + s.id.uuidString)
            changed()
        }
    }

    // MARK: Typing in several sessions

    private var connected: Set<UUID> { Set(all.filter { $0.phase == .connected }.map(\.id)) }

    func typeTogether(_ view: UUID, _ picked: Set<UUID>) {
        guard let v = views.first(where: { $0.id == view }), let t = TypeTogether(view: v, picked: picked, connected: connected, open: Set(all.map(\.id))) else { return }
        passwords = [:]
        for id in t.receiving {
            var w = PasswordWatch()
            w.allow(get(id)?.term?.lineToCursor ?? "")
            passwords[id] = w
        }
        together = t
        changed()
    }
    func stopTyping() { together = nil; passwords = [:]; changed() }
    private func stopTyping(_ why: TypeTogether.Stop) {
        let w = Wording.typingStopped(why) { get($0)?.host.name }
        stopTyping()
        MainWindow.shared.toast(w)
    }
    private func checkTyping() {
        guard let t = together, let why = t.stop(view: views.first { $0.id == t.layout }, connected: connected, open: Set(all.map(\.id))) else { return }
        stopTyping(why)
    }
    func asksForPassword(_ s: Session) -> Bool { var w = PasswordWatch(); return s.term.map { w.asks($0.lineToCursor) } ?? false }
    private func lookForPasswords() {
        guard var t = together else { return }
        for id in t.receiving {
            guard let v = get(id)?.term, passwords[id, default: PasswordWatch()].asks(v.lineToCursor) else { continue }
            t.leaveOut(id)
            passwords[id] = nil
        }
        if t != together { together = t; changed() }
    }
    private func others(_ s: Session) -> [Term] {
        guard together != nil else { return [] }
        checkTyping()
        lookForPasswords()
        return together?.others(from: s.id).compactMap { get($0)?.term } ?? []
    }
    private func typed(_ b: [UInt8], _ s: Session) {
        guard let here = s.term, gtk_widget_has_focus(here.vte) != 0 else { return }
        for o in others(s) { o.sendAlone(TypeTogether.key(b, applicationCursor: o.stream.applicationCursor, controlH: (here.sendsControlH, o.sendsControlH))) }
        for id in Array(passwords.keys) { passwords[id]?.typed(b.last) }
    }
    private func paste(_ text: String, _ s: Session) -> Bool {
        guard !others(s).isEmpty, let t = together else { return false }
        let clean = PasteTogether.clean(text)
        guard !clean.isEmpty else { return true }
        guard PasteTogether.asksFirst(clean) else { sendPaste(clean, t.receiving); return true }
        let d = Dialog(Wording.pasteAsk(lines: PasteTogether.lines(clean), sessions: t.receiving.count), width: 500)
        d.add(para("Each line can run as soon as it is pasted, on \(Wording.sessionNames(t.receiving.compactMap { get($0)?.host.name })).", "dim"),
              textArea(PasteTogether.shown(clean), height: 160, editable: false).box)
        d.foot(button("Cancel") { d.close() }, button("Paste in \(t.receiving.count) sessions", nil, .primary) { [self] in
            d.close()
            checkTyping(); lookForPasswords()
            guard together?.receiving == t.receiving else { return MainWindow.shared.toast("Nothing was pasted: the sessions are not the same any more") }
            sendPaste(clean, t.receiving)
        })
        d.open()
        return true
    }
    private func sendPaste(_ clean: String, _ to: [UUID]) {
        for t in to.compactMap({ get($0)?.term }) { t.sendAlone(PasteTogether.bytes(clean, bracketed: t.stream.bracketedPaste)) }
        for id in Array(passwords.keys) { passwords[id]?.typed(clean.utf8.last) }
    }

    // MARK: Look

    static func theme(_ h: SavedHost?) -> TerminalTheme { TerminalTheme.named(h?.theme ?? WindowSettings.shared.theme, dark: Style.shared.isDark) }
    func style(_ t: Term, _ h: SavedHost?) {
        let s = WindowSettings.shared
        t.style(Self.theme(h), font: h?.font ?? s.font, size: TerminalFont.clamp(h?.fontSize ?? s.fontSize), controlH: h?.backspace == .controlH)
    }
    func restyle() {
        for s in all { if let t = s.term { style(t, s.host.saved) } }
        changed()
    }
    /// A host was changed or saved: its open sessions follow.
    func adopt(_ old: String, id: String? = nil, _ f: (inout HostList.Host) -> Void) {
        for s in all where s.host.id == old {
            f(&s.host)
            if let id { s.host.id = id }
        }
        restyle()
    }
    /// One size up or down, for the host when it has a size of its own.
    func resizeText(_ step: TerminalFont.Step, _ s: Session) {
        if let own = s.host.saved?.fontSize, var f = Hosts.shared.file(s.host.saved?.id) {
            f.fontSize = TerminalFont.stepped(own, step)
            if Hosts.shared.save(f) { adopt(s.host.id) { $0.saved?.fontSize = f.fontSize } }
        } else {
            WindowSettings.shared.fontSize = TerminalFont.stepped(WindowSettings.shared.fontSize, step)
            restyle()
        }
    }

    func usualText(_ s: Session) {
        if s.host.saved?.fontSize != nil, var f = Hosts.shared.file(s.host.saved?.id) {
            f.fontSize = nil
            if Hosts.shared.save(f) { adopt(s.host.id) { $0.saved?.fontSize = nil } }
        } else {
            WindowSettings.shared.fontSize = TerminalFont.defaultSize
            restyle()
        }
    }

    /// Forwards a port that a program opened in a session, then opens it.
    func forward(_ port: Int, _ s: Session) {
        s.offers.removeAll { $0 == port }
        changed()
        guard let t = s.host.tunnel(in: Service.shared.tunnels) else { return }
        Service.shared.ask(ControlRequest(command: "forward", name: t.id.uuidString, port: port)) { r in
            MainWindow.shared.toast(r?.message ?? Service.notRunning)
            guard r?.ok == true else { return }
            after(2) {
                if let f = Service.shared.tunnel(t.id)?.forwards.last(where: { $0.kind == .local && $0.targetPort == port }), let u = f.localURL { openLink(u.absoluteString) }
            }
        }
    }
}

// MARK: The desktop's keyring

/// Passwords of terminal hosts, in the desktop's own keyring (GNOME Keyring,
/// KWallet) and nowhere else.
enum Keyring {
    enum Has { case yes, no, noKeyring }
    static func load(_ account: String) -> String? {
        guard let p = tg_secret_load(account) else { return nil }
        defer { tg_secret_free(p) }
        return String(cString: p)
    }
    static func has(_ account: String) -> Has { !isThere ? .noKeyring : load(account) == nil ? .no : .yes }
    /// Somebody answers for the desktop's secrets.
    static var isThere: Bool {
        guard let bus = try? DBusConnection.session() else { return false }
        defer { bus.shutdown() }
        if bus.nameHasOwner("org.freedesktop.secrets") { return true }
        // Started when it is first used.
        let r = try? bus.call(.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ListActivatableNames"))
        guard case .array(_, let names)? = r?.body.first else { return false }
        return names.contains { $0.string == "org.freedesktop.secrets" }
    }
    /// Nil when it was saved, else why not.
    /// Not to `keep` it: the keyring holds it in memory only, and Tunnels
    /// takes it out after the login.
    static func save(_ account: String, _ label: String, _ password: String, keep: Bool = true) -> String? {
        var why: UnsafeMutablePointer<CChar>?
        if tg_secret_save(account, label, password, keep ? 1 : 0, &why) != 0 { return nil }
        defer { g_free(why) }
        return why.map { String(cString: $0) } ?? "The keyring didn't take it."
    }
    static func forget(_ account: String) { _ = tg_secret_forget(account) }
}

enum Askpass {
    /// The parent is /usr/bin/ssh, and its parent is this same program.
    private static func startedByOurSSH() -> Bool {
        func program(_ pid: pid_t) -> String? {
            (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/\(pid)/exe")).map { $0.hasSuffix(" (deleted)") ? String($0.dropLast(10)) : $0 }
        }
        let ssh = getppid()
        guard program(ssh) == URL(fileURLWithPath: SSHCommandBuilder.systemSSH).resolvingSymlinksInPath().path,
              // "pid (name) state parent": the name can hold spaces and brackets.
              let stat = try? String(contentsOfFile: "/proc/\(ssh)/stat", encoding: .utf8), let end = stat.lastIndex(of: ")"),
              let app = stat[end...].split(separator: " ").dropFirst(2).first.flatMap({ pid_t($0) }) else { return false }
        return program(app) == program(getpid())
    }

    /// Prints the password for ssh, and nothing for any other question.
    static func answer(account: String, prompt: String) -> Never {
        guard SSHCommandBuilder.isPasswordPrompt(prompt), startedByOurSSH(), let p = Keyring.load(account) else { exit(1) }
        print(p)
        exit(0)
    }
}

func askPassword(_ h: SavedHost, _ done: @escaping (_ given: Bool, _ keep: Bool) -> Void) {
    let d = Dialog("Password for \(h.name)", width: 540)
    let e = tg_password_entry()!
    css(e, "field")
    named(e, "Password")
    let why = vbox(0)
    var given = false, keep = true
    let ok = button("Connect", nil, .primary) {
        let p = value(e)
        guard !p.isEmpty else { return }
        if let w = Keyring.save(h.keychainAccount, "Tunnels: \(h.address)", p, keep: keep) { return fill(why, [note(w, .bad)]) }
        given = true
        d.close()
    }
    on(e, "activate") { gtk_widget_activate(ok) }
    d.add(text("Password for \(h.address)", "dim"), e, checkbox("Keep it in the desktop keyring", true) { keep = $0 },
          note("One try, counted toward the login limit. Tunnels never writes a password to a file."),
          note("A key is safer. Edit the host to log in with one.", .ok), why)
    d.foot(nil, button("Cancel") { d.close() }, ok)
    d.closing { done(given, keep) }
    d.open(focus: e)
}

// MARK: Marking the commands on a server

private func script(_ s: Session) -> RemoteScript? {
    guard s.phase == .connected, let cp = s.controlPath else { return nil }
    let r = RemoteScript(tunnel: s.host.server, controlPath: cp, builder: SSHCommandBuilder(controlDirectory: AppPaths.controlDirectory))
    return r.isReady ? r : nil
}

func askMarks(_ s: Session) {
    guard let run = script(s) else { return MainWindow.shared.toast("Not possible now: this session's connection can't be shared") }
    let name = SafeText.line(s.host.name, limit: 60)
    let d = Dialog(Wording.marksAsk(host: s.host.name), width: 560)
    let box = vbox(12, para("Looking at which shell \(name) uses…", "dim"))
    d.add(box)
    d.foot(button("Cancel") { d.close() })
    d.open()
    background({ run.run(ShellMarks.askCommand).map(ShellMarks.answer) }) { a in
        guard d.showing else { return }
        guard case .done(let shell)? = a else {
            return fill(box, [para(a == .otherShell ? "Tunnels can add this to bash and zsh. The shell on \(name) is another one. fish 4 marks its commands by itself." : "\(name) didn't answer over this session's connection. Nothing was changed there.", "dim")])
        }
        let why = vbox(0), code = vbox(0)
        var file = false
        func see() { fill(code, [textArea(file ? "# \(shell.file)\n" + ShellMarks.script(shell) : "# \(shell.rc), at the end\n\(shell.line)", height: file ? 220 : 58, editable: false).box]) }
        see()
        fill(box, [para(Wording.marksBody(host: s.host.name, shell), "dim"), code, start(button("See the whole file, or the line", nil, .link) { file.toggle(); see() }), note(Wording.marksNote(shell)), why])
        d.foot(button("Not on \(name)") { WindowSettings.shared.noMarks.append(s.host.id); d.close(); Sessions.shared.changed() }, button("Cancel") { d.close() }, button("Add it", nil, .primary) {
            background({ run.run(ShellMarks.addCommand).map(ShellMarks.answer) }) { a in
                guard case .done? = a else { return fill(why, [note("It couldn't be added. Check on \(name) that you can write to your home folder.", .bad)]) }
                WindowSettings.shared.noMarks.removeAll { $0 == s.host.id }
                d.close()
                MainWindow.shared.toast("Added. It works from the next session on \(name).")
            }
        })
    }
}

func removeMarks(_ s: Session) {
    guard let run = script(s) else { return MainWindow.shared.toast("Not possible now: this session's connection can't be shared") }
    background({ run.run(ShellMarks.removeCommand).map(ShellMarks.removed) ?? false }) { ok in
        if ok { for t in Sessions.shared.all where t.host.id == s.host.id { t.term?.stopMarks(); t.watch.ended() } }
        MainWindow.shared.toast(ok ? "Removed. \(s.host.name) no longer marks commands." : "Couldn't remove it from \(s.host.name)")
    }
}
