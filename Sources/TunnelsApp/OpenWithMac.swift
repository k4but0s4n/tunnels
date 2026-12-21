import AppKit
import SwiftUI
import TunnelsCore

/// Open with, new ports on the server, and the settings tab for them.
extension AppModel {
    /// The app a forward opens in on this Mac: the chosen one, or the next
    /// choice for its service when that app isn't installed.
    func openApp(_ f: Forward) -> OpenWith.App {
        let chosen = OpenWith.app(for: f, settings: openWith)
        if Self.installed(chosen) { return chosen }
        return OpenWith.choices(for: OpenWith.service(of: f)).first { Self.installed($0) } ?? .copyAddress
    }

    static func installed(_ app: OpenWith.App) -> Bool {
        app.bundleIDs.isEmpty || appURL(app) != nil
    }

    static func appURL(_ app: OpenWith.App) -> URL? {
        app.bundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }

    /// Opens a local forward in its app: the browser at its saved path,
    /// TablePlus or Postico at its address, or psql, redis-cli… in Terminal.
    func openInApp(_ f: Forward) {
        let app = openApp(f)
        if let command = OpenWith.command(for: f, app: app) {
            runInTerminal(command)
            return
        }
        switch app {
        case .copyAddress:
            copyAddress(f)
        case .browser:
            if let url = OpenWith.url(for: f, app: .browser) { NSWorkspace.shared.open(url) }
        default:
            guard let url = OpenWith.url(for: f, app: app), let appURL = Self.appURL(app) else { copyAddress(f); return }
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// A small .command file Terminal runs: no Automation permission needed.
    /// The command holds only a port number from Tunnels' own settings.
    private func runInTerminal(_ command: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-open", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = dir.appendingPathComponent("open-\(UUID().uuidString.prefix(8)).command")
        let script = "#!/bin/sh\nrm -f \"$0\"\n" + command + "\n"
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        } catch {
            copy(command, toast: "Copied \(command)")
            return
        }
        let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
            ?? URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    func newPorts(_ id: UUID) -> [SeenPort] { info[id]?.newPorts ?? [] }

    func forwardNewPort(_ t: Tunnel, _ p: SeenPort) {
        let r = manager.forwardNewPort(t.id, p)
        showToast(r.message ?? "")
    }

    func ignoreNewPort(_ t: Tunnel, _ p: SeenPort) {
        manager.ignoreNewPort(t.id, port: p.port)
        showToast(Wording.portIgnored(p.port, tunnel: t))
    }

    func saveOpenWith() {
        try? openWith.save()
    }
}

/// "New on Cloud: 3000 · node · seen 20 s ago  [Forward] [Ignore]"
struct NewPortRow: View {
    @EnvironmentObject private var model: AppModel
    let tunnel: Tunnel
    let port: SeenPort

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "sparkle")
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(Wording.newPortTitle(port, tunnel: tunnel))
                    .font(.callout.weight(.semibold))
                Text(Wording.newPortDetail(port, now: model.now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Button("Forward") { model.forwardNewPort(tunnel, port) }
                .prominentButton()
                .help("Add a forward from this Mac to port \(port.port) on \(tunnel.host)")
            Button("Ignore") { model.ignoreNewPort(tunnel, port) }
                .softButton()
                .help("Don't offer port \(port.port) again")
        }
        .controlSize(.small)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.08)))
        .accessibilityElement(children: .combine)
    }
}

/// Settings › Open with.
struct OpenWithSettings: View {
    @EnvironmentObject private var model: AppModel
    @State private var adding = false

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                Text("When you open a forward, Tunnels picks the app from what is listening on the server.")
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                // The table, as in the Open with mockup: one row per service,
                // its menu on the right, then your own rules.
                VStack(spacing: 0) {
                    row(header: true, title: Text("Service"), found: Text("Found by"), opens: AnyView(Text("Opens in")))
                    ForEach(OpenWith.Service.allCases, id: \.self) { s in
                        Divider()
                        row(title: Text(s.title), found: Text(s.foundBy), opens: AnyView(
                            Picker("Opens in", selection: binding(for: s)) {
                                ForEach(OpenWith.choices(for: s), id: \.self) { a in
                                    Text(a.title + (AppModel.installed(a) ? "" : " (not installed)")).tag(a)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 210)
                            .accessibilityLabel("\(s.title) opens in")))
                    }
                    ForEach(model.openWith.rules) { r in
                        Divider()
                        row(title: Text(r.process ?? "Port \(String(r.port ?? 0))"), found: Text(r.foundBy), opens: AnyView(
                            HStack(spacing: 8) {
                                Text(r.app.title).frame(width: 176, alignment: .leading)
                                Button {
                                    model.openWith.rules.removeAll { $0.id == r.id }
                                    model.saveOpenWith()
                                } label: { Image(systemName: "minus.circle") }
                                    .buttonStyle(.borderless)
                                    .help("Remove this rule")
                                    .accessibilityLabel("Remove the rule for \(r.foundBy)")
                            }))
                    }
                    Divider()
                    HStack {
                        Button("+ Add a rule") { adding = true }
                        Spacer()
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.1)))

                Toggle(isOn: $model.watchPorts) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Offer new ports on the server")
                        Text("Every 30 s over a connected tunnel's own connection, so no extra login")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $adding) { AddOpenWithRule { r in
            model.openWith.rules.append(r)
            model.saveOpenWith()
        } }
    }

    private func row(header: Bool = false, title: Text, found: Text, opens: AnyView) -> some View {
        HStack(spacing: 14) {
            title.font(header ? .callout : .body.weight(.semibold))
                .foregroundStyle(header ? .secondary : .primary)
                .frame(width: 112, alignment: .leading)
                .lineLimit(1)
            found.font(.callout).foregroundStyle(.secondary)
                .frame(minWidth: 90, maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
                .truncationMode(.tail)
            opens.font(header ? .callout : .body).foregroundStyle(header ? .secondary : .primary)
                .frame(width: 210, alignment: .leading)
        }
        .padding(.horizontal, 16).padding(.vertical, header ? 10 : 8)
    }

    private func binding(for s: OpenWith.Service) -> Binding<OpenWith.App> {
        Binding(get: { model.openWith.app(for: s) }, set: { a in
            model.openWith.apps[s] = a == OpenWith.defaultApp(for: s) ? nil : a
            model.saveOpenWith()
        })
    }
}

struct AddOpenWithRule: View {
    @Environment(\.dismiss) private var dismiss
    let onAdd: (OpenWith.Rule) -> Void
    @State private var byPort = false
    @State private var process = ""
    @State private var port = ""
    @State private var app: OpenWith.App = .copyAddress

    private var rule: OpenWith.Rule? {
        if byPort {
            guard let p = Int(port), (1...65535).contains(p) else { return nil }
            return OpenWith.Rule(port: p, app: app)
        }
        let name = process.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : OpenWith.Rule(process: name, app: app)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a rule").font(.title3.weight(.semibold))
            Picker("Found by", selection: $byPort) {
                Text("Program name").tag(false)
                Text("Port on the server").tag(true)
            }
            .pickerStyle(.segmented)
            if byPort {
                TextField("Port, such as 8123", text: $port)
            } else {
                TextField("Program, such as clickhouse", text: $process)
            }
            Picker("Opens in", selection: $app) {
                ForEach(OpenWith.App.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Add") { if let r = rule { onAdd(r); dismiss() } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(rule == nil)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}
