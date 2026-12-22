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

/// One tab: a host, and one or two terminals on it.
@MainActor
final class TerminalTab: ObservableObject, Identifiable {
    enum Phase: Equatable { case connecting, connected, ended(Int32?), refused(String) }

    let id = UUID()
    let host: HostList.Host
    @Published var phase: Phase = .connecting
    @Published var note: String?
    @Published var offers: [Int] = []
    @Published var split = false {
        didSet {
            // Closing the split ends the second terminal; it never ends the tab.
            guard !split, panes.count > 1 else { return }
            for p in panes.dropFirst() { p.onEnd = nil; p.terminate() }
            panes.removeSubrange(1...)
        }
    }
    @Published var panes: [TunnelsTerminalView] = []
    /// The folder and command the server's shell says it is in.
    @Published var says = SessionTitle()
    /// Shown in a window of its own instead of the main one.
    @Published var ownWindow = false
    /// The shared connection this tab goes over (for Files).
    @Published var controlPath: String?
    /// For reopening by itself after a dropped connection (TabReconnect).
    var everConnected = false
    var tries = 0
    /// Opened from a Files button: show Files once connected.
    var filesWhenConnected = false

    init(host: HostList.Host) { self.host = host }

    var title: String { host.name }

    /// The sidebar's second line: "~/app · npm run dev", "psql · 2 panes".
    var subtitle: String {
        switch phase {
        case .connecting: return "Connecting…"
        case .ended: return "Ended"
        case .refused: return "Not connected"
        case .connected: return says.line(panes: split ? 2 : 1, fallback: "\(host.server.user)@\(Route.short(host.server.host))")
        }
    }

    var isLive: Bool { phase == .connected || phase == .connecting }
}

@MainActor
final class TerminalModel: ObservableObject {
    static let shared = TerminalModel()

    @Published var tabs: [TerminalTab] = []
    @Published var selected: UUID?
    @Published var snippets: [Snippet] = SnippetStore().load()
    /// The session whose files the Files page shows.
    @Published var filesFor: UUID?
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
        tab.phase = .ended(code)
        objectWillChange.send()
        // Only a tab still in the window: a pane of a tab that was closed or
        // replaced ending late schedules nothing.
        guard tabs.contains(where: { $0 === tab }) else { return }
        let decision = TabReconnect.decide(exitCode: code, wasConnected: tab.everConnected, tries: tab.tries, online: online)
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

    /// Opens `tab` again in the same place. `byHand` starts the count afresh.
    func reconnect(_ tab: TerminalTab, byHand: Bool = false) {
        guard let i = tabs.firstIndex(where: { $0 === tab }) else { return }
        retries.forget(tab: tab.id)
        for p in tab.panes { p.terminate() }
        let fresh = TerminalTab(host: tab.host)
        fresh.split = tab.split
        fresh.everConnected = tab.everConnected
        fresh.tries = byHand ? 0 : tab.tries + 1
        fresh.ownWindow = tab.ownWindow
        fresh.filesWhenConnected = tab.filesWhenConnected
        filesModels[tab.id]?.stopWatching()
        filesModels[tab.id] = nil
        if filesFor == tab.id { filesFor = fresh.id }
        if let w = windows.removeValue(forKey: tab.id) { windows[fresh.id] = w }
        tabs[i] = fresh
        if selected == tab.id { selected = fresh.id }
        start(fresh)
    }

    var current: TerminalTab? { tabs.first { $0.id == selected } }

    func hostList() -> HostList {
        let app = AppModel.shared
        let config = SSHConfig.load()
        let fromConfig = config.hostAliases.map { config.tunnel(from: $0).0 }
        let up = Set(app.tunnels.filter { app.state($0.id).isUp }.map(\.id))
        let hosts = HostsModel.shared
        return HostList.make(tunnels: app.tunnels, config: fromConfig, up: up, recents: recents.load(),
                             saved: hosts.hosts.map { $0.resolved(hosts.identities) })
    }

    /// Opens `host` in a new tab, or as a split of the current tab.
    @discardableResult
    func open(_ host: HostList.Host, split: Bool = false, files: Bool = false) -> TerminalTab {
        recents.add(host.id)
        if split, let tab = current, tab.host.id == host.id {
            setSplit(tab, true)
            return tab
        }
        let tab = TerminalTab(host: host)
        tab.filesWhenConnected = files
        tabs.append(tab)
        selected = tab.id
        start(tab)
        return tab
    }

    /// Opens or closes the second terminal beside the first.
    func setSplit(_ tab: TerminalTab, _ on: Bool) {
        tab.split = on
        if on, tab.phase == .connected, tab.panes.count == 1 { addPane(tab) }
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

    /// The files of a connected session, kept while it is open so a file
    /// being edited still saves back after you look at another page.
    func files(_ tab: TerminalTab) -> FilesModel? {
        if let m = filesModels[tab.id] { return m }
        guard tab.phase == .connected, let m = FilesModel(tab: tab) else { return nil }
        filesModels[tab.id] = m
        return m
    }

    /// Shows a host's files: over its open session, or a new one.
    func showFiles(_ host: HostList.Host) {
        let tab = live(on: host.id) ?? open(host)
        filesFor = tab.id
        MainNav.shared.go(.files)
    }

    // MARK: Windows of their own

    private var windows: [UUID: SessionWindow] = [:]

    func moveToOwnWindow(_ tab: TerminalTab) {
        tab.ownWindow = true
        let w = SessionWindow(tab: tab)
        windows[tab.id] = w
        // The window drew itself before it was in `windows`, so it found no
        // session: draw it again now that it can.
        objectWillChange.send()
        w.show()
    }

    /// Back into the main window: its button, or closing its window.
    func bringBack(_ id: UUID) {
        guard let w = windows.removeValue(forKey: id) else { return }
        // Its window lets go of the terminal before the main one takes it.
        w.close()
        tabs.first { $0.id == id }?.ownWindow = false
    }

    func raiseWindow(_ id: UUID) { windows[id]?.show() }

    /// The session a window of its own shows now (reconnecting makes a new one).
    func tab(in w: SessionWindow) -> TerminalTab? {
        windows.first { $0.value === w }.flatMap { p in tabs.first { $0.id == p.key } }
    }

    // MARK: Terminals

    private func start(_ tab: TerminalTab) { addPane(tab) }

    /// Starts one terminal of `tab` (the second one is its split).
    private func addPane(_ tab: TerminalTab) {
        let v = TunnelsTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        style(v, host: tab.host.saved)
        let first = tab.panes.isEmpty
        var sniffer = PortSniffer()
        v.onOutput = { [weak self, weak tab, weak v] text in
            guard let self, let tab, let v else { return }
            if tab.phase == .connecting { self.connected(tab, v) }
            let isTunnel = AppModel.shared.tunnels.contains { $0.id == tab.host.server.id }
            for p in sniffer.feed(text) where isTunnel && !tab.offers.contains(p) { tab.offers.append(p) }
        }
        v.onEnd = { [weak self, weak tab] code in
            guard let self, let tab else { return }
            // The second terminal of a split exiting just closes the split.
            if first { self.ended(tab, code: code) } else { tab.split = false }
        }
        if first {
            v.onTitle = { [weak tab] t in tab?.says.title(t) }
            v.onFolder = { [weak tab] d in tab?.says.directory(d, home: tab?.host.server.user ?? "") }
        }
        tab.panes.append(v)
        guard let args = plan(for: tab) else { return }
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
        objectWillChange.send()  // the sidebar's and the menu's counts
        // The host's settings were open to connect: close them.
        HostsModel.shared.closeIfUnchanged(for: tab.host.id)
        if !tab.everConnected {
            // Let the prompt appear first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak tab, weak v] in
                MainActor.assumeIsolated {
                    if let self, let tab, let v { self.startup(tab, pane: v) }
                }
            }
        }
        tab.everConnected = true
        tab.tries = 0
        // The split opens over the first one's connection: no second login.
        if tab.split, tab.panes.count == 1 { addPane(tab) }
        if tab.filesWhenConnected, tab.controlPath != nil {
            tab.filesWhenConnected = false
            filesFor = tab.id
            MainNav.shared.go(.files)
        }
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
            if t.ownWindow { raiseWindow(t.id) }
        } else { open(host) }
    }

    /// From the panel: end every tab on this host.
    func disconnect(hostID: String) {
        for t in tabs where t.host.id == hostID { close(t) }
    }

    func close(_ tab: TerminalTab) {
        retries.forget(tab: tab.id)
        for p in tab.panes { p.onEnd = nil; p.terminate() }
        filesModels[tab.id]?.stopWatching()
        filesModels[tab.id] = nil
        if filesFor == tab.id { filesFor = nil }
        let w = windows.removeValue(forKey: tab.id)
        tabs.removeAll { $0.id == tab.id }
        if selected == tab.id { selected = tabs.last?.id }
        w?.close()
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
        let command = reattach.command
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
        guard app.tunnels.contains(where: { $0.id == tab.host.server.id }) else { return }
        let r = app.manager.handle(ControlRequest(command: "forward", name: tab.host.server.id.uuidString, port: port))
        if let m = r.message { app.showToast(m) }
        guard r.ok else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            MainActor.assumeIsolated {
                if let t = app.manager.tunnels.first(where: { $0.id == tab.host.server.id }),
                   let f = t.forwards.last(where: { $0.kind == .local && $0.targetPort == port }) {
                    app.open(f)
                }
            }
        }
    }

    func send(_ snippet: Snippet, to tab: TerminalTab? = nil) {
        guard let tab = tab ?? current, let pane = tab.panes.first else { return }
        if snippet.asksFirst {
            let alert = NSAlert()
            alert.messageText = "Run \u{201C}\(snippet.name)\u{201D} on \(tab.host.name)?"
            alert.informativeText = snippet.command + (snippet.project.map { "\n\nFrom \($0)'s \(ProjectFile.fileName), not written by you." } ?? "")
            alert.addButton(withTitle: "Run")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        pane.send(txt: snippet.typed)
        pane.window?.makeFirstResponder(pane)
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
        guard let id = tab.host.saved?.startupSnippet, let s = snippets.first(where: { $0.id == id }) else { return }
        if s.asksFirst {
            let alert = NSAlert()
            alert.messageText = "Run \u{201C}\(s.name)\u{201D} on \(tab.host.name)?"
            alert.informativeText = s.command + "\n\nThis host's startup snippet."
            alert.addButton(withTitle: "Run")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        pane.send(txt: s.typed)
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
        v.font = font(for: host)
        v.lineSpacing = 1.25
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

    func restyle() {
        for t in tabs { for p in t.panes { style(p, host: t.host.saved) } }
        objectWillChange.send()
    }

    /// ⌘F: SwiftTerm's own find bar on the current terminal, which searches
    /// the scrollback too.
    func find(in tab: TerminalTab? = nil) {
        guard let pane = (tab ?? current)?.panes.first else { return }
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
    var onTitle: (@MainActor (String) -> Void)?
    var onFolder: (@MainActor (String?) -> Void)?
    private lazy var relay = Relay(self)

    override init(frame: CGRect) {
        super.init(frame: frame)
        processDelegate = relay
    }

    required init?(coder: NSCoder) { fatalError("made in code only") }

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
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        showScroller()
        let text = String(decoding: slice, as: UTF8.self)
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onOutput?(text) } }
    }

    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onEnd?(exitCode) } }
    }
}
