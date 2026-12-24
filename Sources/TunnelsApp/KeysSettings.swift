import AppKit
import SwiftUI
import TunnelsCore

struct KeysSettings: View {
    @EnvironmentObject private var model: AppModel
    @State private var rows: [KeyRow] = []

    struct KeyRow: Identifiable {
        var id: String { path }
        var path: String
        var usedBy: [String]
        var health: Health
        var status: String

        enum Health { case ready, locked, bad }
        /// A shape and a colour, beside the words.
        var look: (glyph: Glyph, color: Color, back: Color) {
            switch health {
            case .ready: return (.check, Tint.green, Tint.greenBack)
            case .locked: return (.lock, Tint.amber, Tint.amberBack)
            case .bad: return (.warning, Tint.red, Tint.redBack)
            }
        }
    }

    var body: some View {
        SetGroup("Keys your tunnels use") {
            if rows.isEmpty { SetRow("No tunnels yet", last: true) { EmptyView() } }
            ForEach(rows) { r in
                HStack(spacing: 12) {
                    Icon(r.look.glyph, 16, weight: 2.4).foregroundStyle(r.look.color).frame(width: 30, height: 30).background(r.look.back, in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text((r.path as NSString).abbreviatingWithTildeInPath).font(.system(size: 13, weight: .medium, design: .monospaced))
                        Text(r.status).font(.system(size: 12.5))
                        Text("Used by " + r.usedBy.joined(separator: ", ")).font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                if r.id != rows.last?.id { Rule() }
            }
        }
        .task { await load() }
        SetGroup("Keys with a passphrase") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Tunnels never asks for a passphrase. Add the key to the macOS Keychain once, in Terminal:").font(.system(size: 13))
                CodeLine("ssh-add --apple-use-keychain ~/.ssh/your_key")
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
        SetGroup("Staying unbanned") {
            Text("Each tunnel offers only its own key, never more than 3 logins go to one server in 10 minutes (10 on your own network, such as 10.x, 192.168.x or a .lan or .lab name), and a tunnel stops after the server refuses its key twice. These rules can't be turned off.")
                .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
        }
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
                    return KeyRow(path: title, usedBy: names, health: .locked, status: m)
                }
                return KeyRow(path: title, usedBy: names, health: .ready,
                              status: "Ready · \(k.agentName) offers it (it may ask you to approve each login)")
            }
        }.value
        rows = agentRows
        rows += await Task.detached { () -> [KeyRow] in
            list.map { path, names in
                if let p = TunnelValidator.keyProblem(path) {
                    return KeyRow(path: path, usedBy: names, health: .bad, status: p)
                }
                let dummy = Tunnel(name: "", host: "", user: "", keyPath: path, forwards: [])
                if KeyInspector.isEncrypted(path: path) {
                    if StandardPreflight().check(dummy) == nil {
                        return KeyRow(path: path, usedBy: names, health: .ready, status: "Has a passphrase · unlocked in the Keychain")
                    }
                    return KeyRow(path: path, usedBy: names, health: .locked,
                                  status: "Has a passphrase · not unlocked. Run ssh-add --apple-use-keychain \(shellQuote(path))")
                }
                return KeyRow(path: path, usedBy: names, health: .ready, status: "Ready · no passphrase")
            }
        }.value
    }
}

/// Puts the `tunnels` command in ~/.local/bin as a link into the app, so no
/// administrator password is needed.
enum CommandLineTool {
    static var helperPath: String { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tunnels").path }
    static var linkPath: String { NSHomeDirectory() + "/.local/bin/tunnels" }
    static let legacyLink = "/usr/local/bin/tunnels"

    /// `folder`: where the link is, nil when it isn't installed.
    struct Status { var folder: String?; var installed: Bool { folder != nil }; var text: String }

    /// Looks at the link only. It is read while a page is drawn, so it must
    /// never start a program (see `inShellPath`).
    static func status() -> Status {
        let fm = FileManager.default
        for path in [linkPath, legacyLink] {
            if let dest = try? fm.destinationOfSymbolicLink(atPath: path), dest == helperPath {
                let dir = (path as NSString).deletingLastPathComponent
                return Status(folder: dir, text: "is installed in \((dir as NSString).abbreviatingWithTildeInPath)")
            }
        }
        return Status(folder: nil, text: "Pause, resume and list tunnels from Terminal")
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

    /// Whether a login shell finds commands in `folder` (the app's own PATH is
    /// minimal). Runs the person's zsh startup files, so never on the main thread.
    static func inShellPath(_ folder: String) async -> Bool {
        await Task.detached {
            let path = Spawn.run("/bin/zsh", ["-lc", "echo $PATH"])?.stdout ?? ""
            return path.split(whereSeparator: { $0 == ":" || $0.isNewline }).contains { $0 == folder }
        }.value
    }
}
