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
        CommandGroup(after: .textEditing) {
            Button("Find…") { find() }.keyboardShortcut("f")
            Button("Connect or Find Anything…") {
                if nav.finding { nav.finding = false } else { model.show(.quickConnect) }
            }
            .keyboardShortcut("k")
        }
        CommandGroup(replacing: .sidebar) {
            Button(nav.sidebarHidden ? "Show Sidebar" : "Hide Sidebar") { nav.sidebarHidden.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
            Divider()
            Button("Tunnels") { model.show(.main(.tunnels)) }.keyboardShortcut("1")
            Button("Terminal") { model.show(.terminal(nil)) }.keyboardShortcut("2")
            Button("Shared Links") { model.show(.main(.shares)) }.keyboardShortcut("3")
            Button("Files") { model.show(.main(.files)) }.keyboardShortcut("4")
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
            Button("Report a Problem") { NSWorkspace.shared.open(URL(string: "https://github.com/k4but0s4n/tunnels/issues")!) }
            Button("Copy Diagnostics") { model.copyDiagnostics() }
        }
    }

    private func handOver() {
        let open = openWindow
        DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.shared.canOpenWindows(open) } }
    }

    /// In a session: its text. Anywhere else: everything.
    private func find() {
        let terminal = TerminalModel.shared
        if let tab = terminal.inFront {
            terminal.find(in: tab)
        } else if nav.place == .session, let tab = terminal.current, !nav.finding, !terminal.isInOwnWindow(tab) {
            terminal.find(in: tab)
        } else {
            model.show(.quickConnect)
        }
    }
}
