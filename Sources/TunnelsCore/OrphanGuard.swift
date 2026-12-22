import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Ends this run's `ssh` children if the app itself is killed (Force Quit,
/// `kill -9`, a crash), so no tunnel is left holding a local port.
///
/// A quit runs `Supervisor.shutdown()`, but a killed process runs nothing.
/// So at start Tunnels launches one small `/bin/sh` watcher whose input is
/// a pipe only this process holds. The watcher waits on it; when this
/// process ends for any reason the pipe closes, and the watcher sends
/// SIGTERM to each pid in the pid file whose program is still `ssh` (a pid
/// reused by anything else is left alone), then removes the file. After a
/// clean quit the file is already gone, so it does nothing.
public final class OrphanGuard {
    private let process: Process
    private let input: Pipe

    /// The watcher's script: `$1` is the pid file, `$2` the program name.
    static let script = """
    read _ 2>/dev/null
    [ -f "$1" ] || exit 0
    while read -r p; do
      case "$p" in ''|*[!0-9]*) continue ;; esac
      [ "$p" -gt 1 ] || continue
      n=$(ps -o comm= -p "$p" 2>/dev/null)
      n=${n##*/}
      [ "$n" = "$2" ] && kill -TERM "$p" 2>/dev/null
    done < "$1"
    rm -f "$1"
    """

    private init(process: Process, input: Pipe) {
        self.process = process
        self.input = input
    }

    /// Starts the watcher for `pidFile`. Nil if `/bin/sh` can't be started.
    public static func start(pidFile: URL, sshName: String = "ssh") -> OrphanGuard? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "tunnels-orphan-guard", pidFile.path, sshName]
        let input = Pipe()
        p.standardInput = input
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        // Our end must not leak into any other child (ssh, a terminal's
        // shell): while one of them held it open, the watcher would never
        // see it close.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        _ = fcntl(input.fileHandleForReading.fileDescriptor, F_SETFD, FD_CLOEXEC)
        guard (try? p.run()) != nil else { return nil }
        // The watcher has its copy of the read end; drop ours.
        try? input.fileHandleForReading.close()
        return OrphanGuard(process: p, input: input)
    }

    /// What happens when this process dies: the watcher sees its input
    /// close. Tests call it to stand in for a kill.
    public func release() {
        try? input.fileHandleForWriting.close()
    }

    public var isWatching: Bool { process.isRunning }

    /// Waits for the watcher to finish (tests).
    public func waitUntilDone(timeout: TimeInterval) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < end { usleep(20_000) }
        return !process.isRunning
    }
}
