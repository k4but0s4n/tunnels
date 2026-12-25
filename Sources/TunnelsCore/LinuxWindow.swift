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
}
#endif
