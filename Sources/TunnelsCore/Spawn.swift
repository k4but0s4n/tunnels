import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Runs a short local command and waits for it, with posix_spawn and
/// waitpid. Foundation's Process can hang on Linux while the supervisor's own
/// ssh children are running, so helpers that run next to them (ssh-add,
/// ssh-keygen, notify-send, curl) use this instead. On the Mac, Process's
/// waitUntilExit runs the main run loop; inside a SwiftUI update that aborts
/// the app, so code that may run on the main thread uses this too.
public enum Spawn {
    public struct Output: Sendable {
        public var status: Int32
        public var stdout: String
    }

    /// Runs `path` with `arguments`. stdin is /dev/null, stderr is dropped.
    /// `environment` entries are added to (or, with a nil value, removed
    /// from) this process's environment. Returns nil when it cannot start.
    public static func run(_ path: String, _ arguments: [String],
                           environment: [String: String?] = [:]) -> Output? {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-spawn-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: out) }
        guard FileManager.default.createFile(atPath: out.path, contents: nil,
                                             attributes: [.posixPermissions: 0o600]) else { return nil }
        #if os(Linux)
        var actions = posix_spawn_file_actions_t()
        #else
        var actions: posix_spawn_file_actions_t?
        #endif
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, out.path, O_WRONLY | O_TRUNC, 0o600)
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        var env = ProcessInfo.processInfo.environment
        for (k, v) in environment {
            if let v { env[k] = v } else { env.removeValue(forKey: k) }
        }
        let args = [path] + arguments
        var cargs = args.map { strdup($0) } + [nil]
        var cenv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { cargs.forEach { free($0) }; cenv.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, path, &actions, nil, &cargs, &cenv) == 0 else { return nil }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            if errno != EINTR { return nil }
        }
        // WEXITSTATUS, spelled out (the macro is not available in Swift).
        let code = (status >> 8) & 0xff
        let data = (try? Data(contentsOf: out)) ?? Data()
        return Output(status: code, stdout: String(decoding: data, as: UTF8.self))
    }

    /// The full path of the running program. argv[0] is only "tunnels" when
    /// it was found through $PATH, which is no use for starting it again.
    public static var selfPath: String {
        #if os(Linux)
        if let p = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe") { return p }
        #endif
        if let p = Bundle.main.executablePath { return URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
        let a = CommandLine.arguments[0]
        if !a.contains("/"), let found = which(a) { return URL(fileURLWithPath: found).resolvingSymlinksInPath().path }
        return URL(fileURLWithPath: a).resolvingSymlinksInPath().path
    }

    /// The first executable called `name` in $PATH (or the usual system
    /// folders when $PATH is unset, as under some service managers).
    public static func which(_ name: String) -> String? {
        if name.hasPrefix("/") { return access(name, X_OK) == 0 ? name : nil }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/local/bin:/usr/bin:/bin"
        for dir in path.split(separator: ":") where !dir.isEmpty {
            let p = "\(dir)/\(name)"
            if access(p, X_OK) == 0 { return p }
        }
        return nil
    }
}
