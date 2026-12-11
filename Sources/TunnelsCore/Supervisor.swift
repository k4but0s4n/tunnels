import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The numbers behind the reconnect and anti-ban rules. Tests shrink them.
public struct Policy: Sendable {
    public var backoff: Backoff = .standard
    /// No more than this many logins to one server…
    public var maxLoginAttempts = 3
    /// …within this many seconds, across all tunnels.
    public var loginWindow: TimeInterval = 600
    /// Login failures (key refused) within `loginWindow` that stop a tunnel.
    public var maxLoginFailures = 2
    /// A child still running this long without "Authenticated to" counts as up.
    public var upGrace: TimeInterval = 20
    /// Up at least this long before a drop starts the waits over from 5 s.
    public var stableAfter: TimeInterval = 60
    /// Notify when a tunnel comes back after being down longer than this.
    public var longDown: TimeInterval = 300
    public var logLines = 500
    public var maxEvents = 200
    /// SIGTERM, then SIGKILL after this long.
    public var killGrace: TimeInterval = 2

    public init() {}
    public static let standard = Policy()
}

/// Owns every `ssh` child: starts it, reads its stderr, sees it exit, and
/// applies the reconnect and anti-ban rules. All state lives on one serial
/// queue.
public final class Supervisor {
    final class Runner {
        var tunnel: Tunnel
        var state: TunnelState = .paused
        var child: ChildProcess?
        var gen = 0
        var timerGen = 0
        var retries = 0
        var failures: LoginFailureCounter
        var log: RingBuffer<String>
        var events: RingBuffer<TunnelEvent>
        var launchLines: [String] = []
        var authenticated = false
        var attemptAt: Date?
        var upSince: Date?
        var downSince: Date?
        var everUp = false
        var lastProblem: String?

        init(_ t: Tunnel, policy: Policy) {
            tunnel = t
            failures = LoginFailureCounter(limit: policy.maxLoginFailures, window: policy.loginWindow)
            log = RingBuffer(capacity: policy.logLines)
            events = RingBuffer(capacity: policy.maxEvents)
        }
    }

    public let policy: Policy
    public let builder: SSHCommandBuilder
    private let launcher: ProcessLauncher
    private let preflight: Preflight
    private let now: () -> Date
    private let queue = DispatchQueue(label: "tunnels.supervisor")
    private let queueKey = DispatchSpecificKey<Bool>()
    private var runners: [UUID: Runner] = [:]
    private var order: [UUID] = []
    private var limiter: LoginLimiter
    private var online = true
    private var sleeping = false
    private var shutDown = false
    private let pidFile: URL?

    /// Something changed (state, log). Called on the supervisor's queue.
    public var onChange: ((UUID) -> Void)?
    /// A notification worth showing. Called on the supervisor's queue.
    public var onNotice: ((Notice) -> Void)?

    public init(policy: Policy = .standard,
                builder: SSHCommandBuilder = SSHCommandBuilder(),
                launcher: ProcessLauncher = SystemLauncher(),
                preflight: Preflight = StandardPreflight(),
                pidFile: URL? = nil,
                now: @escaping () -> Date = Date.init) {
        self.policy = policy
        self.builder = builder
        self.launcher = launcher
        self.preflight = preflight
        self.pidFile = pidFile
        self.now = now
        self.limiter = LoginLimiter(maxAttempts: policy.maxLoginAttempts, window: policy.loginWindow)
        queue.setSpecific(key: queueKey, value: true)
    }

    private func sync<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) == true { return body() }
        return queue.sync(execute: body)
    }

    // MARK: Public API (safe from any thread)

    /// Makes the running set match `tunnels`: starts new ones, restarts edited
    /// ones, pauses or resumes per `paused`, and stops removed ones.
    public func apply(_ tunnels: [Tunnel]) {
        sync {
            guard !shutDown else { return }
            let ids = Set(tunnels.map(\.id))
            for id in order where !ids.contains(id) {
                if let r = runners[id] { cancelTimer(r); stopChild(r) }
                runners[id] = nil
            }
            order = tunnels.map(\.id)
            for t in tunnels {
                if let r = runners[t.id] {
                    let old = r.tunnel
                    r.tunnel = t
                    if t.paused && !old.paused {
                        pauseRunner(r)
                    } else if !t.paused && old.paused {
                        resumeRunner(r)
                    } else if !t.paused && old.configurationOnly != t.configurationOnly {
                        // Edited while running: start over with the new settings.
                        stopChild(r)
                        r.failures.reset()
                        r.retries = 0
                        start(r)
                    }
                } else {
                    let r = Runner(t, policy: policy)
                    runners[t.id] = r
                    if t.paused { r.state = .paused; changed(r) } else { start(r) }
                }
            }
        }
    }

    /// Kills the child and tries again now (still within the login limit).
    public func reconnect(_ id: UUID) {
        sync {
            guard let r = runners[id], !shutDown else { return }
            r.tunnel.paused = false
            stopChild(r)
            r.failures.reset()
            r.retries = 0
            start(r)
        }
    }

    public func setNetwork(online isOnline: Bool) {
        sync {
            guard isOnline != online else { return }
            online = isOnline
            networkOrPowerChanged()
        }
    }

    public func willSleep() {
        sync {
            sleeping = true
            networkOrPowerChanged()
        }
    }

    public func didWake() {
        sync {
            sleeping = false
            networkOrPowerChanged()
        }
    }

    public func info(_ id: UUID) -> RuntimeInfo? {
        sync {
            guard let r = runners[id] else { return nil }
            return RuntimeInfo(state: r.state, lastProblem: r.lastProblem, log: r.log.items,
                               events: r.events.items, pid: r.child?.pid)
        }
    }

    public func allInfo() -> [UUID: RuntimeInfo] {
        sync {
            var out: [UUID: RuntimeInfo] = [:]
            for (id, r) in runners {
                out[id] = RuntimeInfo(state: r.state, lastProblem: r.lastProblem, log: r.log.items,
                                      events: r.events.items, pid: r.child?.pid)
            }
            return out
        }
    }

    /// Pids of every live child (for tests and the quit check).
    public var childPIDs: [Int32] {
        sync { runners.values.compactMap { $0.child?.pid } }
    }

    /// Stops every child and waits until they are gone, so no stray tunnel
    /// keeps holding a port. Call when the app quits.
    public func shutdown() {
        let children: [ChildProcess] = sync {
            shutDown = true
            var list: [ChildProcess] = []
            for r in runners.values {
                cancelTimer(r)
                r.gen += 1
                if let c = r.child { list.append(c) }
                r.child = nil
            }
            return list
        }
        children.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(policy.killGrace)
        while children.contains(where: { $0.isRunning }) && Date() < deadline {
            usleep(20_000)
        }
        children.filter { $0.isRunning }.forEach { $0.kill() }
        let hardDeadline = Date().addingTimeInterval(1)
        while children.contains(where: { $0.isRunning }) && Date() < hardDeadline { usleep(10_000) }
        if let f = pidFile { try? FileManager.default.removeItem(at: f) }
    }

    /// One login that runs `true` and reports how it went. Counts toward the
    /// login limit like any other attempt.
    public func testConnection(_ t: Tunnel, timeout: TimeInterval = 30,
                               completion: @escaping (_ ok: Bool, _ message: String) -> Void) {
        test(t, timeout: timeout) { completion($0.ok, $0.message) }
    }

    /// Like `testConnection`, with the reason and ssh's output, so the app can
    /// show which step failed.
    public func test(_ t: Tunnel, timeout: TimeInterval = 30,
                     completion: @escaping (TestOutcome) -> Void) {
        queue.async { [self] in
            if let m = preflight.check(t) {
                completion(TestOutcome(ok: false, message: m, stage: .preflight, reason: nil, lines: []))
                return
            }
            let servers = t.servers
            let at = now()
            let next = limiter.nextAllowed(servers, now: at)
            if next > at {
                completion(TestOutcome(ok: false, message: "Not testing now: " + Wording.loginLimitWait(next, now: at, servers: servers),
                                       stage: .loginLimit, reason: nil, lines: []))
                return
            }
            limiter.record(servers, at: at)
            final class Run { var lines: [String] = []; var done = false; var authenticated = false }
            let run = Run()
            let finish: (Bool, String, ExitReason?, TestOutcome.Stage) -> Void = { ok, m, reason, stage in
                if run.done { return }
                run.done = true
                completion(TestOutcome(ok: ok, message: m, stage: stage, reason: reason, lines: run.lines))
            }
            let q = queue
            do {
                let child = try launcher.launch(
                    path: builder.sshPath, arguments: builder.arguments(for: t, mode: .test),
                    onLine: { l in q.async {
                        run.lines.append(l)
                        if FailureClassifier.isAuthenticatedLine(l) { run.authenticated = true }
                    } },
                    onExit: { [weak self] code in q.async {
                        guard let self else { return }
                        if code == 0 {
                            finish(true, "Logged in to \(t.host) as \(t.user) with \((t.keyPath as NSString).lastPathComponent).", nil, .done)
                        } else {
                            let reason = FailureClassifier.classify(lines: run.lines, authenticated: run.authenticated, exitCode: code)
                            if !reason.reachedLogin && t.jump == nil { self.limiter.refund(servers, at: at) }
                            finish(false, Wording.problem(reason, tunnel: t), reason, .ssh)
                        }
                    } })
                queue.asyncAfter(deadline: .now() + timeout) {
                    if !run.done { child.kill(); finish(false, "The server did not answer within \(Int(timeout)) s.", nil, .timeout) }
                }
            } catch {
                limiter.refund(servers, at: at)
                finish(false, "Could not start \(builder.sshPath): \(error.localizedDescription)", nil, .ssh)
            }
        }
    }

    /// Login attempts recorded for a server in the current window (tests, log).
    public func loginAttempts(for server: ServerKey) -> Int {
        sync { limiter.count(for: server, now: now()) }
    }

    /// How much of the login limit is used for `server`: attempts in the
    /// current window, the limit, and when the oldest of them leaves the
    /// window (nil when none are recorded).
    public func loginBudget(for server: ServerKey) -> (used: Int, limit: Int, freesAt: Date?) {
        sync {
            let at = now()
            let recent = limiter.attemptTimes(for: server).filter { at.timeIntervalSince($0) < policy.loginWindow }.sorted()
            return (recent.count, policy.maxLoginAttempts, recent.first.map { $0.addingTimeInterval(policy.loginWindow) })
        }
    }

    /// Counts a connection that is not a tunnel (reading a server's host key
    /// with ssh-keyscan) against the login limit, exactly like a login.
    /// Returns nil when it may go ahead (and records it), or the time when it
    /// may.
    public func reserveConnection(to servers: [ServerKey]) -> Date? {
        sync {
            let at = now()
            let next = limiter.nextAllowed(servers, now: at)
            if next > at { return next }
            limiter.record(servers, at: at)
            return nil
        }
    }

    // MARK: Rules (on the queue)

    private func start(_ r: Runner) {
        cancelTimer(r)
        guard !shutDown else { return }
        if r.tunnel.paused { set(r, .paused); return }
        guard online && !sleeping else { set(r, .offline); return }
        if let m = preflight.check(r.tunnel) {
            // Nothing was sent to the server.
            fail(r, m)
            return
        }
        let servers = r.tunnel.servers
        let t0 = now()
        let next = limiter.nextAllowed(servers, now: t0)
        if next > t0 {
            r.lastProblem = Wording.loginLimitWait(next, now: t0, servers: servers)
            event(r, .waiting, r.lastProblem)
            set(r, .waiting(until: next, reason: .loginLimit))
            schedule(r, at: next)
            return
        }
        limiter.record(servers, at: t0)
        r.attemptAt = t0
        r.gen += 1
        let gen = r.gen
        r.launchLines = []
        r.authenticated = false
        event(r, .started, nil)
        do {
            r.child = try launcher.launch(
                path: builder.sshPath, arguments: builder.arguments(for: r.tunnel),
                onLine: { [weak self, q = queue] line in q.async { self?.gotLine(r, gen, line) } },
                onExit: { [weak self, q = queue] code in q.async { self?.exited(r, gen, code) } })
        } catch {
            limiter.refund(servers, at: t0)
            fail(r, "Could not start \(builder.sshPath): \(error.localizedDescription)")
            return
        }
        writePIDs()
        set(r, .connecting)
        queue.asyncAfter(deadline: .now() + policy.upGrace) { [weak self] in
            guard let self, r.gen == gen, r.child != nil, !r.authenticated else { return }
            self.markUp(r)
        }
    }

    private func gotLine(_ r: Runner, _ gen: Int, _ line: String) {
        guard gen == r.gen else { return }
        let stamp = Self.timeFormatter.string(from: now())
        r.log.append("\(stamp) \(line)")
        r.launchLines.append(line)
        if r.launchLines.count > 200 { r.launchLines.removeFirst() }
        if !r.authenticated && FailureClassifier.isAuthenticatedLine(line) {
            markUp(r)
        } else {
            changed(r)
        }
    }

    private func markUp(_ r: Runner) {
        let t = now()
        r.authenticated = true
        r.upSince = t
        r.failures.reset()
        r.lastProblem = nil
        if let down = r.downSince, t.timeIntervalSince(down) >= policy.longDown {
            onNotice?(Notice(tunnelID: r.tunnel.id, title: "\(r.tunnel.name) is back up",
                             body: "It was down for \(Wording.duration(t.timeIntervalSince(down)))."))
        }
        r.downSince = nil
        event(r, r.everUp ? .reconnected : .connected, nil)
        r.everUp = true
        set(r, .up(since: t))
    }

    private func exited(_ r: Runner, _ gen: Int, _ code: Int32) {
        guard gen == r.gen else { return }
        r.child = nil
        writePIDs()
        let t = now()
        let wasUpSince = r.upSince
        r.upSince = nil
        let reason = FailureClassifier.classify(lines: r.launchLines, authenticated: r.authenticated, exitCode: code)
        if !reason.reachedLogin && r.tunnel.jump == nil, let at = r.attemptAt {
            // ssh never reached the login, so the server saw no attempt.
            limiter.refund(r.tunnel.servers, at: at)
        }
        if let up = wasUpSince {
            if t.timeIntervalSince(up) >= policy.stableAfter { r.retries = 0 }
            r.downSince = r.downSince ?? t
            event(r, .dropped, Wording.problem(reason, tunnel: r.tunnel))
        }

        switch reason {
        case .hostKeyChanged, .hostKeyUnknown:
            fail(r, Wording.problem(reason, tunnel: r.tunnel))
        case .loginRefused:
            if r.failures.record(at: t) {
                event(r, .refused, nil)
                fail(r, Wording.refusedStop)
            } else {
                event(r, .refused, nil)
                retry(r, problem: Wording.refusedOnce(retryIn: policy.backoff.delay(forRetry: r.retries)))
            }
        default:
            retry(r, problem: Wording.problem(reason, tunnel: r.tunnel))
        }
    }

    private func retry(_ r: Runner, problem: String) {
        r.lastProblem = problem
        guard online && !sleeping else { set(r, .offline); return }
        let t = now()
        let wait = policy.backoff.delay(forRetry: r.retries)
        r.retries += 1
        let byBackoff = t.addingTimeInterval(wait)
        let byLimit = limiter.nextAllowed(r.tunnel.servers, now: byBackoff)
        let at = max(byBackoff, byLimit)
        set(r, .waiting(until: at, reason: byLimit > byBackoff ? .loginLimit : .retry))
        schedule(r, at: at)
    }

    private func fail(_ r: Runner, _ message: String) {
        cancelTimer(r)
        stopChild(r)
        r.lastProblem = message
        event(r, .failed, message)
        set(r, .failed(message: message))
        onNotice?(Notice(tunnelID: r.tunnel.id, title: "\(r.tunnel.name) stopped", body: message))
    }

    private func pauseRunner(_ r: Runner) {
        cancelTimer(r)
        stopChild(r)
        r.upSince = nil
        r.downSince = nil
        r.lastProblem = nil
        event(r, .paused, nil)
        set(r, .paused)
    }

    private func resumeRunner(_ r: Runner) {
        r.failures.reset()
        r.retries = 0
        event(r, .resumed, nil)
        start(r)
    }

    private func networkOrPowerChanged() {
        let ready = online && !sleeping
        for id in order {
            guard let r = runners[id] else { continue }
            switch r.state {
            case .waiting(_, .retry) where !ready:
                cancelTimer(r)
                set(r, .offline)
            case .offline where ready, .waiting(_, .retry) where ready:
                // Back on the network: try at once (the login limit still applies).
                r.retries = 0
                start(r)
            default:
                break
            }
        }
    }

    // MARK: Helpers

    private func schedule(_ r: Runner, at date: Date) {
        r.timerGen += 1
        let tg = r.timerGen
        let delay = max(0, date.timeIntervalSince(now()))
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, r.timerGen == tg, self.runners[r.tunnel.id] === r else { return }
            self.start(r)
        }
    }

    private func cancelTimer(_ r: Runner) { r.timerGen += 1 }

    private func stopChild(_ r: Runner) {
        r.gen += 1 // ignore its exit
        guard let c = r.child else { return }
        r.child = nil
        r.upSince = nil
        c.terminate()
        let grace = policy.killGrace
        DispatchQueue.global().asyncAfter(deadline: .now() + grace) { if c.isRunning { c.kill() } }
        writePIDs()
    }

    private func set(_ r: Runner, _ s: TunnelState) {
        r.state = s
        changed(r)
    }

    private func changed(_ r: Runner) { onChange?(r.tunnel.id) }

    private func event(_ r: Runner, _ k: EventKind, _ detail: String?) {
        r.events.append(TunnelEvent(date: now(), kind: k, detail: detail))
    }

    private func writePIDs() {
        guard let f = pidFile else { return }
        let pids = runners.values.compactMap { $0.child?.pid }
        try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (pids.map(String.init).joined(separator: "\n") + "\n").write(to: f, atomically: true, encoding: .utf8)
    }

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// After a crash, kills `ssh` children a previous run left behind (only
    /// processes whose name matches the ssh binary).
    public static func killLeftovers(pidFile: URL, sshName: String = "ssh") {
        guard let text = try? String(contentsOf: pidFile, encoding: .utf8) else { return }
        for p in text.split(separator: "\n").compactMap({ Int32($0) }) where p > 1 {
            if processName(p) == sshName { _ = kill(p, SIGTERM) }
        }
        try? FileManager.default.removeItem(at: pidFile)
    }

    static func processName(_ pid: Int32) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-o", "comm=", "-p", String(pid)]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let d = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let s = String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : (s as NSString).lastPathComponent
    }
}
