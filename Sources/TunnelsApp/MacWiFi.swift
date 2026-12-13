import CoreLocation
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
        DispatchQueue.main.async { [weak self] in self?.onPermissionChange?() }
    }
}
