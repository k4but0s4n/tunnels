import Foundation

/// What of this computer's traffic goes to a network while its Whole network
/// is on, and who is asked for names then. The services are not part of this.
public struct VPNRouting: Codable, Equatable, Sendable {
    /// Who is asked for names: as always, the servers that the VPN server
    /// names, or the person's own.
    public enum DNS: String, Codable, CaseIterable, Sendable { case usual, server, custom }

    public enum Problem: Error, Equatable {
        case badNetwork(String), tooManyNetworks, badAddress, badDomain(String)
    }

    /// All traffic goes through it. Otherwise only the networks below, and
    /// everything else goes straight to the internet.
    public var full = false
    /// The networks that the server names.
    public var sent = true
    /// The person's own: "10.40.20.0/24".
    public var networks: [String] = []
    /// With all traffic in the tunnel: the networks that this computer is on
    /// stay within reach.
    public var near = true
    /// What belongs in the tunnel doesn't leave outside it: not when a Wi-Fi
    /// leads it elsewhere, and not while the connection is away.
    public var block = true
    /// Whole network turns on with the connection.
    public var byItself = false
    public var dns = DNS.usual
    public var servers: [String] = []
    /// Only names in these domains are asked there. Empty: every name.
    public var domains: [String] = []

    public init() {}

    /// Lists from before `block` have it too.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        full = try c.decode(Bool.self, forKey: .full)
        sent = try c.decode(Bool.self, forKey: .sent)
        networks = try c.decode([String].self, forKey: .networks)
        near = try c.decode(Bool.self, forKey: .near)
        block = try c.decodeIfPresent(Bool.self, forKey: .block) ?? true
        byItself = try c.decode(Bool.self, forKey: .byItself)
        dns = try c.decode(DNS.self, forKey: .dns)
        servers = try c.decode([String].self, forKey: .servers)
        domains = try c.decode([String].self, forKey: .domains)
    }

    static let most = 48

    private static func number(_ s: Substring, _ most: UInt32) -> UInt32? {
        guard (1...3).contains(s.utf8.count), s.utf8.allSatisfy({ (0x30...0x39).contains($0) }), let n = UInt32(s), n <= most else { return nil }
        return n
    }
    private static func ip(_ s: Substring) -> UInt32? {
        let p = s.split(separator: ".", omittingEmptySubsequences: false)
        guard p.count == 4 else { return nil }
        var out: UInt32 = 0
        for x in p {
            guard let n = number(x, 255) else { return nil }
            out = out << 8 | n
        }
        return out
    }
    private static func text(_ a: UInt32) -> String { [24, 16, 8, 0].map { String(a >> $0 & 255) }.joined(separator: ".") }

    /// "10.40.20.7/24" is 10.40.20.0/24, and one address is a network of one.
    /// Nil for what can't be somewhere else: this computer itself, what is
    /// only on the same wire, and what goes to many.
    public static func network(_ s: String) -> String? {
        let p = s.trimmingCharacters(in: .whitespaces).split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(p.count), let a = ip(p[0]), let bits = p.count == 2 ? number(p[1], 32) : 32, bits > 0 else { return nil }
        let mask = UInt32.max << (32 - bits), first = a & mask, last = first | ~mask
        for (from, to) in [(0x0000_0000, 0x00FF_FFFF), (0x7F00_0000, 0x7FFF_FFFF), (0xA9FE_0000, 0xA9FE_FFFF), (0xE000_0000, 0xFFFF_FFFF)] as [(UInt32, UInt32)] where first <= to && last >= from { return nil }
        return text(first) + "/\(bits)"
    }

    /// Whether the two have addresses in common.
    static func overlap(_ a: String, _ b: String) -> Bool {
        func range(_ s: String) -> ClosedRange<UInt32>? {
            let p = s.split(separator: "/")
            guard p.count == 2, let n = ip(p[0]), let bits = number(p[1], 32) else { return nil }
            let mask = bits == 0 ? 0 : UInt32.max << (32 - bits)
            return (n & mask)...(n | ~mask)
        }
        guard let x = range(a), let y = range(b) else { return false }
        return x.overlaps(y)
    }

    private static func words(_ s: String) -> [String] { s.components(separatedBy: CharacterSet(charactersIn: ", ;\n\t")).filter { !$0.isEmpty } }

    /// "10.40.1.2, 10.40.1.3"
    public static func addresses(_ s: String) throws -> [String] {
        let all = words(s)
        guard (1...4).contains(all.count), all.allSatisfy({ !$0.contains("/") && network($0) != nil }) else { throw Problem.badAddress }
        return all.map { String(network($0)!.dropLast(3)) }
    }

    /// "home.lan, *.example.com"
    public static func domains(_ s: String) throws -> [String] {
        try words(s).map { w in
            var d = w.lowercased()
            if d.hasPrefix("*.") { d.removeFirst(2) }
            while d.hasPrefix(".") { d.removeFirst() }
            while d.hasSuffix(".") { d.removeLast() }
            let good = !d.isEmpty && d.utf8.count <= 253 && d.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { l in
                (1...63).contains(l.utf8.count) && l.first != "-" && l.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2D || $0 == 0x5F }
            }
            guard good else { throw Problem.badDomain(SafeText.line(w, limit: 60)) }
            return d
        }
    }

    /// The networks of a split tunnel, one under the other, and which of them
    /// the server sent. `from`: what it sent the last time.
    public func list(from server: [String]?) -> [(network: String, sent: Bool)] {
        let theirs = server ?? []
        return (sent ? theirs.map { ($0, true) } : []) + networks.filter { !sent || !theirs.contains($0) }.map { ($0, !sent && theirs.contains($0)) }
    }

    /// Takes one out of that list. The others that the server sent stay, as
    /// the person's own: whatever else it sends later isn't followed then.
    public mutating func leaveOut(_ network: String, from server: [String]?) {
        if sent, let server, server.contains(network) {
            networks = server.filter { !networks.contains($0) } + networks
            sent = false
        }
        networks.removeAll { $0 == network }
    }

    /// Goes by what the server sends again.
    public mutating func followServer(_ server: [String]?) {
        sent = true
        networks.removeAll { (server ?? []).contains($0) }
    }

    /// As it is kept: each network once, and written the same way.
    func checked() throws -> VPNRouting {
        var r = self, seen = Set<String>()
        r.networks = []
        for n in networks {
            guard let good = Self.network(n) else { throw Problem.badNetwork(SafeText.line(n, limit: 40)) }
            if seen.insert(good).inserted { r.networks.append(good) }
        }
        guard r.networks.count <= Self.most else { throw Problem.tooManyNetworks }
        r.servers = dns == .custom ? try Self.addresses(servers.joined(separator: ",")) : []
        r.domains = dns == .usual ? [] : try Self.domains(domains.joined(separator: ","))
        guard r.domains.count <= 32 else { throw Problem.badDomain(r.domains[32]) }
        return r
    }
}
