import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// More than one way in: at home, over a VPN, or through a jump host. A tunnel
// keeps the one address it was made with; that address is who the server *is*.
// A way only says where to knock:
//
// - every way must show the identity (host key) trusted for the server
//   itself: ssh looks it up under the server's own name (`HostKeyAlias`),
//   and stops before the login when it is another one;
// - all ways share one login limit, the strictest of them;
// - a refused key counts for the server, and never makes it try the next way.

/// One way to reach a server.
public struct ServerWay: Codable, Hashable, Identifiable, Sendable {
    /// Where a way can be used.
    public enum When: Hashable, Sendable {
        case always
        /// Only on Wi-Fi networks with these names.
        case wifi([String])
        /// While the way there goes through a VPN on this computer.
        case vpn
    }

    public enum Kind: Sendable { case home, vpn, jump, direct }

    public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    public var jumps: [JumpHost]
    public var when: When

    public init(id: UUID = UUID(), name: String, host: String, port: Int = 22, jumps: [JumpHost] = [], when: When = .always) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.jumps = jumps
        self.when = when
    }

    public var kind: Kind {
        if !jumps.isEmpty { return .jump }
        switch when {
        case .vpn: return .vpn
        case .wifi: return .home
        case .always: return .direct
        }
    }

    /// Whether it can be used on this network.
    public func fits(wifi: String?, vpnOn: Set<UUID>) -> Bool {
        switch when {
        case .always: return true
        case .wifi(let names): return wifi.map(names.contains) ?? false
        case .vpn: return vpnOn.contains(id)
        }
    }

    enum CodingKeys: String, CodingKey { case id, name, host, port, jumps, when, networks }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        host = try c.decode(String.self, forKey: .host)
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        jumps = try c.decodeIfPresent([JumpHost].self, forKey: .jumps) ?? []
        switch try c.decodeIfPresent(String.self, forKey: .when) ?? "always" {
        case "always": when = .always
        case "vpn": when = .vpn
        case "wifi": when = .wifi(try c.decodeIfPresent([String].self, forKey: .networks) ?? [])
        // One from a newer version: never used, rather than used anywhere.
        default: when = .wifi([])
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(host, forKey: .host)
        try c.encode(port, forKey: .port)
        if !jumps.isEmpty { try c.encode(jumps, forKey: .jumps) }
        switch when {
        case .always: try c.encode("always", forKey: .when)
        case .vpn: try c.encode("vpn", forKey: .when)
        case .wifi(let n):
            try c.encode("wifi", forKey: .when)
            try c.encode(n, forKey: .networks)
        }
    }

    /// What stops it from being saved, in words.
    public var problem: String? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n.isEmpty { return "Give each way a name, such as At home." }
        if n.count > 40 || SafeText.hasInvisible(n) { return "Pick a shorter, plain name for \u{201C}\(SafeText.line(n, limit: 40))\u{201D}." }
        if host.trimmingCharacters(in: .whitespaces).isEmpty { return "\(n): enter an address." }
        if !(1...65_535).contains(port) || jumps.contains(where: { !(1...65_535).contains($0.port) }) { return "\(n): the port must be between 1 and 65535." }
        if jumps.contains(where: { $0.host.trimmingCharacters(in: .whitespaces).isEmpty }) { return "\(n): choose the server it goes through." }
        if jumps.count > 4 { return "\(n): that is too many hops." }
        let t = Tunnel(name: n, host: host, port: port, user: "x", keyPath: "", forwards: [], jump: jumps.last)
        var all = t
        all.viaJumps = jumps.count > 1 ? Array(jumps.dropLast()) : nil
        if let p = TunnelValidator.loginProblem(all) { return "\(n): " + p }
        if SafeText.hasInvisible(host) { return "\(n): the address has a hidden character in it." }
        if case .wifi(let w) = when, w.isEmpty { return "\(n): choose the Wi-Fi it is for." }
        return nil
    }
}

/// The ways to one server, the first that fits is taken.
public struct ServerWays: Codable, Hashable, Identifiable, Sendable {
    public static let most = 6
    /// The address its tunnels were made with, and its identity is kept under.
    public var server: ServerKey
    public var ways: [ServerWay]
    public var id: ServerKey { server }

    public init(server: ServerKey, ways: [ServerWay]) {
        self.server = server
        self.ways = ways
    }

    /// The ways of a server nobody added one to: as its tunnel goes now.
    public static func first(for t: Tunnel) -> ServerWay {
        let through = t.jumpChain.last.map { "Through " + Wording.shortHost($0.host) }
        return ServerWay(name: through ?? "Direct", host: t.host, port: t.port, jumps: t.jumpChain)
    }

    public var problem: String? {
        if ways.isEmpty { return "Keep at least one way." }
        if ways.count > Self.most { return "\(Self.most) ways are enough for one server." }
        if let p = ways.compactMap(\.problem).first { return p }
        if Set(ways.map { $0.name.lowercased() }).count < ways.count { return "Two ways have the same name." }
        return nil
    }

    /// Whether `t` may take them. The same private address behind two jump
    /// hosts is two servers: a tunnel with hops of its own must be one of the
    /// ways here.
    public func isFor(_ t: Tunnel) -> Bool {
        guard ServerKey(host: t.host, port: t.port) == server, t.shareRelay == nil, t.receiver == nil else { return false }
        return t.jumpChain.isEmpty || ways.contains { $0.jumps == t.jumpChain && ServerKey(host: $0.host, port: $0.port) == server }
    }

    /// One login limit for all: the strict one, unless every way stays on
    /// this computer's own network.
    var isStrict: Bool {
        !server.isPrivate || ways.contains { w in !([ServerKey(host: w.host, port: w.port)] + w.jumps.map { ServerKey(host: $0.host, port: $0.port) }).allSatisfy(\.isPrivate) }
    }

    /// Other addresses that are certainly this same server, for the limit. An
    /// address behind a jump host, or this computer itself, says nothing.
    var addresses: [ServerKey] {
        ways.filter(\.jumps.isEmpty).map { ServerKey(host: $0.host, port: $0.port) }
            .filter { $0 != server && !["localhost", "127.0.0.1", "::1", "[::1]"].contains($0.host) }
    }
}

extension Tunnel {
    /// This tunnel going the given way: another address and other hops, but
    /// still the same server, for its identity and its login limit.
    func going(_ w: ServerWay) -> Tunnel {
        var t = self
        t.wayOf = ServerKey(host: host, port: port)
        t.host = w.host
        t.port = w.port
        t.jump = w.jumps.last
        t.viaJumps = w.jumps.count > 1 ? Array(w.jumps.dropLast()) : nil
        return t
    }
}

/// `ways.json`, beside the tunnel list: the ways, and when each last worked.
public struct WaysBook: Codable, Equatable, Sendable {
    public var servers: [ServerWays] = []
    public var worked: [UUID: Date] = [:]

    public init() {}

    public func ways(for t: Tunnel) -> ServerWays? { servers.first { $0.isFor(t) } }
    public func ways(of s: ServerKey) -> ServerWays? { servers.first { $0.server == s } }

    public mutating func set(_ w: ServerWays) {
        if let i = servers.firstIndex(where: { $0.server == w.server }) { servers[i] = w } else { servers.append(w) }
        tidy()
    }

    public mutating func remove(_ s: ServerKey) {
        servers.removeAll { $0.server == s }
        tidy()
    }

    private mutating func tidy() {
        let ids = Set(servers.flatMap(\.ways).map(\.id))
        worked = worked.filter { ids.contains($0.key) }
    }

    /// Only what can be used, whoever wrote the file.
    var usable: [ServerWays] { servers.filter { $0.problem == nil } }
}

public struct WaysStore: Sendable {
    public let url: URL
    public init(url: URL = AppPaths.directory.appendingPathComponent("ways.json")) { self.url = url }

    /// Nil when there is a file that can't be read: it is not written over.
    public func load() -> WaysBook? {
        guard FileManager.default.fileExists(atPath: url.path) else { return WaysBook() }
        guard let d = try? Data(contentsOf: url), d.count < 5_000_000 else { return nil }
        let j = JSONDecoder()
        j.dateDecodingStrategy = .secondsSince1970
        return try? j.decode(WaysBook.self, from: d)
    }

    public func save(_ b: WaysBook) throws {
        let j = JSONEncoder()
        j.dateEncodingStrategy = .secondsSince1970
        j.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AppPaths.writePrivate(try j.encode(b), to: url)
    }
}

/// Whether the way to an address goes through a VPN on this computer. Asks
/// the system's own routing table; nothing is sent to anyone.
public enum VPNRoute {
    static let prefixes = ["utun", "tun", "tap", "wg", "ppp", "ipsec", "tailscale", "zt", "feth"]

    static func isVPN(_ interface: String) -> Bool { prefixes.contains { interface.hasPrefix($0) } }

    /// The network interface that packets to `host` leave through. A name is
    /// looked up first, so not on the main thread.
    public static func interface(to host: String) -> String? {
        var hints = addrinfo(), found: UnsafeMutablePointer<addrinfo>?
        #if os(Linux)
        hints.ai_socktype = Int32(SOCK_DGRAM.rawValue)
        #else
        hints.ai_socktype = SOCK_DGRAM
        #endif
        guard getaddrinfo(host, "22", &hints, &found) == 0, let first = found else { return nil }
        defer { freeaddrinfo(found) }
        let fd = socket(first.pointee.ai_family, first.pointee.ai_socktype, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        // For a datagram socket this only picks the route and the address.
        guard connect(fd, first.pointee.ai_addr, first.pointee.ai_addrlen) == 0 else { return nil }
        var own = sockaddr_storage(), length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        guard withUnsafeMutablePointer(to: &own, { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }) == 0,
              let mine = text(&own, length) else { return nil }
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        var next = list
        while let i = next {
            next = i.pointee.ifa_next
            guard let a = i.pointee.ifa_addr else { continue }
            let family = Int32(a.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var copy = sockaddr_storage()
            let size = family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size
            memcpy(&copy, a, size)
            if text(&copy, socklen_t(size)) == mine { return String(cString: i.pointee.ifa_name) }
        }
        return nil
    }

    private static func text(_ a: inout sockaddr_storage, _ length: socklen_t) -> String? {
        var out = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let r = withUnsafePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { getnameinfo($0, length, &out, socklen_t(out.count), nil, 0, NI_NUMERICHOST) }
        }
        return r == 0 ? String(cString: out).split(separator: "%").first.map(String.init) : nil
    }

    /// The ways whose VPN is on now.
    public static func on(_ servers: [ServerWays]) -> Set<UUID> {
        Set(servers.flatMap(\.ways).filter { $0.when == .vpn && interface(to: $0.host).map(isVPN) == true }.map(\.id))
    }
}

extension Wording {
    /// "at home", "over the VPN", "through bastion", "over Office line".
    public static func byWay(_ w: ServerWay) -> String {
        let n = w.name.trimmingCharacters(in: .whitespaces), l = n.lowercased()
        if l == "direct" { return "directly" }
        for p in ["at ", "in ", "through ", "over ", "via ", "from "] where l.hasPrefix(p) { return n.prefix(1).lowercased() + n.dropFirst() }
        return l == "vpn" ? "over the VPN" : "over " + n
    }

    /// "Only on Wi-Fi “Home”", "When the VPN is on", "Everywhere else"
    public static func wayWhen(_ w: ServerWay, isLast: Bool) -> String {
        switch w.when {
        case .always: return isLast ? "Everywhere else" : "Everywhere"
        case .vpn: return "When the VPN is on"
        case .wifi(let n): return "Only on Wi-Fi " + names(n.map { "“\($0)”" })
        }
    }

    /// "192.168.1.20, port 22", "bastion.example.com → media-1.lan"
    public static func wayAddress(_ w: ServerWay) -> String {
        if !w.jumps.isEmpty { return (w.jumps.map(\.host) + [w.host + (w.port == 22 ? "" : ":\(w.port)")]).joined(separator: " → ") }
        return "\(w.host), port \(w.port)"
    }

    /// Left because its network is gone.
    static let lostInBreak = "The connection didn\u{2019}t survive without the network"
    /// "Slept 16 min, same connection"
    static func sameConnection(after t: TimeInterval, slept: Bool) -> String {
        (slept ? "Slept " : "No network for ") + duration(t) + ", same connection"
    }
    static func wayLeft(_ w: ServerWay, wifi: String?) -> String {
        switch w.when {
        case .wifi(let n): return "Left Wi-Fi " + names(n.map { "“\($0)”" })
        case .vpn: return "The VPN went off"
        case .always: return "Going another way"
        }
    }

    /// "Back over the VPN after 4 s, 1 login"
    static func wayBack(_ w: ServerWay, after: TimeInterval?, logins: Int) -> String {
        guard let after else { return "Up " + byWay(w) }
        return "Back \(byWay(w)) after \(duration(after)), \(logins) login\(logins == 1 ? "" : "s")"
    }

    public static func noWay(_ server: ServerKey) -> String { "None of the ways to \(shortHost(server.host)) fits the network you are on. It starts by itself when one does." }

    /// Another server answered there. It stops, and trusts nothing by itself.
    static func wayOtherIdentity(_ w: ServerWay, _ server: ServerKey) -> String {
        "What answered \(byWay(w)) (\(w.host)) did not show the identity you trusted for \(shortHost(server.host)). Tunnels stopped there and logged in nowhere. Check that address, or ask whoever runs the server."
    }

    public static let waysIntro = "Tunnels takes the first one that fits the network you are on."
    public static let waysIdentity = "Every way has to show the identity you trusted. If one shows another, Tunnels stops there and logs in nowhere."
    /// "Three ways are not three times the logins…"
    public static func waysLimit(_ n: Int) -> String {
        let w = ["", "One way", "Two ways", "Three ways", "Four ways", "Five ways", "Six ways"], m = ["", "", "two", "three", "four", "five", "six"]
        guard n > 1, n < w.count else { return "Every way shares this server’s limit. A refused key stops them all." }
        return "\(w[n]) are not \(m[n]) times the logins: they share this server’s limit. A refused key stops them all."
    }
}
