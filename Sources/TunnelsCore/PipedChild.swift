import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A program that is talked to over pipes: Tunnels Connect's receiver, and the
/// ssh that pairs. What must stay secret goes in over the input, which only
/// this process holds, never in an argument or the environment. The child
/// gets no other open file.
final class PipedChild {
    let pid: Int32
    private let lock = NSLock()
    private var ended = false
    private var input: Int32
    /// It leads a process group of its own, which ends with it.
    private let group: Bool

    private init(pid: Int32, input: Int32, group: Bool) {
        self.pid = pid
        self.group = group
        self.input = input
    }

    /// `onLine` gets each line, without its end. Nil means that a line was
    /// too long; no more follow. `onExit` is called once, after the last line.
    /// Without `onError`, what it says on stderr is thrown away. With `group`,
    /// what it starts itself doesn't outlive it.
    static func start(_ path: String, arguments: [String] = [], environment: [String: String] = [:], maxLine: Int = PipedChild.usualLine, group: Bool = false,
                      onLine: @escaping (Data?) -> Void, onError: ((Data?) -> Void)? = nil,
                      onExit: @escaping () -> Void) throws -> PipedChild {
        var toChild: [Int32] = [-1, -1], fromChild: [Int32] = [-1, -1], errors: [Int32] = [-1, -1]
        guard pipe(&toChild) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        guard pipe(&fromChild) == 0 else {
            let e = errno
            close(toChild[0]); close(toChild[1])
            throw POSIXError(.init(rawValue: e) ?? .EIO)
        }
        if onError != nil, pipe(&errors) != 0 {
            let e = errno
            for fd in toChild + fromChild { close(fd) }
            throw POSIXError(.init(rawValue: e) ?? .EIO)
        }
        // No other child may hold these: the receiver ends when its input
        // closes, and a terminal's shell must never be able to write to it.
        for fd in toChild + fromChild + errors where fd >= 0 { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        // A child that stopped reading must not hang the app.
        _ = fcntl(toChild[1], F_SETFL, O_NONBLOCK)

        #if os(Linux)
        var actions = posix_spawn_file_actions_t()
        var attr = posix_spawnattr_t()
        #else
        // A child that has gone is an error when writing, not a signal.
        _ = fcntl(toChild[1], F_SETNOSIGPIPE, 1)
        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        #endif
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawn_file_actions_adddup2(&actions, toChild[0], 0)
        posix_spawn_file_actions_adddup2(&actions, fromChild[1], 1)
        if onError != nil {
            posix_spawn_file_actions_adddup2(&actions, errors[1], 2)
        } else {
            posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
        }
        var none = sigset_t(); sigemptyset(&none)
        var all = sigset_t(); sigfillset(&all)
        posix_spawnattr_setsigmask(&attr, &none)
        posix_spawnattr_setsigdefault(&attr, &all)
        var flags = POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        #if os(Linux)
        for fd in SpawnedChild.openDescriptors() where fd > 2 { posix_spawn_file_actions_addclose(&actions, fd) }
        #else
        flags |= POSIX_SPAWN_CLOEXEC_DEFAULT
        #endif
        if group {
            flags |= POSIX_SPAWN_SETPGROUP
            posix_spawnattr_setpgroup(&attr, 0)
        }
        posix_spawnattr_setflags(&attr, Int16(flags))

        var argv = ([path] + arguments).map { strdup($0) } + [nil]
        var envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, path, &actions, &attr, &argv, &envp)
        close(toChild[0]); close(fromChild[1])
        if errors[1] >= 0 { close(errors[1]) }
        guard rc == 0 else {
            close(toChild[1]); close(fromChild[0])
            if errors[0] >= 0 { close(errors[0]) }
            throw POSIXError(.init(rawValue: rc) ?? .EIO)
        }

        let run = PipedChild(pid: pid, input: toChild[1], group: group)
        let read = DispatchSemaphore(value: 0)
        if let onError {
            let t = Thread {
                readLines(errors[0], maxLine, onError)
                close(errors[0])
                read.signal()
            }
            t.name = "tunnels.piped.err"
            t.start()
        }
        let reader = Thread {
            readLines(fromChild[0], maxLine, onLine)
            close(fromChild[0])
            read.signal()
            // It can't report any more, so it has ended or has no more use.
            run.closeInput()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { run.kill() }
        }
        reader.name = "tunnels.piped.out"
        reader.start()
        let waiter = Thread {
            run.reap()
            run.closeInput()
            // Its last lines come first.
            for _ in 0..<(onError == nil ? 1 : 2) { _ = read.wait(timeout: .now() + 1) }
            onExit()
        }
        waiter.name = "tunnels.piped.wait"
        waiter.start()
        return run
    }

    /// Longer than any line the receiver or ssh writes.
    static let usualLine = 16 * 1024

    private static func readLines(_ fd: Int32, _ maxLine: Int, _ onLine: (Data?) -> Void) {
        var line = Data(), buf = [UInt8](repeating: 0, count: 4096)
        var tooLong = false
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return }
            if tooLong { continue }
            for b in buf[0..<n] {
                if b == 0x0A {
                    onLine(line)
                    line.removeAll(keepingCapacity: true)
                } else if line.count < maxLine {
                    line.append(b)
                } else {
                    tooLong = true
                    onLine(nil)
                    break
                }
            }
        }
    }

    /// Waits for the end. It is marked before it is reaped, so a signal can
    /// never reach another program that got the same pid.
    private func reap() {
        var info = siginfo_t()
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) == -1 && errno == EINTR {}
        lock.lock()
        ended = true
        // Its number is still taken, so the group is still its own.
        if group { _ = signalProcess(-pid, SIGKILL) }
        lock.unlock()
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
    }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return !ended }

    /// False when the child is gone or no longer reads.
    func send(_ data: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard input >= 0 else { return false }
        #if os(Linux)
        // Linux has no F_SETNOSIGPIPE: hold the signal back on this thread
        // and take it away again if the write raised it.
        var pipeSignal = sigset_t(), before = sigset_t()
        sigemptyset(&pipeSignal)
        sigaddset(&pipeSignal, SIGPIPE)
        pthread_sigmask(SIG_BLOCK, &pipeSignal, &before)
        defer {
            var now = timespec()
            while sigtimedwait(&pipeSignal, nil, &now) == -1 && errno == EINTR {}
            pthread_sigmask(SIG_SETMASK, &before, nil)
        }
        #endif
        return data.withUnsafeBytes { b in
            var sent = 0
            while sent < b.count {
                let n = write(input, b.baseAddress! + sent, b.count - sent)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    func closeInput() {
        lock.lock(); defer { lock.unlock() }
        if input >= 0 { close(input); input = -1 }
    }

    func kill() {
        lock.lock(); defer { lock.unlock() }
        if !ended { _ = signalProcess(group ? -pid : pid, SIGKILL) }
    }
}

/// `kill`, by a name that a method called `kill` does not hide.
private func signalProcess(_ pid: Int32, _ s: Int32) -> Int32 { kill(pid, s) }
