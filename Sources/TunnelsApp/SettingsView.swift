import AppKit
import SwiftUI
import TunnelsCore
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            SharingSettings().tabItem { Label("Sharing", systemImage: "globe") }
            OpenWithSettings().tabItem { Label("Open with", systemImage: "arrow.up.forward.app") }
            KeysSettings().tabItem { Label("Keys", systemImage: "key") }
            AgentSettings().tabItem { Label("AI agents", systemImage: "sparkles") }
            AboutSettings().tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 600)
    }
}

struct SharingSettings: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $model.keepAwakeWhileSharing) {
                    Text("Keep the Mac awake while sharing")
                    Text("It won't go to sleep by itself while a share is up. The screen can still turn off.")
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct GeneralSettings: View {
    @State private var diagnosticsShowNames = false
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var hotkey = PanelHotkey.shared
    @State private var cli = CommandLineTool.status()

    @AppStorage(Appearance.key) private var appearance: Appearance = .system

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
                Picker("Appearance", selection: $appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .onChange(of: appearance) { _, a in a.apply() }
            }
            Section("Keyboard") {
                Toggle(isOn: $hotkey.isOn) {
                    Text("Open the panel from any app")
                    if hotkey.isOn && !hotkey.registered {
                        Text("Another app already uses \(hotkey.choice.label). Pick other keys.")
                            .foregroundStyle(.orange)
                    } else {
                        Text("Press the keys again to close it")
                    }
                }
                if hotkey.isOn {
                    Picker("Keys", selection: $hotkey.choiceRaw) {
                        ForEach(PanelHotkey.Choice.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                }
                Toggle(isOn: $hotkey.quickShareOn) {
                    Text("Quick share with ⌃⌥S")
                    if hotkey.quickShareOn && !hotkey.quickShareRegistered {
                        Text("Another app already uses ⌃⌥S.").foregroundStyle(.orange)
                    } else {
                        Text("Pick a dev server on this Mac and get a public link")
                    }
                }
                Toggle(isOn: $hotkey.terminalOn) {
                    Text("Terminal with ⌃⌥K")
                    if hotkey.terminalOn && !hotkey.terminalRegistered {
                        Text("Another app already uses ⌃⌥K.").foregroundStyle(.orange)
                    } else {
                        Text("Open the terminal's Quick connect from any app")
                    }
                }
                LabeledContent {
                    Button("Copy example") {
                        model.copy("tunnels://toggle/@Work", toast: "Copied tunnels://toggle/@Work")
                    }
                } label: {
                    Text("Shortcuts and links")
                    Text("The Shortcuts app lists Tunnels' actions (Start Tunnel, Share a Port…). Links work too: tunnels://pause/NAME, resume, toggle, reconnect or copy-link. @GROUP works for a whole group.")
                }
            }
            if Updates.shared.isOn {
                UpdatesSection()
            }
            Section("Notifications") {
                Toggle(isOn: $model.notifyStops) {
                    Text("Tell me when a tunnel stops for good")
                    Text("A refused key, a changed server identity, or a port that's taken")
                }
                Toggle(isOn: $model.notifyBack) {
                    Text("Tell me when it's back after a long drop")
                    Text("Only after more than 5 minutes down, never for short drops")
                }
            }
            Section("Troubleshooting") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Diagnostics for a bug report")
                        Text("Versions, each tunnel's setup and state, recent events and ssh's last lines. Never keys or passphrases.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    Button("Copy") { model.copyDiagnostics(showNames: diagnosticsShowNames) }
                }
                Toggle("Include tunnel, server and user names", isOn: $diagnosticsShowNames)
                    .help("Off: names, IP addresses, key paths and fingerprints are replaced, so the report is safe to post publicly.")
            }
            Section("Command line") {
                LabeledContent {
                    if cli.installed {
                        Button("Uninstall") { CommandLineTool.uninstall(); cli = CommandLineTool.status() }
                    } else {
                        Button("Install") {
                            if let error = CommandLineTool.install() { model.notice = error }
                            cli = CommandLineTool.status()
                        }
                    }
                } label: {
                    Text("tunnels")
                        .font(.system(.body, design: .monospaced))
                    Text(cli.text)
                }
                if cli.installed && !cli.inPath {
                    Text("Add ~/.local/bin to your PATH, for example: echo 'export PATH=\"$HOME/.local/bin:$PATH\"' >> ~/.zshrc")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Section("Your tunnel list") {
                LabeledContent {
                    HStack {
                        Button("Import…") { importList() }
                        Button("Export…") { exportList() }
                    }
                } label: {
                    Text("Import or export")
                    Text("Exports names, servers and key paths. Never the keys.")
                }
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([AppPaths.tunnelsFile])
                }
                if let n = model.notice {
                    Text(n).font(.caption)
                }
            }
        }
        .formStyle(.grouped)
        .frame(height: 520)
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

struct KeysSettings: View {
    @EnvironmentObject private var model: AppModel
    @State private var rows: [KeyRow] = []

    struct KeyRow: Identifiable {
        var id: String { path }
        var path: String
        var usedBy: [String]
        var symbol: String
        var color: Color
        var status: String
    }

    var body: some View {
        Form {
            Section("Keys your tunnels use") {
                if rows.isEmpty {
                    Text("No tunnels yet.").foregroundStyle(.secondary)
                }
                ForEach(rows) { r in
                    HStack(alignment: .top) {
                        Image(systemName: r.symbol).foregroundStyle(r.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text((r.path as NSString).abbreviatingWithTildeInPath)
                                .font(.system(.body, design: .monospaced))
                            Text(r.status).font(.caption)
                            Text("Used by " + r.usedBy.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("Keys with a passphrase") {
                Text("Tunnels never asks for a passphrase. Add the key to the macOS Keychain once, in Terminal:")
                CodeLine("ssh-add --apple-use-keychain ~/.ssh/your_key")
            }
            Section("Staying unbanned") {
                Text("Each tunnel offers only its own key, never more than 3 logins go to one server in 10 minutes (10 on your own network, such as 10.x, 192.168.x or a .lan or .lab name), and a tunnel stops after the server refuses its key twice. These rules can't be turned off.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 520)
        .task { await load() }
    }

    private func load() async {
        var byKey: [String: [String]] = [:]
        for t in model.tunnels {
            if t.agent == nil, !t.keyPath.isEmpty { byKey[t.keyPath, default: []].append(t.name) }
            if let j = t.jump, !j.keyPath.isEmpty { byKey[j.keyPath, default: []].append("\(t.name) (jump host)") }
        }
        let list = byKey.sorted { $0.key < $1.key }
        // Keys held by an agent (1Password, Secretive…), one row per key.
        var byAgentKey: [String: (AgentKey, [String])] = [:]
        for t in model.tunnels {
            if let k = t.agent { byAgentKey[k.blob, default: (k, [])].1.append(t.name) }
        }
        let agentList = byAgentKey.values.sorted { $0.0.label < $1.0.label }
        let agentRows = await Task.detached { () -> [KeyRow] in
            agentList.map { k, names in
                let title = "\(k.label) in \(k.agentName)"
                if let m = AgentList.check(k) {
                    return KeyRow(path: title, usedBy: names, symbol: "exclamationmark.triangle.fill", color: .orange, status: m)
                }
                return KeyRow(path: title, usedBy: names, symbol: "checkmark.circle.fill", color: .green,
                              status: "Ready · \(k.agentName) offers it (it may ask you to approve each login)")
            }
        }.value
        rows = agentRows
        rows += await Task.detached { () -> [KeyRow] in
            list.map { path, names in
                if let p = TunnelValidator.keyProblem(path) {
                    return KeyRow(path: path, usedBy: names, symbol: "xmark.octagon.fill", color: .red, status: p)
                }
                let dummy = Tunnel(name: "", host: "", user: "", keyPath: path, forwards: [])
                if KeyInspector.isEncrypted(path: path) {
                    if StandardPreflight().check(dummy) == nil {
                        return KeyRow(path: path, usedBy: names, symbol: "lock.open.fill", color: .green, status: "Has a passphrase · unlocked in the Keychain")
                    }
                    return KeyRow(path: path, usedBy: names, symbol: "lock.fill", color: .orange,
                                  status: "Has a passphrase · not unlocked. Run ssh-add --apple-use-keychain \(shellQuote(path))")
                }
                return KeyRow(path: path, usedBy: names, symbol: "checkmark.circle.fill", color: .green, status: "Ready · no passphrase")
            }
        }.value
    }
}

struct AboutSettings: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? TunnelsVersion.string
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(short) (\($0))" } ?? short
    }

    var body: some View {
        VStack(spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
            Text("Tunnels").font(.title.weight(.semibold))
            Text("Version \(version)").foregroundStyle(.secondary).textSelection(.enabled)
            HStack {
                Link("Releases and updates", destination: URL(string: "https://github.com/k4but0s4n/tunnels/releases")!)
                Text("·").foregroundStyle(.secondary)
                Link("Documentation", destination: URL(string: "https://github.com/k4but0s4n/tunnels/tree/main/docs")!)
                Text("·").foregroundStyle(.secondary)
                Link("Report a problem", destination: URL(string: "https://github.com/k4but0s4n/tunnels/issues")!)
            }
            .font(.callout)
            Text("Tunnels connects only to your servers. No account, no tracking, no telemetry. Open source under the MIT License.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 40)
        }
        .padding(30)
        .frame(maxWidth: .infinity)
        .frame(height: 520)
    }
}

/// Puts the `tunnels` command in ~/.local/bin as a link into the app, so no
/// administrator password is needed.
enum CommandLineTool {
    static var helperPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tunnels").path }
    static var linkPath: String { NSHomeDirectory() + "/.local/bin/tunnels" }
    static let legacyLink = "/usr/local/bin/tunnels"

    struct Status { var installed: Bool; var inPath: Bool; var text: String }

    static func status() -> Status {
        let fm = FileManager.default
        for path in [linkPath, legacyLink] {
            if let dest = try? fm.destinationOfSymbolicLink(atPath: path), dest == helperPath {
                let dir = (path as NSString).deletingLastPathComponent
                let inPath = shellPath().contains(dir)
                return Status(installed: true, inPath: inPath, text: "is installed in \((dir as NSString).abbreviatingWithTildeInPath)")
            }
        }
        return Status(installed: false, inPath: false, text: "Pause, resume and list tunnels from Terminal")
    }

    /// Returns a message when it fails.
    static func install() -> String? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: (linkPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            if (try? fm.destinationOfSymbolicLink(atPath: linkPath)) != nil { try fm.removeItem(atPath: linkPath) }
            if fm.fileExists(atPath: linkPath) { return "\(linkPath) already exists and is not a link to Tunnels. Remove it first." }
            try fm.createSymbolicLink(atPath: linkPath, withDestinationPath: helperPath)
            return nil
        } catch {
            return "Could not install the command: \(error.localizedDescription)"
        }
    }

    static func uninstall() {
        if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath), dest == helperPath {
            try? FileManager.default.removeItem(atPath: linkPath)
        }
    }

    /// The PATH a login shell sees (the app's own PATH is minimal).
    static func shellPath() -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", "echo $PATH"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

/// Shown only in builds that can update themselves (see `Updates`).
struct UpdatesSection: View {
    @ObservedObject private var updates = Updates.shared

    var body: some View {
        Section("Updates") {
            Toggle("Check for updates automatically", isOn: Binding(
                get: { updates.checksAutomatically },
                set: { updates.checksAutomatically = $0 }))
            Toggle(isOn: Binding(get: { updates.notifyUpdates }, set: { updates.notifyUpdates = $0 })) {
                Text("Tell me when an update is available")
                Text("A quiet note at the top of the panel and one notification per new version, instead of a window popping up.")
            }
            if let a = updates.available {
                HStack {
                    Text("Tunnels \(a.version) is available.")
                    Spacer()
                    Button("What's new") { updates.openNotes() }
                    Button("Install…") { updates.checkNow() }
                }
            }
            HStack {
                Text("Updates are signed, and Tunnels checks the signature before it installs one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Check Now") { updates.checkNow() }
                    .disabled(!updates.canCheck)
            }
        }
    }
}
