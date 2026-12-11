import SwiftUI
import TunnelsCore

/// Identifies an editor window: an existing tunnel, a new one, or a new one
/// filled from a `Host` in ~/.ssh/config or from a template.
struct EditorTarget: Codable, Hashable {
    var id: UUID?
    var configHost: String?
    var template: TunnelTemplate?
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

        WindowGroup("Server identity", id: "trust", for: TrustTarget.self) { $target in
            if let target {
                TrustView(target: target)
                .opensInFront()
                    .environmentObject(model)
            }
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
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: model.overall.symbolName)
            .accessibilityLabel(model.overall.accessibilityText)
            .onAppear { model.labelAppeared(openWindow) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // No Dock icon (also set by LSUIElement in Info.plist).
        NSApp.setActivationPolicy(.accessory)
        MainActor.assumeIsolated { AppModel.shared.start() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Kill every ssh child so no tunnel is left holding a port.
        MainActor.assumeIsolated { AppModel.shared.shutdown() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

extension OverallState {
    /// One shape per state, so the icon reads without colour.
    var symbolName: String {
        switch self {
        case .empty, .allUp: return "point.3.filled.connected.trianglepath.dotted"
        case .reconnecting: return "arrow.triangle.2.circlepath"
        case .failed: return "exclamationmark.triangle.fill"
        case .allPaused: return "pause.circle"
        }
    }

    var accessibilityText: String {
        switch self {
        case .empty: return "Tunnels: none yet"
        case .allUp: return "Tunnels: all up"
        case .reconnecting: return "Tunnels: some reconnecting"
        case .failed: return "Tunnels: a tunnel needs you"
        case .allPaused: return "Tunnels: all paused"
        }
    }
}
