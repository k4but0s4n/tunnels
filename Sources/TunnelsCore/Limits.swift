import Foundation

/// The growing wait between reconnects: 5 s, 15 s, 30 s, 1 min, 2 min, then
/// every 3 min.
public struct Backoff: Sendable, Equatable {
    public static let standard = Backoff(steps: [5, 15, 30, 60, 120, 180])
    public let steps: [TimeInterval]
    public init(steps: [TimeInterval]) {
        precondition(!steps.isEmpty)
        self.steps = steps
    }
    /// The wait before retry number `n` (0-based).
    public func delay(forRetry n: Int) -> TimeInterval {
        steps[min(max(n, 0), steps.count - 1)]
    }
}

/// Caps login attempts per server across all tunnels: never more than
/// `maxAttempts` within `window` seconds (3 in 10 minutes by default), which
/// keeps us well under a typical fail2ban `maxretry` of 5. A server on this
/// Mac's own network (`ServerKey.isPrivate`) gets `privateMaxAttempts`
/// instead (10 by default): no one else shares its address, and a lab
/// machine is reached far more often.
///
/// Every ssh start is counted as an attempt *before* it runs. An attempt is
/// only given back when ssh never reached the server's login (the name did
/// not resolve, the connection timed out or was refused).
public struct LoginLimiter: Sendable {
    public let maxAttempts: Int
    public let privateMaxAttempts: Int
    public let window: TimeInterval
    private var attempts: [ServerKey: [Date]] = [:]
    /// Other addresses of a server with more than one way in: they count as it.
    private var same: [ServerKey: ServerKey] = [:]
    /// Those that get the strict limit wherever they are.
    private var strict: Set<ServerKey> = []

    /// One limit for all the ways to a server.
    public mutating func share(_ list: [ServerWays]) {
        // Never freer than before: what was counted stays counted.
        same = [:]
        for w in list { for a in w.addresses where same[a] == nil && !list.contains(where: { $0.server == a }) { same[a] = w.server } }
        strict = Set(list.filter(\.isStrict).map(\.server))
        for (a, s) in same { if let old = attempts.removeValue(forKey: a) { attempts[s] = ((attempts[s] ?? []) + old).sorted() } }
    }

    private func one(_ s: ServerKey) -> ServerKey { same[s] ?? s }
    /// Each server once, though two of its addresses are named.
    private func each(_ list: [ServerKey]) -> [ServerKey] { list.reduce(into: []) { if !$0.contains(one($1)) { $0.append(one($1)) } } }

    public init(maxAttempts: Int = 3, privateMaxAttempts: Int = 10, window: TimeInterval = 600) {
        self.maxAttempts = maxAttempts
        self.privateMaxAttempts = max(maxAttempts, privateMaxAttempts)
        self.window = window
    }

    /// How many logins `server` may have within the window.
    public func limit(for server: ServerKey) -> Int {
        one(server).isPrivate && !strict.contains(one(server)) ? privateMaxAttempts : maxAttempts
    }

    /// The limit to name when `servers` are held back: the one that's full.
    public func limit(for servers: [ServerKey], now: Date) -> Int {
        servers.filter { count(for: $0, now: now) >= limit(for: $0) }.map(limit(for:)).min()
            ?? servers.map(limit(for:)).min() ?? maxAttempts
    }

    public func count(for server: ServerKey, now: Date) -> Int {
        (attempts[one(server)] ?? []).filter { now.timeIntervalSince($0) < window }.count
    }

    /// The earliest time one more attempt may go to every one of `servers`.
    /// `keeping`: logins left for the person, by what goes by itself.
    public func nextAllowed(_ servers: [ServerKey], now: Date, keeping: Int = 0) -> Date {
        var result = now
        for s in each(servers) {
            let recent = (attempts[s] ?? []).filter { now.timeIntervalSince($0) < window }.sorted()
            let max = Swift.max(1, limit(for: s) - keeping)
            if recent.count >= max {
                // The oldest attempt that has to leave the window first.
                let t = recent[recent.count - max].addingTimeInterval(window)
                if t > result { result = t }
            }
        }
        return result
    }

    public func allows(_ servers: [ServerKey], now: Date) -> Bool {
        nextAllowed(servers, now: now) <= now
    }

    public mutating func record(_ servers: [ServerKey], at date: Date) {
        for s in each(servers) {
            var list = (attempts[s] ?? []).filter { date.timeIntervalSince($0) < window }
            list.append(date)
            attempts[s] = list
        }
    }

    /// Gives back an attempt that never reached the server's login.
    public mutating func refund(_ servers: [ServerKey], at date: Date) {
        for s in each(servers) {
            if var list = attempts[s], let i = list.lastIndex(of: date) {
                list.remove(at: i)
                attempts[s] = list
            }
        }
    }

    /// Attempt times per server, for tests and the log.
    public func attemptTimes(for server: ServerKey) -> [Date] { attempts[one(server)] ?? [] }
}

/// Counts *login* failures (the server refused the key) for one tunnel,
/// separately from network drops: `limit` of them within `window` stops the
/// tunnel for good until the person presses Reconnect.
public struct LoginFailureCounter: Sendable {
    public let limit: Int
    public let window: TimeInterval
    private(set) var failures: [Date] = []

    public init(limit: Int = 2, window: TimeInterval = 600) {
        self.limit = limit
        self.window = window
    }

    /// Records a failure. Returns true when the tunnel must stop.
    public mutating func record(at date: Date) -> Bool {
        failures = failures.filter { date.timeIntervalSince($0) < window }
        failures.append(date)
        return failures.count >= limit
    }

    public mutating func reset() { failures.removeAll() }
    public var count: Int { failures.count }
}
