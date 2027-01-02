import AppKit
import SwiftUI
import TunnelsCore
import UniformTypeIdentifiers

// Settings, inside the window: the pages in the sidebar's place, the
// settings beside them.

struct SettingsSidebar: View {
    let page: SettingsPage
    @ObservedObject private var nav = MainNav.shared
    @State private var search = ""

    private static func glyph(_ p: SettingsPage) -> Glyph {
        switch p {
        case .general: return .sliders
        case .appearance: return .look
        case .shortcuts: return .keyboard
        case .openWith: return .open
        case .keys: return .key
        case .agents: return .spark
        case .advanced: return .log
        case .about: return .info
        }
    }

    var body: some View {
        let pages = SettingsPage.search(search)
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 52).background(WindowDrag())
            Button { nav.leaveSettings() } label: {
                HStack(spacing: 6) { Icon(.back, 16); Text("Back to Tunnels").font(.system(size: 13.5, weight: .medium)) }
                    .foregroundStyle(Tint.link).padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            HStack(spacing: 8) {
                Icon(.search, 14).foregroundStyle(Tint.dim)
                TextField("", text: $search, prompt: Text("Search settings").foregroundColor(Tint.dim))
                    .textFieldStyle(.plain).font(.system(size: 13)).accessibilityLabel("Search settings")
                    .onSubmit { if let p = pages.first { nav.go(.settings(p)) } }
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(Tint.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Tint.edge))
            .padding(.top, 8).padding(.bottom, 12)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(pages) { p in
                        NavRow(glyph: Self.glyph(p), title: p.title, on: p == page, color: p == page ? Tint.blue : Tint.dim) { nav.go(.settings(p)) }
                    }
                    if pages.isEmpty { Text("Nothing matches.").font(.system(size: 13)).foregroundStyle(Tint.dim).padding(10) }
                }
            }
            .scrollIndicators(.never)
        }
        .padding(.horizontal, 10).padding(.bottom, 10)
        .frame(width: 236)
        .background(Tint.side)
        .overlay(alignment: .trailing) { Tint.line.frame(width: 1) }
    }
}

struct SettingsContent: View {
    let page: SettingsPage

    var body: some View {
        VStack(spacing: 0) {
            PageBar(page.title)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) { content }
                    .frame(maxWidth: 680)
                    .padding(EdgeInsets(top: 12, leading: 24, bottom: 24, trailing: 24))
                    .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .general: GeneralPage()
        case .appearance: AppearancePage()
        case .shortcuts: ShortcutsPage()
        case .openWith: OpenWithSettings()
        case .keys: KeysSettings()
        case .agents: AIPage()
        case .advanced: AdvancedPage()
        case .about: AboutPage()
        }
    }
}

// MARK: - Pieces

/// A heading over a white box of settings.
struct SetGroup<Rows: View>: View {
    let title: String
    /// Said above the settings, when something keeps them from working.
    var note: AnyView?
    @ViewBuilder let rows: Rows
    init(_ title: String, note: AnyView? = nil, @ViewBuilder rows: () -> Rows) { self.title = title; self.note = note; self.rows = rows() }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
            note
            VStack(spacing: 0) { rows }.whiteCard()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One setting: its name, a line about it, and its control.
struct SetRow<Control: View>: View {
    let title: String
    let text: String
    var warning: String?
    var last = false
    @ViewBuilder let control: Control
    @Environment(\.aiScreen) private var ai

    init(_ title: String, _ text: String = "", warning: String? = nil, last: Bool = false, @ViewBuilder control: () -> Control) {
        self.title = title
        self.text = text
        self.warning = warning
        self.last = last
        self.control = control()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: ai ? 14 : 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13.5, weight: .medium))
                    if let warning {
                        Text(warning).font(.system(size: 12.5)).foregroundStyle(Tint.amber)
                    } else if !text.isEmpty {
                        Text(text).font(.system(size: 12.5)).foregroundStyle(Tint.dim).padding(.vertical, ai ? 1.5 : 0)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                control
            }
            .padding(.horizontal, ai ? 14 : 16).padding(.vertical, 12)
            .frame(minHeight: ai ? nil : 52)
            if !last { Rule() }
        }
    }
}

/// A setting that is a switch.
struct SetSwitch: View {
    let title: String
    let text: String
    var warning: String?
    var last = false
    @Binding var on: Bool

    init(_ title: String, _ text: String = "", warning: String? = nil, last: Bool = false, on: Binding<Bool>) {
        self.title = title
        self.text = text
        self.warning = warning
        self.last = last
        _on = on
    }

    var body: some View {
        SetRow(title, text, warning: warning, last: last) { Toggle(title, isOn: $on).toggleStyle(Switch()) }
    }
}

// MARK: - General

private struct GeneralPage: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var updates = Updates.shared
    @ObservedObject private var notifier = Notifier.shared

    var body: some View {
        SetGroup("Starting") {
            SetSwitch("Open at login", "Your tunnels come up when you log in, without opening the window", last: true,
                      on: Binding(get: { model.openAtLogin }, set: { model.setOpenAtLogin($0) }))
        }
        SetGroup("Notifications", note: notifier.blocked ? AnyView(BlockedNotifications()) : nil) {
            SetSwitch("When a tunnel stops for good", "A refused key, a changed server identity, or a port that's taken", on: $model.notifyStops)
            SetSwitch("When it's back after a long drop", "Only after more than 5 minutes down, never for short drops", on: $model.notifyBack)
            SetRow("When a long command ends", "In a session you aren't looking at. The server needs command marks: click an arrow at the top of its session to add them.") {
                HStack(spacing: 12) {
                    PickMenu("After " + Self.span(model.watchSettings.longerThan)) {
                        Picker("Longer than", selection: $model.notifyCommandsAfter) {
                            ForEach(SessionWatch.Settings.choices, id: \.self) { Text("After " + Self.span($0)).tag($0) }
                        }
                        .pickerStyle(.inline).labelsHidden()
                    }
                    .disabled(!model.notifyCommands)
                    Toggle("When a long command ends", isOn: $model.notifyCommands).toggleStyle(Switch())
                }
            }
            SetSwitch("When a program on a server needs you", "A coding agent waiting for an answer, for example. At most one a minute for each session.",
                      last: !updates.isOn, on: $model.notifyNeedsYou)
            if updates.isOn {
                SetSwitch("When an update is available", Wording.updateSwitch, last: true,
                          on: Binding(get: { updates.notifyUpdates }, set: { updates.notifyUpdates = $0 }))
            }
        }
        HStack(alignment: .top, spacing: 10) {
            Icon(.shield, 15)
            Text("A notification from a session shows the host's name and the time only. Never the command, its output, or words the server sent.")
                .font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(Tint.dim)
        .padding(.horizontal, 4)
        SetGroup("Your tunnel list") {
            SetRow("Import tunnels", "From a file made with Export. They start paused.") { Button("Import…") { TunnelFiles.importList() }.buttonStyle(.pill()) }
            SetRow("Export tunnels", "Names, servers and key paths. Never the keys.") { Button("Export…") { TunnelFiles.exportList() }.buttonStyle(.pill()) }
            SetRow("Add servers from ~/.ssh/config", "Pick the ones you use with ssh today", last: true) {
                Button("Choose…") { model.show(.onboarding) }.buttonStyle(.pill())
            }
        }
        if let n = model.notice { NoteBar(text: n) { Button("OK") { model.notice = nil }.buttonStyle(.pill(.soft, 28)) } }
    }
}

extension GeneralPage {
    /// "30 seconds", "1 minute".
    fileprivate static func span(_ s: TimeInterval) -> String {
        s < 60 ? "\(Int(s)) seconds" : s < 120 ? "1 minute" : "\(Int(s / 60)) minutes"
    }
}

/// macOS blocks Tunnels' notifications: say so, and open the place to allow them.
private struct BlockedNotifications: View {
    var body: some View {
        HStack(spacing: 12) {
            Icon(.warning, 18)
            (Text(Wording.notificationsBlocked).fontWeight(.semibold) + Text(" " + Wording.notificationsBlockedEffect))
                .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Open System Settings…") { Notifier.shared.openSystemSettings() }.buttonStyle(.pill())
        }
        .foregroundStyle(Tint.amber)
        .padding(EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 10))
        .background(Tint.amberBack, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .contain)
        .onAppear { Notifier.shared.refreshPermission() }
    }
}

@MainActor
enum TunnelFiles {
    static func importList() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url { AppModel.shared.importTunnels(from: url) }
    }

    static func exportList() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "tunnels-export.json"
        NSApp.activate()
        if panel.runModal() == .OK, let url = panel.url { AppModel.shared.exportTunnels(to: url) }
    }
}

// MARK: - Appearance

private struct AppearancePage: View {
    @AppStorage(Appearance.key) private var look: Appearance = .system
    @ObservedObject private var presence = Presence.shared

    var body: some View {
        SetGroup("Look") {
            HStack(spacing: 28) {
                ForEach(Appearance.allCases) { a in LookTile(look: a, on: look == a) { look = a; a.apply() } }
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        ThemeGallery()
        SetGroup("Terminal text and sessions") { TerminalTextRows() }
        SetGroup("Where Tunnels shows up") {
            SetSwitch("Menu bar icon", "Status at a glance, and quick switches", on: $presence.menuIcon)
            SetRow("Dock icon", "So you can always reach the window, even when the menu bar is full",
                   warning: presence.menuIcon ? nil : "Always on while the menu bar icon is off, so you can reach the window") {
                PickMenu((presence.menuIcon ? presence.dock : .always).title) {
                    Picker("Dock icon", selection: $presence.dock) { ForEach(AppPresence.Dock.allCases, id: \.self) { Text($0.title).tag($0) } }
                        .pickerStyle(.inline).labelsHidden()
                }
                .disabled(!presence.menuIcon)
            }
            SetRow("Clicking the menu bar icon", last: true) {
                PickMenu(presence.click.title) {
                    Picker("Clicking the menu bar icon", selection: $presence.click) { ForEach(AppPresence.MenuClick.allCases, id: \.self) { Text($0.title).tag($0) } }
                        .pickerStyle(.inline).labelsHidden()
                }
                .disabled(!presence.menuIcon)
            }
        }
    }
}

/// The terminal's themes, each shown in its own colours. A theme never
/// changes the app's look.
private struct ThemeGallery: View {
    @ObservedObject private var model = TerminalModel.shared
    @State private var shown = ThemesShown.all

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("Terminal theme").font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Text("\(shown.count) themes").font(.system(size: 12.5)).foregroundStyle(Tint.dim)
                ThemeFilter(shown: $shown)
            }
            ThemeGrid(shown: shown, columns: 4, gap: 14, rowGap: 16, spacing: 12,
                      first: .init(name: TerminalTheme.sameAsApp, halves: [.appLight, .appDark], on: model.themeName == TerminalTheme.sameAsApp) {
                          model.themeName = TerminalTheme.sameAsApp
                      },
                      chosen: model.themeName) { model.themeName = $0 }
                .padding(EdgeInsets(top: 18, leading: 18, bottom: 16, trailing: 18))
                .whiteCard()
            Text("Only the terminal text area. The menu and windows never change with it. A host can have its own theme.")
                .font(.system(size: 12.5)).foregroundStyle(Tint.dim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The terminal's font, and whether sessions stay on the server.
private struct TerminalTextRows: View {
    @ObservedObject private var model = TerminalModel.shared
    @ObservedObject private var workspaces = WorkspacesModel.shared

    private var fontWords: String {
        (model.fontName.isEmpty ? "SF Mono" : model.fontName) + ", \(Int(model.fontSize)) pt"
    }

    var body: some View {
        SetRow("Font") {
            PickMenu(fontWords) {
                Picker("Size", selection: $model.fontSize) {
                    ForEach(Array(stride(from: TerminalFont.sizes.lowerBound, through: TerminalFont.sizes.upperBound, by: 1)), id: \.self) {
                        Text("\(Int($0)) pt").tag($0)
                    }
                }
                Divider()
                Picker("Font", selection: $model.fontName) {
                    Text("SF Mono").tag("")
                    ForEach(model.monospacedFonts, id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.inline).labelsHidden()
            }
        }
        SetRow("Keep sessions", "Joins the session \"\(Reattach.sessionName)\" on the server when tmux or zellij is there, so lost Wi-Fi loses nothing. A host can have its own choice.") {
            PickMenu(words(model.reattach)) {
                Picker("Keep sessions", selection: $model.reattach) { ForEach(Reattach.allCases, id: \.self) { Text(words($0)).tag($0) } }
                    .pickerStyle(.inline).labelsHidden()
            }
        }
        SetRow("After a restart", "The sessions that were open when Tunnels closed: hosts, folders and layout. Never what they printed.", last: true) {
            PickMenu(words(workspaces.choice)) {
                Picker("After a restart", selection: $workspaces.choice) { ForEach(LastSessions.Choice.allCases, id: \.self) { Text(words($0)).tag($0) } }
                    .pickerStyle(.inline).labelsHidden()
            }
        }
    }

    private func words(_ c: LastSessions.Choice) -> String {
        switch c {
        case .ask: return "Ask me"
        case .bringBack: return "Bring the sessions back"
        case .startEmpty: return "Start empty"
        }
    }

    private func words(_ r: Reattach) -> String { r == .off ? "New each time" : "Keep with \(r.rawValue)" }
}

/// A small picture of the window in a look.
private struct LookTile: View {
    let look: Appearance
    let on: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            VStack(spacing: 8) {
                HStack(spacing: 0) {
                    if look != .dark { half.environment(\.colorScheme, .light) }
                    if look != .light { half.environment(\.colorScheme, .dark) }
                }
                .frame(width: 176, height: 104)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).inset(by: on ? -3 : -1)
                    .strokeBorder(on ? Tint.blue : Tint.edge, lineWidth: on ? 3 : 1))
                HStack(spacing: 5) {
                    if on { Icon(.check, 14, weight: 2.6).foregroundStyle(Tint.blue) }
                    Text(look.title).font(.system(size: 13, weight: on ? .semibold : .regular))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(look.title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var half: some View {
        GeometryReader { g in
            HStack(spacing: 0) {
                Tint.side.frame(width: g.size.width * 0.3).overlay(alignment: .trailing) { Tint.line.frame(width: 1) }
                VStack(alignment: .leading, spacing: 6) {
                    Capsule().fill(Tint.text).frame(width: g.size.width * 0.35, height: 6)
                    RoundedRectangle(cornerRadius: 4).fill(Tint.selected).frame(height: 12)
                    RoundedRectangle(cornerRadius: 4).fill(Tint.well).frame(height: 12)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 12).padding(.horizontal, 10)
            }
        }
        .background(Tint.window)
    }
}

// MARK: - Shortcuts

private struct ShortcutsPage: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var hotkey = PanelHotkey.shared

    var body: some View {
        SetGroup("From any app") {
            SetRow("Open the menu", "Press the keys again to close it",
                   warning: hotkey.isOn && !hotkey.registered ? "Another app already uses \(hotkey.choice.label). Pick other keys." : nil) {
                HStack(spacing: 12) {
                    if hotkey.isOn {
                        PickMenu(hotkey.choice.label) {
                            Picker("Keys", selection: $hotkey.choiceRaw) { ForEach(PanelHotkey.Choice.allCases) { Text($0.label).tag($0.rawValue) } }
                                .pickerStyle(.inline).labelsHidden()
                        }
                    }
                    Toggle("Open the menu from any app", isOn: $hotkey.isOn).toggleStyle(Switch())
                }
            }
            SetRow("Quick share", "Pick a dev server on this Mac and get a public link",
                   warning: hotkey.quickShareOn && !hotkey.quickShareRegistered ? "Another app already uses ⌃⌥S." : nil) {
                HStack(spacing: 12) { Key("⌃⌥S"); Toggle("Quick share from any app", isOn: $hotkey.quickShareOn).toggleStyle(Switch()) }
            }
            SetRow("Connect or find anything", "The window, with ⌘K open",
                   warning: hotkey.terminalOn && !hotkey.terminalRegistered ? "Another app already uses ⌃⌥K." : nil, last: true) {
                HStack(spacing: 12) { Key("⌃⌥K"); Toggle("Connect or find from any app", isOn: $hotkey.terminalOn).toggleStyle(Switch()) }
            }
        }
        SetGroup("In the window") {
            let keys = [("Connect or find anything", "⌘K"), ("New tunnel", "⌘N"), ("New session", "⌘T"), ("Find in the terminal", "⌘F"),
                        ("Type in several sessions, or stop", "⌥⌘I"),
                        ("Larger or smaller terminal text", "⌘+ and ⌘−"),
                        ("Tunnels, Terminal, Shared links", "⌘1 to ⌘3"), ("Show or hide a session's files", "⌘4"), ("Hide or show the sidebar", "⌃⌘S"), ("Settings", "⌘,")]
            ForEach(keys, id: \.0) { k in SetRow(k.0, last: k.0 == keys.last?.0) { Key(k.1) } }
        }
        SetGroup("Other apps") {
            SetRow("Shortcuts app", "It lists Tunnels' actions: Start Tunnel, Share a Port and more") {
                Button("Open Shortcuts") {
                    if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") { NSWorkspace.shared.open(u) }
                }
                .buttonStyle(.pill())
            }
            SetRow("Links", "tunnels://pause/NAME, resume, toggle, reconnect or copy-link. @GROUP works for a whole group.", last: true) {
                Button("Copy example") { model.copy("tunnels://toggle/@Work", toast: "Copied tunnels://toggle/@Work") }.buttonStyle(.pill())
            }
        }
    }
}

// MARK: - Advanced and About

private struct AdvancedPage: View {
    @EnvironmentObject private var model: AppModel
    @State private var showNames = false
    @State private var cli = CommandLineTool.status()
    /// False once a shell was asked and doesn't look in the command's folder.
    @State private var inPath = true

    var body: some View {
        SetGroup("Sharing") {
            SetSwitch("Keep the Mac awake while sharing", "It won't go to sleep by itself while a link is live. The screen can still turn off.", last: true,
                      on: $model.keepAwakeWhileSharing)
        }
        SetGroup("Command line") {
            SetRow("The tunnels command", cli.installed ? "It " + cli.text : cli.text, last: !(cli.installed && !inPath)) {
                if cli.installed {
                    Button("Uninstall") { CommandLineTool.uninstall(); cli = CommandLineTool.status() }.buttonStyle(.pill())
                } else {
                    Button("Install") {
                        if let error = CommandLineTool.install() { model.notice = error }
                        cli = CommandLineTool.status()
                    }
                    .buttonStyle(.pill())
                }
            }
            if cli.installed && !inPath {
                Text("Add ~/.local/bin to your PATH, for example: echo 'export PATH=\"$HOME/.local/bin:$PATH\"' >> ~/.zshrc")
                    .font(.system(size: 12.5)).foregroundStyle(Tint.dim).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        }
        .task(id: cli.folder) {
            guard let folder = cli.folder else { inPath = true; return }
            let found = await CommandLineTool.inShellPath(folder)
            if !Task.isCancelled { inPath = found }
        }
        FolderGroup(installed: cli.installed)
        SetGroup("For a bug report") {
            SetRow("Diagnostics", "Versions, each tunnel's setup and state, recent events and ssh's last lines. Never keys or passphrases.") {
                Button("Copy") { model.copyDiagnostics(showNames: showNames) }.buttonStyle(.pill())
            }
            SetSwitch("Include tunnel, server and user names", "Off, names, addresses, key paths and fingerprints are replaced, so it is safe to post", last: true, on: $showNames)
        }
        SetGroup("Files") {
            SetRow("The tunnel list", "tunnels.json, on this Mac only", last: true) {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([AppPaths.tunnelsFile]) }.buttonStyle(.pill())
            }
        }
        if let n = model.notice { NoteBar(text: n) { Button("OK") { model.notice = nil }.buttonStyle(.pill(.soft, 28)) } }
    }
}

/// The projects whose tunnels start when a shell enters their folder: the
/// second yes of `tunnels project`, to give or take back here.
private struct FolderGroup: View {
    let installed: Bool
    @EnvironmentObject private var model: AppModel
    @State private var approvals = ProjectApprovals.load()

    var body: some View {
        let projects = model.projects
        SetGroup("Start a project's tunnels in its folder") {
            if projects.isEmpty {
                SetRow("No project here yet", "Run tunnels project in a folder with a \(ProjectFile.fileName)") { EmptyView() }
            }
            ForEach(projects) { p in
                let folder = SafeText.line((p.directory as NSString).abbreviatingWithTildeInPath)
                if let text = try? ProjectFile.read((p.directory as NSString).appendingPathComponent(ProjectFile.fileName)), approvals.approved[p.directory] == text {
                    SetSwitch(SafeText.line(p.name), "\(folder) · \(SafeText.line(p.tunnels.map(\.name).joined(separator: ", ")))",
                              on: Binding(get: { approvals.startsInFolder(p.directory, text: text) }, set: { set($0, p.directory, text) }))
                } else {
                    SetRow(SafeText.line(p.name), "\(folder) · its \(ProjectFile.fileName) changed: approve it again with tunnels project") {
                        HStack(spacing: 6) { Icon(.warning, 16); Text("Off").font(.system(size: 13, weight: .medium)) }.foregroundStyle(Tint.amber)
                    }
                }
            }
            SetRow("Your shell", "Add this line to \(ShellHook.file(shell)). Tunnels never changes that file.",
                   warning: installed ? nil : "Install the tunnels command above first", last: true) {
                Button { model.copy(ShellHook.line(shell), toast: "Copied the line for \(ShellHook.file(shell))") } label: { Tag("Copy the line", .copy) }
                    .buttonStyle(.pill()).disabled(!installed)
            }
        }
        .onAppear { approvals = ProjectApprovals.load() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in approvals = ProjectApprovals.load() }
    }

    private var shell: String {
        let s = ((ProcessInfo.processInfo.environment["SHELL"] ?? "") as NSString).lastPathComponent
        return ShellHook.shells.contains(s) ? s : "zsh"
    }

    private func set(_ on: Bool, _ directory: String, _ text: String) {
        var a = ProjectApprovals.load()
        if a.setStartsInFolder(on, directory, text: text) { try? a.save() }
        approvals = a
    }
}

private struct AboutPage: View {
    @ObservedObject private var updates = Updates.shared

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? TunnelsVersion.string
        return (info?["CFBundleVersion"] as? String).map { "\(short) (\($0))" } ?? short
    }

    private func link(_ title: String, _ path: String) -> some View {
        Button(title) { NSWorkspace.shared.open(URL(string: "https://github.com/k4but0s4n/tunnels" + path)!) }.buttonStyle(.pill())
    }

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 88, height: 88).accessibilityHidden(true)
            Text("Tunnels").font(.system(size: 20, weight: .bold))
            Text("Version \(version)").font(.system(size: 13)).foregroundStyle(Tint.dim).textSelection(.enabled)
            HStack(spacing: 8) {
                link("What's new", "/releases")
                link("Documentation", "/tree/main/docs")
                link("Report a problem", "/issues")
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        SetGroup("Updates") {
            if updates.isOn {
                if let a = updates.available {
                    SetRow(Wording.updateReady(a.version), "Your tunnels restart for a few seconds while it installs") {
                        HStack(spacing: 6) {
                            Button("What's new") { updates.openNotes() }.buttonStyle(.pill())
                            Button("Install…") { updates.checkNow() }.buttonStyle(.pill(.primary))
                        }
                    }
                } else {
                    SetRow("Check for updates", "Updates are signed, and Tunnels checks the signature before it installs one") {
                        Button("Check now") { updates.checkNow() }.buttonStyle(.pill()).disabled(!updates.canCheck)
                    }
                }
                SetSwitch("Check for updates automatically", last: true,
                          on: Binding(get: { updates.checksAutomatically }, set: { updates.checksAutomatically = $0 }))
            } else {
                SetRow("Updates", "This copy was built without an update feed, so it can't update itself", last: true) {
                    Button("See releases") { NSWorkspace.shared.open(URL(string: "https://github.com/k4but0s4n/tunnels/releases/latest")!) }.buttonStyle(.pill())
                }
            }
        }
        SetGroup("License") {
            SetRow("Open source under the MIT License", "Copyright (c) 2026 Gianluca Busco Arre", last: true) { link("Read the license", "/blob/main/LICENSE") }
        }
        Text("Tunnels connects only to your servers. No account, no tracking, no telemetry.")
            .font(.system(size: 12.5)).foregroundStyle(Tint.dim).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
    }
}
