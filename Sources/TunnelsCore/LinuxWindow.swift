#if os(Linux)
import Foundation

/// The Linux app's window (`tunnels-app`, its own package), as the command,
/// the tray, the service's notifications and the Omarchy panel open it.
public enum LinuxWindow {
    public static let id = "io.github.k4but0s4n.Tunnels"
    static let path = "/io/github/k4but0s4n/Tunnels"

    /// Where the program is: beside this one, or in PATH. Nil when only the
    /// command and the service are installed, as on a server.
    public static var program: String? {
        let beside = URL(fileURLWithPath: Spawn.selfPath).deletingLastPathComponent().appendingPathComponent("tunnels-app").path
        return access(beside, X_OK) == 0 ? beside : Spawn.which("tunnels-app")
    }

    /// What asks the window that is open, or the desktop to start it, to show
    /// something: a tunnel's id or name, or nothing for the window alone.
    static func message(_ what: String?) -> DBusMessage {
        .call(id, path, "org.freedesktop.Application", "ActivateAction",
              [.string("show"), .array("v", [.variant(.string(what ?? ""))]), .properties([])])
    }

    /// Opens the window, or brings it to the front. The desktop starts it, so
    /// it doesn't stop with the program that asked (the service, the tray).
    /// False when it isn't installed or there is no desktop.
    @discardableResult
    public static func open(_ what: String? = nil) -> Bool {
        guard let program else { return false }
        if let bus = try? DBusConnection.session(), (try? bus.call(message(what), timeout: 10)) != nil { return true }
        let e = ProcessInfo.processInfo.environment
        guard e["WAYLAND_DISPLAY"]?.isEmpty == false || e["DISPLAY"]?.isEmpty == false else { return false }
        return Spawn.run("/bin/sh", ["-c", "setsid \"$@\" >/dev/null 2>&1 </dev/null &", "sh", program] + (what.map { [$0] } ?? []))?.status == 0
    }

    // MARK: Omarchy's theme

    /// Where Omarchy keeps the theme in use: since Omarchy 4, and before it.
    /// An update can leave the old folder behind, so the new one goes first.
    static func themeFolders(_ home: String) -> [String] {
        [home + "/.local/state/omarchy/current/theme", home + "/.config/omarchy/current/theme"]
    }

    public static func isOmarchy(home: String = NSHomeDirectory()) -> Bool {
        themeFolders(home).contains { FileManager.default.fileExists(atPath: $0) }
    }

    /// The theme's `colors.toml`. Nil when this isn't Omarchy, or the theme has none.
    public static func omarchyColors(home: String = NSHomeDirectory()) -> String? {
        guard let folder = themeFolders(home).first(where: { FileManager.default.fileExists(atPath: $0) }) else { return nil }
        return try? String(contentsOfFile: folder + "/colors.toml", encoding: .utf8)
    }

    // MARK: The app's icon on Omarchy

    public static let appID = "io.github.k4but0s4n.Tunnels"

    /// The bar's mark (TunnelsIcon.qml: a tunnel arch in a hill) in one colour.
    public static func markSVG(color: String) -> String {
        """
        <svg xmlns="http://www.w3.org/2000/svg" width="128" height="128" viewBox="0 0 24 24" fill="none" stroke="\(color)" stroke-width="2">
        <path d="M3 21V11A9 9 0 0 1 21 11V21M8 21V13A4 4 0 0 1 16 13V21M1 21H23"/>
        </svg>

        """
    }

    /// Makes the window's icon, in the title bar and the app list, the bar's
    /// mark in the theme's foreground. The icon's name has the colour in it,
    /// so that nothing keeps showing the last theme's from its cache. Only the
    /// person's own folder is written: a package's desktop entry is copied
    /// there, marked as ours and hidden once the package is gone.
    public static func themeIcon(color: String, dataHome: String,
                                 dataDirs: [String] = ["/usr/local/share", "/usr/share"]) {
        guard color.count == 7, color.first == "#", color.dropFirst().allSatisfy(\.isHexDigit) else { return }
        let fm = FileManager.default
        let entry = "\(dataHome)/applications/\(appID).desktop", mine = "X-Tunnels-Copy=true"
        var text = try? String(contentsOfFile: entry, encoding: .utf8)
        let before = text
        if text == nil || text?.contains(mine) == true {
            let system = dataDirs.lazy.compactMap { try? String(contentsOfFile: "\($0)/applications/\(appID).desktop", encoding: .utf8) }.first
            text = system.map { $0.replacingOccurrences(of: "[Desktop Entry]\n", with: "[Desktop Entry]\n\(mine)\nTryExec=tunnels-app\n") }
        }
        guard let text else { return }

        let name = "\(appID)-theme-\(color.dropFirst().lowercased())"
        let icons = "\(dataHome)/icons/hicolor", folder = "\(icons)/scalable/apps"
        try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: "\(folder)/\(name).svg") {
            guard (try? markSVG(color: color).write(toFile: "\(folder)/\(name).svg", atomically: true, encoding: .utf8)) != nil else { return }
            for old in (try? fm.contentsOfDirectory(atPath: folder)) ?? [] where old.hasPrefix("\(appID)-theme-") && old != "\(name).svg" {
                try? fm.removeItem(atPath: "\(folder)/\(old)")
            }
            // An icon cache is read again once the theme's folder is newer.
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: icons)
        }

        let themed = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.hasPrefix("Icon=") ? "Icon=\(name)" : String($0) }.joined(separator: "\n")
        guard themed != before else { return }
        try? fm.createDirectory(atPath: "\(dataHome)/applications", withIntermediateDirectories: true)
        try? themed.write(toFile: entry, atomically: true, encoding: .utf8)
    }
}
#endif
