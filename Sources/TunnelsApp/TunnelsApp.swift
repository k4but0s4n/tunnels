import SwiftUI
import TunnelsCore

/// Identifies an editor window: an existing tunnel, a new one, or a new one
/// filled from a `Host` in ~/.ssh/config or from a template.
struct EditorTarget: Codable, Hashable {
    var id: UUID?
    var configHost: String?
    var template: TunnelTemplate?
    /// Open the "Paste your ssh command" sheet at once.
    var pasteCommand: Bool?
    /// A tunnel an AI agent suggested, to check and to choose the key for.
    var suggested: AgentGate.Suggestion?
    /// A new tunnel with its server and port filled in, to look at and save.
    var filled: Tunnel?
}

/// Identifies a "trust this server" window.
struct TrustTarget: Codable, Hashable {
    enum Kind: String, Codable { case unknown, changed }
    var kind: Kind
    var host: String
    var port: Int
    /// The tunnel that stopped, if any.
    var tunnelID: UUID?
}

/// Tunnels is also ssh's askpass helper for terminal hosts that log in with
/// a password: ssh starts this same program with TUNNELS_ASKPASS_ACCOUNT
/// set, and it prints that one Keychain item, then exits, without starting
/// the app.
@main
enum Main {
    static func main() {
        if let account = ProcessInfo.processInfo.environment[SSHCommandBuilder.askpassAccountVariable] {
            exit(Askpass.run(account: account))
        }
        TunnelsApp.main()
    }
}

struct TunnelsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared
    @StateObject private var presence = Presence.shared

    /// SwiftUI writes this back while it updates the scenes. Storing the same
    /// value again would publish a change and update them again, without end.
    private var menuIcon: Binding<Bool> {
        Binding(get: { presence.menuIcon }, set: { if $0 != presence.menuIcon { presence.menuIcon = $0 } })
    }

    var body: some Scene {
        MenuBarExtra(isInserted: menuIcon) {
            PanelView()
                .environmentObject(model)
        } label: {
            MenuBarLabel()
                .environmentObject(model)
        }
        .menuBarExtraStyle(.window)

        WindowGroup("Tunnel", id: "editor", for: EditorTarget.self) { $target in
            EditorView(target: target ?? EditorTarget())
                .opensInFront()
                .environmentObject(model)
        }
        // tunnels:// links go to the app delegate; never open this window for one.
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)

        WindowGroup("Log", id: "log", for: UUID.self) { $id in
            LogView(selection: id)
                .opensInFront()
                .environmentObject(model)
        }
        // tunnels:// links go to the app delegate; never open this window for one.
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 980, height: 700)

        WindowGroup("Test connection", id: "test", for: UUID.self) { $id in
            if let id {
                TestConnectionWindow(tunnelID: id)
                .opensInFront()
                    .environmentObject(model)
            }
        }
        // tunnels:// links go to the app delegate; never open this window for one.
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)

        WindowGroup("What's on the server", id: "ports", for: UUID.self) { $id in
            if let id {
                ServerPortsWindow(tunnelID: id)
                    .opensInFront()
                    .environmentObject(model)
            }
        }
        // tunnels:// links go to the app delegate; never open this window for one.
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)

        WindowGroup("Share a port", id: "share", for: UUID.self) { $id in
            if let id {
                ShareWindow(tunnelID: id)
                    .opensInFront()
                    .environmentObject(model)
            }
        }
        // tunnels:// links go to the app delegate; never open this window for one.
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)

        WindowGroup("Server identity", id: "trust", for: TrustTarget.self) { $target in
            if let target {
                TrustView(target: target)
                .opensInFront()
                    .environmentObject(model)
            }
        }
        // tunnels:// links go to the app delegate; never open this window for one.
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)

        WindowGroup("Edit forward", id: "forward-editor", for: ForwardTarget.self) { $target in
            if let target {
                ForwardEditorWindow(target: target)
                    .opensInFront()
                    .environmentObject(model)
            }
        }
        // tunnels:// links go to the app delegate; never open this window for one.
        .handlesExternalEvents(matching: [])
        .windowResizability(.contentSize)

        WindowGroup("Requests", id: "inspector", for: UUID.self) { $id in
            if let id {
                InspectorWindow(tunnelID: id)
                    .opensInFront()
                    .environmentObject(model)
            }
        }
        // tunnels:// links go to the app delegate; never open this window for one.
        .handlesExternalEvents(matching: [])

        Window("Tunnels", id: "main") {
            MainWindow()
                .opensInFront()
                .environmentObject(model)
        }
        .handlesExternalEvents(matching: [])
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1280, height: 800)
        .commands { AppCommands() }

        Window("AI agent", id: "agent-approval") {
            AgentApprovalView()
                .opensInFront()
                .environmentObject(model)
        }
        .windowResizability(.contentSize)

        Window("Quick share", id: "quick-share") {
            QuickShareView()
                .opensInFront()
                .environmentObject(model)
        }
        .windowResizability(.contentSize)

        Window("Share a port from this Mac", id: "relay-share") {
            SharePortView()
                .opensInFront()
                .environmentObject(model)
        }
        .windowResizability(.contentSize)

        Window("Welcome to Tunnels", id: "onboarding") {
            OnboardingView()
                .opensInFront()
                .environmentObject(model)
        }
        .windowResizability(.contentSize)
    }
}

struct MenuBarLabel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var look = MenuBarLook.shared
    @ObservedObject private var updates = Updates.shared
    /// The icon says how they are too.
    @ObservedObject private var networks = NetworksModel.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: MenuBarIcon.image(model.iconStatus, dark: look.dark, update: updates.card != nil))
            .accessibilityLabel(model.iconStatus.accessibilityText + (updates.card == nil ? "" : ", " + Wording.updateDot))
            .onAppear {
                model.canOpenWindows(openWindow)
                look.start()
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if Shots.on != nil {
            MainActor.assumeIsolated { NSApp.setActivationPolicy(.accessory); Shots.start() }
            return
        }
        // Started at login, Tunnels stays in the menu bar.
        if let e = NSAppleEventManager.shared().currentAppleEvent, e.eventID == AEEventID(kAEOpenApplication),
           e.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem) {
            MainActor.assumeIsolated { AppModel.shared.opensAtStart = false }
        }
        // The Dock icon, as chosen in Settings (LSUIElement in Info.plist
        // keeps it from flashing by at login).
        MainActor.assumeIsolated {
            NSApp.setActivationPolicy(.accessory)
            DockPresence.shared.start()
            DockPresence.shared.update()
        }
        // System, Light or Dark, as chosen in Settings.
        MainActor.assumeIsolated { Appearance.current.apply() }
        // Signed automatic updates, only in builds that carry a feed and key.
        MainActor.assumeIsolated { Updates.shared.start() }
        MainActor.assumeIsolated { AppModel.shared.start() }
        MainActor.assumeIsolated { PanelHotkey.shared.start() }
        MainActor.assumeIsolated { WidgetRestart.afterUpdate() }
        // `kill`, logout and Ctrl-C quit like the Quit command, so every ssh
        // child is stopped (applicationWillTerminate), not left running.
        stopSources = [SIGTERM, SIGINT, SIGHUP].map { sig in
            // Handled, not ignored: a program started from here would inherit
            // that, and a session's ssh could then not be told to end.
            signal(sig) { _ in }
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            s.setEventHandler { MainActor.assumeIsolated { NSApp.terminate(nil) } }
            s.resume()
            return s
        }
    }

    private var stopSources: [DispatchSourceSignal] = []

    /// tunnels:// links (Shortcuts, Raycast, bookmarks). See `TunnelsURL`.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { for url in urls { TunnelsURL.handle(url) } }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Kill every ssh child so no tunnel is left holding a port.
        MainActor.assumeIsolated { AppModel.shared.shutdown() }
        MainActor.assumeIsolated { WidgetRestart.beforeQuit() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// The Dock icon, or opening Tunnels again: its window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        MainActor.assumeIsolated {
            if !NSApp.windows.contains(where: DockPresence.isAppWindow) { AppModel.shared.show(.main(nil)); return false }
            return true
        }
    }

    /// Right-click on the Dock icon: the sessions, a new one, ⌘K, and the
    /// tunnels.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        MainActor.assumeIsolated { DockMenu.make() }
    }
}

@MainActor
enum DockMenu {
    private final class Action: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }
    private static var actions: [Action] = []

    private static func item(_ title: String, key: String = "", _ run: @escaping () -> Void) -> NSMenuItem {
        let a = Action(run)
        actions.append(a)
        let i = NSMenuItem(title: title, action: #selector(Action.fire), keyEquivalent: key)
        i.target = a
        return i
    }

    static func make() -> NSMenu {
        actions = []
        let menu = NSMenu()
        let model = AppModel.shared
        let rows = TerminalModel.shared.shellRows(limit: 5, recent: true)
        if !rows.isEmpty {
            let title = NSMenuItem(title: "Sessions", action: nil, keyEquivalent: "")
            title.isEnabled = false
            menu.addItem(title)
            for r in rows {
                let i = item(r.host.name + (r.note.isEmpty ? "" : " · " + r.note)) { model.show(.shell(r.host)) }
                i.state = r.openTabs > 0 ? .on : .off
                menu.addItem(i)
            }
            menu.addItem(.separator())
        }
        menu.addItem(item("New session…") { model.show(.main(.terminal)) })
        menu.addItem(item("Connect or find anything…") { model.show(.quickConnect) })
        menu.addItem(.separator())
        menu.addItem(item("Show tunnels") { model.show(.main(.tunnels)) })
        return menu
    }
}

extension IconStatus {
    var accessibilityText: String {
        switch self {
        case .none: return "Tunnels: none yet"
        case .up: return "Tunnels: up"
        case .reconnecting: return "Tunnels: reconnecting"
        case .needsYou: return "Tunnels: a tunnel or network needs you"
        case .paused: return "Tunnels: paused"
        }
    }
}
