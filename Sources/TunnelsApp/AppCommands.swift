import AppKit
import SwiftUI
import TunnelsCore

/// The menus at the top of the screen. They exist for the whole run, with or
/// without the menu bar icon, so they also hand the window opener to the
/// model.
struct AppCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject private var updates = Updates.shared
    @ObservedObject private var model = AppModel.shared
    @ObservedObject private var nav = MainNav.shared
    @ObservedObject private var terminal = TerminalModel.shared

    var body: some Commands {
        let _ = handOver()
        CommandGroup(replacing: .appInfo) {
            Button("About Tunnels") { model.show(.main(.settings(.about))) }
            if updates.isOn {
                Button(updates.available.map { "Install Update \($0.version)…" } ?? "Check for Updates…") { updates.checkNow() }
            }
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { model.show(.main(.settings(.general))) }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button("New Tunnel…") { model.show(.editor(EditorTarget())) }.keyboardShortcut("n")
            Button("New Tunnel from an ssh Command…") { model.show(.editor(EditorTarget(pasteCommand: true))) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("New Session…") { model.show(.main(.terminal)) }.keyboardShortcut("t")
            Button("New Host…") { model.show(.main(.terminal)); HostsModel.shared.newHost() }
            Divider()
            Button("Share a Port…") { model.show(.relayShare) }
            Button("Quick Share a Dev Server…") { model.show(.quickShare) }
            Divider()
            Button("Add Servers from ~/.ssh/config…") { model.show(.onboarding) }
            Button("Import Tunnels…") { TunnelFiles.importList() }
            Button("Export Tunnels…") { TunnelFiles.exportList() }
        }
        // In place of the system's Close, which always closes the window.
        CommandGroup(replacing: .saveItem) {
            Button("Close") { closeInFront() }.keyboardShortcut("w")
            Button("Close Window") { Self.closeWindow() }
        }
        CommandGroup(after: .textEditing) {
            Button("Find…") { find() }.keyboardShortcut("f")
            Button("Connect or Find Anything…") {
                if nav.finding { nav.finding = false } else { model.show(.quickConnect) }
            }
            .keyboardShortcut("k")
            Button("Read All Servers Now") { HealthModel.shared.readAll() }.keyboardShortcut("r").disabled(nav.place != .health)
            Button(terminal.together == nil ? "Type in Several Sessions…" : "Stop Typing in Several Sessions") {
                if terminal.together != nil { terminal.stopTyping() } else { Asking.shared.typeTogether() }
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            Button("Close All Sessions Shown Together") {
                if let tab = session { WorkspacesModel.shared.closeAll(terminal.layout(with: tab)?.sessions.compactMap { terminal.tab($0) } ?? [tab]) }
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(session == nil)
        }
        CommandGroup(replacing: .sidebar) {
            Button(nav.sidebarHidden ? "Show Sidebar" : "Hide Sidebar") { nav.sidebarHidden.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
            Button(session.map { terminal.filesOpen.contains($0.id) } == true ? "Hide Files" : "Show Files") {
                if let tab = session { terminal.toggleFiles(tab) }
            }
            .keyboardShortcut("4")
            .disabled(session == nil)
            Button("Larger Terminal Text") { resizeText(.larger) }.keyboardShortcut("+")
            Button("Smaller Terminal Text") { resizeText(.smaller) }.keyboardShortcut("-")
            Divider()
            Button("Tunnels") { model.show(.main(.tunnels)) }.keyboardShortcut("1")
            Button("Terminal") { model.show(.terminal(nil)) }.keyboardShortcut("2")
            Button("Shared Links") { model.show(.main(.shares)) }.keyboardShortcut("3")
            Button("Servers") { model.show(.main(.health)) }
            Button("Workspaces") { model.show(.main(.workspaces)) }
            Button("Connect") { model.show(.main(.connect)) }
            Button("SASE") { model.show(.main(.sase)) }
            Button("Keys") { model.show(.main(.keys)) }
            Button("Snippets") { model.show(.main(.snippets)) }
            Button("Known Servers") { model.show(.main(.servers)) }
            Divider()
        }
        CommandMenu("Tunnels") {
            Button("Resume All") { model.resumeAll() }.disabled(!model.anyPaused)
            Button("Pause All") { model.pauseAll() }.disabled(!model.anyRunning)
            Divider()
            ForEach(model.tunnels) { t in Menu(t.name) { TunnelActions(tunnel: t).environmentObject(model) } }
            if !model.tunnels.isEmpty { Divider() }
            RecentlyRemovedMenu()
            Button("Log and History") { model.show(.log(nav.tunnel)) }
        }
        CommandGroup(replacing: .help) {
            Button("Tunnels Help") { NSWorkspace.shared.open(URL(string: "https://github.com/k4but0s4n/tunnels/tree/main/docs")!) }
            Button("Introduction to Tunnels") { model.show(.introduction) }
            Button("Report a Problem") { NSWorkspace.shared.open(URL(string: "https://github.com/k4but0s4n/tunnels/issues")!) }
            Button("Copy Diagnostics") { model.copyDiagnostics() }
        }
    }

    private func handOver() {
        let open = openWindow
        DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.shared.canOpenWindows(open) } }
    }

    /// The session the person is looking at, if any.
    private var session: TerminalTab? {
        let terminal = TerminalModel.shared
        if let tab = terminal.inFront { return tab }
        guard nav.place == .session, !nav.finding, let tab = terminal.current, !terminal.isInOwnWindow(tab) else { return nil }
        return tab
    }

    /// ⌘W: the session with the keyboard, or ⌘K when it is open. In any other
    /// window or page, the window. Asked when pressed: the menu isn't told
    /// when another window comes to the front.
    private func closeInFront() {
        let terminal = TerminalModel.shared
        if let tab = terminal.inFront { terminal.askToClose([tab]); return }
        guard NSApp.keyWindow?.identifier?.rawValue.hasPrefix("main") == true else { Self.closeWindow(); return }
        if nav.finding { nav.finding = false } else if let tab = session { terminal.askToClose([tab]) } else { Self.closeWindow() }
    }

    private static func closeWindow() { NSApp.sendAction(#selector(NSWindow.performClose(_:)), to: nil, from: nil) }

    /// In a session: its text. Anywhere else: everything.
    private func find() {
        if let tab = session { TerminalModel.shared.find(in: tab) } else if nav.place == .health || nav.place == .tunnels && model.tunnels.contains(where: { !$0.isShare }) { nav.searches += 1 } else { model.show(.quickConnect) }
    }

    private func resizeText(_ step: TerminalFont.Step) {
        if let tab = session { TerminalModel.shared.resizeText(step, in: tab) }
    }
}
