import SwiftUI
import TunnelsCore

/// Identifies an editor window: an existing tunnel, or a new one.
struct EditorTarget: Codable, Hashable {
    var id: UUID?
}

@main
struct TunnelsApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = AppModel.shared

    var body: some Scene {
        MenuBarExtra {
            MenuContent()
                .environmentObject(model)
        } label: {
            Image(systemName: model.overall.symbolName)
                .accessibilityLabel(model.overall.accessibilityText)
        }
        .menuBarExtraStyle(.menu)

        WindowGroup("Tunnel", id: "editor", for: EditorTarget.self) { $target in
            EditorView(target: target ?? EditorTarget(id: nil))
                .environmentObject(model)
        }
        .windowResizability(.contentSize)

        WindowGroup("Log", id: "log", for: UUID.self) { $id in
            if let id {
                LogView(tunnelID: id)
                    .environmentObject(model)
            }
        }

        Settings {
            SettingsView()
                .environmentObject(model)
        }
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
    var symbolName: String {
        switch self {
        case .empty, .allUp: return "network"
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
        case .failed: return "Tunnels: some failed"
        case .allPaused: return "Tunnels: all paused"
        }
    }
}

extension TunnelState {
    /// The status dot in the menu.
    var dot: String {
        switch self {
        case .up: return "🟢"
        case .connecting, .waiting, .offline: return "🟡"
        case .failed: return "🔴"
        case .paused: return "⚪️"
        }
    }
}
