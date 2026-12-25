import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// One run of the receiver program. It gets no arguments, an empty
/// environment, and no open file but its input and output: what it needs to
/// know goes in over the input, which only this process holds.
final class ReceiverProcess {
    let pid: Int32
    private let lock = NSLock()
    private var ended = false
    private var input: Int32

    private init(pid: Int32, input: Int32) {
        self.pid = pid
        self.input = input
    }

    /// `onLine` gets each line, without its end. Nil means that a line was
    /// too long; no more follow. `onExit` is called once, after the last line.
    static func start(_ path: String, onLine: @escaping (Data?) -> Void, onExit: @escaping () -> Void) throws -> ReceiverProcess {
        var toChild: [Int32] = [-1, -1], fromChild: [Int32] = [-1, -1]
        guard pipe(&toChild) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        guard pipe(&fromChild) == 0 else {
            let e = errno
            close(toChild[0]); close(toChild[1])
            throw POSIXError(.init(rawValue: e) ?? .EIO)
        }
        // No other child may hold these: the receiver ends when its input
        // closes, and a terminal's shell must never be able to write to it.
        for fd in toChild + fromChild { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        // A receiver that stopped reading must not hang the app.
        _ = fcntl(toChild[1], F_SETFL, O_NONBLOCK)

        #if os(Linux)
        var actions = posix_spawn_file_actions_t()
        var attr = posix_spawnattr_t()
        #else
        // A receiver that has gone is an error when writing, not a signal.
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
        // Its last words after a crash are not worth the risk of keeping
        // text that a stranger may have caused.
        posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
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
        posix_spawnattr_setflags(&attr, Int16(flags))

        var argv = [strdup(path), nil]
        var envp: [UnsafeMutablePointer<CChar>?] = [nil]
        defer { free(argv[0]) }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, path, &actions, &attr, &argv, &envp)
        close(toChild[0]); close(fromChild[1])
        guard rc == 0 else {
            close(toChild[1]); close(fromChild[0])
            throw POSIXError(.init(rawValue: rc) ?? .EIO)
        }

        let run = ReceiverProcess(pid: pid, input: toChild[1])
        let read = DispatchSemaphore(value: 0)
        let reader = Thread {
            readLines(fromChild[0], onLine)
            close(fromChild[0])
            read.signal()
            // It can't report any more, so it has ended or has no more use.
            run.closeInput()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { run.kill() }
        }
        reader.name = "tunnels.receiver.out"
        reader.start()
        let waiter = Thread {
            run.reap()
            run.closeInput()
            // Its last lines come first.
            _ = read.wait(timeout: .now() + 1)
            onExit()
        }
        waiter.name = "tunnels.receiver.wait"
        waiter.start()
        return run
    }

    private static func readLines(_ fd: Int32, _ onLine: (Data?) -> Void) {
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
                } else if line.count < ReceiverEvent.maxLine {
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
        lock.unlock()
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
    }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return !ended }

    /// False when the receiver is gone or no longer reads.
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

    /// The receiver ends by itself when its input closes.
    func closeInput() {
        lock.lock(); defer { lock.unlock() }
        if input >= 0 { close(input); input = -1 }
    }

    func kill() {
        lock.lock(); defer { lock.unlock() }
        if !ended { _ = signalProcess(pid, SIGKILL) }
    }
}

/// `kill`, by a name that a method called `kill` does not hide.
private func signalProcess(_ pid: Int32, _ s: Int32) -> Int32 { kill(pid, s) }
