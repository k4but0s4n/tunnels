import Foundation
import TunnelsCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The optional service check, as on the Mac: while a tunnel is up, soon
/// after it comes up and then every minute (every 20 s while the service is
/// down). It only connects to a port on this computer, so it never adds a
/// login at the server.
final class HealthChecker: @unchecked Sendable {
    enum Result: Equatable { case checking, ok, down(String) }

    var onChange: (() -> Void)?

    private let queue = DispatchQueue(label: "tunnelsd.health")
    private var results: [UUID: Result] = [:]
    private var lastRun: [UUID: Date] = [:]
    private var upSince: [UUID: Date] = [:]
    private var running: Set<UUID> = []
    private var answers: [UUID: Date] = [:]

    static let interval: TimeInterval = 60
    static let downInterval: TimeInterval = 20
    static let settle: TimeInterval = 2
    static let timeout = 10

    /// What the panel and `tunnels status` show, or nil (no check, or the
    /// tunnel is not up).
    func status(_ id: UUID) -> String? {
        queue.sync {
            switch results[id] {
            case .checking: return "Checking the service…"
            case .ok: return "Service answers"
            case .down(let m): return m
            case nil: return nil
            }
        }
    }

    /// When it answered last, since the tunnel came up.
    func answered(_ id: UUID) -> Date? { queue.sync { answers[id] } }

    func tick(_ tunnels: [Tunnel], state: @escaping (UUID) -> TunnelState) {
        queue.async { [self] in
            let now = Date()
            var changed = false
            let ids = Set(tunnels.map(\.id))
            for id in results.keys where !ids.contains(id) { results[id] = nil; changed = true }
            for t in tunnels {
                guard let check = t.healthCheck, case .up(let since) = state(t.id) else {
                    if results[t.id] != nil { results[t.id] = nil; changed = true }
                    lastRun[t.id] = nil
                    upSince[t.id] = nil
                    answers[t.id] = nil
                    continue
                }
                if upSince[t.id] != since { upSince[t.id] = since; lastRun[t.id] = nil }
                guard !running.contains(t.id), now.timeIntervalSince(since) >= Self.settle else { continue }
                let every: TimeInterval
                if case .down = results[t.id] { every = Self.downInterval } else { every = Self.interval }
                if let last = lastRun[t.id], now.timeIntervalSince(last) < every { continue }
                running.insert(t.id)
                lastRun[t.id] = now
                if results[t.id] == nil { results[t.id] = .checking; changed = true }
                let id = t.id
                DispatchQueue.global().async { [self] in
                    let problem = Self.probe(check)
                    queue.async { [self] in
                        running.remove(id)
                        guard upSince[id] != nil else { return }
                        let r: Result = problem.map { .down($0) } ?? .ok
                        if r == .ok { answers[id] = Date() }
                        if results[id] != r { results[id] = r; onChange?() }
                    }
                }
            }
            if changed { onChange?() }
        }
    }

    static func probe(_ c: HealthCheck) -> String? {
        switch c.kind {
        case .port: return port(c.port)
        case .web: return web(c)
        }
    }

    /// ssh accepts the connection here even when nothing listens on the
    /// server; it then closes it at once. So "opens and stays open for a
    /// moment" is the real test.
    static func port(_ p: Int) -> String? {
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        guard fd >= 0 else { return "Could not check port \(p)." }
        defer { close(fd) }
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(clamping: p).bigEndian)
        addr.sin_addr.s_addr = UInt32(0x7f000001).bigEndian
        let r = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard r == 0 else { return "Port \(p) on this computer doesn't accept connections." }
        // Wait briefly: an immediate close means the service is not there.
        var wait = timeval(tv_sec: 1, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var b: UInt8 = 0
        let n = recv(fd, &b, 1, Int32(MSG_PEEK))
        if n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
            return "The tunnel is up, but nothing answers on the server's side of port \(p). Is the service running?"
        }
        return nil
    }

    /// An HTTP(S) request that gets any answer but a server error (5xx).
    /// Uses curl, which every Arch install has; certificates are not checked
    /// (only localhost is ever asked, and nothing secret is sent).
    static func web(_ c: HealthCheck) -> String? {
        guard let url = c.url else { return "The address to check is not valid." }
        guard let curl = Spawn.which("curl") else { return port(c.port) }
        guard let r = Spawn.run(curl, ["-s", "-k", "-o", "/dev/null", "-w", "%{http_code}", "--max-time", String(timeout),
                                       "-A", "Tunnels service check", url.absoluteString]) else { return port(c.port) }
        let code = Int(r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        switch r.status {
        case 0:
            return code >= 500 ? "\(url.absoluteString) answered with a server error (\(code))." : nil
        case 7: return "Port \(c.port) on this computer doesn't accept connections."
        case 28: return "\(url.absoluteString) didn't answer within \(timeout) s."
        case 52, 56:
            let hint = c.https ? "" : " If it only speaks https, change the check to https."
            return "Nothing answers at \(url.absoluteString): the connection closed at once. Is the service running on the server?\(hint)"
        case 35: return "\(url.absoluteString) doesn't speak https. Change the check to http."
        default: return "\(url.absoluteString) did not answer (curl error \(r.status))."
        }
    }
}
