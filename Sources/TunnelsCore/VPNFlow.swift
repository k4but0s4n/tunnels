import Foundation

/// How fast a network's traffic went since it connected, for a graph. It is
/// only in memory and starts again with each connection. The network program
/// reports every two seconds while something moves and is silent otherwise,
/// so a time without a report is a time without traffic.
public struct VPNFlow: Equatable, Sendable {
    public enum Span: String, CaseIterable, Sendable { case minutes, hour, all }
    /// Bytes a second.
    public struct Point: Equatable, Sendable {
        public var down = 0.0, up = 0.0
        public init(down: Double = 0, up: Double = 0) { (self.down, self.up) = (down, up) }
    }

    /// How often the network program reports.
    static let pace: TimeInterval = 2

    /// Equal steps of time with the bytes of each. The last `limit` stay, or
    /// all of them, in longer steps as it goes on.
    private struct Steps: Equatable, Sendable {
        var width: TimeInterval
        let limit: Int, grows: Bool
        var bytes: [Int: Point] = [:]

        mutating func make(room at: TimeInterval) {
            if grows {
                while at / width >= Double(limit) {
                    width *= 2
                    bytes = bytes.reduce(into: [:]) { all, b in
                        all[b.key / 2, default: Point()].down += b.value.down
                        all[b.key / 2, default: Point()].up += b.value.up
                    }
                }
            } else {
                // One more than is shown: the graph ends a report earlier.
                let first = Int(at / width) - limit - 1
                bytes = bytes.filter { $0.key >= first }
            }
        }

        mutating func add(_ p: Point, from a: TimeInterval, to b: TimeInterval) {
            make(room: b)
            for i in Int(a / width)...Int(b / width) {
                let part = (min(b, Double(i + 1) * width) - max(a, Double(i) * width)) / (b - a)
                guard part > 0 else { continue }
                bytes[i, default: Point()].down += p.down * part
                bytes[i, default: Point()].up += p.up * part
            }
        }

        /// The steps that are over, oldest first.
        func points(at now: TimeInterval) -> [Point] {
            var s = self
            s.make(room: now)
            let end = Int(now / s.width)
            return ((grows ? 0 : end - limit)..<max(end, 1)).map { i in
                let b = s.bytes[i] ?? Point()
                return Point(down: b.down / s.width, up: b.up / s.width)
            }
        }
    }

    public let since: Date
    /// The fastest so far.
    public private(set) var top = Point()
    private var last: (at: TimeInterval, down: UInt64, up: UInt64) = (0, 0, 0)
    private var minutes = Steps(width: 2, limit: 150, grows: false)
    private var hour = Steps(width: 30, limit: 120, grows: false)
    private var all = Steps(width: 2, limit: 150, grows: true)

    public init(since: Date) { self.since = since }

    public static func == (a: VPNFlow, b: VPNFlow) -> Bool {
        a.since == b.since && a.last == b.last && a.top == b.top && a.minutes == b.minutes && a.hour == b.hour && a.all == b.all
    }

    /// Takes what went through it in all, as counted at `now`.
    mutating func add(down: UInt64, up: UInt64, at now: Date) {
        let b = now.timeIntervalSince(since)
        guard b > last.at, down >= last.down, up >= last.up else { return }
        let p = Point(down: Double(down - last.down), up: Double(up - last.up)), a = max(last.at, b - Self.pace), took = max(b - a, Self.pace * 0.75)
        last = (b, down, up)
        guard p != Point() else { return }
        top = Point(down: max(top.down, p.down / took), up: max(top.up, p.up / took))
        minutes.add(p, from: a, to: b)
        hour.add(p, from: a, to: b)
        all.add(p, from: a, to: b)
    }

    /// Oldest first, in equal steps, ending just before `now`: what moved
    /// since the last report isn't known yet.
    public func points(_ span: Span, at now: Date) -> [Point] {
        let at = max(0, now.timeIntervalSince(since) - Self.pace)
        switch span {
        case .minutes: return minutes.points(at: at)
        case .hour: return hour.points(at: at)
        case .all: return all.points(at: at)
        }
    }

    /// A round number at the top of a graph whose half is round too.
    public static func scale(_ points: [Point]) -> Double {
        let most = points.reduce(0) { max($0, $1.down, $1.up) }
        guard most > 2000 else { return 2000 }
        let ten = pow(10, (log10(most)).rounded(.down))
        return ([1, 2, 4, 6, 8].map { $0 * ten }.first { $0 >= most }) ?? 10 * ten
    }
}
