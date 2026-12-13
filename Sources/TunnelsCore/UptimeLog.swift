import Foundation

/// When each tunnel was up, down or paused over the last 24 hours, for the
/// Linux service's "Last 24 hours" bar. Kept in `history.json` beside the
/// tunnel list, so the bar survives a restart; time when tunnelsd was not
/// running shows as "no data". (The Mac app keeps its own copy of the same
/// idea in UptimeHistory.)
public struct UptimeLog: Sendable {
    public struct Mark: Codable, Equatable, Sendable {
        public var date: Date
        public var kind: String   // up, down, paused, unknown
        public init(date: Date, kind: String) { self.date = date; self.kind = kind }
    }

    public struct Summary: Equatable, Sendable {
        public var percentUp: Int?
        public var drops: Int
        public var longestDown: TimeInterval

        /// "96% up · 3 drops · longest 7 min", or "No history yet".
        public var text: String {
            guard let p = percentUp else { return "No history yet" }
            var parts = ["\(p)% up", "\(drops) drop\(drops == 1 ? "" : "s")"]
            if longestDown >= 60 { parts.append("longest \(Wording.duration(longestDown))") }
            return parts.joined(separator: " · ")
        }
    }

    public private(set) var marks: [UUID: [Mark]] = [:]
    public private(set) var dirty = false

    public init(marks: [UUID: [Mark]] = [:]) { self.marks = marks }

    public static var file: URL { AppPaths.directory.appendingPathComponent("history.json") }

    public static func load(from url: URL = file) -> UptimeLog {
        guard let data = try? Data(contentsOf: url) else { return UptimeLog() }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return UptimeLog(marks: (try? dec.decode([UUID: [Mark]].self, from: data)) ?? [:])
    }

    public mutating func save(to url: URL = file) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let data = try? enc.encode(marks) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        dirty = false
    }

    public static func kind(_ s: TunnelState) -> String {
        switch s {
        case .up: return "up"
        case .paused, .standby: return "paused"
        default: return "down"
        }
    }

    /// Nothing was watching from the last mark until now (the service was
    /// stopped).
    public mutating func markGap(at date: Date = Date()) {
        for id in marks.keys { append(id, Mark(date: date.addingTimeInterval(-0.001), kind: "unknown"), now: date) }
    }

    public mutating func record(_ id: UUID, _ s: TunnelState, at date: Date = Date()) {
        // Connecting right after a start, a resume or a gap is not time down:
        // only a tunnel that was up can drop.
        if case .connecting = s, marks[id]?.last?.kind != "up" { return }
        append(id, Mark(date: date, kind: Self.kind(s)), now: date)
    }

    private mutating func append(_ id: UUID, _ m: Mark, now: Date) {
        var list = marks[id] ?? []
        if list.last?.kind == m.kind { return }
        list.append(m)
        let cutoff = now.addingTimeInterval(-25 * 3600)
        if let lastOld = list.lastIndex(where: { $0.date < cutoff }), lastOld > 0 {
            list.removeFirst(lastOld)
        }
        marks[id] = list
        dirty = true
    }

    public mutating func forget(except ids: Set<UUID>) {
        for id in marks.keys where !ids.contains(id) { marks[id] = nil; dirty = true }
    }

    private func kind(_ id: UUID, at date: Date) -> String {
        marks[id]?.last(where: { $0.date <= date })?.kind ?? "unknown"
    }

    /// The last 24 hours in `count` slices, oldest first: up, down, paused
    /// or unknown. A slice with any time down shows as down, so a short drop
    /// stays visible; otherwise it shows what the slice was mostly.
    public func segments(_ id: UUID, now: Date, count: Int = 48) -> [String] {
        let slice = 24 * 3600 / Double(count)
        let list = marks[id] ?? []
        return (0..<count).map { i in
            let from = now.addingTimeInterval(-24 * 3600 + Double(i) * slice)
            let to = from.addingTimeInterval(slice)
            if kind(id, at: from) == "down" || list.contains(where: { $0.kind == "down" && $0.date > from && $0.date < to }) {
                return "down"
            }
            return kind(id, at: from.addingTimeInterval(slice / 2))
        }
    }

    /// Paused time and time without data are left out of the percentage.
    public func summary(_ id: UUID, now: Date) -> Summary {
        let start = now.addingTimeInterval(-24 * 3600)
        let list = marks[id] ?? []
        var up: TimeInterval = 0, down: TimeInterval = 0, longest: TimeInterval = 0
        var drops = 0
        for (i, m) in list.enumerated() {
            let from = max(m.date, start)
            let to = i + 1 < list.count ? list[i + 1].date : now
            guard to > from else { continue }
            let d = to.timeIntervalSince(from)
            if m.kind == "up" { up += d }
            if m.kind == "down" {
                down += d
                longest = max(longest, d)
                if i > 0, list[i - 1].kind == "up", m.date >= start { drops += 1 }
            }
        }
        let total = up + down
        return Summary(percentUp: total > 0 ? Int((up / total * 100).rounded(.down)) : nil, drops: drops, longestDown: longest)
    }
}

/// The Linux service's settings, in `settings.json` beside the tunnel list.
/// (The Mac app keeps these in its own preferences.)
public struct Preferences: Codable, Equatable, Sendable {
    /// Tell me when a tunnel stops for good.
    public var notifyStops = true
    /// Tell me when it's back after a long drop.
    public var notifyBack = true
    /// Check for a new version once a day, and say when there is one.
    public var checkUpdates = true

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        notifyStops = try c.decodeIfPresent(Bool.self, forKey: .notifyStops) ?? true
        notifyBack = try c.decodeIfPresent(Bool.self, forKey: .notifyBack) ?? true
        checkUpdates = try c.decodeIfPresent(Bool.self, forKey: .checkUpdates) ?? true
    }

    public static var file: URL { AppPaths.directory.appendingPathComponent("settings.json") }

    public static func load(from url: URL = file) -> Preferences {
        guard let d = try? Data(contentsOf: url) else { return Preferences() }
        return (try? JSONDecoder().decode(Preferences.self, from: d)) ?? Preferences()
    }

    public func save(to url: URL = file) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try enc.encode(self).write(to: url, options: .atomic)
    }
}
