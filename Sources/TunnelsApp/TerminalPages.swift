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
        if h.needsKey { return "No key" }
        if let a = h.saved?.auth { return a.title }
        return h.server.agent != nil ? "Agent" : h.server.keyPath.hasSuffix("_sk") ? "Security key" : "Key"
    }
}

// MARK: - A session

/// The sessions of one layout, under the name and the tools of the one that
/// has the keyboard.
struct LayoutPage: View {
    let layout: PaneLayout
    /// Shown in a window of its own.
    var alone = false
    @ObservedObject private var model = TerminalModel.shared

    var body: some View {
        if let tab = model.tab(layout.focus) { SessionPage(tab: tab, layout: layout, alone: alone) } else { Tint.window }
    }
}

private struct SessionPage: View {
    @ObservedObject var tab: TerminalTab
    let layout: PaneLayout
    let alone: Bool
    @ObservedObject private var model = TerminalModel.shared
    @ObservedObject private var nav = MainNav.shared

    /// In a narrow window the tools are icons from the start: beside a short
    /// name they could be left less than that, and pushed the page out of it.
    private var title: some View {
        ViewThatFits(in: .horizontal) {
            bar(words: true)
            bar(words: false)
        }
    }

    private func bar(words: Bool) -> some View {
        PageBar(tab.title, tab.hostname) {
            AskButton(tab: tab)
            if let v = tab.pane { JumpPill(tab: tab, marks: v.marks) }
            if layout.isSplit || model.together?.layout == layout.id { TogetherButton(layout: layout) }
            if words { tools } else { toolbar(words: false) }
            if alone {
                Button { model.bringBack(layout.id) } label: { Icon(.window, 16) }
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
            if model.ownWindows.contains(layout.id) && !alone {
                EmptyNote(glyph: .window, title: "\(tab.title) is in its own window", text: "Close that window, or bring it back, to see it here again.") {
                    Button("Bring it back") { model.bringBack(layout.id) }.buttonStyle(.pill(.primary, 32))
                    Button("Show its window") { model.raiseWindow(tab) }.buttonStyle(.pill(.soft, 32))
                }
            } else {
                if let t = model.together, t.layout == layout.id { TogetherBanner(together: t, focus: layout.focus) }
                SessionWithFiles(layout: layout)
                StatusStrip(tab: tab)
            }
        }
        .background(Tint.window)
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
            let open = model.filesOpen.contains(tab.id)
            ToolButton(glyph: .files, title: "Files", words: words, on: open,
                       help: open ? "Close Files (⌘4)" : "Browse, upload and edit files over this session's login (⌘4)") { model.toggleFiles(tab) }
                .disabled(!open && (tab.phase != .connected || tab.controlPath == nil))
            ToolButton(glyph: .ports, title: "Ports", words: words, help: "What's listening on this server, to use on this Mac") {
                if let t = tab.host.tunnel(in: AppModel.shared.tunnels) { AppModel.shared.show(.ports(t.id)) }
            }
            .disabled(tab.host.tunnel(in: AppModel.shared.tunnels) == nil)
            SnippetTool(tab: tab, words: words)
            ToolButton(glyph: .split, title: "Split", words: words,
                       help: layout.isFull ? "Four sessions fit in one view" : "Another session on this server beside this one, over the same login") {
                model.split(tab)
            }
            .disabled(tab.phase != .connected || layout.isFull)
            ToolButton(glyph: .search, title: "Find", words: words, help: "Search this terminal and its scrollback (⌘F)") { model.find(in: tab) }
        }
        .padding(2)
        .background(Tint.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Tint.edge))
        .fixedSize()
    }
}

/// "Type in several", and "Typing in 3" while it is on.
private struct TogetherButton: View {
    let layout: PaneLayout
    @ObservedObject private var model = TerminalModel.shared

    var body: some View {
        let on = model.together?.layout == layout.id ? model.together?.receiving.count : nil
        let words = on.map { "Typing in \($0)" } ?? "Type in several"
        Button { Asking.shared.together = .init(layout: layout.id, what: .choose) } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { Icon(.keyboard, 16); Text(words) }.fixedSize()
                Icon(.keyboard, 16)
            }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(on == nil ? Tint.text : Tint.amber)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(on == nil ? Tint.card : Tint.amberBack, in: Capsule())
            .overlay(Capsule().strokeBorder(on == nil ? Tint.edge : Tint.amber))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Type in several sessions of this view at once (⌥⌘I)")
        .accessibilityLabel(words)
        .accessibilityAddTraits(on == nil ? [] : .isSelected)
    }
}

private struct TogetherBanner: View {
    let together: TypeTogether
    let focus: UUID
    @ObservedObject private var model = TerminalModel.shared

    var body: some View {
        let names = (together.receiving.contains(focus) ? together.receiving : []).compactMap { model.tab($0)?.title }
        HStack(spacing: 10) {
            Icon(.keyboard, 18)
            Text(Wording.typingBanner(here: model.tab(focus)?.title ?? "", receiving: names)).font(.system(size: 13, weight: .semibold))
                .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            Text("⌥⌘I").font(.system(size: 12, weight: .medium)).accessibilityHidden(true)
            Button("Stop") { model.stopTyping() }.buttonStyle(.pill(.soft, 28)).help("Stop typing in several sessions (⌥⌘I)")
        }
        .foregroundStyle(Tint.amber)
        .padding(EdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 8))
        .background(Tint.amberBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(EdgeInsets(top: 10, leading: 10, bottom: 0, trailing: 10))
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
struct PortOffer: View {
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
                    .foregroundStyle(Tint.text)
                    // The terminal behind it would show through.
                    .presentationBackground(Tint.card)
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
        Button("Split") { model.split(tab) }.disabled(tab.phase != .connected || !model.hasRoom(beside: tab))
        let others = model.tabs.filter { $0 !== tab && model.layout(with: $0)?.contains(tab.id) == false && model.hasRoom(beside: $0) }
        if !others.isEmpty {
            Menu("Show beside") {
                ForEach(others) { o in
                    Button(others.filter { $0.title == o.title }.count > 1 && !o.subtitle.isEmpty ? "\(o.title) (\(o.subtitle))" : o.title) {
                        model.show(tab, beside: o)
                        if model.isInOwnWindow(o) { model.raiseWindow(o) } else { MainNav.shared.go(.session) }
                    }
                }
            }
        }
        if model.layout(with: tab)?.isSplit == true { Button("Take out of the split") { model.takeOut(tab) } }
        Button("Files") { model.openFiles(tab) }.disabled(tab.phase != .connected || tab.controlPath == nil)
        EditorButtons(host: tab.host)
        if model.isInOwnWindow(tab) {
            Button("Move back into the main window") { model.bringBack(tab) }
        } else {
            Button("Move to its own window") { model.moveToOwnWindow(tab) }
        }
        Button("Edit host…") { HostActions.edit(tab.host) }
        MarkButtons(host: tab.host)
        Divider()
        if !tab.isLive { Button("Reconnect") { model.reconnect(tab, byHand: true) } }
        Button(tab.isLive ? "Disconnect and close" : "Close") { model.askToClose([tab]) }
        CloseAllButton(tabs: model.layout(with: tab)?.sessions.compactMap { model.tab($0) } ?? [tab])
    }
}

/// "Close all of “Home lab”…", for a view of several or a workspace.
struct CloseAllButton: View {
    let tabs: [TerminalTab]
    var body: some View {
        if let w = WorkspacesModel.shared.workspace(of: tabs) {
            Button("Close all of \u{201C}\(w.name)\u{201D}") { WorkspacesModel.shared.closeAll(tabs) }
        } else if tabs.count > 1 {
            Button("Close all \(tabs.count)") { WorkspacesModel.shared.closeAll(tabs) }
        }
    }
}

/// A window of its own for a session, and those it is split with there.
@MainActor
final class SessionWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let layout: UUID

    init(layout: UUID, title: String) {
        self.layout = layout
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 620, height: 360)
        window.contentView = NSHostingView(rootView: SessionWindowView(id: layout) { [weak self] in self?.window.title = $0 }
            .environmentObject(AppModel.shared))
        window.delegate = self
        window.center()
    }

    var isKey: Bool { window.isKeyWindow }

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

    func windowWillClose(_ notification: Notification) { TerminalModel.shared.bringBack(layout) }
}

private struct SessionWindowView: View {
    let id: UUID
    let named: (String) -> Void
    @ObservedObject private var model = TerminalModel.shared
    var body: some View {
        let layout = model.layout(id)
        Group {
            if let layout { LayoutPage(layout: layout, alone: true).environment(\.holdsWindowButtons, true) } else { Tint.window }
        }
        .overlay(alignment: .bottom) { ToastView() }
        .modifier(TogetherSheet(window: id))
        .foregroundStyle(Tint.text)
        .tint(Tint.blue)
        .ignoresSafeArea()
        .background(WindowSetup().frame(width: 0, height: 0))
        .onChange(of: layout.flatMap { model.tab($0.focus)?.title }) { _, t in if let t { named(t) } }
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

    /// The hidden hosts are unfolded, until you leave the page.
    @State private var showsHidden = false

    var body: some View {
        let everything = model.hostList()
        let list = everything.hiding(hosts.hidden).shown
        let recent = model.recentIDs()
        let dates = model.lastUsed()
        // A last use from before times were kept has no day.
        let used = { (h: HostList.Host) in dates[h.id].map { Wording.lastUsed($0, now: app.now) } ?? (recent.contains(h.id) ? "Earlier" : "Never") }
        let filter = hosts.filter.kept(in: everything)
        let shown = list.filtered(by: filter)
        let away = everything.filtered(by: filter).hiding(hosts.hidden).hidden
        // Hidden hosts are still found by typing their name.
        let found = typed.isEmpty ? nil : everything.filtered(by: filter).find(typed)
        let lines = visible(shown, away, found, filter)
        let several = lines.filter { hosts.selection.contains($0.id) }
        let picked = pick(lines, shown, recent)
        VStack(spacing: 0) {
            PageBar("Terminal", subtitle(several.count, filter.isOn ? shown.all.count : nil, list.all.count)) {
                Button { hosts.newHost() } label: { Tag("New host", .plus) }.buttonStyle(.pill(.soft, 32))
                    .help("New host: its login, jump hosts, proxy and more")
            }
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    field(everything, list, filter, shown.all.count)
                    if let p = problem {
                        Label { Text(p) } icon: { Icon(.warning, 15) }.font(.system(size: 13)).foregroundStyle(Tint.red)
                    }
                    if everything.all.isEmpty {
                        Text("Your hosts show here: the servers of your tunnels, the ones in ~/.ssh/config, and the ones you add.")
                            .font(.system(size: 13)).foregroundStyle(Tint.dim)
                        Spacer(minLength: 0)
                    } else {
                        GeometryReader { g in
                            table(HostColumns(width: g.size.width), Lines(list: shown, hidden: away, found: found, all: lines, several: several, picked: picked, filter: filter, used: used))
                        }
                    }
                }
                .padding(EdgeInsets(top: 8, leading: 20, bottom: 0, trailing: 14))
                if hosts.draft != nil {
                    HostEditorPanel(host: Binding(get: { hosts.draft ?? SavedHost(host: "", user: "") }, set: { hosts.draft = $0 }),
                                    onConnect: { saved in
                                        if let h = model.hostList().all.first(where: { $0.saved?.id == saved.id }) { connect(h) }
                                    })
                        .frame(width: 420)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Tint.line))
                        .padding(EdgeInsets(top: 8, leading: 0, bottom: 12, trailing: 12))
                } else if several.count > 1 {
                    HostsDetails(list: several)
                } else if let h = picked {
                    // Not by its id, which changes when picking a theme saves it.
                    HostDetails(host: h, lastUsed: dates[h.id]) { connect(h) }.id(h.name + " " + h.server.user + "@" + h.server.host + ":\(h.server.port)")
                }
            }
        }
        .onAppear { if hosts.draft == nil { typing = true } }
    }

    private var typed: String { text.trimmingCharacters(in: .whitespaces) }

    private func subtitle(_ several: Int, _ shown: Int?, _ all: Int) -> String {
        if several > 1 { return "\(several) of \(all) selected" }
        if let shown { return "\(shown) of \(all) host\(all == 1 ? "" : "s")" }
        return (model.liveCount > 0 ? "\(model.liveCount) open, " : "") + "\(all) host\(all == 1 ? "" : "s")"
    }

    /// Every host with a line on the page now, from the top.
    private func visible(_ shown: HostList, _ hidden: [HostList.Host], _ found: [HostList.Host]?, _ filter: HostFilter) -> [HostList.Host] {
        if let found { return found }
        return shown.sections.filter { filter.isOn || !hosts.folded.contains($0.title.lowercased()) }.flatMap(\.hosts) + (showsHidden ? hidden : [])
    }

    /// The host whose details show: the one you clicked, else the best match
    /// for what is typed, else the one used last.
    private func pick(_ lines: [HostList.Host], _ shown: HostList, _ recent: [String]) -> HostList.Host? {
        let clicked = { (h: HostList.Host) in h.id == nav.host }
        if let h = lines.first(where: clicked) ?? (typed.isEmpty ? shown.all.first(where: clicked) : nil) { return h }
        if !typed.isEmpty { return lines.first }
        let all = shown.all
        return recent.lazy.compactMap { id in all.first { $0.id == id } }.first ?? all.first
    }

    /// One click: its details. With ⌘ or ⇧: several, to set their group or
    /// tags together.
    private func click(_ h: HostList.Host, _ lines: Lines) {
        if hosts.draft != nil { hosts.cancel() }
        let keys = NSEvent.modifierFlags
        let from = lines.several.count > 1 ? lines.several.map(\.id) : [lines.picked?.id].compactMap { $0 }
        if keys.contains(.command) {
            var now = Set(from)
            if now.remove(h.id) == nil { now.insert(h.id) }
            if now.count > 1 {
                hosts.selection = now
            } else {
                hosts.selection = []
                nav.host = now.first ?? h.id
            }
        } else if keys.contains(.shift), let a = lines.all.firstIndex(where: { $0.id == lines.picked?.id }), let b = lines.all.firstIndex(where: { $0.id == h.id }), a != b {
            hosts.selection = Set(lines.all[min(a, b)...max(a, b)].map(\.id))
        } else {
            hosts.selection = []
            nav.host = h.id
        }
    }

    private func connect(_ h: HostList.Host) {
        hosts.cancel()
        model.open(h)
        nav.go(.session)
    }

    private func field(_ everything: HostList, _ list: HostList, _ filter: HostFilter, _ matching: Int) -> some View {
        HStack(spacing: 10) {
            Icon(.search, 16).foregroundStyle(Tint.dim)
            // Beside a host's settings there is only room for their number.
            FilterTokens(list: everything, filter: filter, limit: hosts.draft == nil ? 2 : 0)
            TextField("", text: $text, prompt: Text(filter.isOn ? "Find in these hosts" : "Find a host, or type user@server or an ssh command").foregroundColor(Tint.dim))
                .textFieldStyle(.plain).font(.system(size: 13.5)).focused($typing)
                .accessibilityLabel("Host to find or connect to")
                .onSubmit { go(everything, filter) }
                .onChange(of: text) { problem = nil }
            Button { go(everything, filter) } label: { Key("↵ Connect") }.buttonStyle(.plain)
                .disabled(typed.isEmpty)
                .accessibilityLabel("Connect")
            HostFilterButton(list: list, filter: filter, matching: matching)
        }
        .padding(.leading, 14).padding(.trailing, 6)
        .frame(height: 40)
        .background(Tint.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Tint.edge))
    }

    private func go(_ list: HostList, _ filter: HostFilter) {
        let shown = list.filtered(by: filter).find(typed)
        let what = ConnectText.resolve(text, in: list, shown: shown)
        if what == .unknown, filter.isOn, !typed.isEmpty, shown.isEmpty, !list.find(typed).isEmpty {
            problem = "No host in this filter matches. Clear the filter to look in all of them."
            return
        }
        if what == .unknown { problem = "That isn't one of your hosts, and it doesn't look like user@server or an ssh command."; return }
        text = ""
        HostActions.connect(what)
    }

    // MARK: The list

    /// What the list shows.
    private struct Lines {
        let list: HostList
        let hidden: [HostList.Host]
        /// The matches, while something is typed.
        let found: [HostList.Host]?
        /// Every host with a line, from the top.
        let all: [HostList.Host]
        let several: [HostList.Host]
        let picked: HostList.Host?
        let filter: HostFilter
        let used: (HostList.Host) -> String
    }

    private func table(_ columns: HostColumns, _ l: Lines) -> some View {
        VStack(spacing: 0) {
            HostCells(columns: columns) { EmptyView() } name: { Text("Name") } address: { Text(columns.address >= 120 ? "Address and tags" : "Address") } login: { Text("Log in with") }
                used: { Text("Last used") } buttons: { EmptyView() }
                .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tint.dim)
                .frame(height: 28)
                .accessibilityHidden(true)
            Rule()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let found = l.found {
                        if found.isEmpty { nothing(l.filter.isOn ? "No host in this filter matches." : "No host matches. Press ↵ to connect to what you typed.", l.filter) }
                        rows(found, columns, l).padding(.top, 4)
                    } else {
                        if l.filter.isOn, l.list.sections.isEmpty, l.hidden.isEmpty { nothing("No host has all of this.", l.filter) }
                        ForEach(l.list.sections, id: \.title) { s in
                            // A filter shows all it finds.
                            let folded = !l.filter.isOn && hosts.folded.contains(s.title.lowercased())
                            header(s.title, s.hosts.count, folded) { hosts.toggleFolded(s.title) }.allowsHitTesting(!l.filter.isOn)
                            if !folded { rows(s.hosts, columns, l) }
                        }
                        if !l.hidden.isEmpty {
                            header("Hidden", l.hidden.count, !showsHidden) { showsHidden.toggle() }
                            if showsHidden { rows(l.hidden, columns, l) }
                        }
                    }
                }
                .padding(.bottom, 16)
            }
        }
    }

    private func nothing(_ words: String, _ filter: HostFilter) -> some View {
        HStack(spacing: 6) {
            Text(words).font(.system(size: 13)).foregroundStyle(Tint.dim)
            if filter.isOn { LinkButton("Clear the filter") { hosts.filter = HostFilter() } }
        }
        .padding(.horizontal, 10).padding(.top, 14)
    }

    private func header(_ title: String, _ count: Int, _ folded: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Icon(folded ? .right : .down, 13).foregroundStyle(Tint.dim)
                Text(title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Tint.text).lineLimit(1)
                Text("\(count)").font(.system(size: 12)).foregroundStyle(Tint.dim)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
        .help(folded ? "Show these hosts" : "Fold the group")
        .accessibilityLabel("\(title), \(count) host\(count == 1 ? "" : "s"), \(folded ? "folded" : "shown")")
        .accessibilityAddTraits(.isHeader)
    }

    private func rows(_ list: [HostList.Host], _ columns: HostColumns, _ l: Lines) -> some View {
        let several = l.several.count > 1
        return ForEach(list) { h in
            let on = several ? l.several.contains { $0.id == h.id } : h.id == l.picked?.id
            HostRow(host: h, on: on, with: several && on ? l.several : [], columns: columns, used: l.used(h)) { click(h, l) } connect: {
                // A second ⌘-click isn't a double-click.
                if NSEvent.modifierFlags.isDisjoint(with: [.command, .shift]) { connect(h) }
            }
        }
    }
}

/// The widths of the host list's columns. In a narrow window, or beside a
/// host's settings, the login goes first, then the last use.
struct HostColumns: Equatable {
    static let edge: CGFloat = 10, gap: CGFloat = 12, dot: CGFloat = 10, buttons: CGFloat = 56
    let name: CGFloat, address: CGFloat
    let login: CGFloat?, used: CGFloat?

    init(width: CGFloat) {
        login = width >= 580 ? 88 : nil
        used = width >= 400 ? 78 : nil
        let others = [Self.dot, login, used, Self.buttons].compactMap { $0 }
        let left = max(120, width - 2 * Self.edge - others.reduce(0, +) - Self.gap * CGFloat(others.count + 1))
        name = min(max((left * 0.4).rounded(), 60), 220)
        address = left - name
    }
}

/// One line of the host list, or its headings.
private struct HostCells<D: View, N: View, A: View, L: View, U: View, B: View>: View {
    let columns: HostColumns
    @ViewBuilder let dot: D
    @ViewBuilder let name: N
    @ViewBuilder let address: A
    @ViewBuilder let login: L
    @ViewBuilder let used: U
    @ViewBuilder let buttons: B

    var body: some View {
        HStack(spacing: HostColumns.gap) {
            ZStack { dot }.frame(width: HostColumns.dot)
            ZStack { name }.frame(width: columns.name, alignment: .leading)
            ZStack { address }.frame(width: columns.address, alignment: .leading)
            if let w = columns.login { ZStack { login }.frame(width: w, alignment: .leading) }
            if let w = columns.used { ZStack { used }.frame(width: w, alignment: .leading) }
            HStack(spacing: 4) { buttons }.frame(width: HostColumns.buttons, alignment: .trailing)
        }
        .lineLimit(1)
        .padding(.horizontal, HostColumns.edge)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct HostRow: View {
    let host: HostList.Host
    let on: Bool
    /// The hosts picked together with it, itself too; else none.
    let with: [HostList.Host]
    let columns: HostColumns
    let used: String
    let pick: () -> Void
    let connect: () -> Void
    @ObservedObject private var model = TerminalModel.shared
    @State private var over = false

    var body: some View {
        let live = model.live(on: host.id)
        let state = live.map { $0.phase == .connected ? "Open" : "Connecting" }
        ZStack(alignment: .trailing) {
            Button(action: pick) {
                HostCells(columns: columns) {
                    if let live { Dot(on: live.phase == .connected, busy: live.phase == .connecting) }
                } name: {
                    Text(host.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.text)
                } address: {
                    AddressAndTags(host: host, width: columns.address, part: .address)
                } login: {
                    Text(TerminalWords.kind(host))
                } used: {
                    if let live, let state {
                        Text(state).fontWeight(.medium).foregroundStyle(live.phase == .connected ? Tint.green : Tint.amber)
                    } else {
                        Text(used)
                    }
                } buttons: { EmptyView() }
                .font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture(count: 2).onEnded(connect))
            .help("\(host.name), \(host.detail)\nClick for its details, ⌘-click to pick several, double-click to connect")
            .accessibilityLabel(([host.name, host.address, TerminalWords.kind(host), state ?? "last used: " + used]
                                + (host.tags.isEmpty ? [] : ["tags: " + host.tags.joined(separator: ", ")])).joined(separator: ", "))
            .accessibilityAddTraits(on ? .isSelected : [])
            if !host.tags.isEmpty {
                // The tags are buttons of their own, so they lie on the line.
                HostCells(columns: columns) { EmptyView() } name: { EmptyView() } address: {
                    AddressAndTags(host: host, width: columns.address, part: .tags)
                } login: { EmptyView() } used: { EmptyView() } buttons: { EmptyView() }
                    .font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            HStack(spacing: 4) {
                Button { HostActions.edit(host) } label: { Icon(.edit, 14) }.buttonStyle(.round(on ? .soft : .ghost, 26))
                    .help("Edit \(host.name)").accessibilityLabel("Edit \(host.name)")
                Button { if let live { model.selected = live.id; MainNav.shared.go(.session) } else { connect() } } label: { Icon(.terminal, 14) }
                    .buttonStyle(.round(on ? .primary : .ghost, 26))
                    .help(live == nil ? "Connect to \(host.name)" : "Go to its session")
                    .accessibilityLabel(live == nil ? "Connect to \(host.name)" : "Go to the session on \(host.name)")
            }
            .padding(.trailing, HostColumns.edge)
        }
        .background(on ? Tint.selected : Tint.text.opacity(over ? 0.05 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { over = $0 }
        .contextMenu {
            if with.count > 1 { HostsActions(list: with) } else { HostActions(host: host) }
        }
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
        EditorButtons(host: host)
        if ProxmoxServer.start(from: host) != nil {
            Button("Add as Proxmox or ESXi…") { MainNav.shared.go(.health); MainNav.shared.reveal(); ProxmoxModel.shared.adding = .init(from: host) }
        }
        Divider()
        Button("Edit host…") { Self.edit(host) }
        if let s = host.saved, let own = hosts.host(s.id) {
            Button("Duplicate") { hosts.duplicate(own); MainNav.shared.go(.terminal) }
            if s.auth == .password { Button("Set up a key…") { hosts.keySetup = own } }
        }
        HostLabelMenus(list: [host])
        MarkButtons(host: host)
        MonitorButtons(list: [host])
        Divider()
        if hosts.hidden.contains(host.id) {
            Button("Show in the list again") { hosts.setHidden(false, host) }
        } else {
            Button("Hide from this list") { hosts.setHidden(true, host) }
        }
        Button("Delete…", role: .destructive) { hosts.askToDelete([host]) }
    }

    /// The host's settings, beside the list. For a host that isn't saved yet
    /// (a tunnel's server, ~/.ssh/config) saving them keeps it in Tunnels.
    @MainActor static func edit(_ h: HostList.Host) {
        let hosts = HostsModel.shared
        if let s = h.saved, let own = hosts.host(s.id) {
            hosts.edit(own)
            // Saved by getting a group, a tag or a theme, before it had a key.
            if h.needsKey { hosts.draft?.identity = hosts.firstKey }
        } else {
            var s = h.editable
            // ~/.ssh/config may name no key: start with the one a new host
            // gets, shown in the settings to change before saving.
            if h.needsKey { s.identity = hosts.firstKey }
            hosts.newHost(filled: s)
        }
        hosts.draftSource = h
        hosts.selection = []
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
            VStack(alignment: .leading, spacing: 2) {
                Text(host.name).font(.system(size: 17, weight: .bold)).lineLimit(1).truncationMode(.middle).help(host.name)
                Text(used).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
            }
            if let live = model.live(on: host.id) {
                Button { model.selected = live.id; MainNav.shared.go(.session) } label: { Tag("Go to its session", .terminal) }
                    .buttonStyle(.pill(.primary, 34, wide: true))
            } else {
                Button(action: connect) { Tag("Connect", .terminal) }.buttonStyle(.pill(.primary, 34, wide: true))
            }
            HStack(spacing: 6) {
                Button { HostActions.edit(host) } label: { Tag("Edit", .edit) }
                Button { model.showFiles(host) } label: { Tag("Files", .files) }
                Button { HostsModel.shared.askToDelete([host]) } label: { Icon(.trash, 15) }.buttonStyle(.round(.soft, 32))
                    .help("Delete \(host.name)").accessibilityLabel("Delete \(host.name)")
                IconMenu(glyph: .more, label: "More actions", kind: .soft, size: 32) { HostActions(host: host) }
            }
            .buttonStyle(.pill(.soft, 32, wide: true))
            MonitorLine(host: host)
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
                        if let o = host.origin { Fact("From", o) }
                        if !host.tags.isEmpty {
                            if TagFit.count(host.tags, address: "", width: 172) == host.tags.count {
                                HStack(spacing: 5) {
                                    Text("Tags").font(.system(size: 12.5)).foregroundStyle(Tint.dim).frame(width: 92, alignment: .leading).padding(.trailing, 3)
                                    ForEach(host.tags, id: \.self) { HostTag(name: $0) }
                                }
                                .frame(minHeight: 24)
                            } else {
                                Fact("Tags", host.tags.joined(separator: ", "), lines: 3)
                            }
                        }
                        ForEach(host.also, id: \.self) { Fact("Also", $0, lines: 3) }
                    }
                    Rule()
                    VStack(alignment: .leading, spacing: 4) {
                        Fact("On connect", saved?.startupSnippet.flatMap { id in model.snippets.first { $0.id == id } }.map { "Snippet: " + $0.name } ?? "Just the shell")
                        Fact("Session", session)
                        HostThemeRow(host: host)
                        Fact("Tunnels", tunnels.isEmpty ? "None" : tunnels.map { t in t.name + (t.forwards.first.map { ", :\(String($0.listenPort))" } ?? "") }.joined(separator: "; "))
                    }
                }
            }
            .scrollIndicators(.never)
        }
        .detailsPanel()
    }

    private var logIn: String {
        let kind = TerminalWords.kind(host)
        switch kind {
        case "No key": return "No key chosen yet"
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
    /// It has the keyboard, among those shown with it.
    let focused: Bool

    func makeNSView(context: Context) -> Holder { Holder() }

    func updateNSView(_ h: Holder, context: Context) {
        h.tab = tab
        h.hold(tab.pane)
        h.focus(focused)
    }

    static func dismantleNSView(_ h: Holder, coordinator: ()) { h.letGo() }

    final class Holder: NSView {
        weak var tab: TerminalTab?
        private weak var pane: NSView?
        private var focused = false
        private var watching: NSKeyValueObservation?
        /// Just put on the screen, not picked by the person.
        private var isComing = true

        func hold(_ v: NSView?) {
            guard v !== pane || v?.superview !== self else { return }
            // Its terminal moved to another window while this one was going away.
            if v != nil, v === pane, window == nil || v?.superview is Holder { return }
            letGo()
            pane = v
            focused = false
            guard let v else { return }
            v.frame = bounds
            v.autoresizingMask = [.width, .height]
            addSubview(v)
            lookedAt()
        }

        /// Takes the keyboard when its session gets it.
        func focus(_ on: Bool) {
            defer { focused = on }
            if on, !focused { takeKeyboard() }
        }

        /// Its session is on the screen now.
        private func lookedAt() { DispatchQueue.main.async { MainActor.assumeIsolated { TerminalModel.shared.lookedAt() } } }

        private func takeKeyboard() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let v = self.pane, v.superview === self, self.focused, !self.hasKeyboard, !MainNav.shared.finding else { return }
                // It was in "Ask" when the person left.
                if self.isComing, let tab = self.tab, AIModel.shared.takesKeyboard(tab) { return }
                v.window?.makeFirstResponder(v)
            }
        }

        private var hasKeyboard: Bool {
            guard let pane, let r = window?.firstResponder as? NSView else { return false }
            return r.isDescendant(of: pane)
        }

        /// A click in the terminal, or the keyboard, moved the focus here.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Moving to another place in the view takes the keyboard away.
            isComing = true
            if window != nil, focused { takeKeyboard() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in MainActor.assumeIsolated { self?.isComing = false } }
            lookedAt()
            watching = window?.observe(\.firstResponder) { [weak self] _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.hasKeyboard, let tab = self.tab else { return }
                        AIModel.shared.hasKeyboard(tab, terminal: true)
                        guard !self.focused else { return }
                        TerminalModel.shared.focus(tab)
                    }
                }
            }
        }

        func letGo() { if let p = pane, p.superview === self { p.removeFromSuperview() } }

        override func resizeSubviews(withOldSize oldSize: NSSize) { pane?.frame = bounds }
    }
}
