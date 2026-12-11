import AppKit
import SwiftUI
import TunnelsCore
import UniformTypeIdentifiers

/// "Show log": the events and the last 500 lines of ssh's output.
struct LogView: View {
    let tunnelID: UUID
    @EnvironmentObject private var model: AppModel

    var body: some View {
        let t = model.tunnels.first { $0.id == tunnelID }
        let info = model.info[tunnelID]
        VStack(alignment: .leading, spacing: 8) {
            if let t {
                Text(t.name).font(.headline)
                Text(model.statusLine(tunnelID)).foregroundStyle(.secondary)
                if let p = info?.lastProblem { Text(p).textSelection(.enabled) }
            } else {
                Text("This tunnel was removed.").foregroundStyle(.secondary)
            }
            GroupBox("Events") {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array((info?.events ?? []).reversed().enumerated()), id: \.offset) { _, e in
                            Text("\(e.date.formatted(date: .omitted, time: .standard))  \(Self.label(e.kind))\(e.detail.map { ": " + $0 } ?? "")")
                                .font(.system(.caption, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(height: 120)
            }
            GroupBox("ssh output (last 500 lines)") {
                ScrollView {
                    Text((info?.log ?? []).joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack {
                Spacer()
                Button("Copy log") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString((info?.log ?? []).joined(separator: "\n"), forType: .string)
                }
            }
        }
        .padding()
        .frame(minWidth: 560, minHeight: 420)
        .navigationTitle("Log: \(t?.name ?? "")")
    }

    static func label(_ k: EventKind) -> String {
        switch k {
        case .started: return "Started"
        case .connected: return "Connected"
        case .reconnected: return "Reconnected"
        case .dropped: return "Dropped"
        case .refused: return "Refused by the server"
        case .failed: return "Stopped"
        case .paused: return "Paused"
        case .resumed: return "Resumed"
        case .waiting: return "Waiting"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    /// "0.8.0 (42)" from the bundle; the code's version when run unbundled.
    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? TunnelsVersion.string
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    private var helperPath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tunnels").path
    }

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
            }
            Section("Tunnel list") {
                HStack {
                    Button("Import…") { importList() }
                    Button("Export…") { exportList() }
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([AppPaths.tunnelsFile])
                    }
                }
                Text("The list holds where your keys are, never the keys themselves, and no passwords.")
                    .font(.caption).foregroundStyle(.secondary)
                if let n = model.notice {
                    Text(n).font(.caption)
                }
            }
            Section("Keys with a passphrase") {
                Text("Tunnels never asks for a passphrase. Add the key to the macOS Keychain once, in Terminal:")
                Text("ssh-add --apple-use-keychain ~/.ssh/your_key")
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
            }
            Section("Command line") {
                Text("Pause, resume and list tunnels from Terminal. To install the `tunnels` command:")
                Text("sudo ln -sf '\(helperPath)' /usr/local/bin/tunnels")
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
            Section("Staying unbanned") {
                Text("Each tunnel offers only its own key, never more than 3 logins go to one server in 10 minutes, and a tunnel stops after the server refuses its key twice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Text("Tunnels \(appVersion)")
                    .font(.caption).foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
    }

    private func importList() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { model.importTunnels(from: url) }
    }

    private func exportList() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "tunnels-export.json"
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url { model.exportTunnels(to: url) }
    }
}
