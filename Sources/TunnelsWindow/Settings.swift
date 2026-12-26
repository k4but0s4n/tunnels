import Foundation
import TunnelsCore

/// The window's own settings, in `window.json` beside the tunnels. What the
/// service reads too (notifications, updates) stays in `Preferences`.
struct WindowSettings: Codable, Equatable {
    enum Look: String, Codable, CaseIterable { case desktop, light, dark }

    var look = Look.desktop
    var omarchyColors = true
    var sidebarHidden = false
    var width = 1180, height = 760
    var foldedGroups: [String] = []
    var hiddenHosts: [String] = []
    var welcomed = false
    var theme = TerminalTheme.sameAsApp
    var font = ""
    var fontSize = TerminalFont.defaultSize
    var reattach = Reattach.off.rawValue
    var notifyCommands = true
    var notifyCommandsAfter = 30.0
    var notifyNeedsYou = true
    /// Hosts that were asked about command marks and said no.
    var noMarks: [String] = []
    /// Hosts and editors that are not asked about again, each at its address.
    var editorTrusted: [String] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WindowSettings()
        func get<T: Decodable>(_ k: CodingKeys, _ other: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) .flatMap { $0 } ?? other }
        look = get(.look, d.look)
        omarchyColors = get(.omarchyColors, d.omarchyColors)
        sidebarHidden = get(.sidebarHidden, d.sidebarHidden)
        width = max(360, get(.width, d.width))
        height = max(360, get(.height, d.height))
        foldedGroups = get(.foldedGroups, d.foldedGroups)
        hiddenHosts = get(.hiddenHosts, d.hiddenHosts)
        welcomed = get(.welcomed, d.welcomed)
        theme = get(.theme, d.theme)
        font = get(.font, d.font)
        fontSize = TerminalFont.clamp(get(.fontSize, d.fontSize))
        reattach = get(.reattach, d.reattach)
        notifyCommands = get(.notifyCommands, d.notifyCommands)
        notifyCommandsAfter = get(.notifyCommandsAfter, d.notifyCommandsAfter)
        notifyNeedsYou = get(.notifyNeedsYou, d.notifyNeedsYou)
        noMarks = get(.noMarks, d.noMarks)
        editorTrusted = get(.editorTrusted, d.editorTrusted)
    }

    static var file: URL { AppPaths.directory.appendingPathComponent("window.json") }

    /// Change a value and it is saved.
    static var shared: WindowSettings = load() {
        didSet { if shared != oldValue { shared.save() } }
    }

    static func load() -> WindowSettings {
        guard let d = try? Data(contentsOf: file) else { return WindowSettings() }
        return (try? JSONDecoder().decode(WindowSettings.self, from: d)) ?? WindowSettings()
    }

    private func save() {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let d = try? e.encode(self) else { return }
        try? AppPaths.makePrivateFolder(AppPaths.directory)
        try? AppPaths.writePrivate(d, to: Self.file)
    }

    var watch: SessionWatch.Settings { .init(commands: notifyCommands, longerThan: notifyCommandsAfter, attention: notifyNeedsYou) }
}

func changePreferences(_ f: (inout Preferences) -> Void) {
    var p = Preferences.load()
    f(&p)
    try? p.save()
}
