import Foundation

/// When Tunnels says that a newer version is ready, and where. The menu and
/// the sidebar say it whatever macOS allows; the notification comes once per
/// version, and only counts as sent when macOS lets it through.
public struct UpdateNotice: Equatable, Sendable {
    /// The version on offer, if there is one.
    public var version: String?
    /// "When an update is available" in Settings.
    public var wanted: Bool
    /// The last version that a notification was sent for.
    public var notified: String?
    /// The version that got "Not now".
    public var dismissed: String?

    public init(version: String?, wanted: Bool, notified: String? = nil, dismissed: String? = nil) {
        self.version = version
        self.wanted = wanted
        self.notified = notified
        self.dismissed = dismissed
    }

    /// The line in the menu: until it is installed.
    public var showsLine: Bool { wanted && version != nil }

    /// The sidebar's card and the dot on the menu bar icon: until it is
    /// installed, or "Not now" for this version. The next version shows again.
    public var showsCard: Bool { showsLine && dismissed != version }

    /// Whether to send the notification now. While macOS blocks Tunnels'
    /// notifications the version stays unsent, so it is sent once they are
    /// allowed, unless the person already said "Not now".
    public func notifies(allowed: Bool) -> Bool {
        allowed && showsCard && notified != version
    }
}

extension Wording {
    public static func updateReady(_ version: String) -> String { "Tunnels \(version) is available" }
    public static func updateCard(_ version: String) -> String { "Tunnels \(version) is here" }
    public static let updateDot = "an update is available"
    public static let updateSwitch = "Once per version. The menu and the sidebar show it too, even when macOS blocks notifications"
    public static let notificationsBlocked = "macOS is blocking notifications from Tunnels."
    public static let notificationsBlockedEffect = "You won't hear about stopped tunnels or updates."
}
