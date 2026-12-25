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
        guard let pid = spawn(path, arguments, environment, out: out.path, err: "/dev/null") else { return nil }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            if errno != EINTR { return nil }
        }
        // WEXITSTATUS, spelled out (the macro is not available in Swift).
        let code = (status >> 8) & 0xff
        let data = (try? Data(contentsOf: out)) ?? Data()
        return Output(status: code, stdout: String(decoding: data, as: UTF8.self))
    }

    private static func spawn(_ path: String, _ arguments: [String], _ environment: [String: String?], out: String, err: String) -> pid_t? {
        #if os(Linux)
        var actions = posix_spawn_file_actions_t()
        #else
        var actions: posix_spawn_file_actions_t?
        #endif
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, out, O_WRONLY | O_TRUNC, 0o600)
        posix_spawn_file_actions_addopen(&actions, 2, err, O_WRONLY | O_TRUNC, 0o600)
        var env = ProcessInfo.processInfo.environment
        for (k, v) in environment {
            if let v { env[k] = v } else { env.removeValue(forKey: k) }
        }
        let args = [path] + arguments
        var cargs = args.map { strdup($0) } + [nil]
        var cenv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { cargs.forEach { free($0) }; cenv.forEach { free($0) } }
        var pid: pid_t = 0
        // A thread of a Mac's dispatch queue has its signals blocked, and what it
        // starts would have too: SIGTERM would never stop it.
        #if os(Linux)
        var attr = posix_spawnattr_t()
        #else
        var attr: posix_spawnattr_t?
        #endif
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        var none = sigset_t(), usual = sigset_t()
        sigemptyset(&none)
        sigemptyset(&usual)
        for s in [SIGTERM, SIGINT, SIGHUP, SIGPIPE] { sigaddset(&usual, s) }
        posix_spawnattr_setsigmask(&attr, &none)
        posix_spawnattr_setsigdefault(&attr, &usual)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        guard posix_spawn(&pid, path, &actions, &attr, &cargs, &cenv) == 0 else { return nil }
        return pid
    }

    /// A command that is running: it can be waited for in steps and stopped.
    /// Its output and its errors are kept apart.
    public final class Running: @unchecked Sendable {
        private let pid: pid_t
        private let out: URL, err: URL
        private let over = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var status: Int32?

        fileprivate init(pid: pid_t, out: URL, err: URL) {
            (self.pid, self.out, self.err) = (pid, out, err)
            Thread.detachNewThread { [self] in
                // Waits without collecting it, so that `stop` never signals
                // another process that got the same number.
                var info = siginfo_t()
                while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
                lock.lock()
                var s: Int32 = 0
                while waitpid(pid, &s, 0) == -1 { if errno != EINTR { s = 0xff00; break } }
                status = s
                lock.unlock()
                over.signal()
            }
        }

        /// True once it has ended.
        public func wait(_ seconds: Double) -> Bool {
            guard over.wait(timeout: .now() + seconds) == .success else { return false }
            over.signal()
            return true
        }

        public func stop() {
            lock.lock()
            defer { lock.unlock() }
            if status == nil { kill(pid, SIGTERM) }
        }

        /// What it said, after it has ended.
        public func result() -> (status: Int32, stdout: String, stderr: String) {
            while !wait(3600) {}
            defer { for u in [out, err] { try? FileManager.default.removeItem(at: u) } }
            func text(_ u: URL) -> String { String(decoding: (try? Data(contentsOf: u)) ?? Data(), as: UTF8.self) }
            lock.lock()
            let s = status ?? 0xff00
            lock.unlock()
            // Ended by a signal is not a success.
            return (s & 0x7f != 0 ? 128 + (s & 0x7f) : (s >> 8) & 0xff, text(out), text(err))
        }
    }

    /// Starts `path` without waiting for it. Nil when it cannot start.
    public static func start(_ path: String, _ arguments: [String], environment: [String: String?] = [:]) -> Running? {
        let files = ["out", "err"].map { FileManager.default.temporaryDirectory.appendingPathComponent("tunnels-spawn-\(UUID().uuidString)-\($0)") }
        for f in files {
            guard FileManager.default.createFile(atPath: f.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { return nil }
        }
        guard let pid = spawn(path, arguments, environment, out: files[0].path, err: files[1].path) else {
            files.forEach { try? FileManager.default.removeItem(at: $0) }
            return nil
        }
        return Running(pid: pid, out: files[0], err: files[1])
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
