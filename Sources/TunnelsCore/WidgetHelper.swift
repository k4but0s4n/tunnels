import Foundation

/// macOS runs the widgets in a process of their own, the widget helper, and
/// can leave it running when an update replaces the app. The old helper then
/// draws for a version that is no longer installed, and macOS throws every
/// drawing away: the widgets go blank until the helper ends. So Tunnels ends
/// its helper when it quits, and again the first time a new build opens (for
/// an update from a version that didn't), and macOS starts the new one.
public enum WidgetHelper {
    /// Where the build that last ended the helper is kept (user defaults).
    public static let buildKey = "widgetHelperBuild"

    /// The helper program's name.
    public static let name = "TunnelsWidgets"

    public struct Process: Equatable, Sendable {
        public var pid: Int32
        public var user: UInt32
        /// The program's path when it was started.
        public var path: String
        public init(pid: Int32, user: UInt32, path: String) { self.pid = pid; self.user = user; self.path = path }
    }

    /// The helper's program inside the app at `app`.
    public static func program(inApp app: String) -> String {
        app + "/Contents/PlugIns/\(name).appex/Contents/MacOS/\(name)"
    }

    /// The helper needs a restart when this build hasn't done it yet.
    public static func needsRestart(build: String, last: String?) -> Bool {
        !build.isEmpty && build != last
    }

    /// This user's helpers of the app at `app`, and nothing else: never the
    /// app itself, another copy's helper or another user's.
    public static func helpers(_ all: [Process], app: String, user: UInt32) -> [Int32] {
        let program = program(inApp: app)
        return all.filter { $0.pid > 1 && $0.user == user && $0.path == program }.map(\.pid)
    }
}
