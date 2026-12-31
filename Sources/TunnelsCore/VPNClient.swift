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
        init() {}
    }

    struct Service: Codable, Equatable {
        var id: String, host: String, port: Int, local: Int
    }

    /// Called on the client's queue.
    var onChange: (() -> Void)?

    private let programs: Programs
    private let timing: Timing
    private let queue = DispatchQueue(label: "tunnels.vpn")
    private let queueKey = DispatchSpecificKey<Bool>()
    private var profile: Secret?
    private var services: [Service] = []
    private var process: PipedChild?
    private var ending: [PipedChild] = []
    private var gen = 0, retries = 0
    private var upSince: Date?
    private var current = State.off
    private var found: [String: String] = [:]
    private var said: [String] = []

    init(programs: Programs, timing: Timing = Timing()) {
        self.programs = programs
        self.timing = timing
        queue.setSpecific(key: queueKey, value: true)
    }

    deinit { process?.closeInput() }

    private func sync<T>(_ body: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) == true { return body() }
        return queue.sync(execute: body)
    }

    var state: State { sync { current } }
    /// What is known of each service: answers, refused, no-answer…
    var answers: [String: String] { sync { found } }
    var log: [String] { sync { said } }
    var pid: Int32? { sync { process?.pid } }

    func start(_ profile: Secret, services: [Service]) {
        sync {
            self.profile = profile
            self.services = services
            retries = 0
            said = []
            launch()
        }
    }

    func set(_ services: [Service]) {
        sync {
            guard services != self.services else { return }
            self.services = services
            let ids = Set(services.map(\.id))
            found = found.filter { ids.contains($0.key) }
            if let p = process, !p.send(Self.line(["services": services])) { p.kill() }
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
            end()
            set(.off)
            return ending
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
    }

    private struct Event: Decodable {
        var event: String
        var state: String?, exchange: String?, id: String?, reason: String?, line: String?
    }

    private static func line<T: Encodable>(_ v: T) -> Data { ((try? JSONEncoder().encode(v)) ?? Data()) + Data([0x0A]) }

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
            let begin = Start(start: .init(openvpn: programs.openvpn, profile: String(decoding: profile.bytes, as: UTF8.self)), services: services)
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
                set(.up(since: Date(), exchange: SafeText.line(e.exchange ?? "", limit: 60)))
            case "reconnecting"?:
                found = [:]
                set(.connecting)
            default: break
            }
        case "service":
            guard let id = e.id, services.contains(where: { $0.id == id }), found[id] != e.state else { return }
            found[id] = e.state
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
    }

    private func set(_ s: State) {
        guard s != current else { return }
        current = s
        onChange?()
    }
}
