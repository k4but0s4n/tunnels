import Darwin
import Foundation
import TunnelsCore
import WidgetKit

/// Ends the widget helper when Tunnels quits, and one left over from before
/// an update, so the widgets don't stay blank. See `WidgetHelper` for why.
@MainActor
enum WidgetRestart {
    static func afterUpdate() {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        let defaults = UserDefaults.standard
        guard WidgetHelper.needsRestart(build: build, last: defaults.string(forKey: WidgetHelper.buildKey)) else { return }
        let app = Bundle.main.bundlePath
        Task.detached(priority: .utility) {
            let old = helpers(app)
            old.forEach { _ = kill($0, SIGTERM) }
            if !old.isEmpty {
                try? await Task.sleep(for: .seconds(2))
                // Still there: end it for good.
                Set(old).intersection(helpers(app)).forEach { _ = kill($0, SIGKILL) }
            }
            await MainActor.run {
                UserDefaults.standard.set(build, forKey: WidgetHelper.buildKey)
                WidgetCenter.shared.reloadAllTimelines()
            }
        }
    }

    /// Tunnels quits before an update replaces it. Without a helper left
    /// running, macOS has to ask the new one which widgets there are; it asks
    /// only once per version, right when the new version opens, and an old
    /// helper would answer with the old list. macOS starts the helper again
    /// whenever a widget needs drawing.
    static func beforeQuit() {
        helpers(Bundle.main.bundlePath).forEach { _ = kill($0, SIGTERM) }
    }

    private nonisolated static func helpers(_ app: String) -> [Int32] {
        WidgetHelper.helpers(running(), app: app, user: getuid())
    }

    /// This user's running programs with the helper's name. Only for those is
    /// the path read: macOS hands it over together with the program's
    /// arguments and environment, which are nobody's business here.
    private nonisolated static func running() -> [WidgetHelper.Process] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        guard n > 0 else { return [] }
        return pids.prefix(Int(n)).compactMap { pid in
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
            guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == getuid(),
                  name(pid) == WidgetHelper.name, let path = startedPath(pid) else { return nil }
            return .init(pid: pid, user: info.pbi_uid, path: path)
        }
    }

    private nonisolated static func name(_ pid: pid_t) -> String? {
        var buf = [UInt8](repeating: 0, count: 256)
        let n = proc_name(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(decoding: buf.prefix { $0 != 0 }, as: UTF8.self) : nil
    }

    /// The path a program was started from. Unlike proc_pidpath, it's still
    /// known after an update has replaced and deleted the program's file.
    private nonisolated static func startedPath(_ pid: pid_t) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buf = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buf, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        // An argument count, then the path up to a zero byte.
        return String(decoding: buf[MemoryLayout<Int32>.size..<size].prefix { $0 != 0 }, as: UTF8.self)
    }
}
