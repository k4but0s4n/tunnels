import AppKit
import Combine
import Foundation
import Sparkle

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

    @Published private(set) var canCheck = false
    private var controller: SPUStandardUpdaterController?
    private var cancellable: AnyCancellable?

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
        let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        controller = c
        cancellable = c.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.canCheck = $0 }
    }

    /// "Check for Updates…": shows Sparkle's window, in front.
    func checkNow() {
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        controller?.checkForUpdates(nil)
    }

    var checksAutomatically: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            controller?.updater.automaticallyChecksForUpdates = newValue
            objectWillChange.send()
        }
    }
}
