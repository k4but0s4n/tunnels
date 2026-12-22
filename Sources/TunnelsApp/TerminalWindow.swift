import AppKit
import Network
import SwiftTerm
import SwiftUI
import TunnelsCore

// The built-in terminal (Terminal mockup): the hosts on the left, tabs on
// top, a terminal (or two side by side), a line offering to forward a dev
// server that starts in it, and a status line. Every tab is /usr/bin/ssh
// with Tunnels' own rules: one key, host key checked, and over a running
// tunnel's connection when there is one, so no new login is counted.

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
    var panes: [TunnelsTerminalView] = []
    /// The shared connection this tab goes over (for Files).
    @Published var controlPath: String?
    /// For reopening by itself after a dropped connection (TabReconnect).
    var everConnected = false
    var tries = 0
    /// Opened from a card's Files button: show Files once connected.
    var filesWhenConnected = false

    init(host: HostList.Host) { self.host = host }

    var title: String { host.name }
}

@MainActor
final class TerminalModel: ObservableObject {
    static let shared = TerminalModel()

    @Published var tabs: [TerminalTab] = []
    @Published var selected: UUID?
    @Published var quickConnect = false
    @Published var snippets: [Snippet] = SnippetStore().load()
    @Published var showSnippets = false
    @Published var filesFor: TerminalTab?
    @AppStorage("terminalReattach") var reattach: Reattach = UserDefaults.standard.bool(forKey: "terminalTmux") ? .tmux : .off

    @AppStorage("terminalTheme") var themeName = TerminalTheme.tunnels.name { didSet { restyle() } }
    @AppStorage("terminalFont") var fontName = "" { didSet { restyle() } }
    @AppStorage("terminalFontSize") var fontSize = TerminalFont.defaultSize { didSet { restyle() } }
    @Published var showAppearance = false

    private let recents = TerminalRecents()
    private var monitor: NWPathMonitor?
    private var online = true
    /// Pending automatic reopens, each tied to one tab and attempt.
    private var retries = TabRetryBook()

    private init() { watchNetworkAndSleep() }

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
        tabs[i] = fresh
        if selected == tab.id { selected = fresh.id }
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
    func open(_ host: HostList.Host, split: Bool = false) {
        recents.add(host.id)
        if split, let tab = current, tab.host.id == host.id {
            tab.split = true
            return
        }
        let tab = TerminalTab(host: host)
        tabs.append(tab)
        selected = tab.id
    }

    /// The panel's Shells list: hosts with tabs open, then recent ones.
    /// Only tabs still connected (or connecting) count as open.
    func shellRows(limit: Int = 3, recent: Bool = false) -> [ShellList.Row] {
        let live = tabs.filter { $0.phase == .connected || $0.phase == .connecting }
        if !recent && live.isEmpty { return [] }
        return ShellList.make(hosts: hostList().all, openTabs: live.map(\.host.id), recents: recents.entries(),
                              limit: limit, recent: recent)
    }

    /// From the panel or the Dock: the host's open tab if it has one, else a new tab.
    func reopen(_ host: HostList.Host) {
        if let t = tabs.first(where: { $0.host.id == host.id }) { selected = t.id } else { open(host) }
    }

    /// From the panel: end every tab on this host.
    func disconnect(hostID: String) {
        for t in tabs where t.host.id == hostID { close(t) }
    }

    func close(_ tab: TerminalTab) {
        retries.forget(tab: tab.id)
        for p in tab.panes { p.terminate() }
        tabs.removeAll { $0.id == tab.id }
        if selected == tab.id { selected = tabs.last?.id }
    }

    /// The ssh arguments for one terminal of `tab`, or nil (with the reason
    /// on the tab) when it can't connect now.
    func plan(for tab: TerminalTab) -> [String]? {
        let saved = tab.host.saved
        // A saved host's own session choice wins over the window's.
        let reattach = saved.map(\.reattachMode).flatMap { $0 == .off ? nil : $0 } ?? self.reattach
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
            let toward = Wording.countsToward(AppModel.shared.supervisor.loginLimit(for: tab.host.server))
            tab.note = reattach.note + (saved?.auth == .password ? "one password login, one try (\(toward))"
                                                                  : "one login (\(toward))")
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

    func send(_ snippet: Snippet) {
        guard let pane = current?.panes.first else { return }
        if snippet.asksFirst {
            let alert = NSAlert()
            alert.messageText = "Run \u{201C}\(snippet.name)\u{201D} on \(current?.host.name ?? "the server")?"
            alert.informativeText = snippet.command + (snippet.project.map { "\n\nFrom \($0)'s \(ProjectFile.fileName), not written by you." } ?? "")
            alert.addButton(withTitle: "Run")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        pane.send(txt: snippet.typed)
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

    /// Puts the chosen theme and font on a terminal: the host's own, when
    /// it was saved with one, else the window's.
    func style(_ v: TunnelsTerminalView, host: SavedHost? = nil) {
        let theme = TerminalTheme.named(host?.theme ?? themeName)
        func ns(_ h: String) -> NSColor {
            let c = TerminalTheme.rgb(h) ?? (0, 0, 0)
            return NSColor(srgbRed: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
        }
        v.font = font(for: host)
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
        let c = TerminalTheme.rgb(TerminalTheme.named(host?.theme ?? themeName).background) ?? (0, 0, 0)
        return SwiftUI.Color(.sRGB, red: Double(c.r) / 255, green: Double(c.g) / 255, blue: Double(c.b) / 255)
    }

    private func restyle() {
        for t in tabs { for p in t.panes { style(p, host: t.host.saved) } }
        objectWillChange.send()
    }

    /// ⌘F: SwiftTerm's own find bar on the current terminal, which searches
    /// the scrollback too.
    func find() {
        guard let pane = current?.panes.first else { return }
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        pane.window?.makeFirstResponder(pane)
        pane.performTextFinderAction(item)
    }

    /// Snippets from the `.tunnels.toml` of projects added here.
    var projectSnippets: [Snippet] { AppModel.shared.projects.compactMap(\.file).flatMap(\.snippets) }

    /// What the current tab offers: the person's own, then its projects'
    /// ones meant for this server (or any server).
    var offeredSnippets: [Snippet] {
        guard let host = current?.host.server.host else { return snippets }
        return Snippet.offered(own: snippets, projects: projectSnippets, host: host)
    }
}

/// SwiftTerm's local-process terminal, running ssh, watching its output
/// for dev servers starting.
final class TunnelsTerminalView: LocalProcessTerminalView {
    var onOutput: ((String) -> Void)?
    var onEnd: ((Int32?) -> Void)?

    override func dataReceived(slice: ArraySlice<UInt8>) {
        super.dataReceived(slice: slice)
        let text = String(decoding: slice, as: UTF8.self)
        DispatchQueue.main.async { self.onOutput?(text) }
    }

    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        DispatchQueue.main.async { self.onEnd?(exitCode) }
    }
}

struct TerminalPane: NSViewRepresentable {
    @ObservedObject var tab: TerminalTab
    let index: Int

    func makeNSView(context: Context) -> TunnelsTerminalView {
        let v = TunnelsTerminalView(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        MainActor.assumeIsolated { TerminalModel.shared.style(v, host: self.tab.host.saved) }
        var sniffer = PortSniffer()
        let tab = self.tab
        v.onOutput = { text in
            MainActor.assumeIsolated {
                if tab.phase == .connecting {
                    tab.phase = .connected
                    // The host's settings were open to connect: close them.
                    HostsModel.shared.closeIfUnchanged(for: tab.host.id)
                    if !tab.everConnected && index == 0 {
                        // Let the prompt appear first.
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            MainActor.assumeIsolated { TerminalModel.shared.startup(tab, pane: v) }
                        }
                    }
                    tab.everConnected = true
                    tab.tries = 0
                    if tab.filesWhenConnected, tab.controlPath != nil {
                        tab.filesWhenConnected = false
                        TerminalModel.shared.filesFor = tab
                    }
                }
                let isTunnel = AppModel.shared.tunnels.contains { $0.id == tab.host.server.id }
                for p in sniffer.feed(text) where isTunnel && !tab.offers.contains(p) { tab.offers.append(p) }
            }
        }
        v.onEnd = { [index] code in MainActor.assumeIsolated {
            // The second terminal of a split exiting just closes the split.
            if index > 0 { tab.split = false } else { TerminalModel.shared.ended(tab, code: code) }
        } }
        MainActor.assumeIsolated {
            if tab.panes.count <= index { tab.panes.append(v) } else { tab.panes[index] = v }
            if let args = TerminalModel.shared.plan(for: tab) {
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
        }
        return v
    }

    func updateNSView(_ nsView: TunnelsTerminalView, context: Context) {}

    static func dismantleNSView(_ nsView: TunnelsTerminalView, coordinator: ()) {
        nsView.terminate()
    }
}

/// The terminal window, version 2 of the redesign: an icon rail on the
/// left (Hosts, Keys, Snippets, Files, Known hosts), the host list, tabs in
/// the title bar, the terminal with room around its text, and a strip on
/// the right with Files, Snippets, Ports, Split, Find and Info.
struct TerminalWindow: View {
    @ObservedObject private var model = TerminalModel.shared
    @ObservedObject private var hosts = HostsModel.shared
    @EnvironmentObject private var app: AppModel
    @State private var search = ""
    @State private var showInfo = false

    var body: some View {
        HStack(spacing: 0) {
            rail
            Divider()
            page
        }
        .frame(minWidth: hosts.draft == nil ? 900 : 1260, minHeight: 560)
        // System, Light or Dark comes from Appearance.apply() (NSApp).
        .toolbar {
            ToolbarItem(placement: .navigation) { tabStrip }
            ToolbarItem(placement: .primaryAction) {
                Button { model.quickConnect = true } label: {
                    Text("⌘K  Connect to…").foregroundStyle(.secondary).frame(minWidth: 140, alignment: .leading)
                }
                .help("Connect to a host by name, or run a snippet (⌘K)")
            }
        }
        .sheet(item: $hosts.keySetup) { h in KeySetupView(host: h) }
        .sheet(isPresented: $model.quickConnect) { QuickConnectView().environmentObject(app) }
        .sheet(isPresented: $model.showSnippets) { SnippetsView() }
        .sheet(item: $model.filesFor) { tab in
            if let m = FilesModel(tab: tab) { FilesView(model: m) } else { Text("Files need the tab to be connected.").padding() }
        }
        .background(
            Button("") { model.quickConnect = true }.keyboardShortcut("k").hidden()
        )
    }

    // MARK: Rail

    private enum RailItem: Hashable { case page(HostsModel.Page), files }

    private var rail: some View {
        VStack(spacing: 4) {
            railButton(.page(.hosts), "Hosts", "server.rack", key: "1")
            railButton(.page(.keychain), "Keys", "key", key: "2")
            railButton(.page(.snippets), "Snippets", "chevron.left.forwardslash.chevron.right", key: "3")
            railButton(.files, "Files", "folder", key: nil)
            railButton(.page(.knownHosts), "Known", "checkmark.shield", key: "4")
            Spacer()
            Button { model.showAppearance = true } label: {
                Image(systemName: "gearshape").font(.system(size: 15)).foregroundStyle(Look.dim)
                    .frame(width: 44, height: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Theme, font and appearance")
            .accessibilityLabel("Theme, font and appearance")
            .popover(isPresented: $model.showAppearance) { AppearanceView().padding(12) }
        }
        .padding(.vertical, 10)
        .frame(width: 64)
        // Not under the title bar: it keeps its own colour there.
        .background(Look.panel, ignoresSafeAreaEdges: [])
    }

    private func railButton(_ item: RailItem, _ title: String, _ symbol: String, key: Character?) -> some View {
        let on: Bool = { if case .page(let p) = item { return hosts.page == p }; return false }()
        let disabled = item == .files && !filesAvailable
        let b = Button {
            switch item {
            case .page(let p): hosts.page = p
            case .files: if let t = model.current { hosts.page = .hosts; model.filesFor = t }
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 16, weight: on ? .semibold : .regular))
                Text(title).font(.system(size: 10, weight: on ? .semibold : .regular))
            }
            .foregroundStyle(on ? Look.blue : Look.dim)
            .frame(width: 52, height: 46)
            .background(on ? Look.selected : Color.clear, in: RoundedRectangle(cornerRadius: 9))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(item == .files ? (filesAvailable ? "Files on this tab's server" : "Files: connect a tab first")
                             : "\(title)" + (key.map { " (⌘\($0))" } ?? ""))
        return Group {
            if let key { b.keyboardShortcut(KeyEquivalent(key), modifiers: .command) } else { b }
        }
    }

    private var filesAvailable: Bool {
        guard let t = model.current else { return false }
        return t.phase == .connected && t.controlPath != nil
    }

    // MARK: Pages

    @ViewBuilder
    private var page: some View {
        switch hosts.page {
        case .hosts:
            HStack(spacing: 0) {
                hostList.frame(width: 240)
                Divider()
                shells
            }
        case .keychain: KeychainPage()
        case .snippets: SnippetsView(embedded: true)
        case .knownHosts: KnownHostsPage().environmentObject(app)
        }
    }

    private var shells: some View {
        HStack(spacing: 0) {
            Group {
                if let tab = model.current {
                    TabContent(tab: tab).id(tab.id)
                } else {
                    ContentUnavailableView("Pick a host", systemImage: "terminal",
                                           description: Text("Double-click a host to connect, click it for its settings, or press ⌘K."))
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity)
            if hosts.draft != nil {
                // The host's settings, between the terminal and the strip:
                // a column of its own, so the host list never gets squeezed.
                Divider()
                HostEditorPanel(host: Binding(get: { hosts.draft ?? SavedHost(host: "", user: "") },
                                              set: { hosts.draft = $0 }),
                                onConnect: { saved in
                                    if let h = model.hostList().all.first(where: { $0.saved?.id == saved.id }) { model.open(h) }
                                })
                .frame(width: 420)
                .transition(.move(edge: .trailing))
            }
            Divider()
            actionStrip
        }
    }

    // MARK: Action strip

    @ViewBuilder
    private var actionStrip: some View {
        // Observed, so Split, Files and the rest follow the tab as it changes.
        if let tab = model.current {
            ObservingTab(tab: tab) { strip(for: $0) }
        } else {
            strip(for: nil)
        }
    }

    private func strip(for tab: TerminalTab?) -> some View {
        let connected = tab?.phase == .connected
        let split = tab?.split == true
        return VStack(spacing: 4) {
            stripButton("Files", "folder", enabled: filesAvailable,
                        help: filesAvailable ? "Browse, upload and edit files over this tab's login" : "Files need a connected tab with a shared login") {
                if let t = tab { model.filesFor = t }
            }
            stripButton("Snippets", "chevron.left.forwardslash.chevron.right", enabled: true,
                        help: "Run a saved command in this tab") { model.showSnippets = true }
            stripButton("Ports", "arrow.right.to.line", enabled: tab.map { t in app.tunnels.contains { $0.id == t.host.server.id } } ?? false,
                        help: "What's listening on this server, to forward to this Mac") {
                if let t = tab { app.show(.ports(t.host.server.id)) }
            }
            stripButton(split ? "Unsplit" : "Split", "rectangle.split.2x1", enabled: connected || split, on: split,
                        help: split ? "Close the second terminal" : "A second terminal on the same server, side by side") {
                if let t = tab { t.split.toggle() }
            }
            stripButton("Find", "magnifyingglass", enabled: tab != nil, help: "Search this terminal and its scrollback (⌘F)") { model.find() }
                .keyboardShortcut("f")
            stripButton("Info", "info.circle", enabled: tab != nil, help: "This connection: login, route, logins left") { showInfo.toggle() }
                .popover(isPresented: $showInfo, arrowEdge: .leading) {
                    if let t = tab { ConnectionInfo(tab: t).padding(14).frame(width: 280) }
                }
            Spacer()
        }
        .padding(.vertical, 10)
        .frame(width: 56)
        // Not under the title bar: it keeps its own colour there.
        .background(Look.panel, ignoresSafeAreaEdges: [])
    }

    private func stripButton(_ title: String, _ symbol: String, enabled: Bool, on: Bool = false, help: String,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: on ? symbol + ".fill" : symbol).font(.system(size: 15, weight: on ? .semibold : .regular))
                Text(title).font(.system(size: 9.5, weight: on ? .semibold : .regular))
            }
            .foregroundStyle(on ? Look.blue : Look.dim)
            .frame(width: 48, height: 44)
            .background(on ? Look.selected : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(on ? .isSelected : [])
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .help(help)
        .accessibilityLabel(title)
    }

    // MARK: Tabs (in the title bar)

    private var tabStrip: some View {
        HStack(spacing: 6) {
            Button { hosts.page = .hosts } label: {
                Label("Hosts", systemImage: "server.rack").labelStyle(.titleAndIcon)
                    .foregroundStyle(hosts.page == .hosts && model.current == nil ? Look.text : Look.dim)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            ForEach(model.tabs) { tab in
                TabButton(tab: tab, selected: tab.id == model.selected && hosts.page == .hosts,
                          select: { model.selected = tab.id; hosts.page = .hosts }, close: { model.close(tab) })
            }
            Button { model.quickConnect = true } label: { Image(systemName: "plus") }
                .buttonStyle(.borderless)
                .padding(.horizontal, 6)
                .help("New tab (⌘K)")
                .accessibilityLabel("New tab")
        }
    }

    // MARK: Host list

    /// The host whose settings are open, else the one in the current tab.
    private func isShown(_ h: HostList.Host) -> Bool {
        if let d = hosts.draft { return hosts.draftSource?.id == h.id || h.saved?.id == d.id }
        return model.current?.host.id == h.id
    }

    /// One click on a host: its settings on the right, with Connect.
    private func showSettings(_ h: HostList.Host) {
        if let s = h.saved, let own = hosts.host(s.id) { hosts.edit(own) } else { saveAsHost(h) }
        hosts.draftSource = h
    }

    /// A host that isn't saved yet (a tunnel's server, ~/.ssh/config) as a
    /// new saved host, ready to edit.
    private func saveAsHost(_ h: HostList.Host) {
        let t = h.server
        var s = SavedHost(label: h.name, host: t.host, port: t.port, user: t.user, group: t.group,
                          auth: t.agent != nil ? .agent : .key, identity: t.keyPath, agent: t.agent, jumps: t.jumpChain)
        if t.keyPath.hasSuffix("_sk") { s.auth = .securityKey }
        hosts.draft = s
        hosts.draftIsNew = true
        hosts.draftPassword = ""
        hosts.draftSource = h
    }

    /// Whether `h` has a tab open, and how it's doing, for its dot.
    private func liveState(_ h: HostList.Host) -> TerminalTab.Phase? {
        model.tabs.first { $0.host.id == h.id }?.phase
    }

    private var hostList: some View {
        let list = model.hostList()
        let shown = search.isEmpty ? list.sections : [HostList.Section(title: "Matches", hosts: list.search(search))]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                TextField("Search", text: $search)
                    .textFieldStyle(.roundedBorder)
                Button { hosts.newHost() } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderedProminent)
                    .help("New host: its login, jump hosts, proxy and more")
                    .accessibilityLabel("New host")
            }
            .padding(.horizontal, 10)
            List {
                ForEach(shown, id: \.title) { section in
                    Section(section.title.uppercased()) {
                        ForEach(section.hosts) { h in
                            hostRow(h)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            HStack(spacing: 6) {
                Text("Sessions").foregroundStyle(Look.dim)
                Picker("Sessions", selection: $model.reattach) {
                    ForEach(Reattach.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden()
            }
            .font(.caption)
            .padding(.horizontal, 10)
            .help("Each tab attaches to (or starts) the session \"tunnels\" on the server, when tmux or zellij is there, so a closed tab loses nothing.")
        }
        .padding(.vertical, 10)
        .background(Look.sidebar, ignoresSafeAreaEdges: [])
    }

    private func hostRow(_ h: HostList.Host) -> some View {
        let state = liveState(h)
        return Button { showSettings(h) } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(state == .connected ? Color.green : state == .connecting ? Color.orange : Color.secondary.opacity(0.5))
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(h.name).fontWeight(.semibold).lineLimit(1)
                    Text(h.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if h.saved?.auth == .password {
                    Text("pw").font(.caption2).foregroundStyle(.secondary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
                        .help("Logs in with a password")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { hosts.cancel(); model.open(h) })
        .help("Click for its settings, double-click to connect")
        .accessibilityValue(state == .connected ? "connected" : state == .connecting ? "connecting" : "")
        .listRowBackground(
            isShown(h)
                ? AnyView(RoundedRectangle(cornerRadius: 7).fill(Look.selected).padding(.horizontal, 6))
                : AnyView(Color.clear))
        .contextMenu {
            Button("Open in a new tab") { model.open(h) }
            Button("Open as a split") { model.open(h, split: true) }
            Divider()
            if let s = h.saved, let own = hosts.host(s.id) {
                Button("Edit host…") { hosts.edit(own) }
                Button("Duplicate") { hosts.duplicate(own) }
                if s.auth == .password { Button("Set up a key…") { hosts.keySetup = own } }
                Button("Delete", role: .destructive) { hosts.delete(own) }
            } else {
                Button("Save as a host…") { saveAsHost(h) }
            }
        }
    }
}

private struct TabButton: View {
    @ObservedObject var tab: TerminalTab
    let selected: Bool
    let select: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tab.phase == .connected ? Color.green : tab.phase == .connecting ? Color.orange : Color.secondary)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(tab.title).lineLimit(1).fontWeight(selected ? .semibold : .regular)
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Close \(tab.title)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        // Each tab is its own chip, and the current one stands out with
        // an accent fill and border (and bold text), not only a shade.
        .background(RoundedRectangle(cornerRadius: 7)
            .fill(selected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 7)
            .strokeBorder(selected ? Color.accentColor.opacity(0.8) : Color.primary.opacity(0.12), lineWidth: selected ? 1.5 : 1))
        .foregroundStyle(selected ? Color.primary : Color.secondary)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .accessibilityElement(children: .combine)
        .accessibilityValue(tab.phase == .connected ? "connected" : tab.phase == .connecting ? "connecting" : "ended")
        .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
    }
}

/// Info on the right strip: how this tab is connected.
private struct ConnectionInfo: View {
    @ObservedObject var tab: TerminalTab

    var body: some View {
        let s = tab.host.server
        VStack(alignment: .leading, spacing: 8) {
            Text(tab.host.name).font(.headline)
            row("Status", TabContent.stateText(tab.phase))
            row("Login", "\(s.user)@\(s.host)" + (s.port == 22 ? "" : ":\(String(s.port))"))
            if !s.jumpChain.isEmpty { row("Via", s.jumpChain.map(\.host).joined(separator: " → ")) }
            row("Using", TabContent.loginText(tab))
            if let note = tab.note { Text(note.prefix(1).uppercased() + note.dropFirst()).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack(alignment: .top) {
            Text(k).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
            Text(v).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
    }
}

private struct TabContent: View {
    @ObservedObject var tab: TerminalTab
    @ObservedObject private var model = TerminalModel.shared

    var body: some View {
        VStack(spacing: 0) {
            if case .refused(let why) = tab.phase {
                ContentUnavailableView("Not connected", systemImage: "hourglass", description: Text(why))
            } else {
                // The terminal with room around its text, in its own colour.
                // One container either way, so the first terminal keeps its
                // session when the split opens or closes.
                SplitPanes(showsRight: tab.split, background: model.background(for: tab.host.saved)) {
                    TerminalPane(tab: tab, index: 0)
                } right: {
                    TerminalPane(tab: tab, index: 1)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                // Only under the terminal, never up into the title bar.
                .background(model.background(for: tab.host.saved), ignoresSafeAreaEdges: [])
            }
            ForEach(tab.offers, id: \.self) { port in
                HStack {
                    Text("Forward **localhost:\(String(port))** on \(tab.host.name) to this Mac?")
                    Spacer()
                    Button("Forward and open") { model.forward(port, in: tab) }.buttonStyle(.borderedProminent)
                    Button("Not now") { tab.offers.removeAll { $0 == port } }
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.1))
            }
            statusLine
        }
    }

    static func loginText(_ tab: TerminalTab) -> String {
        let s = tab.host.server
        switch tab.host.saved?.auth {
        case .password?: return "Password · in Keychain"
        case .securityKey?: return "Security key: \(URL(fileURLWithPath: s.keyPath).lastPathComponent)"
        case .agent?: return "Key: \(s.keyDescription)"
        default: return s.agent != nil ? "Key: \(s.keyDescription)" : "Key: \(URL(fileURLWithPath: s.keyPath).lastPathComponent)"
        }
    }

    static func stateText(_ phase: TerminalTab.Phase) -> String {
        switch phase {
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .ended(let code): return "Ended" + (code.map { $0 == 0 ? "" : " (\($0))" } ?? "")
        case .refused: return "Not connected"
        }
    }

    private var statusLine: some View {
        let s = tab.host.server
        let via = s.jumpChain.isEmpty ? "" : " via " + s.jumpChain.map(\.host).joined(separator: ", ")
        return HStack(spacing: 14) {
            HStack(spacing: 5) {
                Circle().fill(tab.phase == .connected ? Color.green : tab.phase == .connecting ? Color.orange : Color.secondary)
                    .frame(width: 7, height: 7)
                Text(Self.stateText(tab.phase)).fontWeight(.medium)
            }
            Text("\(s.user)@\(s.host)\(via)")
            Text(Self.loginText(tab))
            if let note = tab.note {
                Text(note.prefix(1).uppercased() + note.dropFirst()).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if case .ended = tab.phase {
                Button("Reconnect") { model.reconnect(tab, byHand: true) }
            }
        }
        .font(.caption)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(.bar)
    }
}

/// ⌘K: hosts, a new user@host, and snippets, by typing (QuickConnect mockup).
struct QuickConnectView: View {
    @ObservedObject private var model = TerminalModel.shared
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection = 0

    private enum Row { case host(HostList.Host, split: Bool), new(QuickHost), snippet(Snippet) }

    private var rows: [Row] {
        var out: [Row] = []
        let hosts = model.hostList().search(query)
        for h in hosts.prefix(6) {
            out.append(.host(h, split: false))
            if h.id == hosts.first?.id { out.append(.host(h, split: true)) }
        }
        if !query.isEmpty, hosts.isEmpty, let q = QuickHost.parse(query) { out.append(.new(q)) }
        let words = query.lowercased()
        out += model.offeredSnippets.filter { words.isEmpty || ($0.name + " " + $0.command).lowercased().contains(words) }
            .prefix(4).map { .snippet($0) }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Connect to").foregroundStyle(.secondary)
                TextField("host, user@host or a snippet", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .onSubmit { run(selection, split: false) }
                Text("⌘K").foregroundStyle(.secondary)
            }
            Divider()
            let list = rows
            ForEach(Array(list.enumerated()), id: \.offset) { i, row in
                Button { run(i, split: false) } label: { label(row) }
                    .buttonStyle(.plain)
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(i == selection ? Color.accentColor.opacity(0.25) : .clear))
            }
            if list.isEmpty {
                Text("New host from **user@host**: opens the host editor, after checking the host key.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 520)
        .onChange(of: query) { selection = 0 }
        .onKeyPress(.downArrow) { selection = min(selection + 1, max(rows.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { selection = max(selection - 1, 0); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }

    @ViewBuilder
    private func label(_ row: Row) -> some View {
        switch row {
        case .host(let h, let split):
            line(split ? "\(h.name) (new tab, split)" : h.name, h.detail, split ? "⌘↵" : "↵ open")
        case .new(let q):
            line("New host \(q.user)@\(q.host)" + (q.port == 22 ? "" : ":\(q.port)"),
                 "save it with a key, password or agent; checks the host key first", "↵")
        case .snippet(let s):
            line("Snippet: \(s.name)", s.command + (s.project.map { " · from \($0)" } ?? "") + (s.asksFirst ? " · asks first" : ""), "")
        }
    }

    private func line(_ title: String, _ sub: String, _ hint: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).fontWeight(.medium)
                Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func run(_ i: Int, split: Bool) {
        let list = rows
        guard list.indices.contains(i) else { return }
        switch list[i] {
        case .host(let h, let s): model.open(h, split: s || split)
        case .new(let q): newHost(q)
        case .snippet(let s): model.send(s)
        }
        dismiss()
    }

    /// A host typed in: first its identity (like any new server), then one
    /// key from ~/.ssh, picked by the person.
    private func newHost(_ q: QuickHost) {
        if HostKeys.knownFingerprints(host: q.host, port: q.port).isEmpty {
            app.show(.trust(TrustTarget(kind: .unknown, host: q.host, port: q.port, tunnelID: nil)))
            return
        }
        // The host editor, filled in: pick a key, a password or an agent.
        HostsModel.shared.page = .hosts
        HostsModel.shared.newHost(from: q)
    }
}

struct SnippetsView: View {
    /// Shown as the window's Snippets page rather than a sheet.
    var embedded = false
    @ObservedObject private var model = TerminalModel.shared
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var command = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Snippets").font(.headline)
            List {
                ForEach(model.snippets) { s in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(s.name).fontWeight(.medium)
                            Text(s.command).font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if s.asksFirst { Text("asks first").font(.caption).foregroundStyle(.secondary) }
                        Button("Run") { if embedded { HostsModel.shared.page = .hosts } else { dismiss() }; model.send(s) }
                    }
                }
                .onDelete { model.snippets.remove(atOffsets: $0); model.saveSnippets() }
                let fromProjects = model.offeredSnippets.filter { $0.project != nil }
                if !fromProjects.isEmpty {
                    Section("From .tunnels.toml") {
                        ForEach(fromProjects) { s in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(s.name).fontWeight(.medium)
                                    Text(s.command).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(s.project ?? "").font(.caption).foregroundStyle(.secondary)
                                Button("Run") { if embedded { HostsModel.shared.page = .hosts } else { dismiss() }; model.send(s) }
                            }
                        }
                    }
                }
            }
            .frame(minHeight: 160)
            HStack {
                TextField("Name", text: $name).frame(width: 140)
                TextField("Command", text: $command)
                Button("Add") {
                    model.snippets.append(Snippet(name: name, command: command))
                    model.saveSnippets()
                    name = ""; command = ""
                }
                .disabled(name.isEmpty || command.isEmpty)
            }
            if !embedded { HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) } }
        }
        .padding(14)
        .frame(minWidth: 520, maxWidth: embedded ? .infinity : 520, maxHeight: embedded ? .infinity : nil)
    }
}

/// Theme, font and size for every terminal.
struct AppearanceView: View {
    @ObservedObject private var model = TerminalModel.shared
    @AppStorage(Appearance.key) private var appearance: Appearance = .system

    var body: some View {
        Form {
            Picker("Window", selection: $appearance) {
                ForEach(Appearance.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: appearance) { _, a in a.apply() }
            Picker("Theme", selection: $model.themeName) {
                ForEach(TerminalTheme.all) { t in Text(t.name).tag(t.name) }
            }
            Picker("Font", selection: $model.fontName) {
                Text("System monospaced").tag("")
                ForEach(model.monospacedFonts, id: \.self) { Text($0).tag($0) }
            }
            Stepper(value: $model.fontSize, in: TerminalFont.sizes, step: 1) {
                Text("Size \(Int(model.fontSize)) pt")
            }
        }
        .frame(width: 300)
    }
}


/// Re-renders `content` whenever `tab` changes (its phase, split…).
private struct ObservingTab<Content: View>: View {
    @ObservedObject var tab: TerminalTab
    let content: (TerminalTab) -> Content
    var body: some View { content(tab) }
}

/// Two terminals side by side with a divider you can see and drag. Each
/// side keeps at least `minSide` points, so neither can be dragged away;
/// double-click the divider to share the width evenly again.
private struct SplitPanes<Left: View, Right: View>: View {
    let showsRight: Bool
    let background: SwiftUI.Color
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right
    @State private var fraction: CGFloat = 0.5
    @State private var start: CGFloat?
    @State private var hovering = false
    private let minSide: CGFloat = 180
    private let grip: CGFloat = 12

    init(showsRight: Bool, background: SwiftUI.Color, @ViewBuilder left: () -> Left, @ViewBuilder right: () -> Right) {
        self.showsRight = showsRight
        self.background = background
        self.left = left()
        self.right = right()
    }

    var body: some View {
        GeometryReader { geo in
            let usable = max(geo.size.width - grip, 1)
            let lo = min(0.5, minSide / usable), hi = 1 - lo
            let f = min(max(fraction, lo), hi)
            HStack(spacing: 0) {
                left.frame(width: showsRight ? usable * f : geo.size.width)
                if showsRight {
                divider
                    .gesture(DragGesture(minimumDistance: 1)
                        .onChanged { g in
                            let s = start ?? f
                            if start == nil { start = f }
                            fraction = min(max(s + g.translation.width / usable, lo), hi)
                        }
                        .onEnded { _ in start = nil })
                    .onTapGesture(count: 2) { fraction = 0.5 }
                right.frame(width: usable * (1 - f))
                }
            }
        }
    }

    private var divider: some View {
        ZStack {
            background
            Rectangle()
                // Grey reads on dark and light themes alike.
                .fill(Color.gray.opacity(hovering || start != nil ? 0.95 : 0.6))
                .frame(width: 2)
                .padding(.vertical, 4)
        }
        .frame(width: grip)
        .contentShape(Rectangle())
        .onHover { inside in
            hovering = inside
            if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
        }
        .help("Drag to resize, double-click to even out")
        .accessibilityLabel("Split divider")
    }
}
