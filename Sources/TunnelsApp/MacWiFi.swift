import CoreLocation
import AppKit
import CoreWLAN
import Foundation

/// The Wi-Fi network's name, for tunnels with a network rule.
///
/// Since macOS 14 the name can only be read once the person has allowed
/// Location Services for Tunnels. Tunnels asks only when a tunnel has a
/// network rule, never at launch for everyone, and it does not read or keep
/// the location itself.
final class MacWiFi: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    static let shared = MacWiFi()
    /// Posted on the main queue when Location permission changes.
    static let permissionChanged = Notification.Name("TunnelsWiFiPermissionChanged")

    private let location = CLLocationManager()
    /// Called on the main queue when permission changes, so the name can be
    /// read again.
    var onPermissionChange: (() -> Void)?

    override private init() {
        super.init()
        location.delegate = self
    }

    /// The current network's name, or nil when not on Wi-Fi or not allowed.
    func current() -> String? {
        CWWiFiClient.shared().interface()?.ssid().flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The Wi-Fi networks this Mac has joined before, newest first as macOS
    /// keeps them. CoreWLAN first; `networksetup` when it gives none.
    func savedNetworks() -> [String] {
        let iface = CWWiFiClient.shared().interface()
        var names: [String] = []
        if let profiles = iface?.configuration()?.networkProfiles.array as? [CWNetworkProfile] {
            names = profiles.compactMap { $0.ssid }.filter { !$0.isEmpty }
        }
        if names.isEmpty, let dev = iface?.interfaceName {
            names = Self.parsePreferred(Self.run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", dev]))
        }
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    /// "Preferred networks on en0:\n\tHome\n\tStudio" → ["Home", "Studio"].
    static func parsePreferred(_ out: String) -> [String] {
        out.split(separator: "\n").dropFirst()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Error") }
    }

    private static func run(_ path: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    /// Opens System Settings at Location Services.
    func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    var allowed: Bool {
        switch location.authorizationStatus {
        case .authorizedAlways, .authorized: return true
        default: return false
        }
    }

    var denied: Bool {
        switch location.authorizationStatus {
        case .denied, .restricted: return true
        default: return false
        }
    }

    /// Asks once, when the answer is not known yet.
    func askIfNeeded() {
        if location.authorizationStatus == .notDetermined {
            location.requestWhenInUseAuthorization()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        DispatchQueue.main.async { [weak self] in
            self?.onPermissionChange?()
            NotificationCenter.default.post(name: MacWiFi.permissionChanged, object: nil)
        }
    }
}
