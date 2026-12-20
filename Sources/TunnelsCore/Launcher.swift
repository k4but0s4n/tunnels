import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A running child process the supervisor owns.
public protocol ChildProcess: AnyObject {
    var pid: Int32 { get }
    var isRunning: Bool { get }
    /// SIGTERM.
    func terminate()
    /// SIGKILL.
    func kill()
}

public protocol ProcessLauncher {
    /// Starts `path`. `onLine` gets each stderr and stdout line (a share
    /// relay prints its address on stdout); `onExit` is called once,
    /// after the last line (or after a short grace if a grandchild keeps
    /// stderr open). Callbacks come on any thread.
    func launch(path: String, arguments: [String],
                onLine: @escaping (String) -> Void,
                onExit: @escaping (Int32) -> Void) throws -> ChildProcess
}

final class SystemChild: ChildProcess {
    let process: Process
    /// Held open for the child's life: a relay share's session ends when its
    /// input does, so ssh must not read end-of-file from /dev/null.
    let input: Pipe?
    private let lock = NSLock()
    private var ended = false
    init(_ p: Process, input: Pipe? = nil) { process = p; self.input = input }
    var pid: Int32 { process.processIdentifier }
    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return !ended && process.isRunning
    }
    /// The child has exited (seen by `ExitWatcher` before Foundation does).
    func markEnded() { lock.lock(); ended = true; lock.unlock() }
    func terminate() { if isRunning { process.terminate() } }
    func kill() {
        let p = pid
        if p > 0 && isRunning { _ = Foundation.kill(p, SIGKILL) }
    }
}

#if os(Linux)
/// Foundation on Linux learns that a child ended on one shared thread that
/// waits for each child in turn, and ssh closes the socket Foundation
/// watches as soon as it starts. So while one long-lived ssh runs (a
/// tunnel), Foundation does not report any later child ending until that
/// one ends: a port list or a second tunnel's drop would go unnoticed. This
/// waits for one child on its own thread, without reaping it (WNOWAIT), so
/// Foundation still reaps it and the pid cannot be reused meanwhile.
enum ExitWatcher {
    static func watch(_ pid: Int32, _ done: @escaping (Int32) -> Void) {
        let t = Thread {
            var info = siginfo_t()
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1 {
                if errno != EINTR { return }
            }
            // Like Foundation: the exit status, or the signal that ended it.
            done(info._sifields._sigchld.si_status)
        }
        t.stackSize = 64 * 1024
        t.start()
    }
}
#endif

/// Splits bytes into lines and joins "process exited" with "stderr closed".
final class OutputJoiner {
    private let lock = NSLock()
    private var buffer = Data()
    private var exitCode: Int32?
    private var eof = false
    private var fired = false
    private let onLine: (String) -> Void
    private let onExit: (Int32) -> Void

    init(onLine: @escaping (String) -> Void, onExit: @escaping (Int32) -> Void) {
        self.onLine = onLine
        self.onExit = onExit
    }

    func feed(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [String] = []
        while let i = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let line = buffer[buffer.startIndex..<i]
            buffer.removeSubrange(buffer.startIndex...i)
            if !line.isEmpty { lines.append(String(decoding: line, as: UTF8.self)) }
        }
        lock.unlock()
        lines.forEach(onLine)
    }

    func endOfOutput() {
        lock.lock()
        let rest = buffer
        buffer = Data()
        eof = true
        let code = exitCode
        lock.unlock()
        if !rest.isEmpty { onLine(String(decoding: rest, as: UTF8.self)) }
        if let c = code { fire(c) }
    }

    func exited(_ code: Int32) {
        lock.lock()
        exitCode = code
        let done = eof
        lock.unlock()
        if done {
            fire(code)
        } else {
            // A ProxyCommand grandchild may hold stderr a little longer.
            DispatchQueue.global().asyncAfter(deadline: .now() + 1.0) { [weak self] in self?.fire(code) }
        }
    }

    private func fire(_ code: Int32) {
        lock.lock()
        if fired { lock.unlock(); return }
        fired = true
        lock.unlock()
        onExit(code)
    }
}

public struct SystemLauncher: ProcessLauncher {
    public init() {}
    public func launch(path: String, arguments: [String],
                       onLine: @escaping (String) -> Void,
                       onExit: @escaping (Int32) -> Void) throws -> ChildProcess {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        // Nothing is ever written here; the pipe only stays open.
        let input = Pipe()
        p.standardInput = input
        var env = ProcessInfo.processInfo.environment
        // Never let ssh pop up a passphrase dialog either.
        env["SSH_ASKPASS_REQUIRE"] = "never"
        env.removeValue(forKey: "SSH_ASKPASS")
        p.environment = env
        let pipe = Pipe()
        p.standardError = pipe
        let joiner = OutputJoiner(onLine: onLine, onExit: onExit)
        pipe.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty {
                h.readabilityHandler = nil
                joiner.endOfOutput()
            } else {
                joiner.feed(d)
            }
        }
        // stdout gets its own line splitter feeding the same `onLine`; only
        // stderr decides when the output is over.
        let out = Pipe()
        p.standardOutput = out
        let outJoiner = OutputJoiner(onLine: onLine, onExit: { _ in })
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            if d.isEmpty {
                h.readabilityHandler = nil
                outJoiner.endOfOutput()
            } else {
                outJoiner.feed(d)
            }
        }
        p.terminationHandler = { proc in
            joiner.exited(proc.terminationStatus)
            try? input.fileHandleForWriting.close()
        }
        try p.run()
        let child = SystemChild(p, input: input)
        #if os(Linux)
        ExitWatcher.watch(p.processIdentifier) { code in
            child.markEnded()
            joiner.exited(code)
            try? input.fileHandleForWriting.close()
        }
        #endif
        return child
    }
}
