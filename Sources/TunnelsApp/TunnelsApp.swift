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

@main
struct TunnelsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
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
        .windowResizability(.contentSize)

        WindowGroup("Log", id: "log", for: UUID.self) { $id in
            LogView(selection: id)
                .opensInFront()
                .environmentObject(model)
        }
        .defaultSize(width: 980, height: 700)

        WindowGroup("Test connection", id: "test", for: UUID.self) { $id in
            if let id {
                TestConnectionWindow(tunnelID: id)
                .opensInFront()
                    .environmentObject(model)
            }
        }
        .windowResizability(.contentSize)

        WindowGroup("What's on the server", id: "ports", for: UUID.self) { $id in
            if let id {
                ServerPortsWindow(tunnelID: id)
                    .opensInFront()
                    .environmentObject(model)
            }
        }
        .windowResizability(.contentSize)

        WindowGroup("Share a port", id: "share", for: UUID.self) { $id in
            if let id {
                ShareWindow(tunnelID: id)
                    .opensInFront()
                    .environmentObject(model)
            }
        }
        .windowResizability(.contentSize)

        WindowGroup("Server identity", id: "trust", for: TrustTarget.self) { $target in
            if let target {
                TrustView(target: target)
                .opensInFront()
                    .environmentObject(model)
            }
        }
        .windowResizability(.contentSize)

        WindowGroup("Edit forward", id: "forward-editor", for: ForwardTarget.self) { $target in
            if let target {
                ForwardEditorWindow(target: target)
                    .opensInFront()
                    .environmentObject(model)
            }
        }
        .windowResizability(.contentSize)

        WindowGroup("Requests", id: "inspector", for: UUID.self) { $id in
            if let id {
                InspectorWindow(tunnelID: id)
                    .opensInFront()
                    .environmentObject(model)
            }
        }

        Window("Terminal", id: "terminal") {
            TerminalWindow()
                .environmentObject(model)
        }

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

        Window("Share through a free relay", id: "relay-share") {
            RelayShareView()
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

        Settings {
            SettingsView()
                .opensInFront()
                .environmentObject(model)
        }
    }
}

/// The menu bar icon. It is alive for the whole run, so it also hands the
/// window opener to the model.
struct MenuBarLabel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var look = MenuBarLook.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(nsImage: MenuBarIcon.image(model.iconStatus, dark: look.dark))
            .accessibilityLabel(model.iconStatus.accessibilityText)
            .onAppear {
                model.labelAppeared(openWindow)
                look.start()
            }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // No Dock icon (also set by LSUIElement in Info.plist).
        NSApp.setActivationPolicy(.accessory)
        // While a window is open, show in Cmd-Tab and the Dock.
        MainActor.assumeIsolated { DockPresence.shared.start() }
        // Signed automatic updates, only in builds that carry a feed and key.
        MainActor.assumeIsolated { Updates.shared.start() }
        MainActor.assumeIsolated { AppModel.shared.start() }
        MainActor.assumeIsolated { PanelHotkey.shared.start() }
    }

    /// tunnels:// links (Shortcuts, Raycast, bookmarks). See `TunnelsURL`.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated { for url in urls { TunnelsURL.handle(url) } }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Kill every ssh child so no tunnel is left holding a port.
        MainActor.assumeIsolated { AppModel.shared.shutdown() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

extension IconStatus {
    var accessibilityText: String {
        switch self {
        case .none: return "Tunnels: none yet"
        case .up: return "Tunnels: up"
        case .reconnecting: return "Tunnels: reconnecting"
        case .needsYou: return "Tunnels: a tunnel needs you"
        case .paused: return "Tunnels: paused"
        }
    }
}
