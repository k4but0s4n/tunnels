import Foundation
import TunnelsCore

/// The window's line to tunnelsd. The service owns every tunnel and counts
/// every login; the window shows what it says and asks it to do things.
final class Service {
    static let shared = Service()

    private(set) var running = false
    private(set) var tried = false
    private(set) var list: [TunnelSummary] = []
    /// The tunnels in full, from the file the service saves before it tells.
    private(set) var tunnels: [Tunnel] = []
    private(set) var update: String?
    private(set) var agents = AgentGate.State()
    private(set) var history = UptimeLog()
    var onChange: [() -> Void] = []

    /// Follows the service, also when it is started or updated later.
    func start() {
        let t = Thread { [self] in
            while true {
                try? ControlClient().watch { r in
                    let full = TunnelStore().load().tunnels
                    onMain { [self] in took(r, full) }
                    return true
                }
                onMain { [self] in gone() }
                Thread.sleep(forTimeInterval: 1)
            }
        }
        t.name = "tunnels.watch"
        t.start()
        readHistory()
        every(30) { [self] in readHistory(); return true }
    }

    private func readHistory() { background({ UptimeLog.load() }) { [self] h in history = h } }

    private func took(_ r: ControlResponse, _ full: [Tunnel]) {
        running = true
        tried = true
        list = r.tunnels ?? []
        tunnels = full
        update = r.update
        agents = r.agents ?? AgentGate.State()
        tell()
    }

    private func gone() {
        guard running || !tried else { return }
        running = false
        agents = AgentGate.State()
        tried = true
        tell()
    }

    private func tell() { onChange.forEach { $0() } }

    /// One request, answered on the main thread. Nil when the service isn't
    /// there. `wait`: for a login to a server, longer than the usual answer.
    func ask(_ r: ControlRequest, wait: Bool = false, _ then: @escaping (ControlResponse?) -> Void = { _ in }) {
        background({ try? ControlClient().send(r, timeout: wait ? 50 : 5) }, then: then)
    }

    /// Does it, and says how it went.
    func run(_ command: String, _ name: String? = nil, quiet: Bool = false) {
        ask(ControlRequest(command: command, name: name)) { r in
            if !quiet || r?.ok != true { MainWindow.shared.toast(r?.message ?? Self.notRunning) }
        }
    }

    /// Pauses or resumes every tunnel but the shares, one after another.
    func all(_ command: String) {
        let ids = plain.filter { $0.paused == (command == "resume") }.map(\.id.uuidString)
        guard !ids.isEmpty else { return MainWindow.shared.toast(command == "pause" ? "No tunnel is running" : "No tunnel is paused") }
        background({ ids.filter { (try? ControlClient().send(ControlRequest(command: command, name: $0)))?.ok == true }.count }) { n in
            MainWindow.shared.toast("\(command == "pause" ? "Paused" : "Resumed") \(n) tunnel\(n == 1 ? "" : "s")")
        }
    }

    static let notRunning = "The background service isn't running."

    func startService() {
        background({
            guard let s = Spawn.which("systemctl") else { return false }
            return Spawn.run(s, ["--user", "enable", "--now", "tunnels"])?.status == 0
        }) { ok in
            if !ok { MainWindow.shared.toast("It didn't start. In a terminal, run: systemctl --user status tunnels") }
        }
    }

    // MARK: Words and looks

    func summary(_ id: UUID?) -> TunnelSummary? { id.flatMap { i in list.first { $0.id == i } } }
    func tunnel(_ id: UUID?) -> Tunnel? { id.flatMap { i in tunnels.first { $0.id == i } } }
    /// Those that aren't shares: Shared links lists those.
    var plain: [TunnelSummary] { list.filter { $0.share != true } }
    var shares: [TunnelSummary] { list.filter { $0.share == true } }
    var liveLine: String { let n = shares.filter { $0.state == "up" }.count; return n == 0 ? "" : "\(n) live" }
    var upLine: String {
        let l = plain
        return l.isEmpty ? "" : "\(l.filter { $0.state == "up" }.count) of \(l.count) up"
    }
}

/// How a tunnel's state looks: always a shape and words, never colour alone.
struct StateLook: Equatable {
    var glyph: Glyph
    var tone: String
    var words: String

    init(_ s: TunnelSummary, now: Date = Date()) {
        switch s.state {
        case "up":
            let up = s.upSince.map { Wording.duration(max(0, now.timeIntervalSince1970 - $0)) }
            (glyph, tone, words) = (.check, "ok", up.map { "Up \($0)" } ?? "Up")
        case "waiting":
            let left = Wording.duration(max(0, (s.retryAt ?? 0) - now.timeIntervalSince1970))
            (glyph, tone, words) = s.waitReason == "loginLimit" ? (.clock, "warn", "Waiting \(left), login limit") : (.retry, "warn", "Reconnecting in \(left)")
        case "failed": (glyph, tone, words) = (.alert, "bad", "Stopped")
        case "paused": (glyph, tone, words) = (.pause, "off", "Paused")
        case "offline": (glyph, tone, words) = (.offline, "off", "Waiting for the network")
        case "standby": (glyph, tone, words) = (.clock, "off", s.status.replacingOccurrences(of: " · ", with: ", "))
        default: (glyph, tone, words) = (.retry, "warn", "Connecting…")
        }
        if s.state == "up", let v = s.service, v.lowercased().contains("not") { (glyph, tone, words) = (.warning, "warn", Wording.upNoAnswer) }
    }
    /// The class for its words: grey for what is off.
    var ink: String { tone == "off" ? "dim" : tone }
}
