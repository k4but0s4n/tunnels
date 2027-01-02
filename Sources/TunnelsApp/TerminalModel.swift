import AppKit
import Network
import SwiftTerm
import SwiftUI
import TunnelsCore

// The sessions of the built-in terminal. Every session is /usr/bin/ssh with
// Tunnels' own rules: one key, host key checked, and over a running tunnel's
// connection when there is one, so no new login is counted. A session
// belongs to the app, not to a window: it keeps running while another page
// is shown and while the window is closed. The views are in TerminalPages.

/// One session: a terminal on a host. Where it shows is its layout's to say
/// (`TerminalModel.layouts`).
@MainActor
final class TerminalTab: ObservableObject, Identifiable {
    enum Phase: Equatable { case connecting, connected, ended(Int32?), refused(String) }

    let id = UUID()
    @Published var host: HostList.Host
    @Published var phase: Phase = .connecting
    @Published var note: String?
    @Published var offers: [Int] = []
    @Published var pane: TunnelsTerminalView?
    /// The folder and command the server's shell says it is in.
    @Published var says = SessionTitle()
    /// When to say that a command is done, or that a program needs the person.
    var watch = SessionWatch()
    /// "Done" or "Needs you" beside it, until it is looked at.
    @Published var mark: SessionWatch.Mark?
    /// The shared connection this session goes over (for Files).
    @Published var controlPath: String?
    /// Its own ssh logged in, and the others on that server go over it.
    var sharesLogin = false
    /// Opened with Split: its shell exiting closes it, as long as it is in a
    /// split, and the host's startup snippet has run already.
    var fromSplit = false
    /// A command an AI suggested: put at the first prompt, never run.
    var typed: String?
    /// What Ask opens with once that command is there.
    var question: String?
    /// The folder its shell starts in, and a command of a workspace that
    /// waits at the first prompt. Tunnels never presses Return for it.
    var folder: RemoteFolder?
    var waits: String?
    /// The workspace it was opened from.
    var workspace: UUID?
    /// It goes over this tunnel, and waits for it until then.
    var after: (tunnel: UUID, until: Date)?
    /// "Ubuntu 24.04", once "Ask" looked.
    var serverKind: String?
    /// Whether an AI, by its id, reads this session with each question. Nobody
    /// was asked about one that isn't here.
    var aiReads: [String: Bool] = [:]
    /// Words that looked like a password: those to hide, and those that aren't.
    var aiHides: [String] = [], aiFine: Set<String> = []
    /// What was run here and what it printed, for Ask. Only in memory, and gone
    /// with the session.
    let commands = SessionRecorder()
    /// For reopening by itself after a dropped connection (TabReconnect).
    var everConnected = false
    var tries = 0
    /// ssh stopped before the login, over who the server is.
    @Published var identity: IdentityStop?
    /// ssh stopped before the login: no encryption method that is allowed.
    @Published var encryption: EncryptionStop?
    var connectedAt: Date?
    /// ssh has put its terminal in raw mode, as it does while a shell runs.
    var wasRaw = false

    init(host: HostList.Host) { self.host = host }

    var title: String { host.name }
    /// The server's address, under or beside the name.
    var hostname: String { host.server.host }

    /// The sidebar's third line: "~/app · npm run dev". Empty when the
    /// server's shell says nothing about itself.
    var subtitle: String {
        switch phase {
        case .connecting: return "Connecting…"
        case .ended: return "Ended"
        case .refused: return "Not connected"
        case .connected: return says.line(fallback: "")
        }
    }

    var isLive: Bool { phase == .connected || phase == .connecting }
}

@MainActor
final class TerminalModel: ObservableObject {
    static let shared = TerminalModel()

    @Published var tabs: [TerminalTab] = [] { didSet { checkTyping() } }
    /// The session the main window shows, with those it is split with.
    @Published var selected: UUID? {
        didSet {
            guard let s = selected, let i = index(of: s), layouts[i].focus != s else { return }
            layouts[i].focus(on: s)
        }
    }
    /// What is shown together: every session is in exactly one of these.
    @Published private(set) var layouts: [PaneLayout] = [] { didSet { checkTyping() } }
    /// Typing in several sessions at once. Only here, never saved.
    @Published private(set) var together: TypeTogether?
    private var passwords: [UUID: PasswordWatch] = [:]
    /// The layouts in a window of their own instead of the main one.
    @Published private(set) var ownWindows: Set<UUID> = []
    /// Being looked at before they close: whether a command still runs there.
    @Published var closing: Set<UUID> = []
    @Published var snippets: [Snippet] = SnippetStore().load()
    /// The sessions whose files show beside them, one in each view.
    @Published private(set) var filesOpen: Set<UUID> = []
    private var filesModels: [UUID: FilesModel] = [:]
    @AppStorage("terminalReattach") var reattach: Reattach = UserDefaults.standard.bool(forKey: "terminalTmux") ? .tmux : .off

    @AppStorage("terminalTheme") var themeName = TerminalTheme.sameAsApp { didSet { restyle() } }
    @AppStorage("terminalFont") var fontName = "" { didSet { restyle() } }
    @AppStorage("terminalFontSize") var fontSize = TerminalFont.defaultSize { didSet { restyle() } }

    private let recents = TerminalRecents()
    private var monitor: NWPathMonitor?
    private var online = true
    /// Pending automatic reopens, each tied to one tab and attempt.
    private var retries = TabRetryBook()

    private var lookObservation: NSKeyValueObservation?

    private init() {
        watchNetworkAndSleep()
        for n in [NSWindow.didBecomeKeyNotification, NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { TerminalModel.shared.lookedAt() }
            }
        }
        // "Same as the app" follows light and dark as they change.
        lookObservation = NSApp.observe(\.effectiveAppearance) { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { TerminalModel.shared.restyle() } }
        }
    }

    /// Tabs dropped by sleep or a network change come back when it does.
    private func watchNetworkAndSleep() {
        let m = NWPathMonitor()
        m.pathUpdateHandler = { path in
            let up = path.status == .satisfied
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let cameBack = up && !TerminalModel.shared.online
                    TerminalModel.shared.online = up
                    if cameBack { TerminalModel.shared.networkBack() }
                }
            }
        }
        m.start(queue: DispatchQueue(label: "tunnels.terminal.network"))
        monitor = m
        // A pause that is cut by sleep would end before Wi-Fi is back and
        // spend a login for nothing: wait for the network instead.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                let m = TerminalModel.shared
                m.retries.willSleep()
                for t in m.tabs where m.retries.isWaitingForNetwork(t.id) {
                    t.note = "Connection lost · opens again when the network is back"
                }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            // Give Wi-Fi a moment to join after waking.
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                MainActor.assumeIsolated { TerminalModel.shared.networkBack() }
            }
        }
    }

    private func networkBack() {
        guard online else { return }
        let due = Set(retries.networkBack(open: tabs.map(\.id)))
        for t in tabs where due.contains(t.id) { reconnect(t) }
    }

    /// A tab's terminal ended: open it again by itself when the connection
    /// was lost, rather than the shell exiting.
    func ended(_ tab: TerminalTab, code: Int32?) {
        // What ssh printed itself: nothing here is from a server's shell.
        if tab.phase == .connecting, code == 255, let v = tab.pane {
            // For its panel under Servers, once ssh's last words are there.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak tab, weak v] in
                MainActor.assumeIsolated { if let tab, let v, self.tabs.contains(where: { $0 === tab }) { LoginTroubles.shared.failed(tab.host, v.firstLines) } }
            }
            tab.identity = IdentityStop.find(lines: v.firstLines, server: tab.host.server, saved: tab.host.saved)
            // The same for the encryption, which may have no words at all.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak tab, weak v] in
                MainActor.assumeIsolated {
                    guard let tab, let v, case .ended = tab.phase, self.tabs.contains(where: { $0 === tab }) else { return }
                    tab.encryption = LoginTroubles.encryption(tab.host, v.firstLines)
                    if tab.encryption != nil { self.objectWillChange.send() }
                }
            }
            // ssh's exit can arrive before its last words do: look once more.
            if tab.identity == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak tab, weak v] in
                    MainActor.assumeIsolated {
                        guard let tab, let v, case .ended = tab.phase, self.tabs.contains(where: { $0 === tab }),
                              let stop = IdentityStop.find(lines: v.firstLines, server: tab.host.server, saved: tab.host.saved) else { return }
                        tab.identity = stop
                        tab.note = ""
                        self.retries.forget(tab: tab.id)
                        self.objectWillChange.send()
                    }
                }
            }
        }
        tab.phase = .ended(code)
        filesModels[tab.id]?.session.ended()
        checkTyping()
        tab.wasRaw = false
        tab.watch.ended()
        objectWillChange.send()
        // Only a tab still in the window: a pane of a tab that was closed or
        // replaced ending late schedules nothing.
        guard tabs.contains(where: { $0 === tab }) else { return }
        let decision = TabReconnect.decide(exitCode: code, wasConnected: tab.everConnected && tab.identity == nil, tries: tab.tries, online: online)
        let attempt = retries.dropped(tab: tab.id, decision: decision)
        if retries.isWaitingForNetwork(tab.id) {
            tab.note = "Connection lost · opens again when the network is back"
        } else if let attempt {
            tab.note = "Connection lost · opening again…"
            let id = tab.id
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated {
                    // Tied to this tab and this attempt: does nothing if the
                    // tab was closed, reopened, or the Mac slept meanwhile.
                    guard self.retries.pauseOver(tab: id, attempt: attempt),
                          let t = self.tabs.first(where: { $0.id == id }), case .ended = t.phase else { return }
                    self.reconnect(t)
                }
            }
        }
    }

    /// What waits to be opened until a server's identity is trusted.
    private var afterTrust: [ServerKey: @MainActor () -> Void] = [:]
    func whenTrusted(_ server: ServerKey, _ then: @escaping @MainActor () -> Void) { afterTrust[server] = then }

    /// The person trusted a server: the sessions that stopped for it open.
    func trusted(_ server: ServerKey) {
        afterTrust.removeValue(forKey: server)?()
        for t in tabs where t.identity?.server == server { reconnect(t, byHand: true) }
    }

    /// Opens `tab` again in the same place. `byHand` starts the count afresh.
    func reconnect(_ tab: TerminalTab, byHand: Bool = false) {
        guard let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        retries.forget(tab: tab.id)
        letGo(tab)
        let fresh = TerminalTab(host: tab.host)
        fresh.fromSplit = tab.fromSplit
        fresh.folder = tab.folder
        fresh.workspace = tab.workspace
        fresh.everConnected = tab.everConnected
        fresh.tries = byHand ? 0 : tab.tries + 1
        // Its files stay, with what didn't finish and what is being edited.
        if let m = filesModels.removeValue(forKey: tab.id) { m.move(to: fresh); filesModels[fresh.id] = m }
        if filesOpen.remove(tab.id) != nil { filesOpen.insert(fresh.id) }
        waiting.removeAll { $0 == tab.id }
        for (k, v) in leading where v == tab.id { leading[k] = fresh.id }
        tabs[i] = fresh
        if let l = index(of: tab.id) { layouts[l].replace(tab.id, with: fresh.id) }
        if selected == tab.id { selected = fresh.id }
        start(fresh)
    }

    var current: TerminalTab? { tab(selected) }

    func tab(_ id: UUID?) -> TerminalTab? { id.flatMap { i in tabs.first { $0.id == i } } }

    /// The session with the keyboard in a window of its own, when that is
    /// the window in front.
    var inFront: TerminalTab? { windows.first { $0.value.isKey }.flatMap { layout($0.key) }.flatMap { tab($0.focus) } }

    /// The session with the keyboard.
    var active: TerminalTab? { inFront ?? current }

    /// Every host, without those deleted from the Terminal page.
    func hostList() -> HostList { allHosts().hiding(HostsModel.shared.deleted).shown }

    /// Those too, to tell what a deletion brings back. No page lists them.
    func allHosts() -> HostList {
        let app = AppModel.shared
        let config = SSHConfig.load()
        let fromConfig = config.hostAliases.map { config.tunnel(from: $0).0 }
        let up = Set(app.tunnels.filter { app.state($0.id).isUp }.map(\.id))
        let hosts = HostsModel.shared
        return HostList.make(tunnels: app.tunnels, config: fromConfig, up: up, recents: recents.load(),
                             saved: hosts.hosts.map { $0.resolved(hosts.identities) })
    }

    /// Opens a new session on `host`: on its own, or beside the current one.
    @discardableResult
    func open(_ host: HostList.Host, split: Bool = false) -> TerminalTab {
        recents.add(host.id)
        let tab = TerminalTab(host: host)
        tabs.append(tab)
        if split, let now = current, !isInOwnWindow(now) {
            if !show(tab, beside: now) { layouts.append(PaneLayout(tab.id)) }
        } else {
            layouts.append(PaneLayout(tab.id))
        }
        selected = tab.id
        start(tab)
        return tab
    }

    // MARK: Workspaces

    /// Opens saved views: sessions on hosts that are still there, each in its
    /// place. `after`: a tunnel a session goes over, which has to come up
    /// first. Returns how many opened.
    @discardableResult
    func open(_ views: [Workspace.View], hosts: [UUID: HostList.Host], after: [UUID: UUID] = [:], from workspace: (Int) -> UUID? = { _ in nil }) -> Int {
        let until = Date().addingTimeInterval(45)
        var opened: [TerminalTab] = [], first: UUID?
        for (place, v) in views.enumerated() {
            var v = v
            for s in v.sessions where hosts[s.id] == nil { v.remove(s.id) }
            let new = v.sessions.compactMap { s -> TerminalTab? in
                guard let h = hosts[s.id] else { return nil }
                let tab = TerminalTab(host: h)
                tab.folder = RemoteFolder(s.folder)
                tab.waits = s.command
                tab.workspace = workspace(place)
                if let t = after[s.id] { tab.after = (t, until) }
                return tab
            }
            guard !new.isEmpty else { continue }
            for t in new { recents.add(t.host.id) }
            tabs += new
            if let l = PaneLayout(v.shape, sessions: new.map(\.id)) { layouts.append(l) } else { layouts += new.map { PaneLayout($0.id) } }
            first = first ?? new[0].id
            opened += new
        }
        if let first { selected = first }
        for t in opened { start(t) }
        return opened.count
    }

    /// What is open now, to save: hosts, folders, commands and layout. A
    /// session that waits for the network is still one of them.
    func openViews() -> [Workspace.View] { openPlaces().map(\.view) }

    /// Those with their sessions, and the workspace each was opened from.
    func openPlaces() -> [Workspace.OpenView] {
        layouts.compactMap { l in
            let all = l.sessions.compactMap { tab($0) }
            guard all.count == l.sessions.count else { return nil }
            let saved = all.map { t -> Workspace.Session in
                var s = Workspace.Session(t.host, says: t.says)
                s.folder = s.folder ?? t.folder?.path
                if reattach(for: t.host) != .off { s.command = nil }
                return s
            }
            var v = Workspace.View(sessions: saved, shape: l.shape)
            var there = all
            for (t, s) in zip(all, saved) where !t.isLive && !retries.isWaitingForNetwork(t.id) { v.remove(s.id); there.removeAll { $0 === t } }
            let owners = Set(there.compactMap(\.workspace))
            return v.sessions.isEmpty ? nil : .init(view: v, sessions: there.map(\.id), owner: owners.first)
        }
    }

    /// The sessions that wait for their tunnel: over it once it is up. When it
    /// doesn't come up, they don't log in by themselves instead.
    private func lookAtWaiting() {
        for t in tabs {
            guard t.phase == .connecting, t.pane == nil, let a = t.after else { continue }
            let app = AppModel.shared, name = app.tunnels.first { $0.id == a.tunnel }?.name ?? "Its tunnel"
            let state = app.state(a.tunnel)
            if state.isUp {
                t.after = nil
                start(t)
            } else if state.isFailed || a.until < Date() || app.tunnels.first(where: { $0.id == a.tunnel })?.paused != false {
                t.after = nil
                t.phase = .refused("\(name) isn\u{2019}t up, so this session didn\u{2019}t log in by itself.")
                objectWillChange.send()
            }
        }
    }

    // MARK: Splits

    /// The least a pane is dragged down to: a few columns and lines.
    static let least = (width: 180.0, height: 110.0)
    /// The size each layout was last shown at.
    private var sizes: [UUID: CGSize] = [:]

    private func index(of session: UUID) -> Int? { layouts.firstIndex { $0.contains(session) } }
    func layout(_ id: UUID) -> PaneLayout? { layouts.first { $0.id == id } }
    func layout(with tab: TerminalTab) -> PaneLayout? { index(of: tab.id).map { layouts[$0] } }
    func isInOwnWindow(_ tab: TerminalTab) -> Bool { layout(with: tab).map { ownWindows.contains($0.id) } ?? false }
    /// Another session fits beside this one.
    func hasRoom(beside tab: TerminalTab) -> Bool { layout(with: tab).map { !$0.isFull } ?? false }

    func shown(_ layout: UUID, at size: CGSize) { sizes[layout] = size }

    /// Another session on the same server beside this one, over the same
    /// connection: no second login.
    func split(_ tab: TerminalTab) {
        guard tab.phase == .connected else { return }
        let new = TerminalTab(host: tab.host)
        new.fromSplit = true
        tabs.append(new)
        guard show(new, beside: tab) else { tabs.removeAll { $0 === new }; return }
        if !isInOwnWindow(tab) { selected = new.id }
        start(new)
    }

    /// Shows a session beside another: in the half it was dropped on, or
    /// where there is most room. False, with a word why, when four are there.
    @discardableResult
    func show(_ tab: TerminalTab, beside other: TerminalTab, edge: PaneLayout.Edge? = nil) -> Bool {
        guard tab !== other, let to = index(of: other.id) else { return false }
        let target = layouts[to].id
        var next = layouts[to]
        guard next.insert(tab.id, beside: other.id, edge: edge ?? roomiest(other)) else {
            AppModel.shared.showToast("Four sessions fit in one view. Take one out first.")
            return false
        }
        let wasSelected = selected == tab.id
        if let from = index(of: tab.id), layouts[from].id != target { leave(tab.id, layout: from) }
        if let i = layouts.firstIndex(where: { $0.id == target }) { layouts[i] = next }
        if !ownWindows.contains(target) {
            selected = tab.id
        } else if wasSelected {
            // It went to another window: the main one keeps what it showed.
            selected = tabs.first { !isInOwnWindow($0) }?.id ?? tab.id
        }
        return true
    }

    /// Right of a wide pane, under a narrow one.
    private func roomiest(_ tab: TerminalTab) -> PaneLayout.Edge {
        guard let l = layout(with: tab) else { return .right }
        let size = sizes[l.id] ?? CGSize(width: 1000, height: 680)
        guard let r = l.frames(width: size.width, height: size.height, gap: 10)[tab.id] else { return .right }
        return r.width / 2 < 300 && r.height / 2 >= Self.least.height ? .bottom : .right
    }

    /// Out of a layout, which goes away with its window when it was the last.
    private func leave(_ session: UUID, layout i: Int) {
        if layouts[i].remove(session) { return }
        let id = layouts.remove(at: i).id
        sizes[id] = nil
        ownWindows.remove(id)
        windows.removeValue(forKey: id)?.close()
    }

    /// Its own entry in the sidebar again, still running. The view stays on
    /// the sessions it was with.
    func takeOut(_ tab: TerminalTab) {
        guard let i = index(of: tab.id), layouts[i].isSplit else { return }
        layouts[i].remove(tab.id)
        let rest = layouts[i].focus
        layouts.insert(PaneLayout(tab.id), at: i + 1)
        if selected == tab.id { selected = rest }
    }

    /// The keyboard went to a session. In a window of its own that changes
    /// nothing in the main one.
    func focus(_ tab: TerminalTab) {
        guard let i = index(of: tab.id) else { return }
        if layouts[i].focus != tab.id { layouts[i].focus(on: tab.id) }
        if !ownWindows.contains(layouts[i].id), selected != tab.id { selected = tab.id }
    }

    func drag(_ divider: UUID, in layout: UUID, from start: Double, by points: Double, size: CGSize) {
        guard let i = layouts.firstIndex(where: { $0.id == layout }) else { return }
        layouts[i].drag(divider, from: start, by: points, width: size.width, height: size.height, gap: 10,
                        minWidth: Self.least.width, minHeight: Self.least.height)
    }

    func evenOut(_ divider: UUID, in layout: UUID) {
        guard let i = layouts.firstIndex(where: { $0.id == layout }) else { return }
        layouts[i].evenOut(divider)
    }

    /// When each host was last used, for the start page.
    func lastUsed() -> [String: Date] {
        Dictionary(recents.entries().compactMap { e in e.at.map { (e.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    func recentIDs() -> [String] { recents.load() }

    /// A session on `host` that is still connected (or connecting).
    func live(on hostID: String) -> TerminalTab? { tabs.first { $0.host.id == hostID && $0.isLive } }

    var liveCount: Int { tabs.filter(\.isLive).count }

    // MARK: Files

    /// The session's files, kept while it is open: a file being edited still
    /// saves back, and an upload goes on, when the panel is closed.
    func files(_ tab: TerminalTab) -> FilesModel {
        if let m = filesModels[tab.id] { return m }
        let m = FilesModel(tab: tab)
        filesModels[tab.id] = m
        m.connect()
        return m
    }

    /// sftp over a session's connection; nil when it has none to share.
    func remoteFiles(_ tab: TerminalTab) -> RemoteFiles? {
        guard tab.phase == .connected, let cp = tab.controlPath else { return nil }
        return RemoteFiles(tunnel: tab.host.server, controlPath: cp, builder: SSHCommandBuilder(controlDirectory: AppPaths.controlDirectory))
    }

    /// The session of this view whose files are open.
    func filesTab(in layout: PaneLayout) -> TerminalTab? { tab(layout.sessions.first { filesOpen.contains($0) }) }

    func toggleFiles(_ tab: TerminalTab) { if filesOpen.contains(tab.id) { closeFiles(tab) } else { openFiles(tab) } }

    func closeFiles(_ tab: TerminalTab) {
        filesOpen.remove(tab.id)
        // The keyboard goes back to the terminal.
        if let v = tab.pane { v.window?.makeFirstResponder(v) }
    }

    /// Opens the panel beside a session, wherever that session is.
    func openFiles(_ tab: TerminalTab) {
        if let l = layout(with: tab) { filesOpen.subtract(l.sessions) }
        filesOpen.insert(tab.id)
        if isInOwnWindow(tab) { raiseWindow(tab); return }
        if layout(with: tab)?.contains(selected ?? tab.id) != true || selected == nil { selected = tab.id }
        MainNav.shared.go(.session)
    }

    /// Shows a host's files: beside its open session, or a new one.
    func showFiles(_ host: HostList.Host) { openFiles(live(on: host.id) ?? open(host)) }

    // MARK: Windows of their own

    /// By layout.
    private var windows: [UUID: SessionWindow] = [:]

    /// The session alone: it leaves the split it is in.
    func moveToOwnWindow(_ tab: TerminalTab) {
        takeOut(tab)
        guard let l = layout(with: tab), windows[l.id] == nil else { return }
        ownWindows.insert(l.id)
        let w = SessionWindow(layout: l.id, title: tab.title)
        windows[l.id] = w
        w.show()
    }

    /// Back into the main window: its button, or closing its window.
    func bringBack(_ layout: UUID) {
        guard let w = windows.removeValue(forKey: layout) else { return }
        // Its window lets go of the terminals before the main one takes them.
        w.close()
        ownWindows.remove(layout)
    }

    func bringBack(_ tab: TerminalTab) { if let l = layout(with: tab) { bringBack(l.id) } }

    func raiseWindow(_ tab: TerminalTab) { if let l = layout(with: tab) { windows[l.id]?.show() } }

    // MARK: Terminals

    // One login for each server at a time. Several sessions on a server that
    // open together (after sleep, say) would each find no connection to go
    // over and each log in: the first one leads, and the others wait for its
    // connection. When its login fails, they don't try too.

    /// The session logging in to each server now.
    private var leading: [String: UUID] = [:]
    /// Sessions waiting for one.
    private var waiting: [UUID] = []
    /// Terminals of closed sessions whose ssh holds the connection that
    /// others still go over, by its path. They end with the last of those.
    private var holders: [String: TunnelsTerminalView] = [:]
    private var watch: Timer?

    private func serverKey(_ t: TerminalTab) -> String {
        let s = t.host.server
        return "\(s.user)@\(s.host.lowercased()):\(s.port)"
    }

    private func start(_ tab: TerminalTab) {
        startWatch()
        if let a = tab.after, !AppModel.shared.state(a.tunnel).isUp {
            tab.note = "Waiting for the \(AppModel.shared.tunnels.first { $0.id == a.tunnel }?.name ?? "") tunnel"
            return
        }
        tab.after = nil
        let key = serverKey(tab)
        settle(key)
        if let l = leading[key], l != tab.id {
            tab.note = "Waiting for another session's login to this server"
            waiting.append(tab.id)
        } else {
            addTerminal(tab)
        }
    }

    /// Looks at how the login to a server went, and lets go those waiting.
    private func settle(_ key: String) {
        guard let id = leading[key] else { return }
        var works = true
        if let t = tab(id) {
            switch t.phase {
            case .connecting, .connected:
                // The connection's socket is there once the login is through.
                let there = t.controlPath.map(Self.isSocket) ?? false
                let never = t.phase == .connected && -(t.connectedAt ?? Date()).timeIntervalSinceNow > 3
                guard there || never else { return }
            case .ended:
                // It tries again by itself: the others wait for that.
                if retries.pending[id] != nil { return }
                works = false
            case .refused:
                works = false
            }
        }
        leading[key] = nil
        let mine = waiting.compactMap { tab($0) }.filter { serverKey($0) == key }
        waiting.removeAll { id in mine.contains { $0.id == id } }
        for t in mine {
            if works { start(t) } else {
                t.phase = .refused("Another session's login to \(t.hostname) didn't work, so this one didn't try.")
            }
        }
    }

    private static func isSocket(_ path: String) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType) == .typeSocket
    }

    private func startWatch() {
        guard watch == nil else { return }
        let t = Timer(timeInterval: 0.3, repeats: true) { _ in MainActor.assumeIsolated { TerminalModel.shared.look() } }
        RunLoop.main.add(t, forMode: .common)
        watch = t
    }

    private func look() {
        lookAtWaiting()
        for k in Array(leading.keys) { settle(k) }
        checkTyping()
        for t in tabs { if let v = t.pane { lookIfConnected(t, v) } }
        for t in tabs where t.sharesLogin && t.phase == .connected {
            guard let v = t.pane, let raw = Self.isRaw(v.process.childfd) else { continue }
            if raw {
                t.wasRaw = true
            } else if t.wasRaw, isShared(t) {
                // Its shell exited, but ssh stays for the sessions that go
                // over it, so nothing else would say so.
                t.wasRaw = false
                hold(t)
                finished(t, code: 0)
            }
        }
        if tabs.isEmpty && holders.isEmpty { watch?.invalidate(); watch = nil }
    }

    /// Whether ssh has its terminal in raw mode: from when a shell is open on
    /// the server until it ends. Nil when ssh is gone.
    private static func isRaw(_ fd: Int32) -> Bool? {
        var t = termios()
        guard fd >= 0, tcgetattr(fd, &t) == 0 else { return nil }
        return t.c_lflag & tcflag_t(ICANON) == 0
    }

    /// Words alone don't mean it is connected: "Permission denied" is words
    /// too, and a login that never worked must not be tried again by itself.
    private func lookIfConnected(_ tab: TerminalTab, _ v: TunnelsTerminalView) {
        if tab.phase == .connecting, Self.isRaw(v.process.childfd) == true { connected(tab, v) }
    }

    /// Other sessions go over this one's connection.
    private func isShared(_ tab: TerminalTab) -> Bool {
        guard tab.sharesLogin, let cp = tab.controlPath else { return false }
        return tabs.contains { $0 !== tab && $0.isLive && $0.controlPath == cp }
    }

    private func hold(_ tab: TerminalTab) {
        guard let v = tab.pane, let cp = tab.controlPath else { return }
        v.onOutput = nil
        v.onSignal = nil
        v.onTitle = nil
        v.onFolder = nil
        v.onEnd = { [weak self, weak v] _ in if let self, self.holders[cp] === v { self.holders[cp] = nil } }
        holders[cp] = v
    }

    /// Ends a session's ssh, unless others go over its connection: then it
    /// stays out of sight until the last of them is gone.
    private func letGo(_ tab: TerminalTab) {
        guard let v = tab.pane, !holders.values.contains(where: { $0 === v }) else { return }
        if isShared(tab), v.process.running { hold(tab); return }
        v.onEnd = nil
        v.terminate()
    }

    private func sweep() {
        for (cp, v) in holders where !tabs.contains(where: { $0.isLive && $0.controlPath == cp }) {
            holders[cp] = nil
            v.onEnd = nil
            v.terminate()
        }
    }

    /// A session's shell ended. One opened with Split closes, like a pane.
    private func finished(_ tab: TerminalTab, code: Int32?) {
        if tab.fromSplit, tab.phase == .connected, code != 255, layout(with: tab)?.isSplit == true { close(tab) } else { ended(tab, code: code) }
        sweep()
    }

    /// Starts a session's terminal.
    private func addTerminal(_ tab: TerminalTab) {
        let v = TunnelsTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        style(v, host: tab.host.saved)
        var sniffer = PortSniffer()
        v.onOutput = { [weak self, weak tab, weak v] text in
            guard let self, let tab, let v else { return }
            self.lookIfConnected(tab, v)
            self.lookForPasswords()
            let tunnel = tab.host.tunnel(in: AppModel.shared.tunnels)
            for p in sniffer.feed(text) where !tab.offers.contains(p) {
                if let tunnel, ServerPorts.existingForward(in: tunnel, to: p) == nil { tab.offers = (tab.offers + [p]).suffix(PortSniffer.shown) }
            }
        }
        v.onEnd = { [weak self, weak tab] code in
            if let self, let tab { self.finished(tab, code: code) }
        }
        v.onSignal = { [weak self, weak tab] s in if let self, let tab { self.signal(s, in: tab) } }
        v.onEnded = { [weak tab] code in tab?.commands.ended(code) }
        v.onReturn = { [weak tab, weak v] in if let tab, let v { tab.commands.pressedReturn(in: v, of: tab) } }
        v.onTitle = { [weak tab] t in tab?.says.title(t) }
        v.onFolder = { [weak tab] d in tab?.says.directory(d, home: tab?.host.server.user ?? "") }
        tab.pane = v
        guard let args = plan(for: tab) else { return }
        if tab.sharesLogin { leading[serverKey(tab)] = tab.id }
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        if let h = tab.host.saved {
            if h.charset != "UTF-8" { env["LANG"] = "en_US." + h.charset; env["LC_CTYPE"] = "en_US." + h.charset }
            for (k, val) in SSHCommandBuilder.askpassEnvironment(for: h, helper: Bundle.main.executablePath ?? "") { env[k] = val }
        }
        v.startProcess(executable: SSHCommandBuilder.systemSSH, args: args,
                       environment: env.map { "\($0.key)=\($0.value)" }, execName: "ssh")
    }

    private func connected(_ tab: TerminalTab, _ v: TunnelsTerminalView) {
        tab.phase = .connected
        tab.connectedAt = Date()
        LoginTroubles.shared.worked(tab.host)
        objectWillChange.send()  // the sidebar's and the menu's counts
        // The host's settings were open to connect: close them.
        HostsModel.shared.closeIfUnchanged(for: tab.host.id)
        if !tab.everConnected && !tab.fromSplit {
            // Let the prompt appear first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak tab, weak v] in
                MainActor.assumeIsolated {
                    if let self, let tab, let v { self.startup(tab, pane: v) }
                }
            }
        }
        tab.everConnected = true
        tab.tries = 0
        if filesOpen.contains(tab.id) || filesModels[tab.id] != nil { files(tab).connect() }
    }

    /// The menu's open sessions: hosts with tabs open, then recent ones.
    /// Only tabs still connected (or connecting) count as open.
    func shellRows(limit: Int = 3, recent: Bool = false) -> [ShellList.Row] {
        let live = tabs.filter { $0.phase == .connected || $0.phase == .connecting }
        if !recent && live.isEmpty { return [] }
        return ShellList.make(hosts: hostList().all, openTabs: live.map(\.host.id), recents: recents.entries(),
                              limit: limit, recent: recent)
    }

    /// From the panel or the Dock: the host's open tab if it has one, else a new tab.
    func reopen(_ host: HostList.Host) {
        if let t = tabs.first(where: { $0.host.id == host.id }) {
            selected = t.id
            if isInOwnWindow(t) { raiseWindow(t) }
        } else { open(host) }
    }

    /// From the panel: end every tab on this host.
    func disconnect(hostID: String) { askToClose(tabs.filter { $0.host.id == hostID }) }

    /// Closes sessions, after a question when a command still runs in one.
    /// `name`: the workspace they are; `pausing`: its tunnels that pause too.
    func askToClose(_ list: [TerminalTab], of name: String? = nil, pausing: [Tunnel] = [], staying: Int = 0) {
        let list = list.filter { t in tabs.contains { $0 === t } && !closing.contains(t.id) }
        guard !list.isEmpty || !pausing.isEmpty else { return }
        let looks = list.map { t in
            SessionCheck.Session(name: t.title, isUp: t.phase == .connected, kept: reattach(for: t.host) == .off ? nil : reattach(for: t.host).rawValue, hasMarks: t.watch.hasMarks,
                                 runningSince: t.watch.runningSince, isFull: t.pane?.getTerminal().isCurrentBufferAlternate == true, connection: t.controlPath)
        }
        let ids = Set(list.map(\.id))
        let ways = SessionCheck.connections(looks).compactMap { c in list.first { $0.controlPath == c }.map { (c, $0.host.server) } }
        let builder = AppModel.shared.supervisor.builder
        closing.formUnion(ids)
        Task {
            let answers = ways.isEmpty ? [:] : await Self.running(ways, builder)
            defer { closing.subtract(ids) }
            let v = SessionCheck.verdict(looks, answers: answers, now: Date())
            if let q = Wording.closing(list.count, of: name, v, pausing: pausing.map(\.name), staying: staying) {
                NSApp.activate()
                let alert = NSAlert()
                alert.messageText = q.title
                alert.informativeText = q.body
                let yes = alert.addButton(withTitle: q.button)
                yes.hasDestructiveAction = true
                yes.keyEquivalent = ""
                // Return keeps what runs.
                alert.addButton(withTitle: "Cancel").keyEquivalent = "\r"
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            for t in list { close(t) }
            for t in pausing { AppModel.shared.pause(t.id) }
        }
    }

    /// Asks each server once, over the connection that is open, all at once.
    private static func running(_ ways: [(path: String, server: Tunnel)], _ builder: SSHCommandBuilder) async -> [String: [String?]] {
        await withTaskGroup(of: (String, [String?]?).self) { g in
            for w in ways {
                g.addTask {
                    var s = RemoteScript(tunnel: w.server, controlPath: w.path, builder: builder)
                    s.timeout = SessionCheck.time
                    let run = s
                    return (w.path, await Task.detached(priority: .userInitiated) { run.run(SessionCheck.script).flatMap(SessionCheck.parse) }.value)
                }
            }
            var out: [String: [String?]] = [:]
            for await (p, a) in g { if let a { out[p] = a } }
            return out
        }
    }

    func close(_ tab: TerminalTab) {
        guard tabs.contains(where: { $0 === tab }) else { return }
        retries.forget(tab: tab.id)
        letGo(tab)
        AIModel.shared.closeShell(tab)
        waiting.removeAll { $0 == tab.id }
        filesModels.removeValue(forKey: tab.id)?.session.close()
        filesOpen.remove(tab.id)
        var next: UUID?
        if let i = index(of: tab.id) {
            let id = layouts[i].id
            leave(tab.id, layout: i)
            next = layout(id)?.focus
        }
        tabs.removeAll { $0 === tab }
        if selected == tab.id { selected = next ?? layouts.last { !ownWindows.contains($0.id) }?.focus ?? layouts.last?.focus }
        sweep()
    }

    /// A saved host's own session choice wins over the one in Settings.
    func reattach(for host: HostList.Host) -> Reattach {
        host.saved.map(\.reattachMode).flatMap { $0 == .off ? nil : $0 } ?? reattach
    }

    /// "tmux session kept", when closing the session leaves it on the server.
    func sessionKept(_ host: HostList.Host) -> String? {
        let r = reattach(for: host)
        return r == .off ? nil : "\(r.rawValue) session kept"
    }

    /// The ssh arguments for one terminal of `tab`, or nil (with the reason
    /// on the tab) when it can't connect now.
    func plan(for tab: TerminalTab) -> [String]? {
        let saved = tab.host.saved
        let reattach = reattach(for: tab.host)
        let command = tab.folder == nil ? reattach.command : tab.folder?.start(reattach.command)
        if let h = saved, h.auth == .password, !TerminalKeychain.has(h.keychainAccount) {
            tab.phase = .refused("No password saved for \(h.name). Edit the host and type it: it goes to your Mac's Keychain.")
            return nil
        }
        switch AppModel.shared.supervisor.terminalPlan(for: tab.host.server, command: command, saved: saved) {
        case .reuse(let args, let via, let cp):
            tab.note = reattach.note + "reused " + via
            tab.controlPath = cp
            return args
        case .login(let args, let cp):
            let s = tab.host.server
            let toward = Wording.showsLogins(s) ? " (\(Wording.countsToward(AppModel.shared.supervisor.loginLimit(for: s))))" : ""
            tab.note = reattach.note + (saved?.auth == .password ? "one password login, one try" : "one login") + toward
            tab.controlPath = cp
            tab.sharesLogin = cp != nil
            return args
        case .refused(let why):
            tab.phase = .refused(why)
            return nil
        }
    }

    /// Forwards a port that started in a tab, then opens it.
    func forward(_ port: Int, in tab: TerminalTab) {
        tab.offers.removeAll { $0 == port }
        let app = AppModel.shared
        guard let tunnel = tab.host.tunnel(in: app.tunnels)?.id else { return }
        let r = app.manager.handle(ControlRequest(command: "forward", name: tunnel.uuidString, port: port))
        if let m = r.message { app.showToast(m) }
        guard r.ok else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated {
                if let t = app.manager.tunnels.first(where: { $0.id == tunnel }),
                   let f = t.forwards.last(where: { $0.kind == .local && $0.targetPort == port }) {
                    app.open(f)
                }
            }
        }
    }

    func send(_ snippet: Snippet, to tab: TerminalTab? = nil) {
        guard let tab = tab ?? active, let pane = tab.pane else { return }
        if snippet.asksFirst {
            let alert = NSAlert()
            alert.messageText = "Run \u{201C}\(snippet.name)\u{201D} on \(tab.host.name)?"
            alert.informativeText = snippet.command + (snippet.project.map { "\n\nFrom \($0)'s \(ProjectFile.fileName), not written by you." } ?? "")
            alert.addButton(withTitle: "Run")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        pane.sendAlone(snippet.typed)
        pane.window?.makeFirstResponder(pane)
    }

    /// Puts a command that an AI suggested at the prompt of this session
    /// alone, and never runs it. Once: pressed again, only the keyboard goes
    /// there. The line without the command, or nil when it isn't put there.
    func put(_ c: AICommand, in tab: TerminalTab) -> String? {
        guard c.canBeTyped, tab.phase == .connected, let pane = tab.pane else { return nil }
        if pane.getTerminal().isCurrentBufferAlternate { AppModel.shared.showToast(Wording.AI.noPrompt); return nil }
        if asksForPassword(tab) { AppModel.shared.showToast(Wording.AI.passwordAsked); return nil }
        let p = PromptPut(c.text, line: pane.lineToCursor, after: pane.lineAfterCursor, last: pane.lastPut, now: Date())
        if p.act == .type { pane.put(c.text) }
        pane.window?.makeFirstResponder(pane)
        if p.act == .taken { AppModel.shared.showToast(Wording.AI.promptTaken); return nil }
        return p.before
    }

    // MARK: Typing in several sessions

    private var connected: Set<UUID> { Set(tabs.filter { $0.phase == .connected && $0.pane != nil }.map(\.id)) }

    /// `picked`: the sessions the person ticked. Also to tick them again
    /// while it is on.
    func typeTogether(in layout: UUID, _ picked: Set<UUID>) {
        guard let l = self.layout(layout), let t = TypeTogether(view: l, picked: picked, connected: connected, open: Set(tabs.map(\.id))) else { return }
        passwords = [:]
        for id in t.receiving {
            var w = PasswordWatch()
            w.allow(tab(id)?.pane?.lineToCursor ?? "")
            passwords[id] = w
        }
        together = t
        AccessibilityNotification.Announcement(Wording.typingBanner(here: "", receiving: t.receiving.compactMap { tab($0)?.title })).post()
        if let v = tab(l.focus)?.pane { DispatchQueue.main.async { v.window?.makeFirstResponder(v) } }
    }

    func stopTyping() {
        together = nil
        passwords = [:]
    }

    private func stopTyping(_ why: TypeTogether.Stop) {
        let words = Wording.typingStopped(why) { tab($0)?.title }
        stopTyping()
        AppModel.shared.showToast(words)
    }

    /// Stops it when something isn't as it was when the sessions were ticked.
    private func checkTyping() {
        guard let t = together, let why = t.stop(view: layout(t.layout), connected: connected, open: Set(tabs.map(\.id))) else { return }
        stopTyping(why)
    }

    /// Whether a session asks for a password now, for the list to tick them in.
    func asksForPassword(_ tab: TerminalTab) -> Bool {
        var w = PasswordWatch()
        return tab.pane.map { w.asks($0.lineToCursor) } ?? false
    }

    private func lookForPasswords() {
        guard var t = together else { return }
        for id in t.receiving {
            guard let v = tab(id)?.pane, passwords[id, default: PasswordWatch()].asks(v.lineToCursor) else { continue }
            t.leaveOut(id)
            passwords[id] = nil
        }
        if t != together { together = t }
    }

    /// The other sessions for something typed in `v`, all looked at anew.
    private func others(from v: TunnelsTerminalView) -> [TunnelsTerminalView] {
        guard together != nil, let source = tabs.first(where: { $0.pane === v })?.id else { return [] }
        checkTyping()
        lookForPasswords()
        return together?.others(from: source).compactMap { tab($0)?.pane } ?? []
    }

    /// A key typed in `v`, before it goes to its own session.
    func typed(_ bytes: [UInt8], in v: TunnelsTerminalView) {
        let others = others(from: v)
        guard !others.isEmpty else { return }
        let flags = v.getTerminal().keyboardEnhancementFlags
        if let o = others.first(where: { $0.getTerminal().keyboardEnhancementFlags != flags }), let id = tabs.first(where: { $0.pane === o })?.id {
            return stopTyping(.keys(id))
        }
        for o in others { 
            o.sendAlone(TypeTogether.key(bytes, applicationCursor: o.getTerminal().applicationCursor,
                                         controlH: (v.backspaceSendsControlH, o.backspaceSendsControlH)))
        }
        noteTyped(bytes)
    }

    private func noteTyped(_ bytes: [UInt8]) { for id in Array(passwords.keys) { passwords[id]?.typed(bytes.last) } }

    /// Text pasted in `v`. False: only that session gets it, as always.
    func paste(_ text: String, in v: TunnelsTerminalView) -> Bool {
        guard !others(from: v).isEmpty, let t = together else { return false }
        let clean = PasteTogether.clean(text)
        guard !clean.isEmpty else { return true }
        if PasteTogether.asksFirst(clean) {
            Asking.shared.together = .init(layout: t.layout, what: .paste(clean, t.receiving))
        } else {
            sendPaste(clean, to: t.receiving)
        }
        return true
    }

    /// After the question. Only when it is still about the same sessions.
    func pasteConfirmed(_ text: String, into sessions: [UUID]) {
        checkTyping()
        lookForPasswords()
        guard together?.receiving == sessions else { return AppModel.shared.showToast("Nothing was pasted: the sessions are not the same any more") }
        sendPaste(text, to: sessions)
    }

    private func sendPaste(_ clean: String, to sessions: [UUID]) {
        for v in sessions.compactMap({ tab($0)?.pane }) {
            v.sendAlone(PasteTogether.bytes(clean, bracketed: v.getTerminal().bracketedPasteMode))
        }
        noteTyped([UInt8](clean.utf8.suffix(1)))
    }

    func saveSnippets() { try? SnippetStore().save(snippets) }

    // MARK: Look

    /// Fixed-width fonts installed here, for the font menu.
    var monospacedFonts: [String] {
        (NSFontManager.shared.availableFontFamilies.filter { family in
            guard let f = NSFont(name: family, size: 13) else { return false }
            return f.isFixedPitch || NSFontManager.shared.traits(of: f).contains(.fixedPitchFontMask)
        }).sorted()
    }

    var font: NSFont { font(for: nil) }

    func font(for host: SavedHost?) -> NSFont {
        let size = CGFloat(TerminalFont.clamp(host?.fontSize ?? fontSize))
        let name = host?.font ?? fontName
        if !name.isEmpty, let f = NSFont(name: name, size: size) { return f }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// A saved host's startup snippet, once its shell is up.
    func startup(_ tab: TerminalTab, pane: TunnelsTerminalView) {
        defer {
            // Without Return: the person reads it, and runs it or not.
            if let c = tab.typed, let safe = AICommand(c), safe.risk != .careful {
                pane.put(safe.text)
                if let q = tab.question, !AIModel.never(tab) { AIModel.shared.openShell(tab, question: q, after: safe.text) }
            }
            (tab.typed, tab.question) = (nil, nil)
            // The person's own, from a workspace, or a container's shell. Not into a program that
            // runs already, such as a kept tmux session, or a password question.
            if let c = tab.waits.flatMap(AICommand.init), reattach(for: tab.host) == .off,
               !pane.getTerminal().isCurrentBufferAlternate, !asksForPassword(tab) { pane.sendAlone(c.text) }
            tab.waits = nil
        }
        guard let id = tab.host.saved?.startupSnippet, let s = snippets.first(where: { $0.id == id }) else { return }
        if s.asksFirst {
            let alert = NSAlert()
            alert.messageText = "Run \u{201C}\(s.name)\u{201D} on \(tab.host.name)?"
            alert.informativeText = s.command + "\n\nThis host's startup snippet."
            alert.addButton(withTitle: "Run")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        pane.sendAlone(s.typed)
    }

    /// The colours for a host. "Same as the app" is light in a light app and
    /// dark in a dark one; the app's look never follows the terminal's.
    private func theme(for host: SavedHost?) -> TerminalTheme {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return TerminalTheme.named(host?.theme ?? themeName, dark: dark)
    }

    /// Puts the chosen theme and font on a terminal: the host's own, when
    /// it was saved with one, else the window's.
    func style(_ v: TunnelsTerminalView, host: SavedHost? = nil) {
        let theme = theme(for: host)
        func ns(_ h: String) -> NSColor {
            let c = TerminalTheme.rgb(h) ?? (0, 0, 0)
            return NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
        }
        let f = font(for: host)
        if v.font != f || v.lineSpacing != 1.25 {
            // With a size, SwiftTerm would also reset the terminal here: a
            // running program would lose its modes, and the commands' marks
            // would go. Getting the size back only fits the text again.
            let size = v.frame.size
            v.setFrameSize(.zero)
            v.font = f
            v.lineSpacing = 1.25
            v.setFrameSize(size)
        }
        v.backspaceSendsControlH = host?.backspace == .controlH
        v.nativeBackgroundColor = ns(theme.background)
        v.nativeForegroundColor = ns(theme.foreground)
        v.caretColor = ns(theme.cursor)
        v.installColors(theme.ansi.map { h in
            let c = TerminalTheme.rgb(h) ?? (0, 0, 0)
            return SwiftTerm.Color(red: UInt16(c.r) * 257, green: UInt16(c.g) * 257, blue: UInt16(c.b) * 257)
        })
    }

    /// The terminal's background, to pad around it in the same colour.
    func background(for host: SavedHost?) -> SwiftUI.Color {
        let c = TerminalTheme.rgb(theme(for: host).background) ?? (0, 0, 0)
        return SwiftUI.Color(.sRGB, red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
    }

    /// A theme for one host only, also in its open sessions; nil goes back to
    /// the one in Settings. It never connects.
    func setTheme(_ theme: String?, for host: HostList.Host) {
        guard let new = host.themed(theme), let shown = new.saved else { return }
        let hosts = HostsModel.shared
        // As it is in the file: `shown` may have its identity's login filled in.
        var file = hosts.host(shown.id) ?? shown
        file.theme = theme
        do { try SavedHostStore().upsert(file) } catch {
            AppModel.shared.showToast("Couldn't save hosts.json: \(error.localizedDescription)")
            return
        }
        recents.rename(host.id, to: new.id)
        for t in tabs where t.host.id == host.id {
            if t.host.saved == nil {
                t.host.saved = shown
                t.host.id = new.id
            } else {
                t.host.saved?.theme = theme
            }
        }
        hosts.reload()
        // The same host stays picked under its new id.
        MainNav.shared.host = new.id
        restyle()
    }

    /// A host from a tunnel or ~/.ssh/config was edited and saved as `new`:
    /// it keeps its last use, and its open sessions stay with it.
    func saved(_ host: HostList.Host, as new: SavedHost) {
        recents.rename(host.id, to: HostList.Host.savedID(new.id))
        for t in tabs where t.host.id == host.id {
            if let h = t.host.adopting(new) { t.host = h }
        }
        restyle()
    }

    /// A saved host's open sessions get its new group and tags.
    func relabel(_ new: SavedHost) {
        for t in tabs where t.host.saved?.id == new.id {
            t.host.saved?.group = new.group
            t.host.saved?.tags = new.tags
        }
    }

    /// ⌘+ and ⌘−: one size up or down for good. A host saved with a size of
    /// its own changes that one, in all its sessions; any other session
    /// changes the size in Settings. It never connects.
    func resizeText(_ step: TerminalFont.Step, in tab: TerminalTab) {
        guard let id = tab.host.saved?.id, let own = tab.host.saved?.fontSize else {
            fontSize = TerminalFont.stepped(fontSize, step)
            return
        }
        let size = TerminalFont.stepped(own, step)
        guard size != own else { return }
        let hosts = HostsModel.shared
        if var file = hosts.host(id) {
            file.fontSize = size
            do { try SavedHostStore().upsert(file) } catch {
                AppModel.shared.showToast("Couldn't save hosts.json: \(error.localizedDescription)")
                return
            }
            hosts.reload()
        }
        for t in tabs where t.host.saved?.id == id { t.host.saved?.fontSize = size }
        restyle()
    }

    func restyle() {
        for t in tabs { if let p = t.pane { style(p, host: t.host.saved) } }
        objectWillChange.send()
    }

    // MARK: Done, and needs you

    /// The person is looking at this session: it is on the screen, in the
    /// window they are using.
    private func isWatched(_ tab: TerminalTab) -> Bool {
        guard NSApp.isActive, let w = tab.pane?.window else { return false }
        return w.isKeyWindow
    }

    private func signal(_ s: SessionSignal, in tab: TerminalTab) {
        guard tabs.contains(where: { $0 === tab }) else { return }
        let notice = tab.watch.take(s, at: Date(), watching: isWatched(tab), settings: AppModel.shared.watchSettings)
        if tab.mark != tab.watch.mark { tab.mark = tab.watch.mark }
        if let notice { Notifier.shared.post(notice, session: tab.id, host: tab.host.name) }
    }

    /// Ask has an answer there, or waits for the person.
    func note(_ m: SessionWatch.Mark, _ id: UUID) {
        guard let tab = tab(id) else { return }
        tab.watch.note(m, watching: isWatched(tab))
        if tab.mark != tab.watch.mark { tab.mark = tab.watch.mark }
    }

    /// Takes the marks off the sessions now in view.
    func lookedAt() {
        for t in tabs where t.mark != nil && isWatched(t) {
            t.watch.seen()
            t.mark = nil
            Notifier.shared.withdraw(session: t.id)
        }
    }

    /// From a notification: brings the session forward. One that is gone is ignored.
    func reveal(session id: UUID) {
        guard let t = tab(id) else { return }
        selected = t.id
        if isInOwnWindow(t) { raiseWindow(t) } else { AppModel.shared.show(.main(.session)) }
    }

    /// ⌘F: SwiftTerm's own find bar on the current terminal, which searches
    /// the scrollback too.
    func find(in tab: TerminalTab? = nil) {
        guard let pane = (tab ?? active)?.pane else { return }
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        pane.window?.makeFirstResponder(pane)
        pane.performTextFinderAction(item)
    }

    /// Snippets from the `.tunnels.toml` of projects added here.
    var projectSnippets: [Snippet] { AppModel.shared.projects.compactMap(\.file).flatMap(\.snippets) }

    /// What the current tab offers: the person's own, then its projects'
    /// ones meant for this server (or any server).
    var offeredSnippets: [Snippet] { current.map(offered) ?? snippets }

    func offered(on tab: TerminalTab) -> [Snippet] {
        Snippet.offered(own: snippets, projects: projectSnippets, host: tab.host.server.host)
    }
}

/// SwiftTerm's local-process terminal, running ssh, watching its output
/// for dev servers starting.
final class TunnelsTerminalView: LocalProcessTerminalView {
    // All on the main thread.
    var onOutput: (@MainActor (String) -> Void)?
    var onEnd: (@MainActor (Int32?) -> Void)?
    var onSignal: (@MainActor (SessionSignal) -> Void)?
    private(set) lazy var marks = MainActor.assumeIsolated { CommandMarks(self) }
    private var scanner = SignalScanner()
    /// A command ended, when the shell says so.
    var onEnded: (@MainActor (Int?) -> Void)?
    /// Return goes to the session; it hasn't yet.
    var onReturn: (@MainActor () -> Void)?
    var onTitle: (@MainActor (String) -> Void)?
    var onFolder: (@MainActor (String?) -> Void)?
    private lazy var relay = Relay(self)

    /// How many lines are kept above the screen. SwiftTerm keeps 500 if not
    /// told, and Select All, Copy and Find reach only what is kept. Memory is
    /// used as the lines come: about 3 MB per 1,000 lines.
    static let keptLines = 25_000

    override init(frame: CGRect) {
        super.init(frame: frame)
        changeScrollback(Self.keptLines)
        processDelegate = relay
        // SwiftTerm would let a server read the clipboard as well as write it
        // (OSC 52). Only writing is allowed, and only for the session in use.
        getTerminal().registerOscHandler(code: 52) { [weak self] data in
            guard let text = ServerSays.clipboard(data) else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.copyForServer(text) } }
        }
    }

    private func copyForServer(_ text: String) {
        guard NSApp.isActive, let window, window.isKeyWindow, window.firstResponder === self else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// A ⌘-click on a link: web pages only, never a file or another app.
    override func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
        guard let url = ServerSays.link(link) else { return NSSound.beep() }
        NSWorkspace.shared.open(url)
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

    // MARK: Typing in several sessions

    /// The terminal answers the server by itself (where the cursor is, that
    /// it has the focus, a click in a program). That is never typed.
    private var answering = false
    /// Sent to this session only.
    private var alone = false
    private var inserting = false

    override func send(source: Terminal, data: ArraySlice<UInt8>) {
        let was = answering
        answering = true
        defer { answering = was }
        super.send(source: source, data: data)
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        var data = data
        MainActor.assumeIsolated {
            if isTyped { TerminalModel.shared.typed([UInt8](data), in: self) }
            if !answering, data.contains(13) {
                AIModel.shared.pressedReturn(in: self)
                onReturn?()
            }
            if !answering { if data.contains(13) || data.contains(10) { lastPut = nil } else { lastPut?.touched() } }
            if !answering { data = jump(data) }
        }
        if !data.isEmpty { super.send(source: source, data: data) }
    }

    // MARK: ⌥← and ⌥→ (see WordJump)

    /// This server doesn't know them: Tunnels sends plain arrows.
    private var jumpsByArrows = false
    /// Pressed, and not known yet what the server does with it.
    private var jumping: (id: UUID, before: WordJump.Line, presses: [Bool])?
    /// Where the arrows sent last go; the screen follows a moment later.
    private var aim: (line: WordJump.Line, at: Date)?
    /// Long enough for a server far away to answer.
    private static let jumpWait = 0.6

    private var jumpLine: WordJump.Line {
        let before = lineToCursor
        return .init(text: before + lineAfterCursor, at: before.count)
    }

    @MainActor private func jump(_ data: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        let t = getTerminal()
        guard let back = WordJump.isBack(data), !t.isCurrentBufferAlternate, t.keyboardEnhancementFlags.isEmpty else {
            jumping = nil
            aim = nil
            return data
        }
        if jumpsByArrows {
            var from = jumpLine
            if let aim, aim.line.text == from.text, Date().timeIntervalSince(aim.at) < Self.jumpWait { from = aim.line }
            let sent = WordJump.arrows([back], from: from, application: t.applicationCursor)
            aim = (sent.line, Date())
            return sent.keys[...]
        }
        let keys = WordJump.keys(back: back)[...]
        if jumping != nil { jumping?.presses.append(back); return keys }
        let id = UUID()
        jumping = (id, jumpLine, [back])
        later(id) { v, now in
            guard let j = v.jumping else { return }
            v.jumping = nil
            let answer = WordJump.answer(j.presses, before: j.before, after: now)
            var keys: [UInt8] = []
            switch answer {
            case .leave: return
            case .ignored: break
            case .typed(let n): keys = Array(repeating: 0x7f, count: n)
            }
            keys += WordJump.arrows(j.presses, from: j.before, application: v.getTerminal().applicationCursor).keys
            guard !keys.isEmpty else { return }
            v.sendAlone(keys)
            if answer != .ignored { v.jumpsByArrows = true; return }
            // Only a line editor moves the cursor for the arrows.
            let id = UUID()
            v.jumping = (id, j.before, [])
            v.later(id) { v, now in
                v.jumping = nil
                if now.text == j.before.text, now.at != j.before.at { v.jumpsByArrows = true }
            }
        }
        return keys
    }

    @MainActor private func later(_ id: UUID, _ then: @escaping @MainActor (TunnelsTerminalView, WordJump.Line) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.jumpWait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.jumping?.id == id, !self.getTerminal().isCurrentBufferAlternate else { return }
                then(self, self.jumpLine)
            }
        }
    }

    /// Only what the keyboard sends, in the session that has it.
    private var isTyped: Bool {
        guard !answering, !alone, TerminalModel.shared.together != nil, let window, window.isKeyWindow, window.firstResponder === self else { return false }
        if inserting { return true }
        switch NSApp.currentEvent?.type {
        case .keyDown, .keyUp, .flagsChanged: return true
        default: return false
        }
    }

    func sendAlone(_ bytes: [UInt8]) {
        let was = alone
        alone = true
        defer { alone = was }
        send(bytes)
    }

    /// What Tunnels put at the prompt last, until Return.
    private(set) var lastPut: PromptPut.Last?

    /// A command, without Return.
    func put(_ command: String) {
        sendAlone(command)
        lastPut = .init(command, at: Date())
    }

    func sendAlone(_ text: String) { sendAlone([UInt8](text.utf8)) }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        // Several lines at once, from dictation or a service: like a paste.
        if TerminalModel.shared.together != nil, let s = (string as? String) ?? (string as? NSAttributedString)?.string,
           s.count > 1, PasteTogether.asksFirst(PasteTogether.clean(s)), TerminalModel.shared.paste(s, in: self) { return }
        inserting = true
        defer { inserting = false }
        super.insertText(string, replacementRange: replacementRange)
    }

    override func paste(_ sender: Any) {
        if let text = NSPasteboard.general.string(forType: .string), TerminalModel.shared.paste(text, in: self) { return }
        let was = alone
        alone = true
        defer { alone = was }
        super.paste(sender)
    }

    /// The right-click menu: the usual ones, and what AI can do with the
    /// selected lines.
    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu(), picked = getSelection().map(ServerSays.copied) ?? ""
        let text = picked.trimmingCharacters(in: .whitespacesAndNewlines)
        func add(_ title: String, _ key: String = "", _ on: Bool = true, _ run: @escaping @MainActor (TunnelsTerminalView) -> Void) {
            let i = NSMenuItem(title: title, action: #selector(Pick.fire), keyEquivalent: key)
            let p = Pick { [weak self] in if let self { run(self) } }
            i.target = p
            i.representedObject = p
            i.isEnabled = on
            m.addItem(i)
        }
        m.autoenablesItems = false
        add("Copy", "c", !text.isEmpty) { $0.copy(self) }
        if !text.isEmpty {
            if AIModel.shared.settings.canUseTerminal, let tab = TerminalModel.shared.tabs.first(where: { $0.pane === self }), !AIModel.never(tab) {
                add(Wording.AI.explainLines) { _ in AIModel.shared.explainLines(picked, in: tab) }
                m.items.last?.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)
            }
            let first = String(text.prefix { !$0.isNewline })
            add("Find “\(first.count > 14 ? first.prefix(12) + "…" : first)”") { v in
                let i = NSMenuItem()
                i.tag = NSTextFinder.Action.setSearchString.rawValue
                // Opens the find bar too.
                v.performTextFinderAction(i)
            }
        }
        m.addItem(.separator())
        add("Paste", "v", NSPasteboard.general.string(forType: .string) != nil) { $0.paste(self) }
        add("Select All", "a") { $0.selectAll(nil) }
        return m
    }

    private final class Pick: NSObject {
        let run: @MainActor () -> Void
        init(_ f: @escaping @MainActor () -> Void) { run = f }
        @MainActor @objc func fire() { run() }
    }

    /// The first lines there are, each whole even when it took several rows.
    var firstLines: [String] {
        let t = getTerminal()
        var lines: [String] = []
        for r in 0..<200 {
            guard let l = t.bufferLine(atRow: r) else { break }
            let s = l.translateToString(trimRight: true).replacingOccurrences(of: "\0", with: " ")
            if l.isWrapped, !lines.isEmpty { lines[lines.count - 1] += s } else { lines.append(s) }
        }
        return lines
    }

    /// A command of 300 characters in a narrow split.
    private static let lineRows = 20

    /// The cursor's row among all that are kept, also while the person has
    /// scrolled up.
    private var cursorRow: Int {
        let t = getTerminal()
        return rowCount - t.rows + t.getCursorLocation().y
    }

    /// The rest of the line behind the cursor, also in the rows below.
    var lineAfterCursor: String {
        let t = getTerminal(), x = t.getCursorLocation().x, at = cursorRow
        guard let first = t.bufferLine(atRow: at) else { return "" }
        var text = x < t.cols ? first.translateToString(trimRight: false, startCol: x, endCol: t.cols) : "", row = at + 1
        while row - at < Self.lineRows, let l = t.bufferLine(atRow: row), l.isWrapped { text += l.translateToString(trimRight: false); row += 1 }
        return text.replacingOccurrences(of: "\0", with: " ")
    }
    var wholeLine: String { lineToCursor + lineAfterCursor }

    /// The text from the start of the line to the cursor, also when it was
    /// too long for one row.
    var lineToCursor: String {
        let t = getTerminal(), at = t.getCursorLocation()
        var row = cursorRow
        guard let last = t.bufferLine(atRow: row) else { return "" }
        var text = last.translateToString(trimRight: false, startCol: 0, endCol: min(at.x, t.cols))
        var line = last, rows = 1
        while line.isWrapped, rows < Self.lineRows, let before = t.bufferLine(atRow: row - 1) {
            text = before.translateToString(trimRight: false) + text
            line = before
            row -= 1
            rows += 1
        }
        return text.replacingOccurrences(of: "\0", with: " ")
    }

    /// The session's last lines, for an AI that may read them. "" while a
    /// program such as vim fills the window.
    var recentText: String { text(rows: getTerminal().rows + 600) }
    /// The end of that, for the last command.
    var lastRows: String { text(rows: 200) }

    private func text(rows: Int) -> String {
        guard !getTerminal().isCurrentBufferAlternate else { return "" }
        let end = rowCount
        return text(in: max(0, end - rows)..<end)
    }

    /// How many rows there are, with those above the screen.
    private var rowCount: Int {
        let t = getTerminal()
        var low = 0, high = Self.keptLines + 4_096
        while low < high {
            let mid = (low + high) / 2
            if t.bufferLine(atRow: mid) == nil { high = mid } else { low = mid + 1 }
        }
        return low
    }

    // MARK: One command

    /// The row where the line with the cursor starts.
    private var lineStart: Int {
        let t = getTerminal()
        var row = cursorRow
        while row > 0, t.bufferLine(atRow: row)?.isWrapped == true { row -= 1 }
        return row
    }
    /// The same as an object, which stays the same while the text scrolls.
    var lineAtCursor: BufferLine? { getTerminal().bufferLine(atRow: lineStart) }

    /// What there is of a command: its line, and what is below that, up to the
    /// line with the cursor (`toEnd`: with it). `text`: that line when Return
    /// was pressed, to find it again after the window got another width.
    func seen(from anchor: BufferLine?, text line: String, toEnd: Bool) -> SessionFollower<BufferLine>.Seen {
        let t = getTerminal(), at = lineStart, last = toEnd ? cursorRow + 1 : at
        guard at >= 0, last >= 0 else { return .init(line: nil, output: "") }
        func whole(_ r: Int) -> Range<Int> {
            var e = r + 1
            while e - r < Self.lineRows, t.bufferLine(atRow: e)?.isWrapped == true { e += 1 }
            return r..<e
        }
        var row = stride(from: at, through: 0, by: -1).first { t.bufferLine(atRow: $0) === anchor }
        let typed = line.trimmingCharacters(in: .whitespaces)
        if row == nil, !typed.isEmpty {
            row = stride(from: at - 1, through: max(0, at - 5_000), by: -1).first { r in
                t.bufferLine(atRow: r)?.isWrapped == false && text(in: whole(r)).trimmingCharacters(in: .whitespaces).hasPrefix(typed)
            }
        }
        // Only a session that is full has dropped its line; else it was cleared.
        guard let row else {
            guard rowCount >= Self.keptLines else { return .init(line: "", output: "") }
            return .init(line: nil, output: output(0..<max(0, last)), lines: last)
        }
        let command = whole(row)
        let rows = command.upperBound..<max(command.upperBound, last)
        return .init(line: text(in: command), output: output(rows), lines: rows.count > Self.outputRows ? rows.count : nil)
    }

    /// More rows than this aren't read whole.
    private static let outputRows = 900
    private func output(_ rows: Range<Int>) -> String {
        guard rows.count > Self.outputRows else { return text(in: rows) }
        return text(in: rows.lowerBound..<rows.lowerBound + 300) + "\n" + SessionMemory.between + "\n" + text(in: rows.upperBound - 600..<rows.upperBound)
    }

    private func text(in rows: Range<Int>) -> String {
        let t = getTerminal(), first = rows.lowerBound, low = rows.upperBound
        var text = ""
        for r in rows {
            guard let l = t.bufferLine(atRow: r) else { break }
            // A long line goes on in the next row: one line again.
            if r > first, !l.isWrapped { text += "\n" }
            let goesOn = r + 1 < low && t.bufferLine(atRow: r + 1)?.isWrapped == true
            text += l.translateToString(trimRight: !goesOn, skipNullCellsFollowingWide: true) { t.getCharacter(for: $0) }
        }
        return ServerSays.copied(text.replacingOccurrences(of: "\0", with: " "))
    }

    /// ⌘ and the plus key without ⇧, which the View menu's ⌘+ doesn't catch,
    /// and the keys to go between commands.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let held = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if window?.firstResponder === self, marks.heard, !getTerminal().isCurrentBufferAlternate {
            if held == .command, let up = [126: true, 125: false][event.keyCode] {
                marks.jump(up: up)
                return true
            }
            if held == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "c" {
                marks.copyOutput()
                return true
            }
        }
        if held == .command, window?.firstResponder === self,
           let step = TerminalFont.Step(key: event.charactersIgnoringModifiers ?? ""),
           let tab = TerminalModel.shared.tabs.first(where: { $0.pane === self }) {
            TerminalModel.shared.resizeText(step, in: tab)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// SwiftTerm says the title and the folder to its delegate.
    private final class Relay: LocalProcessTerminalViewDelegate {
        weak var view: TunnelsTerminalView?
        init(_ v: TunnelsTerminalView) { view = v }
        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
        func processTerminated(source: TerminalView, exitCode: Int32?) {}
        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
            DispatchQueue.main.async { [weak view] in MainActor.assumeIsolated { view?.onTitle?(title) } }
        }
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
            DispatchQueue.main.async { [weak view] in MainActor.assumeIsolated { view?.onFolder?(directory) } }
        }
    }

    /// The scroll bar shows only when there is something to scroll to.
    private func showScroller() {
        for case let bar as NSScroller in subviews { bar.alphaValue = canScroll ? 1 : 0 }
    }

    override func layout() {
        super.layout()
        showScroller()
        marks.refresh()
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        feed(watching: slice)
        showScroller()
        let text = String(decoding: slice, as: UTF8.self)
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onOutput?(text) } }
    }

    /// Feeds the terminal, stopping at each mark so that the cursor is where
    /// the mark is. SwiftTerm still reads every byte itself. A bell needs no
    /// stop, and many at once count as one.
    private func feed(watching slice: ArraySlice<UInt8>) {
        MainActor.assumeIsolated {
            var from = slice.startIndex, rang = false
            for (end, signal) in scanner.scan(slice) {
                if signal == .attention { rang = true; continue }
                let to = slice.startIndex + end
                super.dataReceived(slice: slice[from..<to])
                from = to
                // Full-screen programs have no commands; SwiftTerm skips these too.
                guard !getTerminal().isCurrentBufferAlternate, !marks.stopped else { continue }
                marks.take(signal, at: Date())
                if case .ended(let code) = signal { onEnded?(code) }
                onSignal?(signal)
            }
            if from < slice.endIndex { super.dataReceived(slice: slice[from...]) }
            if rang { onSignal?(.attention) }
            marks.refresh()
        }
    }

    override func scrolled(source: TerminalView, position: Double) {
        super.scrolled(source: source, position: position)
        MainActor.assumeIsolated { marks.refresh() }
    }

    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        // SwiftTerm passes on what waitpid gave, not the code itself.
        let exitCode = exitCode.map(TabReconnect.exitCode(waitStatus:))
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onEnd?(exitCode) } }
    }
}
