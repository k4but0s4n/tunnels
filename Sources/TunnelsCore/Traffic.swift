import Foundation

/// Traffic on each card: the connections open through a tunnel's forwards
/// and how fast bytes go each way, read from the system for ssh's own
/// sockets (`ss` on Linux, `nettop` on macOS). Nothing is relayed or
/// recorded; only the counts are read, every few seconds while the panel
/// shows them.
public enum Traffic {
    /// One TCP connection of ssh's, seen from ssh.
    public struct Socket: Equatable, Sendable {
        public var localPort: Int
        public var peerPort: Int
        /// Bytes ssh read from the other end (for a forward: what the app on
        /// this computer sent, going up to the server).
        public var received: UInt64
        /// Bytes ssh wrote to it (for a forward: coming down from the server).
        public var sent: UInt64

        public init(localPort: Int, peerPort: Int, received: UInt64, sent: UInt64) {
            self.localPort = localPort
            self.peerPort = peerPort
            self.received = received
            self.sent = sent
        }
    }

    /// `ss -tinpH state established`: each socket on one line with its
    /// process, then an indented line of counters.
    public static func parseSS(_ text: String, pid: Int32) -> [Socket] {
        var out: [Socket] = []
        var current: (Int, Int)?
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.first == "\t" || line.first == " " {
                guard let (l, p) = current else { continue }
                current = nil
                let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                func counter(_ name: String) -> UInt64? {
                    words.first { $0.hasPrefix(name + ":") }.flatMap { UInt64($0.dropFirst(name.count + 1)) }
                }
                out.append(Socket(localPort: l, peerPort: p, received: counter("bytes_received") ?? 0,
                                  sent: counter("bytes_sent") ?? counter("bytes_acked") ?? 0))
                continue
            }
            current = nil
            guard line.contains("pid=\(pid),") else { continue }
            let endpoints = line.split(separator: " ").compactMap { ServerPorts.splitAddress(String($0)) }
            guard endpoints.count >= 2 else { continue }
            current = (endpoints[0].1, endpoints[1].1)
        }
        return out
    }

    /// `nettop -L 1 -n -x -J state,bytes_in,bytes_out -p PID`: CSV with a
    /// header, one line for the process, then one per connection, named like
    /// "tcp4 127.0.0.1:8081<->127.0.0.1:53422".
    public static func parseNettop(_ text: String) -> [Socket] {
        var lines = text.split(separator: "\n").map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
        guard let header = lines.first(where: { $0.contains("bytes_in") }) else { return [] }
        lines.removeAll { $0 == header }
        guard let inAt = header.firstIndex(of: "bytes_in"), let outAt = header.firstIndex(of: "bytes_out") else { return [] }
        let stateAt = header.firstIndex(of: "state")
        var out: [Socket] = []
        for f in lines {
            guard let name = f.first(where: { $0.contains("<->") }), f.count > max(inAt, outAt) else { continue }
            if let s = stateAt, f.count > s, !f[s].isEmpty, f[s].lowercased() != "established" { continue }
            let ends = name.components(separatedBy: "<->")
            guard ends.count == 2, let l = trailingPort(ends[0]), let p = trailingPort(ends[1]) else { continue }
            out.append(Socket(localPort: l, peerPort: p, received: UInt64(f[inAt]) ?? 0, sent: UInt64(f[outAt]) ?? 0))
        }
        return out
    }

    /// "tcp4 127.0.0.1:8081" or "tcp6 ::1.8081" → 8081.
    static func trailingPort(_ s: String) -> Int? {
        let digits = s.reversed().prefix { $0.isNumber }
        guard !digits.isEmpty, let p = Int(String(digits.reversed())), (1...65535).contains(p) else { return nil }
        let before = s.dropLast(digits.count).last
        return before == ":" || before == "." ? p : nil
    }

    /// ssh's open connections, from the system. nil when it can't say.
    public static func sockets(pid: Int32) -> [Socket]? {
        #if os(macOS)
        guard let r = Spawn.run("/usr/bin/nettop", ["-L", "1", "-n", "-x", "-J", "state,bytes_in,bytes_out", "-p", String(pid)]),
              r.status == 0 else { return nil }
        return parseNettop(r.stdout)
        #else
        for ss in ["/usr/bin/ss", "/bin/ss", "/usr/sbin/ss", "/sbin/ss"] where FileManager.default.isExecutableFile(atPath: ss) {
            guard let r = Spawn.run(ss, ["-tinpH", "state", "established"]), r.status == 0 else { return nil }
            return parseSS(r.stdout, pid: pid)
        }
        return nil
        #endif
    }
}

/// Turns samples into what a card shows: connections per forward, and the
/// speed each way with a short history for the sparkline.
public final class TrafficMeter: @unchecked Sendable {
    public struct Reading: Equatable, Sendable {
        /// Open connections through the tunnel's local forwards.
        public var connections: Int
        /// Per local port.
        public var perPort: [Int: Int]
        /// Bytes per second coming down to this computer, and going up.
        public var down: Double
        public var up: Double
        /// Recent total speeds, oldest first (for the sparkline).
        public var history: [Double]
        /// False when only connections could be read (no byte counters).
        public var hasBytes: Bool
    }

    private struct Key: Hashable { var local: Int; var peer: Int }
    private struct Last { var at: Date; var bytes: [Key: (received: UInt64, sent: UInt64)]; var history: [Double] }

    private let lock = NSLock()
    private var last: [UUID: Last] = [:]
    public let historyLength: Int

    public init(historyLength: Int = 30) { self.historyLength = historyLength }

    /// Adds a sample for a tunnel whose forwards listen on `ports`.
    public func add(_ id: UUID, sockets: [Traffic.Socket], ports: Set<Int>, at now: Date) -> Reading {
        let mine = sockets.filter { ports.contains($0.localPort) }
        var perPort: [Int: Int] = [:]
        for s in mine { perPort[s.localPort, default: 0] += 1 }
        var bytes: [Key: (UInt64, UInt64)] = [:]
        for s in mine { bytes[Key(local: s.localPort, peer: s.peerPort)] = (s.received, s.sent) }
        lock.lock(); defer { lock.unlock() }
        let prev = last[id]
        var down = 0.0, up = 0.0
        if let p = prev, now > p.at {
            var gotDown: UInt64 = 0, gotUp: UInt64 = 0
            for (k, v) in bytes {
                // A connection new since the last sample counts in full.
                let before = p.bytes[k] ?? (0, 0)
                gotUp += v.0 >= before.received ? v.0 - before.received : v.0
                gotDown += v.1 >= before.sent ? v.1 - before.sent : v.1
            }
            let dt = now.timeIntervalSince(p.at)
            down = Double(gotDown) / dt
            up = Double(gotUp) / dt
        }
        var history = prev?.history ?? []
        if prev != nil { history.append(down + up) }
        if history.count > historyLength { history.removeFirst(history.count - historyLength) }
        last[id] = Last(at: now, bytes: bytes.mapValues { (received: $0.0, sent: $0.1) }, history: history)
        let hasBytes = mine.isEmpty || mine.contains { $0.received > 0 || $0.sent > 0 }
        return Reading(connections: mine.count, perPort: perPort, down: down, up: up, history: history, hasBytes: hasBytes)
    }

    public func forget(_ id: UUID) {
        lock.lock(); last[id] = nil; lock.unlock()
    }

    /// Reads the system and adds a sample. nil when it can't be read.
    public func sample(_ t: Tunnel, pid: Int32, at now: Date = Date()) -> Reading? {
        guard let s = Traffic.sockets(pid: pid) else { return nil }
        return add(t.id, sockets: s, ports: Set(t.forwards.filter { $0.kind != .remote }.map(\.listenPort)), at: now)
    }
}

extension Wording {
    /// "1.2 MB/s", "40 KB/s", "0 B/s".
    public static func speed(_ bytesPerSecond: Double) -> String {
        let b = max(0, bytesPerSecond)
        if b < 1000 { return "\(Int(b)) B/s" }
        if b < 1_000_000 { return "\(Int((b / 1000).rounded())) KB/s" }
        if b < 10_000_000 { return String(format: "%.1f MB/s", b / 1_000_000) }
        if b < 1_000_000_000 { return "\(Int((b / 1_000_000).rounded())) MB/s" }
        return String(format: "%.1f GB/s", b / 1_000_000_000)
    }

    /// "4 connections", "1 connection", "No connections".
    public static func connections(_ n: Int) -> String {
        n == 0 ? "No connections" : n == 1 ? "1 connection" : "\(n) connections"
    }

    /// On a forward's row: "2 open" or "idle".
    public static func forwardConnections(_ n: Int) -> String { n == 0 ? "idle" : "\(n) open" }

    /// "↓ 1.2 MB/s · ↑ 40 KB/s".
    public static func traffic(down: Double, up: Double) -> String {
        "↓ \(speed(down)) · ↑ \(speed(up))"
    }
}
