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
    }

    public var rows: [Row]
    public var up: Int
    public var paused: Int
    public var shared: Int
    public var failed: Int
    public var at: Date

    public static let fileName = "widget.json"

    public init(rows: [Row], up: Int, paused: Int, shared: Int, failed: Int, at: Date) {
        self.rows = rows
        self.up = up
        self.paused = paused
        self.shared = shared
        self.failed = failed
        self.at = at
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
