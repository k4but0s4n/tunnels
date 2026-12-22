import AppKit
import SwiftUI
import TunnelsCore

// The app's window: a sidebar with Tunnels, Terminal (and its open
// sessions), Shared links, Files and the library, one page beside it, and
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
        case shares, files, keys, snippets, servers
        case settings(SettingsPage)
    }

    @Published private(set) var place: Place = .tunnels
    /// ⌘K is open.
    @Published var finding = false
    /// The tunnel, the share and the host whose details are shown.
    @Published var tunnel: UUID?
    @Published var share: UUID?
    @Published var host: String?
    @AppStorage("sidebarHidden") var sidebarHidden = false
    private var beforeSettings: Place = .tunnels

    var inSettings: Bool { if case .settings = place { return true }; return false }

    func go(_ p: Place) {
        if !inSettings { beforeSettings = place }
        place = p
        finding = false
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

    var body: some View {
        HStack(spacing: 0) {
            if case .settings(let page) = nav.place {
                SettingsSidebar(page: page)
            } else if !nav.sidebarHidden {
                Sidebar()
            }
            page.frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .sheet(item: $hosts.keySetup) { h in KeySetupView(host: h) }
        .onChange(of: terminal.selected) { _, _ in nav.sessionClosed() }
    }

    @ViewBuilder private var page: some View {
        switch nav.place {
        case .tunnels: TunnelsPage()
        case .terminal: TerminalStartPage()
        case .session:
            if let tab = terminal.current { SessionPage(tab: tab).id(tab.id) } else { TerminalStartPage() }
        case .shares: SharesPage()
        case .files: FilesPage()
        case .keys: KeychainPage()
        case .snippets: SnippetsPage()
        case .servers: KnownHostsPage()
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
                Text(hint).font(.system(size: 12)).foregroundStyle(on ? Tint.blueText : Tint.dim).monospacedDigit()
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
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var nav = MainNav.shared
    @ObservedObject private var terminal = TerminalModel.shared
    @ObservedObject private var updates = Updates.shared

    var body: some View {
        let links = model.tunnels.filter(\.isShare)
        let live = links.filter { model.state($0.id).isUp }.count
        let open = terminal.liveCount
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Spacer()
                SidebarButton(label: "Hide sidebar")
            }
            .padding(.trailing, 8).frame(height: 52)
            .background(WindowDrag())
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    row(.tunnel, "Tunnels", model.upLine, .tunnels)
                    row(.terminal, "Terminal", open == 0 ? "" : "\(open) open", .terminal)
                    if !terminal.tabs.isEmpty {
                        VStack(spacing: 2) { ForEach(terminal.tabs) { SessionRow(tab: $0) } }.padding(.leading, 14)
                    }
                    row(.share, "Shared links", live == 0 ? "" : "\(live) live", .shares)
                    row(.files, "Files", "", .files)
                    Text("Library").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Tint.dim)
                        .padding(.horizontal, 10).padding(.top, 16).padding(.bottom, 4)
                        .accessibilityAddTraits(.isHeader)
                    row(.key, "Keys", "", .keys, Tint.dim)
                    row(.snippets, "Snippets", terminal.snippets.isEmpty ? "" : "\(terminal.snippets.count)", .snippets, Tint.dim)
                    row(.shield, "Known servers", "", .servers, Tint.dim)
                }
            }
            .scrollIndicators(.never)
            Rule().padding(.bottom, 8)
            if let a = updates.notice {
                NavRow(glyph: .download, title: "Update to \(a.version)") { updates.checkNow() }
            }
            NavRow(glyph: .gear, title: "Settings", hint: "⌘,", color: Tint.dim) { nav.go(.settings(.general)) }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .frame(width: 236)
        .background(Tint.side)
        .overlay(alignment: .trailing) { Tint.line.frame(width: 1) }
    }

    private func row(_ g: Glyph, _ title: String, _ hint: String, _ p: MainNav.Place, _ color: Color = Tint.blue) -> some View {
        NavRow(glyph: g, title: title, hint: hint, on: nav.place == p, color: color) { nav.go(p) }
    }
}

/// An open session under Terminal: its dot, its name, and what it is doing.
private struct SessionRow: View {
    @ObservedObject var tab: TerminalTab
    @ObservedObject private var terminal = TerminalModel.shared
    @ObservedObject private var nav = MainNav.shared
    @State private var over = false

    private var on: Bool { nav.place == .session && terminal.selected == tab.id }

    private func select() {
        terminal.selected = tab.id
        nav.go(.session)
        if tab.ownWindow { terminal.raiseWindow(tab.id) }
    }

    var body: some View {
        Button(action: select) {
            HStack(spacing: 9) {
                Dot(on: tab.phase == .connected, busy: tab.phase == .connecting)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tab.title).font(.system(size: 13, weight: on ? .semibold : .medium)).foregroundStyle(Tint.text)
                    Text(tab.subtitle).font(.system(size: 11.5)).foregroundStyle(Tint.dim)
                }
                .lineLimit(1)
                Spacer(minLength: over ? 22 : 0)
            }
            .padding(EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 10))
            .frame(minHeight: 44)
            .background(on ? Tint.selected : over ? Tint.text.opacity(0.05) : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if over {
                Button { terminal.close(tab) } label: { Icon(.close, 13) }
                    .buttonStyle(.round(.ghost, 22)).padding(.trailing, 6)
                    .help("Disconnect and close")
                    .accessibilityLabel("Close \(tab.title)")
            }
        }
        .onHover { over = $0 }
        .accessibilityValue(TerminalWords.state(tab.phase))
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
            DispatchQueue.main.async { [weak self] in self?.place() }
        }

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
