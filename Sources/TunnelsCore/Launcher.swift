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
    /// Writes to its standard input, in the background. Only a connector to
    /// a paired computer is ever written to.
    func send(_ data: Data)
}

extension ChildProcess {
    public func send(_ data: Data) {}
}

/// Writes to a child's input on a queue of its own: a child that doesn't read
/// must hold up nothing but this. What is behind too much is dropped.
final class ChildInput: @unchecked Sendable {
    private let queue = DispatchQueue(label: "tunnels.child.in")
    private let lock = NSLock()
    private var fd: Int32, ended = false, left = 0
    static let most = 4 << 20

    /// `fd` stays the caller's; it is copied.
    init(_ fd: Int32) {
        self.fd = fcntl(fd, F_DUPFD_CLOEXEC, 3)
        _ = fcntl(self.fd, F_SETFL, fcntl(self.fd, F_GETFL) | O_NONBLOCK)
        #if canImport(Darwin)
        _ = fcntl(self.fd, F_SETNOSIGPIPE, 1)
        #endif
    }

    func send(_ d: Data) {
        lock.lock()
        let ok = !ended && fd >= 0 && left + d.count <= Self.most
        if ok { left += d.count }
        lock.unlock()
        guard ok else { return }
        queue.async { self.write(d) }
    }

    private func write(_ d: Data) {
        defer { lock.lock(); left -= d.count; lock.unlock() }
        #if os(Linux)
        // No F_SETNOSIGPIPE there: held back on this thread, and taken away.
        var pipeSignal = sigset_t(), before = sigset_t()
        sigemptyset(&pipeSignal)
        sigaddset(&pipeSignal, SIGPIPE)
        pthread_sigmask(SIG_BLOCK, &pipeSignal, &before)
        defer {
            var none = timespec()
            while sigtimedwait(&pipeSignal, nil, &none) == -1 && errno == EINTR {}
            pthread_sigmask(SIG_SETMASK, &before, nil)
        }
        #endif
        d.withUnsafeBytes { b in
            var sent = 0
            while sent < b.count {
                lock.lock()
                let stop = ended
                lock.unlock()
                if stop { return }
                let n = systemWrite(fd, b.baseAddress! + sent, b.count - sent)
                if n > 0 { sent += n; continue }
                if n < 0 && errno == EINTR { continue }
                guard n < 0, errno == EAGAIN else { return end() }
                var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                _ = poll(&p, 1, 200)
            }
        }
    }

    func end() { lock.lock(); ended = true; lock.unlock() }

    deinit { if fd >= 0 { close(fd) } }
}

/// `write`, by a name that a method called `write` does not hide.
private func systemWrite(_ fd: Int32, _ p: UnsafeRawPointer, _ n: Int) -> Int { write(fd, p, n) }

public protocol ProcessLauncher {
    /// Starts `path`. `onLine` gets each stderr and stdout line (a share
    /// relay prints its address on stdout); `onExit` is called once,
    /// after the last line (or after a short grace if a grandchild keeps
    /// stderr open). Callbacks come on any thread.
    /// `environment`: what this child gets besides the usual.
    func launch(path: String, arguments: [String], environment: [String: String],
                onLine: @escaping (String) -> Void,
                onExit: @escaping (Int32) -> Void) throws -> ChildProcess
}

extension ProcessLauncher {
    public func launch(path: String, arguments: [String], onLine: @escaping (String) -> Void,
                       onExit: @escaping (Int32) -> Void) throws -> ChildProcess {
        try launch(path: path, arguments: arguments, environment: [:], onLine: onLine, onExit: onExit)
    }
}

final class SystemChild: ChildProcess {
    let process: Process
    /// Held open for the child's life: a relay share's session ends when its
    /// input does, so ssh must not read end-of-file from /dev/null.
    let input: Pipe?
    private let writer: ChildInput?
    init(_ p: Process, input: Pipe? = nil) {
        process = p
        self.input = input
        writer = input.map { ChildInput($0.fileHandleForWriting.fileDescriptor) }
    }
    deinit { writer?.end() }
    func send(_ data: Data) { writer?.send(data) }
    var pid: Int32 { process.processIdentifier }
    var isRunning: Bool { process.isRunning }
    func terminate() { if process.isRunning { process.terminate() } }
    func kill() {
        let p = pid
        if p > 0 && process.isRunning { _ = Foundation.kill(p, SIGKILL) }
    }
}

/// Splits bytes into lines and joins "process exited" with "stderr closed".
final class OutputJoiner {
    private let lock = NSLock()
    private var buffer = Data()
    private var exitCode: Int32?
    private var eof = false
    private var fired = false
    /// The rest of a line that was too long is thrown away: what is at the
    /// other end must not decide how much is kept.
    private var skipping = false
    static let longestLine = 65_536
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
            if skipping { skipping = false; continue }
            if !line.isEmpty { lines.append(String(decoding: line, as: UTF8.self)) }
        }
        if skipping { buffer = Data() } else if buffer.count > Self.longestLine {
            lines.append(String(decoding: buffer.prefix(200), as: UTF8.self) + "…")
            buffer = Data()
            skipping = true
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

    /// The environment children get: never a passphrase dialog either.
    static func childEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["SSH_ASKPASS_REQUIRE"] = "never"
        env.removeValue(forKey: "SSH_ASKPASS")
        return env
    }

    public func launch(path: String, arguments: [String], environment: [String: String],
                       onLine: @escaping (String) -> Void,
                       onExit: @escaping (Int32) -> Void) throws -> ChildProcess {
        let environment = Self.childEnvironment().merging(environment) { $1 }
        #if os(Linux)
        return try SpawnedChild.launch(path: path, arguments: arguments, environment: environment,
                                       onLine: onLine, onExit: onExit)
        #else
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = arguments
        // Nothing is ever written here; the pipe only stays open.
        let input = Pipe()
        p.standardInput = input
        p.environment = environment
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
        return SystemChild(p, input: input)
        #endif
    }
}

#if os(Linux)
/// A child started with posix_spawn and watched by its own threads.
///
/// Foundation's Process on Linux learns that a child ended on one shared
/// thread that waits for each child in turn, and ssh closes the socket
/// Foundation watches as soon as it starts. So while one tunnel's ssh ran,
/// no later child's end was reported until that one ended: a second tunnel
/// dropping, or a port list finishing, went unnoticed. Here each child has
/// a thread that waits for it, and one per output stream that reads it with
/// plain blocking reads.
final class SpawnedChild: ChildProcess {
    let pid: Int32
    private let lock = NSLock()
    private var ended = false
    /// Our end of the child's input: held open for its life (a relay share's
    /// session ends when its input does), closed when it ends.
    private var inputFD: Int32
    private let writer: ChildInput
    func send(_ data: Data) { writer.send(data) }

    private init(pid: Int32, inputFD: Int32) {
        self.pid = pid
        self.inputFD = inputFD
        writer = ChildInput(inputFD)
    }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return !ended }

    /// Signals only while the child is not yet reaped, so its pid can't
    /// belong to another process.
    private func signal(_ s: Int32) {
        lock.lock(); defer { lock.unlock() }
        if !ended { _ = Glibc.kill(pid, s) }
    }

    func terminate() { signal(SIGTERM) }
    func kill() { signal(SIGKILL) }

    static func launch(path: String, arguments: [String], environment: [String: String],
                       onLine: @escaping (String) -> Void, onExit: @escaping (Int32) -> Void) throws -> SpawnedChild {
        var inPipe: [Int32] = [-1, -1], outPipe: [Int32] = [-1, -1], errPipe: [Int32] = [-1, -1]
        for i in 0..<3 {
            var p: [Int32] = [-1, -1]
            guard pipe(&p) == 0 else {
                let e = errno
                [inPipe, outPipe, errPipe].flatMap { $0 }.filter { $0 >= 0 }.forEach { close($0) }
                throw POSIXError(.init(rawValue: e) ?? .EIO)
            }
            // Not passed on to any other child.
            _ = fcntl(p[0], F_SETFD, FD_CLOEXEC)
            _ = fcntl(p[1], F_SETFD, FD_CLOEXEC)
            switch i { case 0: inPipe = p; case 1: outPipe = p; default: errPipe = p }
        }
        var actions = posix_spawn_file_actions_t()
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, inPipe[0], 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        // Nothing else of ours goes to the child: a relay's or the control
        // socket's connections would otherwise stay open in it.
        // (closefrom_np needs glibc 2.34; Linux packages build on older.)
        for fd in openDescriptors() where fd > 2 { posix_spawn_file_actions_addclose(&actions, fd) }
        var attr = posix_spawnattr_t()
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        // The child starts with no blocked signals and default handlers.
        var none = sigset_t(); sigemptyset(&none)
        var all = sigset_t(); sigfillset(&all)
        posix_spawnattr_setsigmask(&attr, &none)
        posix_spawnattr_setsigdefault(&attr, &all)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))

        let argv = ([path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, path, &actions, &attr, argv, envp)
        // The child's ends are the child's now.
        close(inPipe[0]); close(outPipe[1]); close(errPipe[1])
        guard rc == 0 else {
            close(inPipe[1]); close(outPipe[0]); close(errPipe[0])
            throw POSIXError(.init(rawValue: rc) ?? .EIO)
        }

        let child = SpawnedChild(pid: pid, inputFD: inPipe[1])
        let joiner = OutputJoiner(onLine: onLine, onExit: onExit)
        let outJoiner = OutputJoiner(onLine: onLine, onExit: { _ in })
        // stderr decides when the output is over; stdout just feeds lines.
        readAll(errPipe[0], name: "tunnels.child.err") { joiner.feed($0) } end: { joiner.endOfOutput() }
        readAll(outPipe[0], name: "tunnels.child.out") { outJoiner.feed($0) } end: { outJoiner.endOfOutput() }
        let waiter = Thread {
            var info = siginfo_t()
            // Wait without reaping, mark it ended, then reap: a signal sent
            // in between still reaches this child.
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1 && errno == EINTR {}
            child.lock.lock()
            child.ended = true
            let input = child.inputFD
            child.inputFD = -1
            child.lock.unlock()
            var status: Int32 = 0
            while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
            child.writer.end()
            if input >= 0 { close(input) }
            // Like Foundation: the exit status, or the signal that ended it.
            let low = status & 0x7f
            joiner.exited(low == 0 ? (status >> 8) & 0xff : low)
        }
        waiter.name = "tunnels.child.wait"
        waiter.start()
        return child
    }

    /// This process's open descriptors, from /proc/self/fd. One closed
    /// since is harmless: the child's close of it just fails.
    static func openDescriptors() -> [Int32] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd") else { return [] }
        return names.compactMap { Int32($0) }
    }

    private static func readAll(_ fd: Int32, name: String, data: @escaping (Data) -> Void, end: @escaping () -> Void) {
        let t = Thread {
            var buf = [UInt8](repeating: 0, count: 16 * 1024)
            while true {
                let n = read(fd, &buf, buf.count)
                if n > 0 { data(Data(buf[0..<n])); continue }
                if n < 0 && errno == EINTR { continue }
                break
            }
            close(fd)
            end()
        }
        t.name = name
        t.start()
    }
}
#endif
