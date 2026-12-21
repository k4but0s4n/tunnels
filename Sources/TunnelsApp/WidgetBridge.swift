import Foundation
import TunnelsCore
import WidgetKit

/// Writes what the desktop widgets show into the folder the app shares with
/// them (the app group named in Info.plist as TunnelsAppGroup), and asks
/// macOS to redraw them when something they show changed. A build without
/// the group (or a Mac that refuses it) simply has no widget data.
@MainActor
final class WidgetBridge {
    static let shared = WidgetBridge()

    private let file: URL?
    private var lastShape: [String] = []
    private var lastWrite = Date.distantPast

    private init() {
        if let group = Bundle.main.object(forInfoDictionaryKey: "TunnelsAppGroup") as? String, !group.isEmpty,
           let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            file = dir.appendingPathComponent(WidgetSnapshot.fileName)
        } else {
            file = nil
        }
    }

    func update(_ model: AppModel) {
        guard let file else { return }
        let snap = WidgetSnapshot.make(model.tunnels, state: { model.state($0) }, shareURL: { model.shareAddress($0) },
                                       now: model.now)
        // What changes the picture: a tunnel's mark, name or button. The
        // times in the status move every minute, so they're written at most
        // once a minute.
        let shape = snap.rows.map { "\($0.id)|\($0.name)|\($0.mark.rawValue)|\($0.link ?? "")" }
        let now = Date()
        guard shape != lastShape || now.timeIntervalSince(lastWrite) >= 60 else { return }
        let reload = shape != lastShape
        lastShape = shape
        lastWrite = now
        guard let data = try? snap.encoded() else { return }
        try? data.write(to: file, options: .atomic)
        if reload { WidgetCenter.shared.reloadAllTimelines() }
    }
}
