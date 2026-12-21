import Foundation

// This file is also compiled into the widget extension (scripts/build-app.sh),
// so it uses Foundation only and nothing else from TunnelsCore. Building a
// snapshot from tunnels is in WidgetSnapshot+Make.swift.

/// What the desktop widgets show, written by the app to the folder it
/// shares with them (an app group) whenever a tunnel changes. The widgets
/// only read this file; their buttons are `tunnels://` links that the app
/// runs through the same control requests as the `tunnels` command.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public enum Mark: String, Codable, Sendable {
        case up, shared, paused, failed, waiting

        /// A symbol next to the colour, so state is never colour alone.
        public var symbol: String {
            switch self {
            case .up: return "✓"
            case .shared: return "↗"
            case .paused: return "❙❙"
            case .failed: return "!"
            case .waiting: return "…"
            }
        }
    }

    public struct Row: Codable, Equatable, Sendable {
        public var id: UUID
        public var name: String
        public var mark: Mark
        public var status: String
        /// The button's title ("Pause", "Resume", "Copy link", "Reconnect").
        public var action: String?
        /// The link the button opens.
        public var link: String?
        /// What it connects: "localhost:5433 → db:5432", or a share's address.
        public var detail: String?
        /// Open connections now, when known.
        public var connections: Int?
        /// Bytes per second, oldest first, one a minute (the sparkline).
        public var traffic: [Double]?
        /// Opens the first forward in its app ("Open", "Open psql").
        public var open: Link?
        /// A shell on the server, over the tunnel's login.
        public var shell: Link?

        public init(id: UUID, name: String, mark: Mark, status: String, action: String?, link: String?,
                    detail: String? = nil, connections: Int? = nil, traffic: [Double]? = nil,
                    open: Link? = nil, shell: Link? = nil) {
            self.id = id
            self.name = name
            self.mark = mark
            self.status = status
            self.action = action
            self.link = link
            self.detail = detail
            self.connections = connections
            self.traffic = traffic
            self.open = open
            self.shell = shell
        }

        /// "3 conn", "idle", or nil when not known.
        public var connectionsText: String? {
            connections.map { $0 == 0 ? "idle" : "\($0) conn" }
        }
    }

    public struct Link: Codable, Equatable, Sendable {
        public var title: String
        public var url: String
        public init(title: String, url: String) { self.title = title; self.url = url }
    }

    /// A share that is on: its address, requests so far and when it stops.
    public struct Share: Codable, Equatable, Sendable {
        public var id: UUID
        public var name: String
        public var url: String
        public var requests: Int?
        public var stopsAt: Date?
        public var copy: String
        public init(id: UUID, name: String, url: String, requests: Int?, stopsAt: Date?, copy: String) {
            self.id = id
            self.name = name
            self.url = url
            self.requests = requests
            self.stopsAt = stopsAt
            self.copy = copy
        }
    }

    public struct Shell: Codable, Equatable, Sendable {
        public var name: String
        public var tabs: Int
        public var link: String
        public init(name: String, tabs: Int, link: String) { self.name = name; self.tabs = tabs; self.link = link }
    }

    public struct Event: Codable, Equatable, Sendable {
        public var at: Date
        public var text: String
        public init(at: Date, text: String) { self.at = at; self.text = text }
    }

    public var rows: [Row]
    public var up: Int
    public var paused: Int
    public var shared: Int
    public var failed: Int
    public var at: Date
    /// All tunnels, bytes per second now.
    public var down: Double
    public var upload: Double
    /// All tunnels, bytes per second, one a minute over the last hour.
    public var history: [Double]
    public var shares: [Share]
    public var shells: [Shell]
    public var events: [Event]

    public static let fileName = "widget.json"

    public init(rows: [Row], up: Int, paused: Int, shared: Int, failed: Int, at: Date,
                down: Double = 0, upload: Double = 0, history: [Double] = [],
                shares: [Share] = [], shells: [Shell] = [], events: [Event] = []) {
        self.rows = rows
        self.up = up
        self.paused = paused
        self.shared = shared
        self.failed = failed
        self.at = at
        self.down = down
        self.upload = upload
        self.history = history
        self.shares = shares
        self.shells = shells
        self.events = events
    }

    enum CodingKeys: String, CodingKey {
        case rows, up, paused, shared, failed, at, down, upload, history, shares, shells, events
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rows = try c.decodeIfPresent([Row].self, forKey: .rows) ?? []
        up = try c.decodeIfPresent(Int.self, forKey: .up) ?? 0
        paused = try c.decodeIfPresent(Int.self, forKey: .paused) ?? 0
        shared = try c.decodeIfPresent(Int.self, forKey: .shared) ?? 0
        failed = try c.decodeIfPresent(Int.self, forKey: .failed) ?? 0
        at = try c.decodeIfPresent(Date.self, forKey: .at) ?? Date()
        down = try c.decodeIfPresent(Double.self, forKey: .down) ?? 0
        upload = try c.decodeIfPresent(Double.self, forKey: .upload) ?? 0
        history = try c.decodeIfPresent([Double].self, forKey: .history) ?? []
        shares = try c.decodeIfPresent([Share].self, forKey: .shares) ?? []
        shells = try c.decodeIfPresent([Shell].self, forKey: .shells) ?? []
        events = try c.decodeIfPresent([Event].self, forKey: .events) ?? []
    }

    /// Tunnels that count toward the ring: everything but shares.
    public var total: Int { rows.filter { $0.mark != .shared }.count }

    /// Points from 0 to 1 for a sparkline, scaled to the largest value (a
    /// flat line low down when there was no traffic).
    public static func normalized(_ values: [Double], count: Int = 20) -> [Double] {
        guard !values.isEmpty else { return Array(repeating: 0.05, count: count) }
        var v = values
        if v.count > count {
            // Average into `count` buckets.
            let size = Double(v.count) / Double(count)
            v = (0..<count).map { i in
                let a = Int((Double(i) * size).rounded(.down)), b = max(a + 1, Int((Double(i + 1) * size).rounded(.down)))
                let slice = values[a..<min(b, values.count)]
                return slice.reduce(0, +) / Double(slice.count)
            }
        }
        let top = v.max() ?? 0
        guard top > 0 else { return Array(repeating: 0.05, count: v.count) }
        return v.map { 0.05 + 0.95 * $0 / top }
    }

    /// "2.4 MB/s", "180 KB/s", "0 B/s"
    public static func speed(_ bps: Double) -> String {
        if bps >= 1_000_000 { return String(format: "%.1f MB/s", bps / 1_000_000) }
        if bps >= 1_000 { return "\(Int(bps / 1_000)) KB/s" }
        return "\(Int(bps)) B/s"
    }

    /// "1 h 12 min", "8 min", "under a minute"
    public static func left(_ until: Date, now: Date) -> String {
        let s = max(0, Int(until.timeIntervalSince(now)))
        if s < 60 { return "under a minute" }
        let h = s / 3600, m = (s % 3600) / 60
        return h > 0 ? (m > 0 ? "\(h) h \(m) min" : "\(h) h") : "\(m) min"
    }

    /// The small widget's big number and its line: "3", "✓ up" and
    /// "❙❙ 1 paused · ↗ 1 shared".
    public var headline: (count: Int, label: String) {
        failed > 0 ? (failed, "! failed") : (up + shared, "✓ up")
    }

    public var detail: String {
        var parts: [String] = []
        if failed > 0 && up + shared > 0 { parts.append("✓ \(up + shared) up") }
        if paused > 0 { parts.append("❙❙ \(paused) paused") }
        if shared > 0 { parts.append("↗ \(shared) shared") }
        return parts.isEmpty ? (rows.isEmpty ? "No tunnels yet" : "Nothing else") : parts.joined(separator: " · ")
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return try e.encode(self)
    }

    public static func decode(_ data: Data) -> WidgetSnapshot? {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return try? d.decode(WidgetSnapshot.self, from: data)
    }
}
