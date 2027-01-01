import Foundation

public enum WaitReason: String, Codable, Sendable {
    /// Ordinary growing wait after a drop.
    case retry
    /// Held back so no more than 3 logins go to one server in 10 minutes.
    case loginLimit
}

/// Why a tunnel is ready but not connected.
public enum StandbyReason: String, Codable, Sendable {
    /// On demand: listening, and connects when something uses it.
    case onDemand
    /// Its network rule holds it on the current network.
    case network
}

public enum TunnelState: Equatable, Codable, Sendable {
    case paused
    case connecting
    case up(since: Date)
    case waiting(until: Date, reason: WaitReason)
    /// No network, or the Mac is asleep: nothing is tried until it is back.
    case offline
    /// Stopped for good until the person presses Reconnect.
    case failed(message: String)
    /// Not connected, and nothing is wrong: waiting to be used (on demand)
    /// or for an allowed network (network rule).
    case standby(StandbyReason)

    public var isUp: Bool { if case .up = self { return true }; return false }
    public var isFailed: Bool { if case .failed = self { return true }; return false }
}

public enum EventKind: String, Codable, Sendable {
    case started, connected, reconnected, dropped, refused, failed, paused, resumed, waiting
}

public struct TunnelEvent: Codable, Equatable, Sendable {
    public var date: Date
    public var kind: EventKind
    public var detail: String?
    /// The detail says it all: "Left Wi-Fi “Home”".
    public var whole: Bool?
    public init(date: Date = Date(), kind: EventKind, detail: String? = nil, whole: Bool? = nil) {
        self.whole = whole
        self.date = date
        self.kind = kind
        self.detail = detail
    }
}

/// What the app shows for one tunnel.
public struct RuntimeInfo: Sendable {
    public var state: TunnelState
    /// The last thing that went wrong, in plain words.
    public var lastProblem: String?
    /// Last 500 lines of ssh's stderr.
    public var log: [String]
    public var events: [TunnelEvent]
    public var pid: Int32?
    /// On demand: connections open through it right now.
    public var connections: Int?
    /// A relay share: the address the relay gave this time.
    public var publicURL: String?
    /// Ports that started listening on the server while it was up.
    public var newPorts: [SeenPort]
    /// The way it goes now, when its server has more than one.
    public var way: ServerWay?

    public init(state: TunnelState, lastProblem: String?, log: [String], events: [TunnelEvent], pid: Int32?,
                connections: Int? = nil, publicURL: String? = nil, newPorts: [SeenPort] = [], way: ServerWay? = nil) {
        self.state = state
        self.lastProblem = lastProblem
        self.log = log
        self.events = events
        self.pid = pid
        self.connections = connections
        self.publicURL = publicURL
        self.newPorts = newPorts
        self.way = way
    }
}

/// The look of the menu bar icon.
public enum OverallState: String, Sendable {
    case empty, allUp, reconnecting, failed, allPaused

    public static func from(_ states: [TunnelState]) -> OverallState {
        if states.isEmpty { return .empty }
        if states.contains(where: { $0.isFailed }) { return .failed }
        if states.allSatisfy({ $0 == .paused }) { return .allPaused }
        if states.contains(where: {
            switch $0 {
            case .connecting, .waiting, .offline: return true
            default: return false
            }
        }) { return .reconnecting }
        return .allUp
    }
}

/// The menu bar icon's badge: green with a check while at least one tunnel
/// or network is up (or ready on demand), yellow with a pause sign when all
/// are paused, held or off, red with "!" when one needs you. Red always wins.
public enum IconStatus: String, Sendable {
    case none, up, reconnecting, paused, needsYou

    /// `networks` are their states, as a VPNNetworks.Report has them.
    public static func from(_ states: [TunnelState], networks: [String] = []) -> IconStatus {
        if states.isEmpty, networks.isEmpty { return .none }
        if networks.contains("failed") || states.contains(where: { $0.isFailed }) { return .needsYou }
        if networks.contains("up") { return .up }
        if states.contains(where: {
            switch $0 {
            case .up, .standby(.onDemand): return true
            default: return false
            }
        }) { return .up }
        if states.contains(where: {
            switch $0 {
            case .connecting, .waiting, .offline: return true
            default: return false
            }
        }) || networks.contains(where: { $0 == "connecting" || $0 == "waiting" }) { return .reconnecting }
        return .paused
    }
}

/// A notification worth showing: a tunnel failed for good, or came back
/// after more than 5 minutes down.
public struct Notice: Sendable, Equatable {
    public var tunnelID: UUID
    public var title: String
    public var body: String
    public enum Kind: Sendable { case state, shared, moved }
    /// What it is about: a share's address, or how a tunnel is.
    public var kind = Kind.state

    public static func shared(_ t: Tunnel, at url: String) -> Notice {
        var n = Notice(tunnelID: t.id, title: "\(t.name) is shared", body: url)
        n.kind = .shared
        return n
    }

    /// Nobody asked for this one: it is shown quietly, in place of the last.
    public static func moved(_ t: Tunnel, to url: String) -> Notice {
        var n = Notice(tunnelID: t.id, title: "\(t.name) has a new address", body: url + "\nThe old link no longer works.")
        n.kind = .moved
        return n
    }

    public init(tunnelID: UUID, title: String, body: String) {
        self.tunnelID = tunnelID
        self.title = title
        self.body = body
    }

    /// A share reached its end time.
    public static func shareEnded(_ t: Tunnel) -> Notice {
        Notice(tunnelID: t.id, title: "Sharing stopped", body: Wording.shareEnded(t.name))
    }
}

/// A fixed-size log of the most recent lines.
struct RingBuffer<T> {
    let capacity: Int
    private(set) var items: [T] = []
    init(capacity: Int) { self.capacity = capacity }
    mutating func append(_ x: T) {
        items.append(x)
        if items.count > capacity { items.removeFirst(items.count - capacity) }
    }
}

/// What "Test connection" found.
public struct TestOutcome: Sendable {
    public enum Stage: String, Sendable {
        /// Stopped before ssh ran: the key is missing or locked.
        case preflight
        /// Not run: the server has had its 3 logins (10 on this Mac's own
        /// network) in the last 10 minutes.
        case loginLimit
        /// ssh ran and ended (see `reason`).
        case ssh
        /// The server did not answer in time.
        case timeout
        /// Logged in.
        case done
    }
    public var ok: Bool
    public var message: String
    public var stage: Stage
    /// Why ssh ended, when it ran and failed.
    public var reason: ExitReason?
    /// ssh's output.
    public var lines: [String]
    /// It went over the tunnel's open connection: no new login was made.
    public var reused: Bool = false
}
