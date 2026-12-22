import AppKit
import SwiftTerm
import SwiftUI
import TunnelsCore

// Terminal in the window: the start page (type a host, or pick one), and a
// session with its tools, the offer to use a port that just opened, and a
// status bar.

enum TerminalWords {
    static func state(_ p: TerminalTab.Phase) -> String {
        switch p {
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .ended(let code): return "Ended" + (code.map { $0 == 0 ? "" : " (\($0))" } ?? "")
        case .refused: return "Not connected"
        }
    }

    /// What it logged in with: "id_ed25519", "password from Keychain".
    static func login(_ h: HostList.Host) -> String {
        let file = URL(fileURLWithPath: h.server.keyPath).lastPathComponent
        switch h.saved?.auth {
        case .password?: return "Password, in Keychain"
        case .securityKey?: return "Security key, \(file)"
        case .agent?: return h.server.keyDescription
        default: return h.server.agent != nil ? h.server.keyDescription : file
        }
    }

    /// The short word on a host's card.
    static func kind(_ h: HostList.Host) -> String {
        if let a = h.saved?.auth { return a.title }
        return h.server.agent != nil ? "Agent" : h.server.keyPath.hasSuffix("_sk") ? "Security key" : "Key"
    }
}

// MARK: - A session

struct SessionPage: View {
    @ObservedObject var tab: TerminalTab
    /// Shown in a window of its own.
    var alone = false
    @ObservedObject private var model = TerminalModel.shared
    @ObservedObject private var nav = MainNav.shared

    private var title: some View {
        PageBar(tab.title, tab.subtitle) {
            tools
            if alone {
                Button { model.bringBack(tab.id) } label: { Icon(.window, 16) }
                    .buttonStyle(.round(.ghost, 32)).help("Move back into the main window").accessibilityLabel("Move back into the main window")
            } else {
                Button { model.moveToOwnWindow(tab) } label: { Icon(.window, 16) }
                    .buttonStyle(.round(.ghost, 32)).help("Move to its own window").accessibilityLabel("Move to its own window")
                Button { nav.go(.terminal) } label: { Tag("New session", .plus) }
                    .buttonStyle(.pill(.primary, 32)).help("Pick a host (⌘T)")
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            title
            Rule()
            if tab.ownWindow && !alone {
                EmptyNote(glyph: .window, title: "\(tab.title) is in its own window", text: "Close that window, or bring it back, to see it here again.") {
                    Button("Bring it back") { model.bringBack(tab.id) }.buttonStyle(.pill(.primary, 32))
                    Button("Show its window") { model.raiseWindow(tab.id) }.buttonStyle(.pill(.soft, 32))
                }
            } else {
                screen
                StatusStrip(tab: tab)
            }
        }
        .background(Tint.window)
    }

    @ViewBuilder private var screen: some View {
        let back = model.background(for: tab.host.saved)
        VStack(spacing: 12) {
            if case .refused(let why) = tab.phase {
                EmptyNote(glyph: .clock, title: "Not connected", text: why) {
                    Button("Try again") { model.reconnect(tab, byHand: true) }.buttonStyle(.pill(.primary, 32))
                    Button("Edit host") { HostActions.edit(tab.host) }.buttonStyle(.pill(.soft, 32))
                }
            } else {
                SplitPanes(showsRight: tab.split, background: back) {
                    TerminalPane(tab: tab, index: 0)
                } right: {
                    TerminalPane(tab: tab, index: 1)
                }
            }
            ForEach(tab.offers, id: \.self) { PortOffer(tab: tab, port: $0) }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(back)
    }

    /// The tools, with words when they fit and icons alone when they don't.
    private var tools: some View {
        ViewThatFits(in: .horizontal) {
            toolbar(words: true)
            toolbar(words: false)
        }
    }

    private func toolbar(words: Bool) -> some View {
        HStack(spacing: 0) {
            ToolButton(glyph: .files, title: "Files", words: words, help: "Browse, upload and edit files over this session's login") {
                model.showFiles(tab.host)
                MainNav.shared.reveal()
            }
            .disabled(tab.phase != .connected || tab.controlPath == nil)
            ToolButton(glyph: .ports, title: "Ports", words: words, help: "What's listening on this server, to use on this Mac") {
                AppModel.shared.show(.ports(tab.host.server.id))
            }
            .disabled(!AppModel.shared.tunnels.contains { $0.id == tab.host.server.id })
            SnippetTool(tab: tab, words: words)
            ToolButton(glyph: .split, title: "Split", words: words, on: tab.split,
                       help: tab.split ? "Close the second terminal" : "A second terminal on the same server, side by side") {
                model.setSplit(tab, !tab.split)
            }
            .disabled(tab.phase != .connected && !tab.split)
            ToolButton(glyph: .search, title: "Find", words: words, help: "Search this terminal and its scrollback (⌘F)") { model.find(in: tab) }
        }
        .padding(2)
        .background(Tint.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Tint.edge))
        .fixedSize()
    }
}

struct ToolButton: View {
    let glyph: Glyph
    let title: String
    var words = true
    var on = false
    let help: String
    let action: () -> Void
    @State private var over = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Icon(glyph, 15)
                if words { Text(title) }
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(on ? Tint.blueText : Tint.text)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(on ? Tint.selected : over && enabled ? Tint.text.opacity(0.06) : .clear, in: Capsule())
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help(help)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Snippets: a list to run one in this session.
private struct SnippetTool: View {
    @ObservedObject var tab: TerminalTab
    let words: Bool
    @ObservedObject private var model = TerminalModel.shared
    @State private var open = false

    var body: some View {
        ToolButton(glyph: .snippets, title: "Snippets", words: words, on: open, help: "Run a saved command in this session") { open.toggle() }
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    let list = model.offered(on: tab)
                    if list.isEmpty { Text("No snippets yet.").foregroundStyle(Tint.dim).padding(8) }
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(list) { s in
                                Button { open = false; model.send(s, to: tab) } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(s.name).font(.system(size: 13, weight: .semibold))
                                            Text(s.command + (s.project.map { " · from \($0)" } ?? "")).font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(Tint.dim)
                                        }
                                        .lineLimit(1)
                                        Spacer(minLength: 8)
                                        if s.asksFirst { Text("Asks first").font(.system(size: 11.5)).foregroundStyle(Tint.dim) }
                                    }
                                    .padding(.horizontal, 10).padding(.vertical, 6).contentShape(Rectangle())
                                }
                                .buttonStyle(HoverRow())
                                .disabled(tab.phase != .connected)
                            }
                        }
                    }
                    .frame(maxHeight: 320)
                    .fixedSize(horizontal: false, vertical: true)
                    Rule()
                    LinkButton("Edit snippets…") { open = false; MainNav.shared.go(.snippets); MainNav.shared.reveal() }.padding(.horizontal, 6)
                }
                .padding(8)
                .frame(width: 320)
                .foregroundStyle(Tint.text)
            }
    }
}

/// A row that lights up under the pointer.
struct HoverRow: ButtonStyle {
    var radius: CGFloat = 8
    func makeBody(configuration: Configuration) -> some View { Row(radius: radius, configuration: configuration) }
    private struct Row: View {
        let radius: CGFloat
        let configuration: Configuration
        @State private var over = false
        var body: some View {
            configuration.label
                .background(Tint.text.opacity(configuration.isPressed ? 0.1 : over ? 0.05 : 0), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .onHover { over = $0 }
        }
    }
}

/// "web-1 just opened port 3000. Use it on this Mac at localhost:3000?"
private struct PortOffer: View {
    @ObservedObject var tab: TerminalTab
    let port: Int
    var body: some View {
        HStack(spacing: 8) {
            Icon(.ports, 17)
            (Text("\(tab.title) just opened port \(String(port)). ").fontWeight(.semibold) + Text("Use it on this Mac at localhost:\(String(port))?"))
                .font(.system(size: 13)).lineLimit(2)
            Spacer(minLength: 8)
            Button("Forward and open") { TerminalModel.shared.forward(port, in: tab) }.buttonStyle(.pill(.primary, 28))
            Button { tab.offers.removeAll { $0 == port } } label: { Text("Not now").foregroundStyle(Tint.blueText) }.buttonStyle(.pill(.ghost, 28))
        }
        .foregroundStyle(Tint.blueText)
        .padding(EdgeInsets(top: 8, leading: 14, bottom: 8, trailing: 8))
        .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct StatusStrip: View {
    @ObservedObject var tab: TerminalTab
    @ObservedObject private var model = TerminalModel.shared
    @EnvironmentObject private var app: AppModel
    @State private var info = false

    var body: some View {
        let s = tab.host.server
        let budget = app.supervisor.loginBudget(for: ServerKey(host: s.host, port: s.port))
        HStack(spacing: 16) {
            HStack(spacing: 6) {
                Dot(on: tab.phase == .connected, busy: tab.phase == .connecting)
                Text(TerminalWords.state(tab.phase)).fontWeight(.semibold).foregroundStyle(Tint.text)
            }
            if case .ended = tab.phase {
                if let n = tab.note { Text(n) }
                Button("Reconnect") { model.reconnect(tab, byHand: true) }.buttonStyle(.pill(.soft, 26))
            } else {
                Text("\(s.user)@\(s.host)" + (s.jumpChain.isEmpty ? "" : " via " + s.jumpChain.map { Route.short($0.host) }.joined(separator: ", ")))
                Text(TerminalWords.login(tab.host))
                if let kept = model.sessionKept(tab.host) { Text(kept) }
            }
            Spacer(minLength: 0)
            if Wording.showsLogins(s) { Text("\(max(0, budget.limit - budget.used)) of \(budget.limit) logins left").fixedSize() }
            Button { info.toggle() } label: { Icon(.info, 15) }
                .buttonStyle(.round(.ghost, 24))
                .help("About this connection")
                .accessibilityLabel("About this connection")
                .popover(isPresented: $info, arrowEdge: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tab.title).font(.system(size: 15, weight: .bold)).padding(.bottom, 4)
                        Fact("Status", TerminalWords.state(tab.phase))
                        Fact("Login", "\(s.user)@\(s.host)" + (s.port == 22 ? "" : ":\(String(s.port))"))
                        if !s.jumpChain.isEmpty { Fact("Through", s.jumpChain.map(\.host).joined(separator: " → ")) }
                        Fact("Using", TerminalWords.login(tab.host))
                        if Wording.showsLogins(s) { Fact("Logins left", Wording.loginsLeft(used: budget.used, limit: budget.limit, freesAt: budget.freesAt, now: app.now)) }
                        if let n = tab.note {
                            Text(n.prefix(1).uppercased() + n.dropFirst()).font(.system(size: 12)).foregroundStyle(Tint.dim)
                                .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
                        }
                    }
                    .padding(16).frame(width: 320)
                }
        }
        .font(.system(size: 12))
        .foregroundStyle(Tint.dim)
        .lineLimit(1)
        .padding(.leading, 24).padding(.trailing, 12)
        .frame(height: 36)
        .background(model.background(for: nil).opacity(model.themeName == TerminalTheme.sameAsApp ? 1 : 0))
        .overlay(alignment: .top) { Rule() }
    }
}

/// The right-click menu of a session.
struct SessionActions: View {
    @ObservedObject var tab: TerminalTab
    @ObservedObject private var model = TerminalModel.shared

    var body: some View {
        Button("New session on \(tab.title)") { model.open(tab.host); MainNav.shared.go(.session) }
        Button(tab.split ? "Close the split" : "Split") { model.selected = tab.id; model.setSplit(tab, !tab.split) }
            .disabled(tab.phase != .connected && !tab.split)
        Button("Files") { model.showFiles(tab.host) }
        if tab.ownWindow {
            Button("Move back into the main window") { model.bringBack(tab.id) }
        } else {
            Button("Move to its own window") { model.moveToOwnWindow(tab) }
        }
        Button("Edit host…") { HostActions.edit(tab.host) }
        Divider()
        if !tab.isLive { Button("Reconnect") { model.reconnect(tab, byHand: true) } }
        Button(tab.isLive ? "Disconnect and close" : "Close") { model.close(tab) }
    }
}

/// A session in a window of its own.
@MainActor
final class SessionWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private var id: UUID

    init(tab: TerminalTab) {
        id = tab.id
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.title = tab.title
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 620, height: 360)
        window.contentView = NSHostingView(rootView: SessionWindowView(window: self).environmentObject(AppModel.shared))
        window.delegate = self
        window.center()
    }

    func show() {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// Without its content first: a closing window that still draws the
    /// session would take the terminal back from the main window.
    func close() {
        window.delegate = nil
        window.contentView = nil
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        if let t = TerminalModel.shared.tab(in: self) { TerminalModel.shared.bringBack(t.id) }
    }
}

private struct SessionWindowView: View {
    let window: SessionWindow
    @ObservedObject private var model = TerminalModel.shared
    var body: some View {
        Group {
            if let t = model.tab(in: window) { SessionPage(tab: t, alone: true).id(t.id).environment(\.holdsWindowButtons, true) } else { Tint.window }
        }
        .foregroundStyle(Tint.text)
        .tint(Tint.blue)
        .ignoresSafeArea()
        .background(WindowSetup().frame(width: 0, height: 0))
    }
}

// MARK: - The start page

struct TerminalStartPage: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = TerminalModel.shared
    @ObservedObject private var hosts = HostsModel.shared
    @ObservedObject private var nav = MainNav.shared
    @State private var text = ""
    @State private var problem: String?
    @FocusState private var typing: Bool

    private let columns = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]

    var body: some View {
        let list = model.hostList()
        let all = list.all
        let used = model.lastUsed()
        let recent = model.recentIDs().compactMap { id in all.first { $0.id == id } }.prefix(4)
        let picked = all.first { $0.id == nav.host } ?? recent.first ?? all.first
        VStack(spacing: 0) {
            PageBar("Terminal", [model.liveCount > 0 ? "\(model.liveCount) open" : nil, "\(all.count) host\(all.count == 1 ? "" : "s")"]
                .compactMap { $0 }.joined(separator: ", ")) {
                Button { hosts.newHost() } label: { Tag("New host", .plus) }.buttonStyle(.pill(.soft, 32))
                    .help("New host: its login, jump hosts, proxy and more")
            }
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        field(list)
                        if let p = problem {
                            Label { Text(p) } icon: { Icon(.warning, 15) }.font(.system(size: 13)).foregroundStyle(Tint.red)
                        }
                        if !text.isEmpty {
                            let found = FindText.ranked(all, text, name: { $0.name }, also: { [$0.detail] + ($0.saved?.tags ?? []) })
                            if !found.isEmpty { section("Matches", nil, found, picked, used) }
                        } else {
                            if !recent.isEmpty { section("Recent", nil, Array(recent), picked, used, recent: true) }
                            ForEach(list.sections, id: \.title) { s in
                                section(s.title, "\(s.hosts.count) host\(s.hosts.count == 1 ? "" : "s")", s.hosts, picked, used)
                            }
                            if all.isEmpty {
                                Text("Your hosts show here: the servers of your tunnels, the ones in ~/.ssh/config, and the ones you add.")
                                    .font(.system(size: 13)).foregroundStyle(Tint.dim)
                            }
                        }
                    }
                    .padding(EdgeInsets(top: 16, leading: 24, bottom: 20, trailing: 20))
                }
                if hosts.draft != nil {
                    HostEditorPanel(host: Binding(get: { hosts.draft ?? SavedHost(host: "", user: "") }, set: { hosts.draft = $0 }),
                                    onConnect: { saved in
                                        if let h = model.hostList().all.first(where: { $0.saved?.id == saved.id }) { connect(h) }
                                    })
                        .frame(width: 420)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Tint.line))
                        .padding(EdgeInsets(top: 8, leading: 0, bottom: 12, trailing: 12))
                } else if let h = picked {
                    HostDetails(host: h, lastUsed: used[h.id]) { connect(h) }.id(h.id)
                }
            }
        }
        .onAppear { if hosts.draft == nil { typing = true } }
    }

    private func connect(_ h: HostList.Host) {
        hosts.cancel()
        model.open(h)
        nav.go(.session)
    }

    private func field(_ list: HostList) -> some View {
        HStack(spacing: 12) {
            Icon(.terminal, 20).foregroundStyle(Tint.blue)
            TextField("", text: $text, prompt: Text("Type a host, user@server or an ssh command").foregroundColor(Tint.dim))
                .textFieldStyle(.plain).font(.system(size: 16)).focused($typing)
                .accessibilityLabel("Host to connect to")
                .onSubmit { go(list) }
                .onChange(of: text) { problem = nil }
            Button("Connect") { go(list) }.buttonStyle(.pill(.primary, 34)).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.leading, 18).padding(.trailing, 10)
        .frame(height: 54)
        .background(Tint.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Tint.blue, lineWidth: 2))
    }

    private func go(_ list: HostList) {
        let what = ConnectText.resolve(text, in: list)
        if what == .unknown { problem = "That isn't one of your hosts, and it doesn't look like user@server or an ssh command."; return }
        text = ""
        HostActions.connect(what)
    }

    private func section(_ title: String, _ count: String?, _ list: [HostList.Host], _ picked: HostList.Host?, _ used: [String: Date],
                         recent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if let count { Text(count).font(.system(size: 12.5)).foregroundStyle(Tint.dim) }
            }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(list) { h in
                    HostCard(host: h, on: h.id == picked?.id,
                             tag: recent ? used[h.id].map { Wording.lastUsed($0, now: app.now) } ?? "" : TerminalWords.kind(h)) {
                        // One click: its details. Two: connect.
                        nav.host = h.id
                        if hosts.draft != nil { hosts.cancel() }
                    } connect: { connect(h) }
                }
            }
        }
    }
}

struct HostCard: View {
    let host: HostList.Host
    let on: Bool
    let tag: String
    let pick: () -> Void
    let connect: () -> Void
    @ObservedObject private var model = TerminalModel.shared

    var body: some View {
        let live = model.live(on: host.id)
        Button(action: pick) {
            HStack(spacing: 12) {
                Icon(.host, 18).foregroundStyle(Tint.blueText).frame(width: 34, height: 34)
                    .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Tint.text)
                    Text(host.detail).font(.system(size: 12)).foregroundStyle(Tint.dim)
                }
                Spacer(minLength: 4)
                if let live {
                    HStack(spacing: 5) {
                        Dot(on: live.phase == .connected, busy: live.phase == .connecting)
                        Text(live.phase == .connected ? "Open" : "Connecting")
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(live.phase == .connected ? Tint.green : Tint.amber).fixedSize()
                } else {
                    Text(tag).font(.system(size: 12)).foregroundStyle(Tint.dim).fixedSize()
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(minHeight: 60)
            .background(on ? Tint.selected : Tint.card, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(on ? Tint.blue : Tint.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded(connect))
        .help("Click for its details, double-click to connect")
        .accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu { HostActions(host: host) }
    }
}

/// Everything a host can do, for its right-click menu.
struct HostActions: View {
    let host: HostList.Host
    @ObservedObject private var hosts = HostsModel.shared

    var body: some View {
        Button("Connect") { TerminalModel.shared.open(host); MainNav.shared.go(.session) }
        Button("Open as a split") { TerminalModel.shared.open(host, split: true); MainNav.shared.go(.session) }
        Button("Files") { TerminalModel.shared.showFiles(host) }
        Divider()
        if let s = host.saved, let own = hosts.host(s.id) {
            Button("Edit host…") { Self.edit(host) }
            Button("Duplicate") { hosts.duplicate(own); MainNav.shared.go(.terminal) }
            if s.auth == .password { Button("Set up a key…") { hosts.keySetup = own } }
            Button("Delete", role: .destructive) { hosts.delete(own) }
        } else {
            Button("Save as a host…") { Self.edit(host) }
        }
    }

    /// The host's settings, beside the list. A host that isn't saved yet (a
    /// tunnel's server, ~/.ssh/config) opens as a new one, filled in.
    @MainActor static func edit(_ h: HostList.Host) {
        let hosts = HostsModel.shared
        if let s = h.saved, let own = hosts.host(s.id) {
            hosts.edit(own)
        } else {
            let t = h.server
            var s = SavedHost(label: h.name, host: t.host, port: t.port, user: t.user, group: t.group,
                              auth: t.agent != nil ? .agent : .key, identity: t.keyPath, agent: t.agent, jumps: t.jumpChain)
            if t.keyPath.hasSuffix("_sk") { s.auth = .securityKey }
            hosts.newHost(filled: s)
        }
        hosts.draftSource = h
        MainNav.shared.host = h.id
        MainNav.shared.go(.terminal)
        MainNav.shared.reveal()
    }

    /// What was typed in the Terminal page's field or ⌘K.
    @MainActor static func connect(_ what: ConnectText, split: Bool = false, files: Bool = false) {
        let hosts = HostsModel.shared
        switch what {
        case .host(let h):
            hosts.cancel()
            if files { TerminalModel.shared.showFiles(h); return }
            TerminalModel.shared.open(h, split: split)
            MainNav.shared.go(.session)
        case .new(let q):
            // First its identity, like any new server, then a key, a
            // password or an agent, picked in the host's settings.
            if HostKeys.knownFingerprints(host: q.host, port: q.port).isEmpty {
                AppModel.shared.show(.trust(TrustTarget(kind: .unknown, host: q.host, port: q.port, tunnelID: nil)))
            }
            MainNav.shared.go(.terminal)
            hosts.newHost(from: q)
        case .command(let s):
            if HostKeys.knownFingerprints(host: s.host, port: s.port).isEmpty, s.jumps.isEmpty {
                AppModel.shared.show(.trust(TrustTarget(kind: .unknown, host: s.host, port: s.port, tunnelID: nil)))
            }
            MainNav.shared.go(.terminal)
            hosts.newHost(filled: s)
        case .unknown:
            break
        }
    }
}

private struct HostDetails: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject private var model = TerminalModel.shared
    let host: HostList.Host
    let lastUsed: Date?
    let connect: () -> Void

    private var used: String {
        guard let d = lastUsed else { return "Not opened yet" }
        let w = Wording.lastUsed(d, now: app.now)
        return "Last opened " + (w == "Today" || w == "Yesterday" ? w.lowercased() : w)
    }

    var body: some View {
        let s = host.server
        let saved = host.saved
        let tunnels = app.tunnels.filter { !$0.isShare && $0.host == s.host && $0.port == s.port }
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Icon(.host, 20).foregroundStyle(Tint.blueText).frame(width: 40, height: 40)
                    .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(host.name).font(.system(size: 16, weight: .bold)).lineLimit(1)
                    Text(used).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                }
                Spacer(minLength: 0)
                IconMenu(glyph: .more, label: "More actions", size: 28) { HostActions(host: host) }
            }
            if let live = model.live(on: host.id) {
                Button { model.selected = live.id; MainNav.shared.go(.session) } label: { Tag("Go to its session", .terminal) }
                    .buttonStyle(.pill(.primary, 34, wide: true))
            } else {
                Button(action: connect) { Tag("Connect", .terminal) }.buttonStyle(.pill(.primary, 34, wide: true))
            }
            Rule()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Fact("Address", s.host + (s.port == 22 ? "" : ":\(String(s.port))"))
                        Fact("User", s.user)
                        Fact("Log in with", logIn)
                        if !s.jumpChain.isEmpty { Fact("Through", s.jumpChain.map(\.host).joined(separator: " → ")) }
                        if let p = saved?.proxy { Fact("Proxy", p.summary) }
                        Fact("Group", saved?.group ?? Tunnel.cleanGroup(s.group) ?? "None")
                        if let t = saved?.tags, !t.isEmpty { Fact("Tags", t.joined(separator: ", ")) }
                    }
                    Rule()
                    VStack(alignment: .leading, spacing: 4) {
                        Fact("On connect", saved?.startupSnippet.flatMap { id in model.snippets.first { $0.id == id } }.map { "Snippet: " + $0.name } ?? "Just the shell")
                        Fact("Session", session)
                        Fact("Theme", saved?.theme ?? model.themeName)
                        Fact("Tunnels", tunnels.isEmpty ? "None" : tunnels.map { t in t.name + (t.forwards.first.map { ", :\(String($0.listenPort))" } ?? "") }.joined(separator: "; "))
                    }
                }
            }
            .scrollIndicators(.never)
            HStack(spacing: 6) {
                Button { HostActions.edit(host) } label: { Tag(saved == nil ? "Save as a host" : "Edit host", .edit) }
                Button { model.showFiles(host) } label: { Tag("Files", .files) }
            }
            .buttonStyle(.pill())
        }
        .detailsPanel()
    }

    private var logIn: String {
        let kind = TerminalWords.kind(host)
        switch kind {
        case "Password": return "Password, in Keychain"
        case "Agent": return host.server.keyDescription
        default: return "\(kind), \(URL(fileURLWithPath: host.server.keyPath).lastPathComponent)"
        }
    }

    private var session: String {
        switch model.reattach(for: host) {
        case .off: return "New each time"
        case .tmux: return "Keep with tmux"
        case .zellij: return "Keep with zellij"
        }
    }
}

// MARK: - The terminal in a page

/// Shows a session's terminal. The terminal belongs to the session: leaving
/// the page only takes it off the screen.
struct TerminalPane: NSViewRepresentable {
    @ObservedObject var tab: TerminalTab
    let index: Int

    func makeNSView(context: Context) -> Holder { Holder() }

    func updateNSView(_ h: Holder, context: Context) {
        h.hold(tab.panes.indices.contains(index) ? tab.panes[index] : nil, focus: index == 0)
    }

    static func dismantleNSView(_ h: Holder, coordinator: ()) { h.letGo() }

    final class Holder: NSView {
        private weak var pane: NSView?

        func hold(_ v: NSView?, focus: Bool) {
            guard v !== pane || v?.superview !== self else { return }
            // Its terminal moved to another window while this one was going away.
            if v != nil, v === pane, window == nil { return }
            letGo()
            pane = v
            guard let v else { return }
            v.frame = bounds
            v.autoresizingMask = [.width, .height]
            addSubview(v)
            if focus {
                DispatchQueue.main.async { [weak self, weak v] in
                    guard let v, v.superview === self, !MainNav.shared.finding else { return }
                    v.window?.makeFirstResponder(v)
                }
            }
        }

        func letGo() { if let p = pane, p.superview === self { p.removeFromSuperview() } }

        override func resizeSubviews(withOldSize oldSize: NSSize) { pane?.frame = bounds }
    }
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
