import Foundation

// Several SASE tenants beside each other: which belong together, every
// network with the tenant it is in, who uses an address, and which addresses
// are still free. Check Point knows nothing of this. It is worked out here
// from what each tenant said.

/// "10.60.0.0/16" as numbers.
public struct SASERange: Equatable, Hashable, Sendable {
    public var first: UInt32, last: UInt32

    static func address(_ s: String) -> UInt32? {
        guard SASEForm.isIP(s) else { return nil }
        return s.split(separator: ".").reduce(0) { $0 << 8 | UInt32($1)! }
    }
    static func text(_ a: UInt32) -> String { [24, 16, 8, 0].map { String(a >> $0 & 255) }.joined(separator: ".") }

    /// A network, or one address.
    public init?(_ s: String) {
        let p = s.trimmingCharacters(in: .whitespaces).split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(p.count), let a = Self.address(String(p[0])) else { return nil }
        guard let bits = p.count == 1 ? 32 : Int(p[1]), (0...32).contains(bits), p.count == 1 || p[1].allSatisfy(\.isNumber) else { return nil }
        let mask = bits == 0 ? 0 : UInt32.max << UInt32(32 - bits)
        (first, last) = (a & mask, a & mask | ~mask)
    }
    init(first: UInt32, last: UInt32) { (self.first, self.last) = (first, last) }

    public func overlaps(_ b: SASERange) -> Bool { first <= b.last && b.first <= last }
    public func contains(_ b: SASERange) -> Bool { first <= b.first && b.last <= last }
    /// It says nothing about where something is: "0.0.0.0/0".
    var isEverything: Bool { first == 0 && last == .max }
    public var ends: String { "\(Self.text(first)) to \(Self.text(last))" }
}

extension SASEReading.Tunnel {
    /// The public address of its other end, if it has one.
    public var end: String? { facts?.first { $0.name == "Other end" }.map(\.value).flatMap { $0 == "Any address" ? nil : $0 } }
    /// Only what it is, for "IPsec" without where it leads.
    public static func kind(_ t: Self) -> Self {
        var t = t
        t.leads = []
        return t
    }
    /// The ranges behind it, without "everything".
    var behind: [SASERange] { leads.compactMap(SASERange.init).filter { !$0.isEverything } }
}

/// Every network of some tenants.
public struct SASELook: Equatable, Sendable {
    /// What doesn't work in a network now, the worst first. Addresses that two
    /// have, and a gateway that isn't reported, are said beside it: both work.
    public enum Trouble: Equatable, Sendable {
        case failed(Int), down(Int)
        var rank: Int { if case .failed = self { return 0 } else { return 1 } }
    }

    /// One network, and the tenant it is in.
    public struct Spot: Equatable, Identifiable, Sendable {
        public var tenant: SASETenant
        public var network: SASEReading.Network
        /// The tenant can't be read now, so how it is isn't known.
        public var old: Bool
        public var trouble: Trouble?
        /// Those with the same addresses, in tenants that are managed together with this one.
        public var twins: [String] = []
        public var id: String { tenant.id.uuidString + " " + network.id }
    }

    /// Why a network fits what was typed.
    public enum Why: Equatable, Sendable {
        /// Its name, its tenant, or something else of it has those letters.
        case words
        /// The address is in its own range.
        case range
        /// It is behind one of its tunnels.
        case behind(String)
        /// It is one of its gateways.
        case gateway
        /// It is the other end of one of its tunnels.
        case end(String)
    }
    public struct Found: Equatable, Identifiable, Sendable {
        public var spot: Spot, why: Why
        public var id: String { spot.id }
    }

    /// In the order of the tenants, and in each as it is read.
    public private(set) var spots: [Spot] = []

    /// `old` are the tenants that can't be read now.
    public init(_ tenants: [SASETenant], _ readings: [UUID: SASEReading], old: Set<UUID> = []) {
        let together = SASEBook.organizations(tenants)
        for t in tenants {
            for n in readings[t.id]?.byNetwork ?? [] { spots.append(Spot(tenant: t, network: n, old: old.contains(t.id))) }
        }
        let ranges = spots.map { SASERange($0.network.subnet) }
        for i in spots.indices {
            let t = spots[i].tenant
            if let o = t.organization, let r = ranges[i], together[o] != nil {
                spots[i].twins = spots.indices.filter { j in
                    spots[j].tenant.id != t.id && spots[j].tenant.organization == o && (ranges[j].map(r.overlaps) ?? false)
                }.map { spots[$0].id }
            }
            let n = spots[i].network, old = spots[i].old
            spots[i].trouble = !old && n.failed > 0 ? .failed(n.failed) : !old && n.down > 0 ? .down(n.down) : nil
        }
    }

    public subscript(_ id: String) -> Spot? { spots.first { $0.id == id } }
    public var troubled: [Spot] { spots.filter { $0.trouble != nil } }

    /// The one to show when none was chosen: the one that needs a look most.
    public static func first(_ l: [Spot]) -> Spot? {
        l.enumerated().min { a, b in
            let (x, y) = (a.element.trouble?.rank ?? 9, b.element.trouble?.rank ?? 9)
            return x == y ? a.offset < b.offset : x < y
        }?.element
    }

    // MARK: Finding

    /// An address or a network finds what it is in; anything else, what has those letters.
    public func find(_ typed: String) -> [Found] {
        let q = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return spots.map { Found(spot: $0, why: .words) } }
        if let r = SASERange(q) {
            return spots.compactMap { s in
                let tunnels = s.network.tunnels
                func why() -> Why? {
                    if let n = SASERange(s.network.subnet), n.overlaps(r) { return .range }
                    if s.network.gateways.contains(where: { SASERange($0.ip) == r }) { return .gateway }
                    if let t = tunnels.first(where: { $0.end.flatMap(SASERange.init) == r }) { return .end(t.name) }
                    if let t = tunnels.first(where: { $0.behind.contains { $0.overlaps(r) } }) { return .behind(t.name) }
                    return nil
                }
                return why().map { Found(spot: s, why: $0) }
            }
        }
        return spots.filter { s in
            let n = s.network
            var all = [n.name, n.subnet, s.tenant.name] + n.regions.map(\.name)
            for g in n.gateways { all += [g.ip, g.name] }
            for t in n.tunnels { all += [t.name, t.end ?? ""] + t.leads }
            return all.contains { $0.lowercased().contains(q) }
        }.map { Found(spot: $0, why: .words) }
    }

    // MARK: The address plan

    /// 65,536 addresses: "10.60.0.0/16".
    public struct Cell: Equatable, Identifiable, Sendable {
        public var range: String
        /// The networks that have addresses in it.
        public var spots: [Spot]
        /// The tunnels with such addresses behind them.
        public var tunnels: [String]
        /// Two that are managed together have the same addresses in it.
        public var twice: Bool
        public var id: String { range }
        public var isFree: Bool { spots.isEmpty && tunnels.isEmpty }
    }
    /// Sixteen cells in a row: "10.48.0.0 to 10.63.255.255".
    public struct Block: Equatable, Identifiable, Sendable {
        public var title: String, cells: [Cell]
        public var id: String { title }
        public var free: Int { cells.filter(\.isFree).count }
    }
    /// A range that isn't a network in one of the blocks.
    public struct Other: Equatable, Identifiable, Sendable {
        public var range: String, spot: Spot
        /// The tunnel it is behind. Nil for the network's own.
        public var tunnel: String?
        public var id: String { spot.id + " " + (tunnel ?? "") + " " + range }
    }

    private static let sixteen: UInt32 = 1 << 20
    /// Where private networks are, and room for more than one of them.
    private static let plain = [SASERange("10.0.0.0/8")!, SASERange("172.16.0.0/12")!]

    /// The blocks that networks are in. Without any, the first one.
    public var blocks: [Block] {
        let mine = spots.compactMap { s in SASERange(s.network.subnet).map { (s, $0) } }
        let behind = spots.flatMap { s in s.network.tunnels.flatMap { t in t.behind.map { (t.name, $0) } } }
        var starts = Set(mine.map(\.1).filter { r in Self.plain.contains { $0.contains(r) } }.map { $0.first / Self.sixteen * Self.sixteen })
        if starts.isEmpty { starts = [Self.plain[0].first] }
        return starts.sorted().map { start in
            Block(title: SASERange(first: start, last: start + Self.sixteen - 1).ends, cells: (0..<16).map { i in
                let first = start + UInt32(i) << 16, r = SASERange(first: first, last: first + 0xFFFF)
                let here = mine.filter { $0.1.overlaps(r) }
                let twice = here.contains { a in a.0.twins.contains { t in here.contains { $0.0.id == t && $0.1.overlaps(a.1) } } }
                var names: [String] = []
                for b in behind where b.1.overlaps(r) && !names.contains(b.0) { names.append(b.0) }
                return Cell(range: SASERange.text(first) + "/16", spots: here.map(\.0), tunnels: names, twice: twice)
            })
        }
    }

    /// Behind tunnels, and the networks that are in no block.
    public var others: [Other] {
        var out: [Other] = []
        for s in spots {
            if let r = SASERange(s.network.subnet), !Self.plain.contains(where: { $0.contains(r) }) { out.append(Other(range: s.network.subnet, spot: s)) }
            for t in s.network.tunnels {
                for l in t.leads where SASERange(l).map({ !$0.isEverything }) ?? false { out.append(Other(range: l, spot: s, tunnel: t.name)) }
            }
        }
        var seen: Set<String> = []
        return out.filter { seen.insert($0.id).inserted }.sorted { a, b in
            let (x, y) = (SASERange(a.range)!, SASERange(b.range)!)
            return (x.first, x.last, a.id) < (y.first, y.last, b.id)
        }
    }

    /// For a new network: free everywhere, in the blocks that are used already if there is room.
    public var free: String? { blocks.lazy.flatMap(\.cells).first(where: \.isFree)?.range }
}

// MARK: - Which belong together

extension SASEBook {
    /// The tenants of each organization. One alone isn't managed with any other.
    public static func organizations(_ tenants: [SASETenant]) -> [String: [UUID]] {
        Dictionary(grouping: tenants.filter { $0.organization != nil }, by: { $0.organization! }).mapValues { $0.map(\.id) }.filter { $0.value.count > 1 }
    }
    /// In the order of the tenants.
    public var organizations: [(name: String, tenants: [SASETenant])] {
        let all = Self.organizations(tenants)
        var seen: Set<String> = []
        return tenants.compactMap { t in
            guard let o = t.organization, all[o] != nil, seen.insert(o).inserted else { return nil }
            return (o, tenants.filter { $0.organization == o })
        }
    }
    public var alone: [SASETenant] {
        let all = Self.organizations(tenants)
        return tenants.filter { $0.organization.map { all[$0] == nil } ?? true }
    }
    public func organization(of id: UUID) -> String? { organizations.first { $0.tenants.contains { $0.id == id } }?.name }

    /// Several tenants from before Tunnels asked, and nobody said whether they belong together.
    public var asks: Bool { tenants.count > 1 && asked != true && organizations.isEmpty }

    /// As an organization's name is kept. Nil when it can't be one.
    public static func cleanName(_ s: String) -> String? {
        let n = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return n.isEmpty || n.count > 60 || n.contains(where: \.isNewline) ? nil : n
    }

    /// These are managed together under this name, in place of those that were under `old`.
    public mutating func arrange(_ name: String, _ members: Set<UUID>, replacing old: String? = nil) {
        for i in tenants.indices {
            if members.contains(tenants[i].id) { tenants[i].organization = name } else if let old, tenants[i].organization == old { tenants[i].organization = nil }
        }
        asked = true
        settle()
    }
    /// It is managed on its own from now on.
    public mutating func leave(_ id: UUID) {
        if let i = tenants.firstIndex(where: { $0.id == id }) { tenants[i].organization = nil }
        asked = true
        settle()
    }
    /// One that is left alone is on its own.
    mutating func settle() {
        let all = Self.organizations(tenants)
        for i in tenants.indices { if let o = tenants[i].organization, all[o] == nil { tenants[i].organization = nil } }
    }
}

/// Two letters for each tenant, different ones as long as there are any.
public enum SASELetters {
    public static func of(_ names: [String]) -> [String] {
        var used: Set<String> = []
        return names.map { name in
            let words = name.uppercased().split { !$0.isLetter && !$0.isNumber }.map(Array.init), all = words.flatMap { $0 }
            guard let a = all.first else { return "?" }
            var tries = words.count > 1 ? [String([a, words[1][0]])] : []
            tries += all.dropFirst().map { String([a, $0]) }
            tries += (2...99).map { "\(a)\($0)" }
            let s = all.count == 1 && !used.contains(String(a)) ? String(a) : tries.first { !used.contains($0) } ?? String(a)
            used.insert(s)
            return s
        }
    }
}

// MARK: - In words

extension Wording {

    /// "12 networks in 10 tenants, 16 gateways, 11 tunnels"
    public static func saseLook(_ l: [SASELook.Spot], tenants: Int) -> String {
        count(l.count, "network") + (tenants > 1 ? " in \(tenants) tenants" : "") + ", " + count(l.reduce(0) { $0 + $1.network.gateways.count }, "gateway") + ", " + count(l.reduce(0) { $0 + $1.network.tunnels.count }, "tunnel")
    }

    /// Beside a network in the list.
    public static func saseSpot(_ s: SASELook.Spot) -> String {
        switch s.trouble {
        case .failed(let n)?: return count(n, "gateway") + " failed"
        case .down(let n)?: return count(n, "tunnel") + " down"
        case nil: return s.old ? "Not read" : !s.twins.isEmpty ? "Overlap" : s.network.tunnels.isEmpty ? "No tunnel" : count(s.network.tunnels.count, "tunnel")
        }
    }

    /// "10.61.4.7 belongs to Services in Corp, and is behind the tunnel Branch of Lab in Retail."
    /// Nil for anything but an address or a network.
    public static func saseFound(_ typed: String, _ l: [SASELook.Found], alone: Bool) -> String? {
        let q = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard SASERange(q) != nil else { return nil }
        func name(_ s: SASELook.Spot) -> String { alone ? s.network.name : "\(s.network.name) in \(s.tenant.name)" }
        var parts: [String] = []
        let own = l.filter { $0.why == .range }.map { name($0.spot) }
        if !own.isEmpty { parts.append("belongs to " + and(own)) }
        for f in l {
            switch f.why {
            case .gateway: parts.append("is a gateway of " + name(f.spot))
            case .end(let t): parts.append("is the other end of the tunnel \(t) of " + name(f.spot))
            case .behind(let t): parts.append("is behind the tunnel \(t) of " + name(f.spot))
            case .range, .words: break
            }
        }
        guard !parts.isEmpty else { return "\(q) is not used here." }
        let more = parts.count > 4 ? ", and \(parts.count - 4) more" : ""
        return q + " " + (more.isEmpty ? and(parts) : parts.prefix(4).joined(separator: ", ")) + more + "." + (own.count > 1 ? " More than one network has this address, so check which one you mean." : "")
    }

    /// What its network's page says about addresses that two networks have.
    public static func saseTwins(_ s: SASELook.Spot, _ twins: [SASELook.Spot]) -> String {
        and(twins.map { "\($0.network.name) in \($0.tenant.name)" + ($0.network.subnet == s.network.subnet ? "" : " (\($0.network.subnet))") })
            + (twins.count == 1 ? " has" : " have") + " the same addresses. Each works, but the two can\u{2019}t be linked."
    }

    /// What is behind a tunnel, in one line.
    public static func saseBehind(_ t: SASEReading.Tunnel) -> String {
        t.leads.map { $0 == "0.0.0.0/0" ? "Everything" : $0 }.joined(separator: ", ")
    }

    /// "4 gateways, 10 tunnels"
    public static func saseRegion(_ r: SASEReading.Region) -> String {
        [r.gateways.isEmpty ? "" : count(r.gateways.count, "gateway"), r.tunnels.isEmpty ? "" : count(r.tunnels.count, "tunnel")].filter { !$0.isEmpty }.joined(separator: ", ")
    }
    /// How a region is, and whether that needs a look.
    public static func saseState(_ r: SASEReading.Region) -> (text: String, bad: Bool) {
        let down = r.tunnels.filter { $0.status == .failed }.count, mute = r.gateways.filter { $0.status == .unknown }.count
        let bad = [r.failed > 0 ? count(r.failed, "gateway") + " failed" : "", down > 0 ? count(down, "tunnel") + " down" : ""].filter { !$0.isEmpty }
        if !bad.isEmpty { return (bad.joined(separator: ", "), true) }
        if r.gateways.isEmpty { return ("", false) }
        return (mute == r.gateways.count ? "Not reported" : mute > 0 ? "\(mute) not reported" : "OK", false)
    }

    /// What to look at when a tunnel is down.
    public static func saseDown(_ t: SASEReading.Tunnel) -> String {
        "Check Point says this tunnel is down. See that the " + (t.end.map { "router at \($0)" } ?? "other end") + " is on and online, and that both ends have the same key, networks and encryption."
    }

    /// A tunnel as text, for whoever looks after the router at its other end.
    public static func saseCopy(_ t: SASEReading.Tunnel, gateway: String) -> String {
        let kind = saseTunnel(.kind(t))
        let names = ["Networks at Check Point", "Networks there", "Other end", "ID of the other end", "Key exchange", "Phase 1", "Phase 2", "Looks for the other end"]
        let facts = names.compactMap { n in t.facts?.first { $0.name == n } }.map { "\($0.name): \($0.value)" }
        return (["Tunnel: \(t.name) (\(kind))", gateway.isEmpty ? "" : "Check Point\u{2019}s gateway: \(gateway)"].filter { !$0.isEmpty } + facts + ["The shared key is not in this text."]).joined(separator: "\n")
    }
}
