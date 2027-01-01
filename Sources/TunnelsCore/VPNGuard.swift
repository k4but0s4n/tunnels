import Foundation

/// A network that this computer is on, known by the hardware address of its
/// router: many have the same addresses.
public struct VPNPlace: Codable, Equatable, Hashable, Sendable {
    public var network: String
    public var router: String?
    public init(network: String, router: String? = nil) { (self.network, self.router) = (network, router) }
}

/// What a network here wants for itself: the way to these addresses, or that
/// they are on it. `why`: route or local.
public struct VPNClaim: Codable, Equatable, Hashable, Sendable {
    public var network: String, why: String
}

/// Runs `tunnels-network guard`, which keeps traffic from leaving outside a
/// tunnel. It is a program beside the connection's own, so that the block
/// stays while that one starts again. Used on its client's queue only.
final class VPNGuard {
    /// All that is wanted, each time.
    struct Wanted: Encodable, Equatable {
        struct Remote: Encodable, Equatable { var host: String, port: Int, tcp: Bool }
        var socket: String
        var full: Bool, near: Bool
        var networks: [String]
        var remotes: [Remote]
        var server: String?
        var home: [VPNPlace], away: [VPNPlace]
        var up: Bool, dns: Bool, off: Bool
    }

    /// What it says of the networks here.
    struct Seen: Equatable {
        /// on, off or failed
        var state: String
        var claims: [VPNClaim] = []
        var asks: [VPNPlace] = [], away: [VPNPlace] = []
    }

    private struct Event: Decodable {
        var event: String
        var state: String?
        var claims: [VPNClaim]?, asks: [VPNPlace]?, away: [VPNPlace]?
        var hosts: [String: [String]]?
    }

    var onChange: (() -> Void)?
    /// The VPN server was found at other addresses.
    var onHosts: (() -> Void)?
    private(set) var seen: Seen?
    /// When it was first said that a network here wants something.
    private(set) var claimed: Date?
    private(set) var hosts: [String: [String]] = [:]

    private let program: String, queue: DispatchQueue
    private var wanted: Wanted?
    private var process: PipedChild?
    private var ending: [PipedChild] = []
    private var gen = 0

    init(program: String, queue: DispatchQueue) {
        self.program = program
        self.queue = queue
    }
    deinit { process?.closeInput() }

    var running: [PipedChild] { ending.filter(\.isRunning) }

    /// Nil ends it, and nothing is blocked any more.
    func want(_ w: Wanted?) {
        guard w != wanted else { return }
        wanted = w
        guard let w else {
            gen += 1
            (seen, claimed, hosts) = (nil, nil, [:])
            ending.removeAll { !$0.isRunning }
            guard let p = process else { return }
            process = nil
            ending.append(p)
            p.closeInput()
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { p.kill() }
            return
        }
        if process == nil { start() } else { send(w) }
    }

    private func send(_ w: Wanted) {
        guard let p = process, let d = try? JSONEncoder().encode(w) else { return }
        if !p.send(d + Data([0x0A])) { p.kill() }
    }

    private func start() {
        gen += 1
        let g = gen
        guard let w = wanted else { return }
        do {
            guard Receiver.isOurs(program) else { throw POSIXError(.ENOENT) }
            process = try PipedChild.start(program, arguments: ["guard"], maxLine: 64 * 1024, onLine: { [weak self] l in
                self?.queue.async { if let self, g == self.gen { self.got(l) } }
            }, onExit: { [weak self] in
                self?.queue.async { if let self, g == self.gen { self.lost() } }
            })
            send(w)
        } catch { lost() }
    }

    /// It ended by itself, and the block with it. It has to come back.
    private func lost() {
        process = nil
        gen += 1
        let g = gen
        say(Seen(state: "failed"))
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in if let self, g == self.gen { self.start() } }
    }

    private func got(_ line: Data?) {
        guard let line, let e = try? JSONDecoder().decode(Event.self, from: line) else {
            process?.kill()
            return
        }
        switch e.event {
        case "hosts":
            var all: [String: [String]] = [:]
            for (h, a) in (e.hosts ?? [:]).prefix(32) { all[h] = a.prefix(16).map { SafeText.line($0, limit: 20) } }
            guard all != hosts else { return }
            hosts = all
            onHosts?()
        case "guard":
            func places(_ a: [VPNPlace]?) -> [VPNPlace] {
                (a ?? []).prefix(16).map { .init(network: SafeText.line($0.network, limit: 20), router: $0.router.map { SafeText.line($0, limit: 20) }) }
            }
            say(Seen(state: SafeText.line(e.state ?? "failed", limit: 10),
                     claims: (e.claims ?? []).prefix(32).map { .init(network: SafeText.line($0.network, limit: 20), why: SafeText.line($0.why, limit: 10)) },
                     asks: places(e.asks), away: places(e.away)))
        default: break
        }
    }

    private func say(_ s: Seen) {
        guard s != seen else { return }
        if s.claims.isEmpty { claimed = nil } else if seen?.claims.isEmpty != false { claimed = Date() }
        seen = s
        onChange?()
    }
}
