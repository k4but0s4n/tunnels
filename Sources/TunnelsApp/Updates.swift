import AppKit
import Combine
import Foundation
import Sparkle
import TunnelsCore

/// Automatic updates through Sparkle 2: signed (EdDSA), verified, and
/// installed by Sparkle itself.
///
/// They are on only in a build that carries both an update feed
/// (`SUFeedURL`) and the public half of the signing key (`SUPublicEDKey`) in
/// its Info.plist; `scripts/build-app.sh` writes them from `SPARKLE_FEED_URL`
/// and `SPARKLE_PUBLIC_KEY`. Without them nothing is started, nothing is
/// fetched, and the update controls are hidden. See docs/releasing.md.
@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()

    /// A newer version Sparkle found, shown as a quiet notice in the panel
    /// (and once as a notification) instead of a window popping up.
    struct Available: Equatable, Codable {
        var version: String
        var build: String
        var notes: URL?
    }

    @Published private(set) var canCheck = false
    @Published private(set) var available: Available?
    private var controller: SPUStandardUpdaterController?
    private let bridge = SparkleBridge()
    private var cancellable: AnyCancellable?

    /// "Tell me when an update is available": the quiet notice. Off, Sparkle
    /// shows its own window when a scheduled check finds an update.
    var notifyUpdates: Bool {
        get { UserDefaults.standard.object(forKey: "notifyUpdates") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "notifyUpdates")
            objectWillChange.send()
        }
    }

    private var rules: UpdateNotice {
        let d = UserDefaults.standard
        return UpdateNotice(version: available?.version, wanted: notifyUpdates,
                            notified: d.string(forKey: Self.notifiedKey), dismissed: d.string(forKey: Self.dismissedKey))
    }

    /// The line in the menu, if any (respects the setting).
    var notice: Available? { rules.showsLine ? available : nil }

    /// The sidebar's card and the menu bar icon's dot: until "Not now".
    var card: Available? { rules.showsCard ? available : nil }

    /// "Not now": the card and the dot go until the next version. The menu
    /// keeps its line.
    func notNow() {
        UserDefaults.standard.set(available?.version, forKey: Self.dismissedKey)
        objectWillChange.send()
    }

    /// Sends the notification for the version on offer, once, and only when
    /// macOS lets it through. Called again when notifications are allowed.
    func notifyIfDue() {
        guard let a = available, rules.notifies(allowed: Notifier.shared.allowed) else { return }
        UserDefaults.standard.set(a.version, forKey: Self.notifiedKey)
        Notifier.shared.postUpdate(version: a.version)
    }

    /// True when this build can update itself.
    static var isConfigured: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        let feed = (info["SUFeedURL"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        let key = (info["SUPublicEDKey"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        return feed.hasPrefix("https://") && !key.isEmpty
    }

    var isOn: Bool { controller != nil }

    func start() {
        guard Self.isConfigured, controller == nil else { return }
        restoreAvailable()
        let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: bridge, userDriverDelegate: bridge)
        controller = c
        cancellable = c.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.canCheck = $0 }
        // Each time Tunnels opens, and not only when the 6 hours are over.
        if c.updater.automaticallyChecksForUpdates { c.updater.checkForUpdatesInBackground() }
    }

    /// "Check for Updates…": shows Sparkle's window, in front.
    func checkNow() {
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        controller?.checkForUpdates(nil)
    }

    /// "What's new": the release notes of the version on offer.
    func openNotes() {
        NSWorkspace.shared.open(UpdateCheck.notesPage(available?.notes))
    }

    // MARK: The found update

    private static let savedKey = "availableUpdate"
    private static let notifiedKey = "notifiedUpdateVersion"
    private static let dismissedKey = "dismissedUpdateVersion"

    /// This copy's build, to tell whether a saved notice is out of date.
    private static var currentBuild: Int {
        Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    }

    func found(_ item: SUAppcastItem) {
        let a = Available(version: item.displayVersionString, build: item.versionString,
                          notes: item.releaseNotesURL ?? item.fullReleaseNotesURL ?? item.infoURL)
        guard (Int(a.build) ?? 0) > Self.currentBuild else { return clear() }
        available = a
        if let data = try? JSONEncoder().encode(a) { UserDefaults.standard.set(data, forKey: Self.savedKey) }
        // The person may have changed the permission since the last look.
        Notifier.shared.refreshPermission()
    }

    func clear() {
        available = nil
        UserDefaults.standard.removeObject(forKey: Self.savedKey)
    }

    /// A notice found earlier stays until this copy is that version or newer.
    private func restoreAvailable() {
        guard let data = UserDefaults.standard.data(forKey: Self.savedKey),
              let a = try? JSONDecoder().decode(Available.self, from: data) else { return }
        if (Int(a.build) ?? 0) > Self.currentBuild { available = a } else { clear() }
    }

    var checksAutomatically: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            controller?.updater.automaticallyChecksForUpdates = newValue
            objectWillChange.send()
        }
    }
}

/// Sparkle's delegates. Scheduled checks are "gentle": when one finds an
/// update, Tunnels shows its own quiet notice instead of Sparkle's window
/// (unless the person turned the notice off). "Install…" then opens
/// Sparkle's usual update window, which downloads, verifies and installs.
final class SparkleBridge: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        DispatchQueue.main.async { MainActor.assumeIsolated { Updates.shared.found(item) } }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        DispatchQueue.main.async { MainActor.assumeIsolated { Updates.shared.clear() } }
    }

    /// "Skip This Version" in Sparkle's window: Tunnels stops offering it too.
    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate updateItem: SUAppcastItem, state: SPUUserUpdateState) {
        guard choice == .skip else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { Updates.shared.clear() } }
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        // With the notice on, Tunnels shows the update itself, quietly.
        MainActor.assumeIsolated { !Updates.shared.notifyUpdates }
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !handleShowingUpdate {
            DispatchQueue.main.async { MainActor.assumeIsolated { Updates.shared.found(update) } }
        }
    }
}
