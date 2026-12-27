import Foundation
import Network
import TunnelsCore

/// What the service check found for one tunnel.
enum ServiceHealth: Equatable {
    case checking
    case ok(at: Date)
    case down(message: String, since: Date)
}

/// Runs each tunnel's optional service check while the tunnel is up: soon
/// after it comes up, then every minute (every 20 s while the service is
/// down). It only connects to the port on this Mac, so it never adds a login
/// to the server.
@MainActor
final class HealthMonitor {
    private(set) var results: [UUID: ServiceHealth] = [:]
    var onChange: (() -> Void)?

    private var lastRun: [UUID: Date] = [:]
    private var upSince: [UUID: Date] = [:]
    private var running: Set<UUID> = []
    /// When each answered last, since its tunnel came up.
    private(set) var answered: [UUID: Date] = [:]

    static let interval: TimeInterval = 60
    static let downInterval: TimeInterval = 20
    /// Give a fresh connection a moment before the first check.
    static let settle: TimeInterval = 2

    /// Called every second with the current tunnels and their states.
    func tick(_ tunnels: [Tunnel], state: (UUID) -> TunnelState, now: Date) {
        var changed = false
        let ids = Set(tunnels.map(\.id))
        for id in results.keys where !ids.contains(id) { results[id] = nil; changed = true }

        for t in tunnels {
            guard let check = t.healthCheck, case .up(let since) = state(t.id) else {
                if results[t.id] != nil { results[t.id] = nil; changed = true }
                lastRun[t.id] = nil
                upSince[t.id] = nil
                answered[t.id] = nil
                continue
            }
            if upSince[t.id] != since {
                // A new connection: check again soon.
                upSince[t.id] = since
                lastRun[t.id] = nil
            }
            guard !running.contains(t.id), now.timeIntervalSince(since) >= Self.settle else { continue }
            let every: TimeInterval
            if case .down = results[t.id] { every = Self.downInterval } else { every = Self.interval }
            if let last = lastRun[t.id], now.timeIntervalSince(last) < every { continue }
            run(t.id, check)
        }
        if changed { onChange?() }
    }

    /// Checks one tunnel now (the "Check now" button).
    func checkNow(_ t: Tunnel) {
        guard let c = t.healthCheck, !running.contains(t.id) else { return }
        run(t.id, c)
    }

    private func run(_ id: UUID, _ check: HealthCheck) {
        running.insert(id)
        lastRun[id] = Date()
        if results[id] == nil { results[id] = .checking; onChange?() }
        Task {
            let problem = await HealthProbe.run(check)
            running.remove(id)
            // The tunnel may have dropped or been edited meanwhile.
            guard upSince[id] != nil else { return }
            if let problem {
                if case .down(_, let since) = results[id] {
                    results[id] = .down(message: problem, since: since)
                } else {
                    results[id] = .down(message: problem, since: Date())
                }
            } else {
                results[id] = .ok(at: Date())
                answered[id] = Date()
            }
            onChange?()
        }
    }
}

/// The results as words, as Linux has them.
final class ServiceWords: @unchecked Sendable {
    private let lock = NSLock()
    private var said: [UUID: String] = [:]
    private var last: [UUID: Date] = [:]

    func set(_ r: [UUID: ServiceHealth], answered: [UUID: Date]) {
        lock.lock(); defer { lock.unlock() }
        last = answered
        said = r.mapValues { h in
            switch h {
            case .checking: return "Checking the service…"
            case .ok: return "Service answers"
            case .down(let m, _): return m
            }
        }
    }
    func words(_ id: UUID) -> String? { lock.lock(); defer { lock.unlock() }; return said[id] }
    func answered(_ id: UUID) -> Date? { lock.lock(); defer { lock.unlock() }; return last[id] }
}

/// The checks themselves. Each returns nil when the service answers, or
/// what went wrong in plain words.
enum HealthProbe {
    static let timeout: TimeInterval = 10

    static func run(_ c: HealthCheck) async -> String? {
        switch c.kind {
        case .port: return await port(c.port)
        case .web: return await web(c)
        }
    }

    /// ssh accepts the connection on this Mac even when nothing listens on
    /// the server; it then closes it at once. So "opens and stays open for a
    /// moment" is the real test.
    static func port(_ p: Int) async -> String? {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: p)) else { return "Port \(p) is not valid." }
        let conn = NWConnection(host: "127.0.0.1", port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "health.port")
        return await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let once = Once(cont, conn)
            conn.stateUpdateHandler = { s in
                switch s {
                case .ready:
                    // Wait briefly: an immediate close means the service is not there.
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 1) { data, _, done, error in
                        if (data?.isEmpty ?? true) && (done || error != nil) {
                            once.finish("The tunnel is up, but nothing answers on the server's side of port \(p). Is the service running?")
                        } else {
                            once.finish(nil)
                        }
                    }
                    queue.asyncAfter(deadline: .now() + 1.5) { once.finish(nil) }
                case .failed, .waiting:
                    once.finish("Port \(p) on this Mac doesn't accept connections.")
                default: break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { once.finish("No answer on port \(p) within \(Int(timeout)) s.") }
        }
    }

    static func web(_ c: HealthCheck) async -> String? {
        guard let url = c.url else { return "The address to check is not valid." }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        req.httpMethod = "GET"
        req.setValue("Tunnels service check", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral, delegate: LocalTrust(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, resp) = try await session.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return nil }
            if http.statusCode >= 500 {
                return "\(url.absoluteString) answered with a server error (\(http.statusCode))."
            }
            return nil
        } catch let e as URLError {
            switch e.code {
            case .timedOut: return "\(url.absoluteString) didn't answer within \(Int(timeout)) s."
            case .networkConnectionLost, .badServerResponse, .cannotParseResponse, .zeroByteResource:
                // Through ssh -L, a service that isn't running shows up as a closed connection.
                let hint = c.https ? "" : " If it only speaks https, change the check to https."
                return "Nothing answers at \(url.absoluteString): the connection closed at once. Is the service running on the server?\(hint)"
            case .cannotConnectToHost: return "Port \(c.port) on this Mac doesn't accept connections."
            case .secureConnectionFailed, .serverCertificateUntrusted, .clientCertificateRejected:
                return "\(url.absoluteString) doesn't speak https. Change the check to http."
            default: return "\(url.absoluteString): \(e.localizedDescription)"
            }
        } catch {
            return "\(url.absoluteString): \(error.localizedDescription)"
        }
    }

    /// Finishes a continuation once and cancels the connection.
    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var cont: CheckedContinuation<String?, Never>?
        private let conn: NWConnection
        init(_ c: CheckedContinuation<String?, Never>, _ conn: NWConnection) { cont = c; self.conn = conn }
        func finish(_ v: String?) {
            lock.lock()
            let c = cont
            cont = nil
            lock.unlock()
            guard let c else { return }
            conn.cancel()
            c.resume(returning: v)
        }
    }

    /// Accepts the self-signed certificates local services often use, for
    /// localhost only: the check reads no data and sends nothing secret.
    final class LocalTrust: NSObject, URLSessionDelegate {
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let host = challenge.protectionSpace.host
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
               ["localhost", "127.0.0.1", "::1"].contains(host), let trust = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
    }
}
