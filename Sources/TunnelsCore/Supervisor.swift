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
    /// …or this many to a server on this Mac's own network.
    public var maxPrivateLoginAttempts = 10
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
    /// On demand: seconds in one "idle minute" (tests shrink it).
    public var idleMinute: TimeInterval = 60
    /// On demand: how often to look for an idle tunnel.
    public var idleCheckEvery: TimeInterval = 15
    /// While up: how often the server's ports are listed over the tunnel's
    /// own connection (never a new login), and the first time after it
    /// comes up.
    public var portWatchEvery: TimeInterval = 30
    public var portWatchFirst: TimeInterval = 3
    /// How long a kept connection gets to answer once the network is back.
    public var heldCheck: TimeInterval = 10
    /// A sleep or a time without a network this long gets a line of its own.
    public var pauseWorthSaying: TimeInterval = 60

    /// A Connect receiver that starts again gets every connector back at
    /// once. Each waits up to this share longer, never shorter.
    public var receiverJitter: Double = 0.2

    /// More than one way in: how long the network gets to settle before a way
    /// that no longer fits is left, and the pause before the next way.
    public var waySettle: TimeInterval = 3
    public var wayPause: TimeInterval = 1

    /// What only reads how servers are: this long between two logins, also
    /// after a sleep, and this many left for the person on each server.
    public var monitorApart: TimeInterval = 2
    public var monitorLeaves = 1
    /// A login with a password that nobody watches ends after this long.
    public var passwordGrace: TimeInterval = 60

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
        /// On demand: the listening relay, and whether something asked for
        /// the connection since it last went idle.
        var relay: DemandRelay?
        var demanded = false
        var idleGen = 0
        /// A relay share: the address the relay printed for this connection.
        var relayURL: String?
        /// The address the person was last told about: a relay moves a free
        /// share to another one all the time.
        var announced: String?
        /// The forwards the open connection has now, as ssh was told, and
        /// whether one is being added or taken away.
        var carried: [Forward] = []
        var changing = false
        /// A share with a password: the gate the forward points at.
        var gate: ShareGate?
        /// New ports on the server since it came up.
        var watch = PortWatch()
        var watchGen = 0
        /// The way it goes, those that led nowhere since it was last up, and
        /// the tunnel as it was started that way.
        var way: ServerWay?
        var tried: Set<UUID> = []
        var going: Tunnel?
        var loginsSinceDown = 0
        /// It was up when the network went away. Its ssh is kept: after a
        /// short break it still works, and nobody has to log in again. Until
        /// the network is back it says so, and doesn't claim to be up.
        var held = false
        /// The newest question whether it still works; an older one that
        /// gets no answer says nothing.
        var askGen = 0
        /// Since when it is without a network or asleep, and which of them.
        var pauseSince: Date?
        var slept = false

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

    /// How many logins `server` may have in 10 minutes: more on this Mac's
    /// own network.
    public func loginLimit(for server: ServerKey) -> Int { sync { limiter.limit(for: server) } }

    /// The strictest limit among the servers `t` logs in to.
    public func loginLimit(for t: Tunnel) -> Int { sync { (routed(t)?.tunnel ?? t).servers.map { limiter.limit(for: $0) }.min() ?? limiter.maxAttempts } }
    private var online = true
    private var sleeping = false
    private var shutDown = false
    /// The Wi-Fi name this computer is on (nil: wired, none, or unknown).
    private var networkName: String?
    private let pidFile: URL?
    /// More than one way to a server, and the ways whose VPN is on.
    private var ways: [ServerWays] = []
    private var vpnOn: Set<UUID> = []
    private var wayGen = 0
    /// When the next monitored server may be logged in to.
    private var nextMonitor = Date.distantPast
    /// A saved password isn't tried again by itself. Called on any thread.
    public var onPasswordStop: ((UUID, PasswordLogin.Stop) -> Void)?

    /// Something changed (state, log). Called on the supervisor's queue.
    public var onChange: ((UUID) -> Void)?
    /// A notification worth showing. Called on the supervisor's queue.
    public var onNotice: ((Notice) -> Void)?
    /// A Connect receiver wrote a line. Called on the supervisor's queue.
    public var onReceiverLine: ((UUID, String) -> Void)?
    /// A listing of a tunnel's server came back from the port watch (for
    /// `DockerFollow`). Called on the supervisor's queue.
    public var onPortsSeen: ((UUID, ServerPorts.Listing) -> Void)?
    /// A way worked. Called on the supervisor's queue.
    public var onWayWorked: ((UUID, Date) -> Void)?
    /// Lists the ports of up tunnels' servers every 30 s, over their own
    /// connection. Off: nothing is listed by itself.
    public var watchPorts: Bool {
        get { sync { watchOn } }
        set { sync { watchOn = newValue; if newValue { for r in runners.values where r.state.isUp { startWatch(r) } } } }
    }
    private var watchOn = true

    public init(policy: Policy = .standard,
                builder: SSHCommandBuilder = .standard(),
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
        self.limiter = LoginLimiter(maxAttempts: policy.maxLoginAttempts, privateMaxAttempts: policy.maxPrivateLoginAttempts,
                                    window: policy.loginWindow)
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
                if let r = runners[id] { cancelTimer(r); stopChild(r); stopRelay(r); stopGate(r) }
                runners[id] = nil
            }
            order = tunnels.map(\.id)
            for t in tunnels {
                if let r = runners[t.id] {
                    let old = r.tunnel
                    r.tunnel = t
                    r.watch.refilter(t)
                    r.gate?.password = t.sharePassword.flatMap { $0.isEmpty ? nil : $0 }
                    r.gate?.inspector.paused = t.shareInspect == false
                    if t.paused && !old.paused {
                        pauseRunner(r)
                    } else if !t.paused && old.paused {
                        resumeRunner(r)
                    } else if !t.paused && old.configurationOnly != t.configurationOnly && canChangeForwards(r, from: old, to: t) {
                        // Only ports came or went: the connection stays.
                        changeForwards(r)
                    } else if !t.paused && old.configurationOnly != t.configurationOnly {
                        // Edited while running: start over with the new settings.
                        stopChild(r)
                        stopRelay(r)
                        stopGate(r)
                        r.failures.reset()
                        r.retries = 0
                        start(r)
                    } else if !t.paused && old.isLeaving && !t.isLeaving && r.child == nil {
                        // It broke while it was only kept, and is wanted again.
                        start(r)
                    } else if !t.paused && old.networkRule != t.networkRule {
                        let allowed = t.networkRule?.allows(networkName) ?? true
                        if r.state == .standby(.network) ? allowed : !allowed { start(r) }
                    }
                } else {
                    let r = Runner(t, policy: policy)
                    runners[t.id] = r
                    if t.paused { r.state = .paused; changed(r) } else { start(r) }
                }
            }
        }
    }

    // MARK: Forwards on an open connection

    /// Whether `t` differs from `old` only in forwards that the open
    /// connection can take on or let go without a new login. On the queue.
    private func canChangeForwards(_ r: Runner, from old: Tunnel, to t: Tunnel) -> Bool {
        var (a, b) = (old.configurationOnly, t.configurationOnly)
        (a.forwards, b.forwards) = ([], [])
        func remote(_ x: Tunnel) -> [[String]] { x.forwards.filter { $0.kind == .remote }.map(SSHCommandBuilder.forwardArgument) }
        // On demand, the relay holds the ports, not ssh.
        return a == b && remote(old) == remote(t) && t.onDemand == nil && !t.forwards.isEmpty && openConnection(for: t) != nil
    }

    /// Whether a forward can be added to `t` now while it stays connected.
    public func keepsConnection(_ t: Tunnel) -> Bool {
        sync { runners[t.id].map { $0.tunnel.onDemand == nil && openConnection(for: $0.tunnel) != nil } ?? false }
    }

    /// Asks the open connection to let go of the forwards that are gone, then
    /// to take the new ones: one request at a time, until it has what the
    /// tunnel has. When it won't, the tunnel starts over with all of them.
    private func changeForwards(_ r: Runner) {
        guard !r.changing, !r.tunnel.paused, openConnection(for: r.tunnel) != nil else { return }
        let has = r.carried, wants = r.tunnel.forwards.filter { $0.kind != .remote }
        func missing(_ x: [Forward], in y: [Forward]) -> [Forward] {
            let there = Set(y.map(SSHCommandBuilder.forwardArgument))
            return x.filter { !there.contains(SSHCommandBuilder.forwardArgument($0)) }
        }
        let gone = missing(has, in: wants), new = missing(wants, in: has)
        guard let f = gone.first ?? new.first else { changed(r); return }
        let adds = gone.isEmpty, gen = r.gen
        let done: (Bool) -> Void = { [weak self] ok in
            // Another connection meanwhile: it was started with its own.
            guard let self, r.gen == gen, self.runners[r.tunnel.id] === r else { return }
            r.changing = false
            if ok {
                if adds { r.carried.append(f) } else { r.carried.removeAll { SSHCommandBuilder.forwardArgument($0) == SSHCommandBuilder.forwardArgument(f) } }
                self.changeForwards(r)
            } else {
                self.stopChild(r)
                r.retries = 0
                self.start(r)
            }
        }
        r.changing = true
        do {
            let child = try launcher.launch(path: builder.sshPath, arguments: builder.changeArguments(for: r.tunnel, f, add: adds),
                                            onLine: { _ in }, onExit: { [q = queue] code in q.async { done(code == 0) } })
            queue.asyncAfter(deadline: .now() + policy.heldCheck) { if child.isRunning { child.kill() } }
        } catch { queue.async { done(false) } }
    }

    /// A line for the receiver at the other end of a connector that is up.
    func send(_ line: Data, to id: UUID) -> Bool {
        sync {
            guard let r = runners[id], r.tunnel.receiver != nil, r.state.isUp, let c = r.child else { return false }
            c.send(line)
            return true
        }
    }

    /// Kills the child and tries again now (still within the login limit).
    public func reconnect(_ id: UUID) {
        sync {
            guard let r = runners[id], !shutDown else { return }
            // No network: it would only end a connection that may still work.
            if r.held { return }
            r.tunnel.paused = false
            stopChild(r)
            r.failures.reset()
            r.retries = 0
            // On demand: "reconnect" means connect now, as if it was used.
            if r.tunnel.onDemand != nil && !r.demanded { r.demanded = true; scheduleIdleCheck(r) }
            start(r)
        }
    }

    /// The Wi-Fi name this computer is on now (nil: wired, none or unknown).
    /// Tunnels with a network rule start or stand by to match.
    public func setNetworkName(_ name: String?) {
        sync {
            let n = name.flatMap { $0.isEmpty ? nil : $0 }
            guard n != networkName else { return }
            networkName = n
            waysChanged()
            for id in order {
                guard let r = runners[id], !r.tunnel.paused, let rule = r.tunnel.networkRule else { continue }
                let allowed = rule.allows(n)
                if r.state == .standby(.network) ? allowed : !allowed {
                    r.retries = 0
                    start(r)
                }
            }
        }
    }

    /// The ways to servers that have more than one.
    public func setWays(_ book: WaysBook) {
        sync {
            let new = book.usable
            guard new != ways else { return }
            let old = ways
            ways = new
            limiter.share(new)
            for id in order {
                guard let r = runners[id], !r.tunnel.paused, !shutDown else { continue }
                let was = old.first { $0.isFor(r.tunnel) }, now = new.first { $0.isFor(r.tunnel) }
                // Working: only a change of the way it uses starts it again.
                if was == now || (r.state.isUp && now?.ways.contains { $0 == r.way } ?? (r.way == nil || r.way?.host == r.tunnel.host && r.way?.jumps == r.tunnel.jumpChain)) { continue }
                if r.state.isUp, was == nil, now?.ways.contains(where: { ServerKey(host: $0.host, port: $0.port) == ServerKey(host: r.tunnel.host, port: r.tunnel.port) && $0.jumps == r.tunnel.jumpChain }) == true { continue }
                if r.state.isFailed { continue }
                stopChild(r)
                r.tried = []
                r.retries = 0
                start(r)
            }
        }
    }

    /// The ways whose VPN is on now (see `VPNRoute`).
    public func setVPN(on: Set<UUID>) {
        sync {
            guard on != vpnOn else { return }
            vpnOn = on
            waysChanged()
        }
    }

    /// Whether a way can be used on this network.
    public func fits(_ w: ServerWay) -> Bool { sync { w.fits(wifi: networkName, vpnOn: vpnOn) } }

    /// The network changed: a moment later, tunnels whose way no longer fits
    /// take the next one. One that works stays, also when an earlier way is
    /// there again: changing would cut what goes over it, and cost a login.
    private func waysChanged() {
        wayGen += 1
        let g = wayGen
        guard !ways.isEmpty else { return }
        queue.asyncAfter(deadline: .now() + policy.waySettle) { [weak self] in
            guard let self, g == self.wayGen, !self.shutDown else { return }
            for id in self.order { if let r = self.runners[id] { self.lookAtWay(r) } }
        }
    }

    private func lookAtWay(_ r: Runner) {
        guard !r.tunnel.paused, online, !sleeping, ways.contains(where: { $0.isFor(r.tunnel) }) else { return }
        let ok = r.way?.fits(wifi: networkName, vpnOn: vpnOn) == true
        switch r.state {
        case .up, .connecting:
            guard !ok, let w = r.way else { return }
            r.downSince = r.downSince ?? now()
            r.loginsSinceDown = 0
            event(r, .dropped, Wording.wayLeft(w, wifi: networkName), whole: true)
            stopChild(r)
        // On its way to the next one already: starting over here would dial
        // the one that didn't answer again.
        case .waiting(let until, .retry) where !r.tried.isEmpty && until.timeIntervalSince(now()) <= policy.wayPause: return
        case .waiting(_, .retry), .standby(.network): break
        default: return
        }
        r.tried = []
        r.retries = 0
        start(r)
    }

    /// `t` as it is started on this network: the first way that fits and
    /// wasn't tried yet. Nil when no way fits at all.
    private func routed(_ t: Tunnel, tried: Set<UUID> = []) -> (tunnel: Tunnel, way: ServerWay?)? {
        guard let w = ways.first(where: { $0.isFor(t) }) else { return (t, nil) }
        let fits = w.ways.filter { $0.fits(wifi: networkName, vpnOn: vpnOn) }
        guard let way = fits.first(where: { !tried.contains($0.id) }) ?? fits.first else { return nil }
        return (t.going(way), way)
    }

    public var currentNetworkName: String? { sync { networkName } }

    public func setNetwork(online isOnline: Bool) {
        sync {
            guard isOnline != online else { return }
            online = isOnline
            networkOrPowerChanged()
            // Back, maybe on another network: a way that no longer fits is
            // left, also when the Wi-Fi's name went away before.
            if isOnline { waysChanged() }
        }
    }

    public func willSleep() {
        sync {
            sleeping = true
            for r in runners.values where r.state.isUp || r.held {
                r.pauseSince = r.pauseSince ?? now()
                r.slept = true
            }
            networkOrPowerChanged()
        }
    }

    public func didWake() {
        sync {
            sleeping = false
            networkOrPowerChanged()
            waysChanged()
            // Those that are up slept too: once the network settled, ask them.
            queue.asyncAfter(deadline: .now() + policy.waySettle) { [weak self] in
                guard let self, !self.shutDown, self.online, !self.sleeping else { return }
                for id in self.order { if let r = self.runners[id], r.state.isUp { self.checkHeld(r) } }
            }
        }
    }

    public func info(_ id: UUID) -> RuntimeInfo? {
        sync {
            guard let r = runners[id] else { return nil }
            return RuntimeInfo(state: r.state, lastProblem: r.lastProblem, log: r.log.items,
                               events: r.events.items, pid: r.child?.pid, connections: r.relay?.openConnections,
                               publicURL: r.relayURL, newPorts: r.watch.fresh, way: r.way)
        }
    }

    public func allInfo() -> [UUID: RuntimeInfo] {
        sync {
            var out: [UUID: RuntimeInfo] = [:]
            for (id, r) in runners {
                out[id] = RuntimeInfo(state: r.state, lastProblem: r.lastProblem, log: r.log.items,
                                      events: r.events.items, pid: r.child?.pid, connections: r.relay?.openConnections,
                                      publicURL: r.relayURL, newPorts: r.watch.fresh, way: r.way)
            }
            return out
        }
    }

    /// The requests that reached a share, while it runs.
    public func inspector(_ id: UUID) -> (inspector: ShareInspector, port: Int)? {
        sync { runners[id]?.gate.map { ($0.inspector, $0.shared) } }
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
                stopRelay(r)
                stopGate(r)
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
    /// With `command`, the login runs that instead of `true` (see `ServerPorts`).
    /// When the tunnel is up, a command goes over its open connection and
    /// costs no login; if that connection has just gone, it logs in as usual.
    public func test(_ t: Tunnel, command: String? = nil, timeout: TimeInterval = 30,
                     completion: @escaping (TestOutcome) -> Void) {
        queue.async { [self] in
            if command != nil, let running = openConnection(for: t) {
                overConnection(running, command: command, timeout: timeout) { [self] outcome in
                    // Called on the queue.
                    if let outcome { completion(outcome) } else { login(t, command: command, timeout: timeout, completion: completion) }
                }
                return
            }
            login(t, command: command, timeout: timeout, completion: completion)
        }
    }

    /// The running tunnel to the same server and account whose shared
    /// connection is there to use. On the queue.
    /// Whether a session on `t`'s server needs no login now, and whose
    /// connection it would go over. Only looks: nothing is counted.
    public func openWay(for t: Tunnel, saved: SavedHost? = nil) -> OpenPlan.Way? {
        sync {
            let wanted = t.connectionIdentity(saved: saved)
            if runners.values.contains(where: { $0.tunnel.connectionIdentity() == wanted && openConnection(for: $0.tunnel) != nil }) { return .tunnel }
            return builder.terminalControlPath(for: t, saved: saved).map(Self.isSocket) == true ? .session : nil
        }
    }

    /// How the built-in terminal reaches `t`'s server: over a running
    /// tunnel's connection to the same server and user (no login), or with
    /// one new login that counts toward the limit (recorded here), or not
    /// now.
    public func terminalPlan(for t: Tunnel, command: String? = nil, saved: SavedHost? = nil) -> TerminalPlan {
        sync {
            if let pre = terminalPreflight(t, saved: saved) { return .refused(pre) }
            let wanted = t.connectionIdentity(saved: saved)
            if let via = runners.values.map(\.tunnel).filter({ $0.connectionIdentity() == wanted }).lazy
                .compactMap({ self.openConnection(for: $0) }).first, let cp = builder.controlPath(for: via) {
                return .reuse(arguments: builder.interactiveArguments(for: t, reuse: cp, command: command, saved: saved),
                              via: via.isMonitor ? "the login that reads this server" : "the \(via.name) tunnel's login", controlPath: cp)
            }
            let master = builder.terminalControlPath(for: t, saved: saved)
            if let m = master, Self.isSocket(m) {
                return .reuse(arguments: builder.interactiveArguments(for: t, reuse: m, command: command, saved: saved),
                              via: "an open tab's login", controlPath: m)
            }
            guard let t = routed(t)?.tunnel else { return .refused(Wording.noWay(ServerKey(host: t.host, port: t.port))) }
            if t.wayOf != nil, let pre = terminalPreflight(t, saved: saved) { return .refused(pre) }
            let servers = t.servers
            let at = now()
            let next = limiter.nextAllowed(servers, now: at)
            if next > at { return .refused("Not connecting now: " + Wording.loginLimitWait(next, now: at, servers: servers, limit: limiter.limit(for: servers, now: at))) }
            limiter.record(servers, at: at)
            return .login(arguments: builder.interactiveArguments(for: t, reuse: nil, master: master, command: command, saved: saved), controlPath: master)
        }
    }

    /// How a command is run on `t`'s server without a terminal: over an open
    /// connection, or, only when `mayLogIn`, with one login that is counted
    /// here. The command itself goes in as the input of `sh`.
    public func scriptPlan(for t: Tunnel, saved: SavedHost? = nil, mayLogIn: Bool, command: String = "sh") -> TerminalPlan {
        let open: (String, String)? = sync {
            let wanted = t.connectionIdentity(saved: saved)
            if let via = runners.values.map(\.tunnel).first(where: { $0.connectionIdentity() == wanted && openConnection(for: $0) != nil }),
               let cp = builder.controlPath(for: via) { return (cp, via.name) }
            if let m = builder.terminalControlPath(for: t, saved: saved), Self.isSocket(m) { return (m, "an open session") }
            return nil
        }
        if let (cp, via) = open { return .reuse(arguments: builder.scriptArguments(for: t, over: cp, command: command), via: via, controlPath: cp) }
        guard mayLogIn else { return .refused("Its connection closed meanwhile. Trying again takes a login") }
        return singleLogin(for: t, command: command, saved: saved)
    }

    /// Another key from now on, after it was checked. What is up stays up:
    /// its login is done, and the next one uses the new key. The rest starts
    /// again with `apply`, as after any change.
    public func takeKeys(_ tunnels: [Tunnel], ways book: WaysBook) {
        sync {
            let new = book.usable
            for r in runners.values where r.state.isUp || r.held {
                guard let t = tunnels.first(where: { $0.id == r.tunnel.id }) else { continue }
                r.tunnel.takeKeys(of: t)
                // The way it goes, as it is saved now.
                if let w = r.way, let now = new.flatMap(\.ways).first(where: { $0.id == w.id }), now.withoutKeys == w.withoutKeys { r.way = now }
            }
            ways = new
            limiter.share(new)
        }
    }

    /// The logins used on a server in the last ten minutes, and how many
    /// there may be.
    public func logins(_ t: Tunnel) -> (used: Int, limit: Int) {
        sync {
            let at = now()
            return (routed(t)?.tunnel ?? t).servers.map { (limiter.count(for: $0, now: at), limiter.limit(for: $0)) }.min { $0.1 - $0.0 < $1.1 - $1.0 } ?? (0, 3)
        }
    }

    /// One login of its own that runs `command` (no terminal) and ends,
    /// never over a shared connection: setting up a key uses it to check the
    /// new key really works. Counted toward the login limit like any other.
    public func singleLogin(for t: Tunnel, command: String, saved: SavedHost? = nil) -> TerminalPlan {
        sync {
            guard let t = routed(t)?.tunnel else { return .refused(Wording.noWay(ServerKey(host: t.host, port: t.port))) }
            if let pre = terminalPreflight(t, saved: saved) { return .refused(pre) }
            let servers = t.servers
            let at = now()
            let next = limiter.nextAllowed(servers, now: at)
            if next > at { return .refused("Not connecting now: " + Wording.loginLimitWait(next, now: at, servers: servers, limit: limiter.limit(for: servers, now: at))) }
            limiter.record(servers, at: at)
            return .login(arguments: builder.interactiveArguments(for: t, reuse: nil, command: command, saved: saved, tty: false),
                          controlPath: nil)
        }
    }

    /// Logins left on a server now, out of the limit (for "Logins this
    /// needs: 2 of your 3 in 10 min").
    public func loginsLeft(_ t: Tunnel) -> Int {
        sync { let at = now(); return (routed(t)?.tunnel ?? t).servers.map { limiter.limit(for: $0) - limiter.count(for: $0, now: at) }.min().map { max(0, $0) } ?? 0 }
    }

    /// A password host has no key of its own to check, only its jump hosts'.
    private func terminalPreflight(_ t: Tunnel, saved: SavedHost?) -> String? {
        saved?.auth == .password ? jumpPreflight(t) : preflight.check(t)
    }

    private func jumpPreflight(_ t: Tunnel) -> String? {
        for j in t.jumpChain {
            let hop = Tunnel(name: j.host, host: j.host, port: j.port, user: j.user, keyPath: j.keyPath, forwards: [])
            if let m = preflight.check(hop) { return "Jump host \(j.host): " + m }
        }
        return nil
    }

    static func isSocket(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFSOCK
    }

    /// Where the open connection of a running tunnel is shared, for things
    /// that only go over one that is there. Nil: none is open.
    public func connectionPath(for id: UUID) -> String? {
        sync { runners[id].flatMap { openConnection(for: $0.tunnel) }.flatMap { builder.controlPath(for: $0) } }
    }

    private func openConnection(for t: Tunnel) -> Tunnel? {
        guard let r = runners[t.id], r.state.isUp, r.child != nil,
              r.tunnel.connectionIdentity() == t.connectionIdentity(),
              let cp = builder.controlPath(for: r.tunnel) else { return nil }
        var st = stat()
        guard lstat(cp, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK else { return nil }
        return r.tunnel
    }

    /// Runs `command` over the tunnel's open connection. Calls back with nil
    /// when that connection could not be used (nothing reached the server),
    /// so the caller can log in instead.
    private func overConnection(_ t: Tunnel, command: String?, timeout: TimeInterval,
                                completion: @escaping (TestOutcome?) -> Void) {
        final class Run { var lines: [String] = []; var done = false }
        let run = Run()
        let q = queue
        let finish: (TestOutcome?) -> Void = { o in
            if run.done { return }
            run.done = true
            completion(o)
        }
        do {
            let child = try launcher.launch(
                path: builder.sshPath,
                arguments: builder.arguments(for: t, mode: command.map { .run($0) } ?? .test, overConnection: true),
                onLine: { l in q.async { if run.lines.count < Self.mostLines { run.lines.append(l) } } },
                onExit: { code in q.async {
                    if code == 0 {
                        finish(TestOutcome(ok: true, message: Wording.overOpenConnection(t), stage: .done,
                                           reason: nil, lines: run.lines, reused: true))
                    } else if Self.connectionUnused(run.lines) {
                        finish(nil)
                    } else {
                        let reason = FailureClassifier.classify(lines: run.lines, authenticated: true, exitCode: code)
                        finish(TestOutcome(ok: false, message: Wording.problem(reason, tunnel: t), stage: .ssh,
                                           reason: reason, lines: run.lines, reused: true))
                    }
                } })
            queue.asyncAfter(deadline: .now() + timeout) {
                if !run.done {
                    child.kill()
                    finish(TestOutcome(ok: false, message: "The server did not answer within \(Int(timeout)) s.",
                                       stage: .timeout, reason: nil, lines: run.lines, reused: true))
                }
            }
        } catch {
            finish(nil)
        }
    }

    /// More than any answer has: a server that never stops talking doesn't
    /// fill the memory here.
    static let mostLines = 5_000

    /// ssh's words when the shared connection was not there and
    /// ProxyCommand=false stopped it before anything reached the server.
    static func connectionUnused(_ lines: [String]) -> Bool {
        lines.contains { l in
            l.contains("kex_exchange_identification") || l.contains("UNKNOWN port 65535")
                || l.contains("Control socket connect") || l.contains("mux_client")
        }
    }

    /// One login, within the login limit.
    private func login(_ t: Tunnel, command: String?, timeout: TimeInterval,
                       completion: @escaping (TestOutcome) -> Void) {
        do {
            guard let t = routed(t)?.tunnel else {
                completion(TestOutcome(ok: false, message: Wording.noWay(ServerKey(host: t.host, port: t.port)), stage: .preflight, reason: nil, lines: []))
                return
            }
            if let m = preflight.check(t) {
                completion(TestOutcome(ok: false, message: m, stage: .preflight, reason: nil, lines: []))
                return
            }
            let servers = t.servers
            let at = now()
            let next = limiter.nextAllowed(servers, now: at)
            if next > at {
                completion(TestOutcome(ok: false, message: "Not testing now: " + Wording.loginLimitWait(next, now: at, servers: servers, limit: limiter.limit(for: servers, now: at)),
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
                    path: builder.sshPath, arguments: builder.arguments(for: t, mode: command.map { .run($0) } ?? .test),
                    onLine: { l in q.async {
                        run.lines.append(l)
                        if FailureClassifier.isAuthenticatedLine(l) { run.authenticated = true }
                    } },
                    onExit: { [weak self] code in q.async {
                        guard let self else { return }
                        if code == 0 {
                            finish(true, "Logged in to \(t.host) as \(t.user) with \(t.keyDescription).", nil, .done)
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
                finish(false, Wording.cannotStartSSH(builder.sshPath, error), nil, .ssh)
            }
        }
    }

    /// "What's on this server?": one login, within the login limit, that
    /// lists the server's listening ports. The listing is nil when the
    /// login failed; the outcome says why.
    public func serverPorts(_ t: Tunnel, timeout: TimeInterval = 30,
                            completion: @escaping (TestOutcome, ServerPorts.Listing?) -> Void) {
        test(t, command: ServerPorts.command, timeout: timeout) { o in
            completion(o, o.ok ? ServerPorts.parse(o.lines) : nil)
        }
    }

    /// The server check for sharing: one login, within the login limit.
    public func shareCheck(_ t: Tunnel, timeout: TimeInterval = 30,
                           completion: @escaping (TestOutcome, Share.Check?) -> Void) {
        test(t, command: Share.checkCommand, timeout: timeout) { o in
            completion(o, o.ok ? Share.parseCheck(o.lines) : nil)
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
            return (recent.count, limiter.limit(for: server), recent.first.map { $0.addingTimeInterval(policy.loginWindow) })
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

    /// Counts the one login that a pairing makes. Returns why it has to wait,
    /// or nil when it may go ahead.
    public func pairingLogin(to s: ServerKey) -> String? {
        reserveConnection(to: [s]).map { "Not connecting now: " + Wording.loginLimitWait($0, now: now(), servers: [s], limit: loginLimit(for: s)) }
    }

    // MARK: Rules (on the queue)

    private func start(_ r: Runner) {
        cancelTimer(r)
        guard !shutDown else { return }
        if r.tunnel.paused { stopRelay(r); stopGate(r); set(r, .paused); return }
        // It was only kept for what went over it.
        if r.tunnel.isLeaving { stopChild(r); set(r, .paused); return }
        if let rule = r.tunnel.networkRule, !rule.allows(networkName) {
            // Held on this network: nothing listens, nothing logs in.
            stopChild(r)
            stopRelay(r)
            stopGate(r)
            r.lastProblem = nil
            if r.state != .standby(.network) { event(r, .paused, Wording.heldByNetwork(rule, current: networkName)) }
            set(r, .standby(.network))
            return
        }
        if r.tunnel.onDemand != nil {
            if r.relay == nil {
                let relay = DemandRelay(now: now)
                relay.onConnection = { [weak self, weak r, q = queue] in
                    q.async { if let r { self?.demand(r) } }
                }
                do {
                    try relay.listen(on: r.tunnel.demandForwards.map(\.listenPort))
                } catch {
                    let p = (error as? DemandRelayError).map { if case .portTaken(let p) = $0 { return p }; return 0 } ?? 0
                    retry(r, problem: Wording.localPortBusy(p, owner: PortOwner.lookup(p), suggestion: nil))
                    return
                }
                r.relay = relay
            }
            if !r.demanded {
                r.lastProblem = nil
                set(r, .standby(.onDemand))
                return
            }
        } else {
            stopRelay(r)
        }
        if r.tunnel.isShare, let f = r.tunnel.forwards.first(where: { $0.kind == .remote }) {
            if r.gate == nil {
                let g = ShareGate(password: r.tunnel.sharePassword, targetPort: f.targetPort, now: now)
                do { try g.start() } catch { fail(r, "\(error)"); return }
                g.inspector.paused = r.tunnel.shareInspect == false
                r.gate = g
            }
        } else {
            stopGate(r)
        }
        guard online && !sleeping else { set(r, .offline); return }
        guard let go = routed(r.tunnel, tried: r.tried) else {
            r.way = nil
            r.lastProblem = Wording.noWay(ServerKey(host: r.tunnel.host, port: r.tunnel.port))
            if r.state != .standby(.network) { event(r, .paused, r.lastProblem) }
            set(r, .standby(.network))
            return
        }
        r.way = go.way
        r.going = go.tunnel
        if go.tunnel.passwordLogin != nil {
            guard r.tunnel.isMonitor, r.tunnel.forwards.isEmpty, r.tunnel.receiver == nil, r.tunnel.shareRelay == nil, r.tunnel.agent == nil else {
                fail(r, "Tunnels never use a password.")
                return
            }
            // The addresses it goes to now: another way there keeps its server.
            guard ([ServerKey(host: go.tunnel.host, port: go.tunnel.port)] + go.tunnel.servers).allSatisfy(\.isPrivate) else {
                r.lastProblem = Wording.passwordOnlyPrivate
                set(r, .standby(.network))
                return
            }
        }
        if let m = go.tunnel.passwordLogin == nil ? preflight.check(go.tunnel) : jumpPreflight(go.tunnel) {
            // Nothing was sent to the server.
            fail(r, m)
            return
        }
        let servers = go.tunnel.servers
        let t0 = now()
        // One after the other: those that wake at the same time wait again.
        if r.tunnel.isMonitor, nextMonitor > t0 {
            set(r, .waiting(until: nextMonitor, reason: .retry))
            schedule(r, at: nextMonitor)
            return
        }
        let next = limiter.nextAllowed(servers, now: t0, keeping: r.tunnel.isMonitor ? policy.monitorLeaves : 0)
        if next > t0 {
            let limit = limiter.limit(for: servers, now: t0), used = servers.map { limiter.count(for: $0, now: t0) }.max() ?? 0
            r.lastProblem = r.tunnel.isMonitor && used < limit ? Wording.monitorWait(next, now: t0, used: used, limit: limit)
                : Wording.loginLimitWait(next, now: t0, servers: servers, limit: limit)
            event(r, .waiting, r.lastProblem)
            set(r, .waiting(until: next, reason: .loginLimit))
            schedule(r, at: next)
            return
        }
        if r.tunnel.isMonitor { nextMonitor = t0.addingTimeInterval(policy.monitorApart) }
        limiter.record(servers, at: t0)
        r.attemptAt = t0
        r.loginsSinceDown += 1
        r.gen += 1
        let gen = r.gen
        r.launchLines = []
        r.authenticated = false
        r.relayURL = nil
        r.changing = false
        r.carried = r.tunnel.forwards.filter { $0.kind != .remote }
        event(r, .started, nil)
        var launched = go.tunnel
        if let relay = r.relay {
            // ssh forwards from inner ports; the relay holds the real ones.
            var maps: [DemandRelay.Mapping] = []
            for i in launched.forwards.indices where launched.forwards[i].kind != .remote {
                guard let inner = DemandRelay.freeInnerPort() else { continue }
                maps.append(.init(listenPort: launched.forwards[i].listenPort, innerPort: inner))
                launched.forwards[i].listenPort = inner
            }
            relay.setInner(maps)
        }
        if let g = r.gate, let i = launched.forwards.firstIndex(where: { $0.kind == .remote }) {
            // Visitors reach the gate (password, inspector), and only it
            // reaches the port.
            launched.forwards[i].targetHost = "127.0.0.1"
            launched.forwards[i].targetPort = g.port
        }
        if let cp = builder.controlPath(for: launched) {
            // A socket left by an ssh that was killed would stop this one
            // from sharing its connection.
            var st = stat()
            if lstat(cp, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK { unlink(cp) }
        }
        do {
            r.child = try launcher.launch(
                path: builder.sshPath, arguments: builder.arguments(for: launched), environment: launched.passwordLogin?.environment ?? [:],
                onLine: { [weak self, q = queue] line in q.async { self?.gotLine(r, gen, line) } },
                onExit: { [weak self, q = queue] code in q.async { self?.exited(r, gen, code) } })
        } catch {
            limiter.refund(servers, at: t0)
            fail(r, Wording.cannotStartSSH(builder.sshPath, error))
            return
        }
        writePIDs()
        set(r, .connecting)
        if launched.passwordLogin != nil {
            // Never taken for up without a word of it: that would hide a refusal.
            queue.asyncAfter(deadline: .now() + policy.passwordGrace) { [weak self] in
                guard let self, r.gen == gen, let c = r.child, !r.authenticated else { return }
                c.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + self.policy.killGrace) { if c.isRunning { c.kill() } }
            }
            return
        }
        queue.asyncAfter(deadline: .now() + policy.upGrace) { [weak self] in
            guard let self, r.gen == gen, r.child != nil, !r.authenticated else { return }
            self.markUp(r)
        }
    }

    private func gotLine(_ r: Runner, _ gen: Int, _ line: String) {
        guard gen == r.gen else { return }
        // Not for the log: a part of the setup, that only Connect reads.
        if r.tunnel.receiver != nil, line.hasPrefix(ConnectorMessage.setupStart) { onReceiverLine?(r.tunnel.id, line); return }
        let stamp = Self.timeFormatter.string(from: now())
        r.log.append("\(stamp) \(line)")
        r.launchLines.append(line)
        if r.launchLines.count > 200 { r.launchLines.removeFirst() }
        if r.tunnel.receiver != nil, line.hasPrefix("{") { onReceiverLine?(r.tunnel.id, line) }
        // The relay may hand out a new address during the session; the
        // newest one wins.
        if let url = ShareRelay.named(r.tunnel.shareRelay)?.url(in: line), url != r.relayURL {
            r.relayURL = url
            if !r.authenticated { markUp(r) }
            // Told once when it starts. After that a new address takes the
            // place of the old one, and the same one is no news.
            if url != r.announced {
                onNotice?(r.announced == nil ? .shared(r.tunnel, at: url) : .moved(r.tunnel, to: url))
                r.announced = url
            }
            changed(r)
            return
        }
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
        r.pauseSince = nil
        r.slept = false
        r.failures.reset()
        r.lastProblem = nil
        if !r.tunnel.isMonitor, let down = r.downSince, t.timeIntervalSince(down) >= policy.longDown {
            onNotice?(Notice(tunnelID: r.tunnel.id, title: "\(r.tunnel.name) is back up",
                             body: "It was down for \(Wording.duration(t.timeIntervalSince(down)))."))
        }
        let down = r.downSince
        r.downSince = nil
        event(r, r.everUp ? .reconnected : .connected, r.way.map { Wording.wayBack($0, after: r.everUp ? down.map(t.timeIntervalSince) : nil, logins: max(1, r.loginsSinceDown)) }, whole: r.way != nil)
        r.tried = []
        r.loginsSinceDown = 0
        if let w = r.way { onWayWorked?(w.id, t) }
        r.everUp = true
        set(r, .up(since: t))
        startWatch(r)
    }

    // MARK: Port watch (on the queue)

    /// Starts listing the server's ports over this connection. A new
    /// connection starts a new baseline.
    private func startWatch(_ r: Runner) {
        // A receiver runs no commands: asking would only be refused.
        guard r.tunnel.receiver == nil, !r.tunnel.isMonitor else { return }
        r.watchGen += 1
        r.watch = PortWatch()
        let g = r.watchGen
        queue.asyncAfter(deadline: .now() + policy.portWatchFirst) { [weak self] in self?.watchTick(r, g) }
    }

    private func stopWatch(_ r: Runner) { r.watchGen += 1 }

    private func watchTick(_ r: Runner, _ g: Int) {
        guard g == r.watchGen, watchOn, !shutDown, r.state.isUp || r.held else { return }
        let again = { [weak self] in
            guard let self else { return }
            self.queue.asyncAfter(deadline: .now() + self.policy.portWatchEvery) { [weak self] in self?.watchTick(r, g) }
        }
        // Only over the open connection: the watch never logs in.
        guard let t = openConnection(for: r.tunnel) else { again(); return }
        overConnection(t, command: ServerPorts.command, timeout: 20) { [weak self] o in
            guard let self, g == r.watchGen else { return }
            if let o, o.ok {
                let l = ServerPorts.parse(o.lines)
                let before = r.watch.fresh
                r.watch.update(l, tunnel: r.tunnel, now: self.now())
                if r.watch.fresh != before { self.changed(r) }
                self.onPortsSeen?(r.tunnel.id, l)
            }
            again()
        }
    }

    private func exited(_ r: Runner, _ gen: Int, _ code: Int32) {
        guard gen == r.gen else { return }
        stopWatch(r)
        r.held = false
        r.child = nil
        r.relayURL = nil
        r.relay?.dropConnections()
        writePIDs()
        let t = now()
        let wasUpSince = r.upSince
        r.upSince = nil
        let reason = FailureClassifier.classify(lines: r.launchLines, authenticated: r.authenticated, exitCode: code)
        let going = r.going ?? r.tunnel
        if !reason.reachedLogin && going.jump == nil, let at = r.attemptAt {
            // ssh never reached the login, so the server saw no attempt.
            limiter.refund(going.servers, at: at)
            r.loginsSinceDown = max(0, r.loginsSinceDown - 1)
        }
        if let up = wasUpSince {
            if t.timeIntervalSince(up) >= policy.stableAfter { r.retries = 0 }
            r.downSince = r.downSince ?? t
            r.loginsSinceDown = 0
            event(r, .dropped, Wording.problem(reason, tunnel: r.tunnel))
        }

        if r.tunnel.isLeaving { cancelTimer(r); set(r, .paused); return }

        if r.tunnel.passwordLogin != nil, let why = PasswordLogin.stop(r.launchLines, reason, authenticated: r.authenticated) {
            event(r, .refused, nil)
            fail(r, why.title + ". " + why.text)
            onPasswordStop?(r.tunnel.id, why)
            return
        }

        switch reason {
        case .noEncryption:
            fail(r, Wording.problem(reason, tunnel: r.tunnel))
        case .hostKeyChanged, .hostKeyUnknown:
            // Another server answered there: that is no reason to try the
            // next way, it is one to stop.
            if let w = r.way, let s = r.going?.wayOf, ServerKey(host: w.host, port: w.port) != s {
                fail(r, Wording.wayOtherIdentity(w, s))
                return
            }
            fail(r, Wording.problem(reason, tunnel: r.tunnel))
        case .loginRefused:
            if r.failures.record(at: t) {
                event(r, .refused, nil)
                fail(r, r.tunnel.receiver == nil ? Wording.refusedStop : Wording.macRefusedKey)
            } else {
                event(r, .refused, nil)
                retry(r, problem: r.tunnel.receiver != nil ? Wording.macRefusedKey : Wording.refusedOnce(retryIn: policy.backoff.delay(forRetry: r.retries)))
            }
        default:
            if nextWay(r, reason, wasUp: wasUpSince != nil) { return }
            retry(r, problem: Wording.problem(reason, tunnel: r.tunnel))
        }
    }

    /// This way led nowhere: the next one that fits, after a moment. Only when
    /// nothing answered, or a jump host on the way broke. A server that said no,
    /// or hung up, is not asked again through another door.
    private func nextWay(_ r: Runner, _ reason: ExitReason, wasUp: Bool) -> Bool {
        guard !wasUp, !r.authenticated, let w = r.way, online, !sleeping, let all = ways.first(where: { $0.isFor(r.tunnel) }) else { return false }
        switch reason {
        case .unreachable: break
        case .other where !w.jumps.isEmpty: break
        default: return false
        }
        r.tried.insert(w.id)
        guard all.ways.contains(where: { !r.tried.contains($0.id) && $0.fits(wifi: networkName, vpnOn: vpnOn) }) else {
            // All of them: from the first again, after the usual wait.
            r.tried = []
            return false
        }
        let at = now().addingTimeInterval(policy.wayPause)
        r.lastProblem = Wording.problem(reason, tunnel: r.tunnel)
        set(r, .waiting(until: at, reason: .retry))
        schedule(r, at: at)
        return true
    }

    private func retry(_ r: Runner, problem: String) {
        r.lastProblem = problem
        guard online && !sleeping else { set(r, .offline); return }
        let t = now()
        var wait = policy.backoff.delay(forRetry: r.retries)
        if r.tunnel.receiver != nil { wait *= 1 + Double.random(in: 0...policy.receiverJitter) }
        r.retries += 1
        let byBackoff = t.addingTimeInterval(wait)
        let byLimit = limiter.nextAllowed((r.going ?? r.tunnel).servers, now: byBackoff)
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
        // The Servers page says it.
        if !r.tunnel.isMonitor { onNotice?(Notice(tunnelID: r.tunnel.id, title: "\(r.tunnel.name) stopped", body: message)) }
    }

    private func pauseRunner(_ r: Runner) {
        cancelTimer(r)
        stopChild(r)
        stopRelay(r)
        stopGate(r)
        r.announced = nil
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
            case .up where !online && !Self.staysHere(r.going ?? r.tunnel):
                r.held = true
                r.askGen += 1
                r.pauseSince = r.pauseSince ?? now()
                set(r, .offline)
            case .offline where ready && r.held && r.child != nil && r.upSince != nil:
                r.held = false
                set(r, .up(since: r.upSince!))
                checkHeld(r)
            case .offline where ready, .waiting(_, .retry) where ready:
                // Back on the network: try at once (the login limit still applies).
                r.retries = 0
                start(r)
            default:
                break
            }
        }
    }

    /// A server on this computer itself needs no network.
    private static func staysHere(_ t: Tunnel) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains((t.jumpChain.first?.host ?? t.host).lowercased())
    }

    /// The network is back: ask over the kept connection whether it still
    /// works. One that is dead would look up until ssh gives up, 90 seconds
    /// later. Asking is no login.
    private func checkHeld(_ r: Runner) {
        guard r.tunnel.receiver == nil, let t = openConnection(for: r.tunnel) else { return }
        r.askGen += 1
        let gen = r.gen, ask = r.askGen
        overConnection(t, command: "true", timeout: policy.heldCheck) { [weak self] o in
            guard let self, r.gen == gen, r.askGen == ask, r.state.isUp, let o else { return }
            if o.ok {
                // Its time up goes on, so say why there was a break in between.
                if let since = r.pauseSince, self.now().timeIntervalSince(since) >= self.policy.pauseWorthSaying {
                    self.event(r, .resumed, Wording.sameConnection(after: self.now().timeIntervalSince(since), slept: r.slept), whole: true)
                    self.changed(r)
                }
                r.pauseSince = nil
                r.slept = false
                return
            }
            guard o.stage == .timeout else { return }
            r.downSince = r.downSince ?? self.now()
            r.loginsSinceDown = 0
            self.event(r, .dropped, Wording.lostInBreak, whole: true)
            self.stopChild(r)
            r.tried = []
            r.retries = 0
            self.start(r)
        }
    }

    // MARK: On demand

    /// A connection arrived at an on-demand tunnel's port.
    private func demand(_ r: Runner) {
        guard !shutDown, runners[r.tunnel.id] === r, r.tunnel.onDemand != nil, !r.tunnel.paused, !r.demanded else { return }
        r.demanded = true
        r.retries = 0
        r.failures.reset()
        scheduleIdleCheck(r)
        start(r)
    }

    private func scheduleIdleCheck(_ r: Runner) {
        r.idleGen += 1
        let g = r.idleGen
        queue.asyncAfter(deadline: .now() + policy.idleCheckEvery) { [weak self] in
            guard let self, r.idleGen == g, r.demanded, self.runners[r.tunnel.id] === r else { return }
            self.checkIdle(r)
        }
    }

    private func checkIdle(_ r: Runner) {
        guard let d = r.tunnel.onDemand, let relay = r.relay else { return }
        let limit = Double(d.idleMinutes) * policy.idleMinute
        if relay.openConnections == 0 && now().timeIntervalSince(relay.lastUsed) >= limit {
            // Unused: let ssh go, keep listening.
            r.demanded = false
            r.idleGen += 1
            cancelTimer(r)
            stopChild(r)
            r.upSince = nil
            r.downSince = nil
            r.lastProblem = nil
            event(r, .paused, "Not used for \(d.idleMinutes) min. It connects again when something uses it.")
            set(r, .standby(.onDemand))
        } else {
            scheduleIdleCheck(r)
        }
    }

    private func stopGate(_ r: Runner) {
        guard let g = r.gate else { return }
        r.gate = nil
        g.stop()
    }

    private func stopRelay(_ r: Runner) {
        r.demanded = false
        r.idleGen += 1
        guard let relay = r.relay else { return }
        r.relay = nil
        relay.stop()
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
        stopWatch(r)
        r.relayURL = nil
        r.held = false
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

    private func event(_ r: Runner, _ k: EventKind, _ detail: String?, whole: Bool = false) {
        r.events.append(TunnelEvent(date: now(), kind: k, detail: detail, whole: whole ? true : nil))
    }

    private func writePIDs() {
        guard let f = pidFile else { return }
        let pids = runners.values.compactMap { $0.child?.pid }
        try? AppPaths.writePrivate(Data((pids.map(String.init).joined(separator: "\n") + "\n").utf8), to: f)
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
        guard let r = Spawn.run("/bin/ps", ["-o", "comm=", "-p", String(pid)]) else { return nil }
        let s = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : (s as NSString).lastPathComponent
    }
}
