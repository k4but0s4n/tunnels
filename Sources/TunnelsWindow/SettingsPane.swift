import CTunnelsGTK
import Foundation
import TunnelsCore

enum SettingsTab: String, CaseIterable {
    case general, appearance, shortcuts, agents, about

    var title: String { self == .about ? "About and updates" : self == .agents ? Wording.AI.page : rawValue.capitalized }
    var glyph: Glyph { switch self { case .general: return .gear; case .appearance: return .brush; case .shortcuts: return .keyboard; case .agents: return .spark; case .about: return .info } }
    /// The settings there, for the search.
    var items: [String] {
        switch self {
        case .general: return ["Start your tunnels when you log in", "Open the window too", "Notifications: a tunnel stopped", "Notifications: a tunnel is back", "Notifications: a long command ended", "Notifications: a program needs you",
                               "Servers from ~/.ssh/config", "Import and export tunnels", "Keep this computer awake while sharing"]
        case .appearance: return ["Look: match the desktop, light or dark"] + (OmarchyTheme.current() == nil ? [] : ["Colours: follow Omarchy's theme"]) + ["Icon in the top bar", "Terminal theme", "Font and size", "Keep sessions with tmux or zellij"]
        case .shortcuts: return ["Keyboard shortcuts", "Shortcuts from any app"]
        case .agents: return ["Connect an AI: ChatGPT, Grok, Ollama or an API key", "What a question to an AI may include", "Agents that use Tunnels: Claude Code, Codex, Grok Build, Cursor", "What agents may do"]
        case .about: return ["Version", "Look for new versions", "What's new", "Documentation", "Report a problem", "Diagnostics for a bug report"]
        }
    }
}

final class SettingsPane: Pane {
    private var tab: SettingsTab { if case .settings(let t) = MainWindow.shared.page { return t }; return .general }
    private var atLogin: Bool?

    override func content() -> String { "\(tab) \(Preferences.load()) \(WindowSettings.shared) \(Service.shared.update ?? "") \(String(describing: atLogin)) \(Service.shared.running) \(tab == .agents ? "\(AI.shared.version) \(showsAgents) \(Agents.shared.signature)" : "")" }

    override func build() {
        let narrow = MainWindow.shared.room != .wide
        let rows: [W?]
        switch tab {
        case .general: rows = general()
        case .appearance: rows = appearance()
        case .shortcuts: rows = shortcutCards()
        case .agents: rows = aiSettings()
        case .about: rows = about()
        }
        let col = vbox(10, list: rows)
        let page = narrow ? pad(col, 6, 16, 20, 16) : center(size(pad(col, 6, 0, 24, 0), 640))
        // In a small window the pages are beside the title, not in a sidebar.
        let tabs = SettingsTab.allCases
        let bar = MainWindow.shared.bar(narrow ? "Settings" : tab.title, back: MainWindow.shared.sideHidden ? { MainWindow.shared.show(.tunnels) } : nil, find: false)
        fill(root, [bar, MainWindow.shared.sideHidden ? pad(segments(["General", "Look", "Keys", "AI", "About"], at: tabs.firstIndex(of: tab)!) { MainWindow.shared.show(.settings(tabs[$0])) }, 0, 16, 10, 16) : nil, keptScroll(page)])
    }

    // MARK: General

    private func general() -> [W?] {
        let p = Preferences.load(), s = WindowSettings.shared
        if atLogin == nil {
            background({ Spawn.which("systemctl").flatMap { Spawn.run($0, ["--user", "is-enabled", "tunnels"])?.status == 0 } ?? false }) { [self] v in atLogin = v; update(force: false) }
        }
        func note(_ title: String, _ sub: String, _ on: Bool, _ more: W? = nil, _ f: @escaping (inout Preferences) -> Void) -> W { line(title, sub, more, toggle(on, title) { _ in changePreferences(f) }) }
        let after = SessionWatch.Settings.choices
        let login = toggle(atLogin ?? false, "Start your tunnels") { [self] on in
            background({ Spawn.which("systemctl").flatMap { Spawn.run($0, ["--user", on ? "enable" : "disable", "tunnels"])?.status == 0 } ?? false }) { [self] ok in
                if !ok { MainWindow.shared.toast("systemd didn't take that change. In a terminal, run: systemctl --user status tunnels") }
                atLogin = nil
                update(force: true)
            }
        }
        enabled(login, atLogin != nil)
        return [heading("When you log in"),
                card([line("Start your tunnels", "The background service starts with your session. Closing this window never stops a tunnel.", login),
                      line("Open the window too", "", toggle(Autostart.opensWindow, "Open the window too") { Autostart.opensWindow = $0 })]),
                heading("Notifications"),
                card([note("A tunnel stopped for good", "", p.notifyStops) { $0.notifyStops.toggle() },
                      note("A tunnel is back after 5 minutes", "", p.notifyBack) { $0.notifyBack.toggle() },
                      line("A long command ended", "In a session you aren't looking at", choice(after.map { "After " + Wording.duration($0) }, at: after.firstIndex(of: s.notifyCommandsAfter) ?? 0) { WindowSettings.shared.notifyCommandsAfter = after[$0] },
                           toggle(s.notifyCommands, "A long command ended") { WindowSettings.shared.notifyCommands = $0 }),
                      line("A program needs you", "Such as a coding agent waiting for an answer", toggle(s.notifyNeedsYou, "A program needs you") { WindowSettings.shared.notifyNeedsYou = $0 })]),
                para("A notification from a session shows the host's name and the time only. Never the command, its output, or words the server sent.", "dim s"),
                heading("Sharing"),
                card([line("Keep this computer awake", "While a port is shared. The lid and Suspend still work.", toggle(p.keepAwakeWhileSharing, "Keep this computer awake while sharing") { on in changePreferences { $0.keepAwakeWhileSharing = on } })]),
                heading("Your tunnels"),
                card([line("Servers from ~/.ssh/config", "", button("Add…") { showWelcome() }),
                      line("Tunnel list", "Holds key paths, never keys", button("Import…") { importTunnels() }, button("Export…") { exportTunnels() })])]
    }

    // MARK: Appearance

    private func appearance() -> [W?] {
        let s = WindowSettings.shared, looks = WindowSettings.Look.allCases
        let first = [TerminalTheme.named(TerminalTheme.all.first { $0.name == s.theme }?.name ?? "Dracula", dark: true)]
        var show = [first[0].name]
        for n in ["Dracula", "Nord", "Gruvbox Dark"] where show.count < 2 && !show.contains(n) { show.append(n) }
        let same = themeTile(TerminalTheme.sameAsApp, [.appLight, .appDark], on: s.theme == TerminalTheme.sameAsApp) { WindowSettings.shared.theme = TerminalTheme.sameAsApp; Sessions.shared.restyle(); MainWindow.shared.refresh() }
        let tiles = hbox(12, list: [same] + show.compactMap { n in TerminalTheme.all.first { $0.name == n } }.map { t in
            themeTile(t.name, [t], on: s.theme == t.name) { WindowSettings.shared.theme = t.name; Sessions.shared.restyle(); MainWindow.shared.refresh() }
        })
        gtk_box_set_homogeneous(tg_box(tiles), 1)
        let fonts = monoFonts(), sizes = Array(9...28), modes = Reattach.allCases
        return [heading("The app"),
                card([line("Look", "", segments(["Match the desktop", "Light", "Dark"], at: looks.firstIndex(of: s.look) ?? 0) { WindowSettings.shared.look = looks[$0]; onMain { Style.shared.apply(); Sessions.shared.restyle(); MainWindow.shared.refresh() } })]
                     + (OmarchyTheme.current() == nil ? [] : [line("Follow Omarchy's theme", "While it matches the desktop", toggle(s.omarchyColors, "Follow Omarchy's theme") { WindowSettings.shared.omarchyColors = $0; onMain { Style.shared.apply() } })])
                     + [line("Icon in the top bar", "From your next login. GNOME needs the AppIndicator extension; Ubuntu has it.", toggle(Autostart.tray, "Icon in the top bar") { Autostart.tray = $0 })]),
                heading("Terminal theme", button("See all \(TerminalTheme.all.count)", nil, .link) { pickTheme(for: nil) }), tiles,
                heading("Sessions"),
                card([line("Font", "", choice(["Best one here"] + fonts, at: (fonts.firstIndex(of: s.font) ?? -1) + 1, search: true) { WindowSettings.shared.font = $0 == 0 ? "" : fonts[$0 - 1]; Sessions.shared.restyle() },
                           choice(sizes.map { "\($0) pt" }, at: sizes.firstIndex(of: Int(s.fontSize)) ?? 4) { WindowSettings.shared.fontSize = Double(sizes[$0]); Sessions.shared.restyle() }),
                      line("Keep sessions on the server", "So a closed session loses nothing", segments(["Off", "tmux", "zellij"], at: modes.firstIndex { $0.rawValue == s.reattach } ?? 0) { WindowSettings.shared.reattach = modes[$0].rawValue })])]
    }

    // MARK: About

    private func about() -> [W?] {
        let v = Service.shared.update
        func link(_ s: String, _ url: String) -> W { pressable(hbox(8, wide(text(s, "sb")), drawn(.open, 16)), "row", name: s) { openLink(url) } }
        let repo = "https://github.com/" + UpdateCheck.repository
        let title = text("Tunnels \(TunnelsVersion.string)", "b xl")
        return [center(css("acc", drawn(.tunnel, 56))), center(title), center(text("Free and open source, MIT License", "dim s")), center(text("Copyright (c) 2026 Gianluca Busco Arre", "dim s")),
                v.map { note(Wording.updateReady($0) + ". Update it the way you installed it; “tunnels update” in a terminal does that too.", .info, button("See it", nil, .link) { openLink(UpdateCheck.releasePage(v!)) }) },
                heading("Updates"),
                card([line("Look for new versions once a day", "Asks GitHub for the newest version's number. Nothing about you is sent.", toggle(Preferences.load().checkUpdates, "Look for new versions once a day") { on in
                    changePreferences { $0.checkUpdates = on }
                    Service.shared.ask(ControlRequest(command: "update-reload"))
                })]),
                heading("Links"),
                card([link("What's new", repo + "/releases"), link("Documentation", repo + "#readme"), link("Report a problem", repo + "/issues"), link("Read the license", repo + "/blob/main/LICENSE"),
                      line("Diagnostics for a bug report", "Versions and states. Server names are left out.", button("Copy", .copy) {
                          Service.shared.ask(ControlRequest(command: "diagnostics")) { r in if let t = r?.message, r?.ok == true { copy(t, toast: "Copied. Read it before you paste it anywhere.") } else { MainWindow.shared.toast(r?.message ?? Service.notRunning) } }
                      })]),
                para("Tunnels connects only to your servers. No account, no tracking, no telemetry.", "dim s")]
    }
}

/// What the desktop starts when you log in, by the files it reads.
enum Autostart {
    private static var folder: URL {
        let x = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory() + "/.config"
        return URL(fileURLWithPath: x).appendingPathComponent("autostart")
    }
    private static func write(_ name: String, _ text: String?) {
        let f = folder.appendingPathComponent(name)
        do {
            guard let text else { if FileManager.default.fileExists(atPath: f.path) { try FileManager.default.removeItem(at: f) }; return }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: f, atomically: true, encoding: .utf8)
        } catch { MainWindow.shared.toast("Couldn't change \(tilde(f.path)): \(error.localizedDescription)") }
    }
    private static func isOn(_ name: String) -> Bool {
        let mine = folder.appendingPathComponent(name).path, all = "/etc/xdg/autostart/" + name
        guard let s = try? String(contentsOfFile: FileManager.default.fileExists(atPath: mine) ? mine : all, encoding: .utf8) else { return false }
        return !s.split(separator: "\n").contains("Hidden=true")
    }
    private static func entry(_ name: String, _ exec: String, hidden: Bool = false) -> String {
        "[Desktop Entry]\nType=Application\nName=\(name)\nExec=\(exec)\nIcon=io.github.k4but0s4n.Tunnels\nTerminal=false\n" + (hidden ? "Hidden=true\n" : "")
    }

    static var opensWindow: Bool {
        get { isOn("io.github.k4but0s4n.Tunnels.desktop") }
        set { write("io.github.k4but0s4n.Tunnels.desktop", newValue ? entry("Tunnels", "tunnels-app") : nil) }
    }
    /// The package's own file starts it for everyone; one here says no.
    static var tray: Bool {
        get { isOn("tunnels-tray.desktop") }
        set { write("tunnels-tray.desktop", entry("Tunnels tray", (Spawn.which("tunnels") ?? "tunnels") + " tray --quiet", hidden: !newValue)) }
    }
}
