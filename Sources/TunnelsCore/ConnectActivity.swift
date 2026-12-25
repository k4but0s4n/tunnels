import Foundation

/// One thing that happened with Tunnels Connect, for the person to look
/// back at. It is kept on this Mac only, and never holds a key, an
/// invitation, or anything that was sent.
public struct ConnectActivity: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case turnedOn, turnedOff, receiverProblem, newIdentity
        case invited, invitationClosed, pairingAsked, pairingEnded
        case approved, refused, revoked
        case connected, disconnected, loginRefused
        case portRefused, serviceAllowed, serviceRefused
    }
    public var date: Date
    public var kind: Kind
    /// The computer's name, as shown.
    public var computer: String?
    /// One of the receiver's fixed words, such as unknown-key.
    public var reason: String?
    public var fingerprint: String?
    public var from: String?
    public var port: Int?
    public var service: String?
    /// How many times, for refused logins that were the same.
    public var count = 1
}

/// The newest events, on disk. Refused logins, which a stranger can cause,
/// have a share of their own so they can't push the rest out.
struct ConnectActivityLog {
    /// What another computer can cause as often as it likes.
    private static func isRefusal(_ k: ConnectActivity.Kind) -> Bool { k == .loginRefused || k == .portRefused }

    static let mostRefused = 50, mostOthers = 150
    let url: URL
    private(set) var items: [ConnectActivity]

    init(url: URL) {
        self.url = url
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        items = (try? Data(contentsOf: url)).flatMap { try? d.decode([ConnectActivity].self, from: $0) } ?? []
    }

    mutating func add(_ a: ConnectActivity) {
        let refused = Self.isRefusal(a.kind)
        if refused, let i = items.lastIndex(where: {
            $0.kind == a.kind && $0.computer == a.computer && $0.port == a.port && $0.reason == a.reason && $0.fingerprint == a.fingerprint && $0.from == a.from
        }), i >= items.count - 10 {
            var same = items.remove(at: i)
            same.count += a.count
            same.date = a.date
            items.append(same)
            return
        }
        items.append(a)
        let most = refused ? Self.mostRefused : Self.mostOthers
        if items.filter({ Self.isRefusal($0.kind) == refused }).count > most,
           let oldest = items.firstIndex(where: { Self.isRefusal($0.kind) == refused }) {
            items.remove(at: oldest)
        }
    }

    func save() {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        if let d = try? e.encode(items) { try? AppPaths.writePrivate(d, to: url) }
    }
}
