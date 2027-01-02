import AppKit
import SwiftUI
import TunnelsCore

// The app's window: a sidebar with Tunnels, Terminal (and its open
// sessions), Shared links and the library, one page beside it, and
// Settings in the same place.

/// Where the window is.
@MainActor
final class MainNav: ObservableObject {
    static let shared = MainNav()

    enum Place: Hashable {
        case tunnels
        /// Terminal's start page: pick a host.
        case terminal
        /// The session picked in the sidebar (`TerminalModel.selected`).
        case session
        /// Computers used from here, and those that use this Mac.
        case connect
        /// SASE tenants, read through their MCP.
        case sase
        case shares, keys, snippets, servers
        /// How the servers are.
        case health
        case workspaces
        /// One command on several servers, under Snippets.
        case runMany
        /// An old key replaced on every server, under Keys.
        case keyReplace
        case settings(SettingsPage)
    }

    @Published private(set) var place: Place = .tunnels
    /// ⌘K is open.
    @Published var finding = false
    /// Counts ⌘F on a page with its own search field.
    @Published var searches = 0
    /// The tunnel, the share and the host whose details are shown.
    @Published var tunnel: UUID?
    @Published var share: UUID?
    @Published var host: String?
    @Published var server: ServerKey?
    @Published var workspace: UUID?
    @AppStorage("sidebarHidden") var sidebarHidden = false
    /// As the person dragged it; `SidebarWidth.fitted` says what fits.
    @AppStorage("sidebarWidth") var sidebarWidth = SidebarWidth.usual
    private var beforeSettings: Place = .tunnels

    var inSettings: Bool { if case .settings = place { return true }; return false }

    /// Picks it on the Servers page: a server, or something in a Proxmox.
    func show(server k: ServerKey) {
        if !ProxmoxModel.shared.pick(k) { server = k; ProxmoxModel.shared.picked = nil }
        // Not hidden by what was typed before.
        HealthModel.shared.filter = ServerFilter()
        HealthModel.shared.box = nil
        HealthModel.shared.reveal = k
    }

    func go(_ p: Place) {
        if !inSettings { beforeSettings = place }
        place = p
        finding = false
    }

    /// The main window is on screen, at least a part of it.
    static var isOnScreen: Bool {
        NSApp.windows.contains { $0.identifier?.rawValue.hasPrefix("main") == true && $0.isVisible && $0.occlusionState.contains(.visible) }
    }

    /// Opens the window, or brings it to the front.
    func reveal() { AppModel.shared.show(.main(nil)) }

    func leaveSettings() { place = beforeSettings }

    /// The page a session closed from: the start page when it was the last.
    func sessionClosed() { if place == .session, TerminalModel.shared.current == nil { place = .terminal } }
}

struct MainWindow: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var nav = MainNav.shared
    @ObservedObject private var hosts = HostsModel.shared
    @ObservedObject private var terminal = TerminalModel.shared
    @ObservedObject private var asking = Asking.shared

    var body: some View {
        GeometryReader { window in
            let width = SidebarWidth.fitted(nav.sidebarWidth, window: window.size.width)
            HStack(spacing: 0) {
                if case .settings(let page) = nav.place {
                    SettingsSidebar(page: page)
                } else if !nav.sidebarHidden {
                    Sidebar(width: width)
                }
                page.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .overlay(alignment: .topLeading) {
                if !nav.sidebarHidden && !nav.inSettings {
                    SidebarEdge(width: width, window: window.size.width)
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if nav.sidebarHidden && !nav.inSettings {
                SidebarButton(label: "Show sidebar").padding(.leading, 82).padding(.top, 14)
            }
        }
        .overlay { if nav.finding { FindOverlay() } }
        .overlay(alignment: .bottom) { ToastView() }
        .foregroundStyle(Tint.text)
        .background(Tint.window)
        .tint(Tint.blue)
        .ignoresSafeArea()
        .frame(minWidth: 1060, minHeight: 620)
        .background(WindowSetup().frame(width: 0, height: 0))
        .sheet(item: $asking.ask) { AskSheet(ask: $0) }
        .modifier(TogetherSheet(window: nil))
        .modifier(WaysSheetHost())
        .modifier(WorkspaceSheets())
        .modifier(SetupSheets())
        .sheet(item: $hosts.keySetup) { h in KeySetupView(host: h) }
        .onChange(of: terminal.selected) { _, _ in nav.sessionClosed() }
    }

    @ViewBuilder private var page: some View {
        switch nav.place {
        case .tunnels: TunnelsPage()
        case .terminal: TerminalStartPage()
        case .session:
            if let tab = terminal.current, let l = terminal.layout(with: tab) { LayoutPage(layout: l).id(l.id) } else { TerminalStartPage() }
        case .connect: ConnectPage()
        case .sase: SASEPage()
        case .shares: SharesPage()
        case .keys: KeychainPage()
        case .snippets: SnippetsPage()
        case .servers: KnownHostsPage()
        case .health: ServersPage()
        case .workspaces: WorkspacesPage()
        case .runMany: RunManyPage()
        case .keyReplace: KeyReplacePage()
        case .settings(let p): SettingsContent(page: p)
        }
    }
}

/// A short confirmation at the bottom ("Copied localhost:5432").
struct ToastView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let t = model.toast {
                Text(t).font(.system(size: 13, weight: .medium)).foregroundStyle(Tint.window)
                    .lineLimit(2)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .background(Tint.text, in: Capsule())
                    .padding(.horizontal, 16).padding(.bottom, 20)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: model.toast)
    }
}

// MARK: - Sidebar

private struct SidebarButton: View {
    let label: String
    var body: some View {
        Button { MainNav.shared.sidebarHidden.toggle() } label: { Icon(.sidebar, 15) }
            .buttonStyle(.round(.ghost, 28))
            .help(label + " (⌃⌘S)")
            .accessibilityLabel(label)
    }
}

/// One line of the sidebar.
struct NavRow: View {
    let glyph: Glyph
    let title: String
    var hint = ""
    var bad = false
    var on = false
    var color = Tint.blue
    let action: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Icon(glyph, 17).foregroundStyle(color)
                Text(title).font(.system(size: 13.5, weight: on ? .semibold : .medium)).foregroundStyle(Tint.text)
                Spacer(minLength: 4)
                Text(hint).font(.system(size: 12)).foregroundStyle(bad ? Tint.red : on ? Tint.blueText : Tint.dim).monospacedDigit()
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background(on ? Tint.selected : over ? Tint.text.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct Sidebar: View {
    let width: Double
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var nav = MainNav.shared
    @ObservedObject private var terminal = TerminalModel.shared
    @ObservedObject private var incoming = IncomingModel.shared
    @ObservedObject private var outgoing = OutgoingModel.shared
    @ObservedObject private var networks = NetworksModel.shared
    @ObservedObject private var sase = SASEModel.shared
    @ObservedObject private var updates = Updates.shared
    @ObservedObject private var health = HealthModel.shared
    @ObservedObject private var proxmox = ProxmoxModel.shared
    @ObservedObject private var workspaces = WorkspacesModel.shared
    @ObservedObject private var keyServers = KeyServersModel.shared

    var body: some View {
        let links = model.tunnels.filter(\.isShare)
        let live = links.filter { model.state($0.id).isUp }.count
        let open = terminal.liveCount
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                SidebarButton(label: "Hide sidebar")
            }
            .padding(.trailing, 2).frame(height: 53)
            .background(WindowDrag())
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    row(.tunnel, "Tunnels", model.upLine, .tunnels)
                    row(.host, "Servers", health.sidebarHint, .health)
                    row(.workspace, "Workspaces", workspaces.book.list.isEmpty ? "" : "\(workspaces.book.list.count)", .workspaces)
                    row(.terminal, "Terminal", open == 0 ? "" : "\(open) open", .terminal)
                    if !terminal.tabs.isEmpty {
                        SessionList().padding(.leading, 14)
                    }
                    row(.laptop, "Connect", connectHint, .connect)
                    row(.sase, "SASE", sase.hint, .sase, bad: sase.hintIsBad)
                    row(.share, "Shared links", live == 0 ? "" : "\(live) live", .shares)
                    Text("Library").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tint.dim)
                        .padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                    row(.key, "Keys", keyServers.withPassword.isEmpty ? "" : "\(keyServers.withPassword.count) to move", .keys, Tint.dim)
                        .onAppear { keyServers.look() }
                    row(.snippets, "Snippets", terminal.snippets.isEmpty ? "" : "\(terminal.snippets.count)", .snippets, Tint.dim)
                    row(.shield, "Known servers", "", .servers, Tint.dim)
                }
            }
            .scrollIndicators(.never)
            if let a = updates.card { UpdateCard(version: a.version).padding(.bottom, 10) }
            Rule().padding(.bottom, 8)
            NavRow(glyph: .gear, title: "Settings", hint: "⌘,", color: Tint.dim) { nav.go(.settings(.general)) }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .frame(width: width)
        .background(Tint.side)
        .overlay(alignment: .trailing) { Tint.line.frame(width: 1) }
    }

    /// What is connected, or what stands in the way. Waiting for others to
    /// connect is not a connection, so it says nothing.
    private var connectHint: String {
        let n = incoming.now
        if outgoing.macs.contains(where: { $0.state == "failed" }) { return "Stopped" }
        if networks.list.contains(where: { $0.state == "failed" }) { return "Needs you" }
        if n.on, case .failed = n.receiver { return "Stopped" }
        // Computers that may connect can't right now, such as when this Mac's address changed.
        if n.on, !n.computers.isEmpty, case .waiting = n.receiver { return "Waiting" }
        return Wording.connected(networks: networks.list.filter { $0.state == "up" }.count, computers: outgoing.macs.filter { $0.state == "up" }.count + (n.on ? n.connected.count : 0))
    }

    private func row(_ g: Glyph, _ title: String, _ hint: String, _ p: MainNav.Place, _ color: Color = Tint.blue, bad: Bool = false) -> some View {
        NavRow(glyph: g, title: title, hint: hint, bad: bad, on: nav.place == p || p == .snippets && nav.place == .runMany || p == .keys && nav.place == .keyReplace, color: color) { nav.go(p) }
    }
}

/// The sidebar's edge: drag it to make the sidebar wider or narrower,
/// double-click it for the usual width. Nothing is drawn on the line that is
/// already there; only the pointer changes.
private struct SidebarEdge: View {
    let width: Double
    let window: Double

    private func set(_ w: Double) { MainNav.shared.sidebarWidth = SidebarWidth.fitted(max(w, SidebarWidth.least), window: window) }

    var body: some View {
        Handle(width: width, set: set)
            .frame(width: 9)
            .frame(maxHeight: .infinity)
            .accessibilityElement()
            .accessibilityLabel("Sidebar width")
            .accessibilityValue("\(Int(width.rounded())) points")
            .accessibilityAdjustableAction { d in set(width + (d == .increment ? 20 : -20)) }
            .offset(x: width - 5)
    }

    /// The mouse part, which draws nothing.
    private struct Handle: NSViewRepresentable {
        let width: Double
        let set: (Double) -> Void

        func makeNSView(context: Context) -> Hook { Hook() }
        func updateNSView(_ v: Hook, context: Context) {
            v.width = width
            v.set = set
        }

        final class Hook: NSView {
            var width = SidebarWidth.usual
            var set: (Double) -> Void = { _ in }
            private var start: (width: Double, x: CGFloat)?

            override init(frame: NSRect) {
                super.init(frame: frame)
                toolTip = "Drag to resize, double-click for the usual width"
            }

            required init?(coder: NSCoder) { fatalError("made in code only") }

            override var mouseDownCanMoveWindow: Bool { false }
            override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
            override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }

            override func mouseDown(with event: NSEvent) {
                start = (width, event.locationInWindow.x)
                if event.clickCount == 2 { set(SidebarWidth.usual); start = nil }
            }

            override func mouseDragged(with event: NSEvent) {
                guard let start else { return }
                set(start.width + event.locationInWindow.x - start.x)
            }

            override func mouseUp(with event: NSEvent) { start = nil }
        }
    }
}

/// "Tunnels 3.2.0 is here", above Settings, until it is installed or "Not now".
private struct UpdateCard: View {
    let version: String

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Icon(.download, 17).foregroundStyle(Tint.blueText)
                Text(Wording.updateCard(version)).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tint.text)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { Updates.shared.notNow() } label: { Icon(.close, 13) }
                    .buttonStyle(.round(.ghost, 22)).help("Not now").accessibilityLabel("Not now")
            }
            HStack(spacing: 6) {
                Button("Install…") { Updates.shared.checkNow() }.buttonStyle(.pill(.primary, 28, wide: true, padding: 6))
                Button("What's new") { Updates.shared.openNotes() }.buttonStyle(.pill(.soft, 28, wide: true, padding: 6))
            }
        }
        .padding(10)
        .background(Tint.blueBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
    }
}

/// The open sessions under Terminal; those shown together are in one box.
private struct SessionList: View {
    @ObservedObject private var terminal = TerminalModel.shared

    /// Row by row, as one reads the view.
    private func inRows(_ l: PaneLayout) -> [UUID] {
        let r = l.miniature()
        return l.sessions.sorted { a, b in
            guard let a = r[a], let b = r[b] else { return false }
            return (a.y, a.x) < (b.y, b.x)
        }
    }

    var body: some View {
        VStack(spacing: 2) {
            ForEach(terminal.layouts) { l in
                let tabs = inRows(l).compactMap { terminal.tab($0) }
                if l.isSplit {
                    VStack(spacing: 0) { SessionCardTitle(tabs: tabs); ForEach(tabs) { SessionRow(tab: $0, split: l) } }
                        .padding(3)
                        .background(Tint.card, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Tint.line))
                        .accessibilityElement(children: .contain)
                        .accessibilityLabel("Shown together")
                } else {
                    ForEach(tabs) { SessionRow(tab: $0) }
                }
            }
        }
    }
}

/// Over sessions that are shown together: their workspace, and one button
/// that closes them all.
private struct SessionCardTitle: View {
    let tabs: [TerminalTab]
    @ObservedObject private var terminal = TerminalModel.shared
    @ObservedObject private var workspaces = WorkspacesModel.shared
    @State private var over = false

    var body: some View {
        let w = workspaces.workspace(of: tabs), name = w?.name ?? "\(tabs.count) together"
        let looking = tabs.contains { terminal.closing.contains($0.id) }
        HStack(spacing: 6) {
            if w != nil { Icon(.workspace, 12) }
            Text(looking ? "Looking what runs…" : name).font(.system(size: 11.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Button { workspaces.closeAll(tabs) } label: { HStack(spacing: 4) { if over { Text("Close all").font(.system(size: 11, weight: .medium)) }; Icon(.close, 12) }.frame(minWidth: 20, minHeight: 20).contentShape(Rectangle()) }
                .buttonStyle(.plain).disabled(looking)
                .help(w.map { "Close all of \u{201C}\($0.name)\u{201D}" } ?? "Close all \(tabs.count)")
                .accessibilityLabel(w.map { "Close all of \($0.name)" } ?? "Close all \(tabs.count) sessions")
        }
        .foregroundStyle(Tint.dim)
        .padding(EdgeInsets(top: 3, leading: 14, bottom: 1, trailing: 8))
        .contentShape(Rectangle())
        .onHover { over = $0 }
        .contextMenu { CloseAllButton(tabs: tabs) }
    }
}

/// "Done" or "Needs you", beside a session that isn't being looked at.
private struct MarkPill: View {
    let mark: SessionWatch.Mark

    static func words(_ m: SessionWatch.Mark) -> String { m == .done ? Wording.markDone : Wording.markNeedsYou }

    var body: some View {
        let done = mark == .done
        HStack(spacing: 4) {
            Icon(done ? .check : .bell, 11, weight: 2.4)
            Text(Self.words(mark)).font(.system(size: 11, weight: .semibold)).fixedSize()
        }
        .foregroundStyle(done ? Tint.green : Tint.amber)
        .padding(.horizontal, 7)
        .frame(height: 18)
        .background(done ? Tint.greenBack : Tint.amberBack, in: Capsule())
        .accessibilityHidden(true)
    }
}

/// An open session: its dot, its name, its server, and what it is doing.
private struct SessionRow: View {
    @ObservedObject var tab: TerminalTab
    var split: PaneLayout?
    @ObservedObject private var terminal = TerminalModel.shared
    @ObservedObject private var nav = MainNav.shared
    @ObservedObject private var drag = PaneDrag.shared
    @State private var over = false

    private var on: Bool { nav.place == .session && terminal.selected == tab.id }
    private var pill: SessionWatch.Mark? { over && split == nil ? nil : tab.mark }

    private func select() {
        terminal.selected = tab.id
        nav.go(.session)
        if terminal.isInOwnWindow(tab) { terminal.raiseWindow(tab) }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        let taken = drag.session == tab.id
        Button(action: select) {
            HStack(alignment: .top, spacing: 9) {
                Dot(on: tab.phase == .connected, busy: tab.phase == .connecting).padding(.top, 4)
                VStack(alignment: .leading, spacing: 1) {
                    // The pill is beside the name only: the address keeps its line.
                    Text(tab.title).font(.system(size: 13, weight: on ? .semibold : .medium)).foregroundStyle(Tint.text)
                        .padding(.trailing, pill == nil ? 0 : pill == .done ? 62 : 92)
                    Text(tab.hostname).font(.system(size: 11.5)).foregroundStyle(Tint.dim)
                    if !tab.subtitle.isEmpty { Text(tab.subtitle).font(.system(size: 11)).foregroundStyle(Tint.dim) }
                }
                .lineLimit(1)
                Spacer(minLength: over && split == nil ? 22 : 0)
                if let split { SplitPicture(layout: split, session: tab.id).opacity(over ? 0 : 1) }
            }
            .padding(EdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 10))
            .overlay(alignment: .topTrailing) { if let pill { MarkPill(mark: pill).padding(.trailing, split == nil ? 8 : 46).padding(.top, 7) } }
            .background(on && !taken ? Tint.selected : over ? Tint.text.opacity(0.05) : .clear, in: shape)
            .overlay { if taken { shape.strokeBorder(Tint.edge, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(taken || terminal.closing.contains(tab.id) ? 0.55 : 1)
        .overlay { DragSource(tab: tab, click: select).accessibilityHidden(true) }
        .overlay(alignment: split == nil ? .trailing : .topTrailing) {
            if over {
                Button { terminal.askToClose([tab]) } label: { Icon(.close, 13) }
                    .buttonStyle(.round(.ghost, 22)).padding(.trailing, 6).padding(.top, split == nil ? 0 : 3)
                    .help("Disconnect and close")
                    .accessibilityLabel("Close \(tab.title)")
            }
        }
        .onHover { over = $0 }
        .help("Drag it onto another session to see both")
        .accessibilityValue([TerminalWords.state(tab.phase), tab.mark.map(MarkPill.words)].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(on ? .isSelected : [])
        .contextMenu { SessionActions(tab: tab) }
    }
}

// MARK: - The window itself

/// Puts the window's three buttons in the middle of the sidebar's header,
/// and takes away the title bar's own drawing.
struct WindowSetup: NSViewRepresentable {
    /// Where the first button starts, and how tall the header is.
    var x: CGFloat = 20
    var height: CGFloat = 54

    func makeNSView(context: Context) -> Hook { Hook(x: x, height: height) }
    func updateNSView(_ v: Hook, context: Context) { v.place() }

    final class Hook: NSView {
        let x: CGFloat, height: CGFloat
        private var observers: [NSObjectProtocol] = []

        init(x: CGFloat, height: CGFloat) {
            self.x = x
            self.height = height
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("made in code only") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.styleMask.insert(.fullSizeContentView)
            window.isMovableByWindowBackground = false
            for n in [NSWindow.didResizeNotification, NSWindow.didEndLiveResizeNotification, NSWindow.didBecomeKeyNotification,
                      NSWindow.didResignKeyNotification, NSWindow.didExitFullScreenNotification, NSWindow.didChangeScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: n, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.place() }
                })
            }
            // macOS puts them back when it lays out the title bar, such as for
            // a new title: move them again whenever they were moved.
            if let button = window.standardWindowButton(.closeButton), let box = button.superview?.superview {
                for v in [button, box] {
                    v.postsFrameChangedNotifications = true
                    observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: v, queue: nil) { [weak self] _ in
                        MainActor.assumeIsolated { self?.placeSoon() }
                    })
                }
            }
            placeSoon()
        }

        /// After the layout that moved them is over.
        private func placeSoon() { DispatchQueue.main.async { [weak self] in self?.place() } }

        func place() {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { window.standardWindowButton($0) }
            guard let bar = buttons.first?.superview, let box = bar.superview else { return }
            var f = box.frame
            f.size.height = height
            f.origin.y = window.frame.height - height
            if box.frame != f { box.frame = f }
            for (i, b) in buttons.enumerated() {
                let p = NSPoint(x: x + CGFloat(i) * 20, y: (height - b.frame.height) / 2)
                if b.frame.origin != p { b.setFrameOrigin(p) }
            }
        }

        deinit { observers.forEach(NotificationCenter.default.removeObserver) }
    }
}
