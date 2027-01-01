import Foundation

/// One connection to a network behind an OpenVPN server: runs the
/// tunnels-network program (network/), which runs openvpn, and starts it again
/// with growing waits after the connection is lost. A login that the server
/// refuses is never tried again by itself. All state lives on one serial queue.
final class VPNClient {
    enum State: Equatable {
        case off
        case connecting
        case up(since: Date, exchange: String)
        /// Tries again at `until`.
        case waiting(until: Date, reason: String)
        /// Stays so until the person does something.
        case failed(reason: String)
    }

    struct Programs: Sendable {
        /// tunnels-network and openvpn.
        var network: String, openvpn: String
    }

    struct Timing {
        var waits = Backoff.standard
        var stableAfter: TimeInterval = 60
        /// openvpn itself gives up on a server that doesn't answer.
        var connectWithin: TimeInterval = 90
        var stopWithin: TimeInterval = 3
        var pause: TimeInterval = 300
        init() {}
    }

    struct Service: Codable, Equatable {
        var id: String, host: String, port: Int, local: Int
    }

    /// The whole network, as the person wants it.
    struct Device: Encodable, Equatable {
        struct Names: Encodable, Equatable {
            /// Empty: those that the VPN server names.
            var servers: [String], domains: [String]
        }
        /// Where tunnels-device answers.
        var socket: String
        var full: Bool?, near: Bool?, sent: Bool?
        var own: [String]?
        var dns: Names?
        static let off = Device(socket: "")
    }

    /// What must not leave outside the tunnel, as the person wants it.
    struct Shield: Equatable {
        var socket: String
        var full: Bool, near: Bool
        var own: [String]
        var remotes: [VPNGuard.Wanted.Remote]
        /// Names are asked there only in some domains.
        var someNames: Bool
        /// The person's answers on networks with the same addresses.
        var home: [VPNPlace] = [], away: [VPNPlace] = []
    }

    /// What came of reaching the whole network.
    struct Whole: Equatable {
        /// on or failed
        var state: String
        var networks: [String], left: [VPNNetworks.Left]
        /// Of the DNS that was wanted: on, none, here, only-tcp, no-answer or failed.
        var dns: String?
        var servers: [String] = []
        /// Left out beside them, because they don't answer.
        var silent: [String] = []
        /// Left out because they are on a network that this computer is on.
        var here: [String] = []
    }

    /// What the server said is there: its networks with the VPN's own last,
    /// and its name servers.
    struct Given: Equatable { var networks: [String], servers: [String] }

    /// Called on the client's queue.
    var onChange: (() -> Void)?

    /// Called on the client's queue when the server refuses the login.
    var onRefused: (() -> Void)?

    private let programs: Programs
    private let timing: Timing
    private let queue = DispatchQueue(label: "tunnels.vpn")
    private let queueKey = DispatchSpecificKey<Bool>()
    private var profile: Secret?
    private var services: [Service] = []
    /// When the whole network is wanted.
    private var device: Device?
    private var shield: Shield?
    private let guardian: VPNGuard
    /// The whole network was on, so that there is something to keep.
    private var begun = false
    private var paused: Date?
    /// What last went through a split tunnel, and where the server was.
    private var led: [String] = [], server: String?
    private var gave: Given?
    private var joined: Whole?
    private var process: PipedChild?
    private var ending: [PipedChild] = []
    private var gen = 0, retries = 0
    private var upSince: Date?
    private var current = State.off
    private var found: [String: String] = [:]
    private var said: [String] = []
    private var flow: (traffic: VPNNetworks.Traffic, at: Date)?
    private var flowed: VPNFlow?

    init(programs: Programs, timing: Timing = Timing()) {
        self.programs = programs
        self.timing = timing
        guardian = VPNGuard(program: programs.network, queue: queue)
        queue.setSpecific(key: queueKey, value: true)
        guardian.onChange = { [weak self] in self?.onChange?() }
        guardian.onHosts = { [weak self] in self?.retryNow() }
    }

    deinit { process?.closeInput() }

    private func sync<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) == true { return body() }
        return queue.sync(execute: body)
    }

    var state: State { sync { current } }
    /// What is known of each service: answers, refused, no-answer…
    var answers: [String: String] { sync { found } }
    /// Nil when it isn't wanted or not known yet.
    var whole: Whole? { sync { joined } }
    /// Nil before the first connection.
    var given: Given? { sync { gave } }
    /// What is kept from leaving, and until when that is paused. Nil while
    /// nothing is.
    var kept: (seen: VPNGuard.Seen?, claimed: Date?, paused: Date?)? { sync { begun ? (guardian.seen, guardian.claimed, paused) : nil } }
    var log: [String] { sync { said } }
    /// Nil until something went through it.
    var traffic: VPNNetworks.Traffic? { sync { flow?.traffic } }
    /// How fast that was, over time.
    var history: VPNFlow? { sync { flowed } }
    var pid: Int32? { sync { process?.pid } }

    func start(_ profile: Secret, services: [Service], device: Device? = nil, shield: Shield? = nil) {
        sync {
            self.profile = profile
            self.shield = shield
            self.device = device
            self.services = services
            retries = 0
            said = []
            launch()
        }
    }

    func set(_ services: [Service]) {
        sync {
            guard services != self.services else { return }
            // One that leads elsewhere now is asked again.
            let same = Set(services.filter(self.services.contains).map(\.id))
            found = found.filter { same.contains($0.key) }
            self.services = services
            if let p = process, !p.send(Self.line(["services": services])) { p.kill() }
        }
    }

    func setWhole(_ device: Device?, shield: Shield? = nil) {
        sync {
            self.shield = shield
            defer { protect() }
            guard device != self.device else { return }
            self.device = device
            joined = nil
            if let p = process, !p.send(Self.line(["whole": device ?? .off])) { p.kill() }
        }
    }

    /// Lets everything out for some minutes, so that the person can sign in to
    /// a Wi-Fi. False when nothing waits.
    func pause() -> Bool {
        sync {
            guard begun, shield?.full == true, !isIn else { return false }
            let end = Date().addingTimeInterval(timing.pause)
            paused = end
            protect()
            onChange?()
            retryNow()
            queue.asyncAfter(deadline: .now() + timing.pause) { [weak self] in
                guard let self, self.paused == end else { return }
                self.unpause()
            }
            return true
        }
    }
    func unpause() {
        sync {
            guard paused != nil else { return }
            paused = nil
            protect()
            onChange?()
        }
    }

    func check(_ s: Service) {
        sync { if case .up = current { _ = process?.send(Self.line(["check": s])) } }
    }

    /// The computer woke up or has a network again.
    func retryNow() {
        sync {
            guard case .waiting = current else { return }
            retries = 0
            launch()
        }
    }

    func stop(wait: Bool = false) {
        let gone: [PipedChild] = sync {
            profile = nil
            shield = nil
            end()
            set(.off)
            protect()
            return ending + guardian.running
        }
        guard wait else { return }
        let limit = Date().addingTimeInterval(timing.stopWithin + 1)
        while gone.contains(where: \.isRunning) && Date() < limit { usleep(10_000) }
    }

    // MARK: On the queue

    private struct Start: Encodable {
        struct Begin: Encodable { var openvpn: String, profile: String }
        var start: Begin
        var services: [Service]
        var whole: Device?
        /// Where the server is: while all else is blocked, openvpn can't ask.
        var hosts: [String: [String]]?
    }

    private struct Event: Decodable {
        var event: String
        var state: String?, exchange: String?, id: String?, reason: String?, line: String?
        var networks: [String]?, left: [VPNNetworks.Left]?
        var dns: String?, servers: [String]?, silent: [String]?, here: [String]?
        var down: UInt64?, up: UInt64?
        var server: String?
    }

    private static func line<T: Encodable>(_ v: T) -> Data { ((try? JSONEncoder().encode(v)) ?? Data()) + Data([0x0A]) }

    /// Addresses and networks, as they come from elsewhere.
    private static func short(_ a: [String]?) -> [String] { (a ?? []).prefix(64).map { SafeText.line($0, limit: 20) } }

    /// The tunnel is there, and the whole network goes through it.
    private var isIn: Bool {
        if case .up = current { return joined?.state == "on" }
        return false
    }

    /// Has the guard keep what has to be kept now. It begins once the whole
    /// network was on, and then stays until the person turns that off.
    private func protect() {
        guard let s = shield else {
            (begun, paused, led) = (false, nil, [])
            return guardian.want(nil)
        }
        if isIn {
            begun = true
            paused = nil
            if let j = joined { led = j.networks + j.left.filter { ["here", "taken"].contains($0.why) }.map(\.network) }
        }
        let networks = s.full ? (gave?.networks ?? []) + s.own : led
        guard begun, s.full || !networks.isEmpty else { return guardian.want(nil) }
        guardian.want(.init(socket: s.socket, full: s.full, near: s.near, networks: networks, remotes: s.remotes, server: server, home: s.home, away: s.away,
                            up: isIn, dns: joined?.dns == "on" && !s.someNames, off: paused != nil))
    }

    private func launch() {
        end()
        guard let profile else { return }
        let g = gen
        set(.connecting)
        // The last run may still hold the ports.
        if ending.contains(where: \.isRunning) {
            queue.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                guard let self, g == self.gen else { return }
                self.launch()
            }
            return
        }
        guard [programs.network, programs.openvpn].allSatisfy(Receiver.isOurs) else { return fail("missing") }
        do {
            let p = try PipedChild.start(programs.network, maxLine: 64 * 1024, onLine: { [weak self] line in
                self?.queue.async { self?.got(line, g) }
            }, onExit: { [weak self] in
                self?.queue.async { if let self, g == self.gen { self.retry("ended") } }
            })
            process = p
            let begin = Start(start: .init(openvpn: programs.openvpn, profile: String(decoding: profile.bytes, as: UTF8.self)), services: services, whole: device,
                              hosts: begun && paused == nil && shield?.full == true ? guardian.hosts : nil)
            if !p.send(Self.line(begin)) { p.kill() }
        } catch { return retry("ended") }
        queue.asyncAfter(deadline: .now() + timing.connectWithin) { [weak self] in
            guard let self, g == self.gen, self.current == .connecting, self.upSince == nil else { return }
            self.retry("unreachable")
        }
    }

    private func end() {
        gen += 1
        upSince = nil
        found = [:]
        joined = nil
        flow = nil
        flowed = nil
        ending.removeAll { !$0.isRunning }
        guard let p = process else { return }
        process = nil
        ending.append(p)
        p.closeInput()
        DispatchQueue.global().asyncAfter(deadline: .now() + timing.stopWithin) { p.kill() }
    }

    private func got(_ line: Data?, _ g: Int) {
        guard g == gen else { return }
        guard let line, let e = try? JSONDecoder().decode(Event.self, from: line) else { return fail("bad-message") }
        switch e.event {
        case "log":
            said.append(SafeText.line(e.line ?? "", limit: 400))
            if said.count > 300 { said.removeFirst(100) }
        case "state":
            switch e.state {
            case "up"?:
                upSince = Date()
                server = e.server.map { SafeText.line($0, limit: 20) }
                gave = Given(networks: Self.short(e.networks), servers: Self.short(e.servers))
                set(.up(since: Date(), exchange: SafeText.line(e.exchange ?? "", limit: 60)))
            case "reconnecting"?:
                found = [:]
                joined = nil
                set(.connecting)
            default: break
            }
        case "service":
            guard let id = e.id, services.contains(where: { $0.id == id }), found[id] != e.state else { return }
            found[id] = e.state
            onChange?()
        case "whole":
            guard device != nil, let state = e.state, state != "off" else { return }
            let new = Whole(state: state, networks: Self.short(e.networks),
                            left: (e.left ?? []).map { .init(network: SafeText.line($0.network, limit: 20), why: SafeText.line($0.why, limit: 20)) },
                            dns: e.dns.map { SafeText.line($0, limit: 20) }, servers: Self.short(e.servers), silent: Self.short(e.silent), here: Self.short(e.here))
            guard new != joined else { return }
            joined = new
            protect()
            onChange?()
        case "traffic":
            let now = Date()
            let t = VPNNetworks.Traffic(down: e.down ?? 0, up: e.up ?? 0)
            // It is silent while nothing moves, so this is of the last two seconds.
            flow = (t.after(flow?.traffic, seconds: min(now.timeIntervalSince(flow?.at ?? now), VPNFlow.pace)), now)
            if flowed == nil { flowed = VPNFlow(since: upSince ?? now) }
            flowed?.add(down: t.down, up: t.up, at: now)
            onChange?()
        case "failed":
            let r = e.reason ?? ""
            // These stay wrong, and trying a refused login again gets a
            // person locked out.
            if ["sign-in", "certificate", "settings", "program", "bad-message", "no-address"].contains(r) { fail(r) } else { retry(r) }
        default: break
        }
    }

    private func retry(_ reason: String) {
        if let up = upSince, Date().timeIntervalSince(up) >= timing.stableAfter { retries = 0 }
        end()
        let wait = timing.waits.delay(forRetry: retries), g = gen
        retries += 1
        set(.waiting(until: Date().addingTimeInterval(wait), reason: reason))
        queue.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, g == self.gen else { return }
            self.launch()
        }
    }

    private func fail(_ reason: String) {
        end()
        // A password that was refused is of no more use.
        profile = nil
        set(.failed(reason: reason))
        if reason == "sign-in" { onRefused?() }
    }

    // MARK: Who the server is

    /// Asks the server for its certificate and says that one's fingerprint.
    /// openvpn is given a profile that no server fits: it ends the connection
    /// when it sees the certificate, before any login is sent. Waits for it.
    static func look(_ profile: Secret, _ programs: Programs, within: TimeInterval = 25) -> Result<String, Ended> {
        guard [programs.network, programs.openvpn].allSatisfy(Receiver.isOurs) else { return .failure(Ended(reason: "missing")) }
        let lock = NSLock(), done = DispatchSemaphore(value: 0)
        var out: Result<String, Ended>?
        func end(_ r: Result<String, Ended>) {
            lock.lock(); defer { lock.unlock() }
            guard out == nil else { return }
            out = r
            done.signal()
        }
        let p: PipedChild
        do {
            p = try PipedChild.start(programs.network, maxLine: 64 * 1024, onLine: { line in
                guard let line, let e = try? JSONDecoder().decode(Event.self, from: line) else { return end(.failure(Ended(reason: "bad-message"))) }
                if e.event == "log", let l = e.line, let at = l.range(of: "got certificate fingerprint: ") {
                    let f = l[at.upperBound...].prefix { $0 != ")" }.uppercased()
                    if VPNServer.isFingerprint(f) { end(.success(f)) }
                } else if e.event == "failed" { end(.failure(Ended(reason: e.reason ?? ""))) }
            }, onExit: { end(.failure(Ended(reason: "ended"))) })
        } catch { return .failure(Ended(reason: "ended")) }
        if !p.send(Self.line(Start(start: .init(openvpn: programs.openvpn, profile: String(decoding: profile.bytes, as: UTF8.self)), services: []))) { p.kill() }
        if done.wait(timeout: .now() + within) == .timedOut { end(.failure(Ended(reason: "unreachable"))) }
        p.closeInput()
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { p.kill() }
        lock.lock(); defer { lock.unlock() }
        return out!
    }
    struct Ended: Error { let reason: String }

    private func set(_ s: State) {
        guard s != current else { return }
        current = s
        protect()
        onChange?()
    }
}
