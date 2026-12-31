import Foundation

// The addresses of Proxmox's and ESXi's machines, their traffic of the last
// hour, and the command that restarts one. Tunnels never runs that command:
// it is put at the prompt of the person's own terminal.

extension ProxmoxReading {
    public struct Address: Hashable, Sendable {
        public var ip: String
        /// The network card, or ESXi's network: "ens18", "VM Network".
        public var on: String?
        public init(ip: String, on: String? = nil) { (self.ip, self.on) = (ip, on) }
        public var isV4: Bool { !ip.contains(":") }
    }

    static let mostAddresses = 16

    /// What a machine says about itself, without what leads nowhere from
    /// outside: loopback, link-local, and the bridges of containers. The
    /// private IPv4 ones come first.
    static func addresses(_ l: [(on: String?, ip: String)]) -> [Address] {
        var seen = Set<String>(), out: [Address] = []
        for (on, raw) in l.prefix(500) {
            let ip = (raw.split(separator: "/").first.map(String.init) ?? "").lowercased()
            guard ConnectService.isIP(ip), !leadsNowhere(ip), on.map(isInner) != true, seen.insert(ip).inserted else { continue }
            let n = SafeText.line(on ?? "", limit: 40)
            out.append(.init(ip: ip, on: n.isEmpty ? nil : n))
        }
        func rank(_ a: Address) -> Int { !a.isV4 ? 2 : isPrivate(a.ip) ? 0 : 1 }
        return Array(out.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element).prefix(mostAddresses))
    }

    private static func octets(_ ip: String) -> [Int] { ip.split(separator: ".").compactMap { Int($0) } }

    static func isPrivate(_ ip: String) -> Bool {
        let o = octets(ip)
        return o.count == 4 && (o[0] == 10 || o[0] == 192 && o[1] == 168 || o[0] == 172 && (16...31).contains(o[1]))
    }

    private static func leadsNowhere(_ ip: String) -> Bool {
        if ip.contains(":") {
            return ip == "::" || ip == "::1" || ip.hasPrefix("ff") || ip.hasPrefix("::ffff:") || ["fe8", "fe9", "fea", "feb"].contains { ip.hasPrefix($0) }
        }
        let o = octets(ip)
        return o.count != 4 || o[0] == 0 || o[0] == 127 || o[0] >= 224 || o[0] == 169 && o[1] == 254
    }

    /// A card that only programs in the machine use. OpenWrt's "br-lan" isn't
    /// one: Docker's has twelve hexadecimal digits there.
    private static func isInner(_ n: String) -> Bool {
        let n = n.lowercased()
        if n == "lo" || n.hasPrefix("br-") && n.count == 15 && n.dropFirst(3).allSatisfy(\.isHexDigit) { return true }
        return ["loopback", "docker", "veth", "virbr", "podman", "cni", "flannel", "cali", "lxcbr", "lxdbr", "vethernet (wsl", "vethernet (default"].contains { n.hasPrefix($0) }
    }

    /// Bytes a second, into and out of a machine, evenly over `span`.
    public struct Traffic: Equatable, Sendable {
        public struct Point: Equatable, Sendable {
            public var into: Double, out: Double
            public init(into: Double, out: Double) { (self.into, self.out) = (into, out) }
        }
        public var points: [Point]
        public var span: TimeInterval
        public init?(points: [Point], span: TimeInterval) {
            guard points.count > 1, span > 0 else { return nil }
            (self.points, self.span) = (points, span)
        }
        public var topInto: Double { points.map(\.into).max() ?? 0 }
        public var topOut: Double { points.map(\.out).max() ?? 0 }
        public var top: Double { max(topInto, topOut) }
    }

    /// A number that a rate can be: 10 TB/s is more than any card does.
    static func rate(_ v: Double?) -> Double? { v.flatMap { $0.isFinite && (0...1e13).contains($0) ? $0 : nil } }
}

extension ProxmoxReading.Item {
    /// The addresses, with those in the same network as the server that told
    /// of them first: this Mac reaches that one.
    public func addresses(near host: String) -> [ProxmoxReading.Address] {
        func start(_ ip: String, _ n: Int) -> [Substring] { Array(ip.split(separator: ".").prefix(n)) }
        guard !host.contains(":"), host.split(separator: ".").count == 4 else { return addresses }
        func rank(_ a: ProxmoxReading.Address) -> Int { !a.isV4 ? 3 : start(a.ip, 3) == start(host, 3) ? 0 : start(a.ip, 2) == start(host, 2) ? 1 : 2 }
        return addresses.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// The number that the host's own commands know it by.
    var commandNumber: Int? {
        if on == .esxi { return id.hasPrefix("vm/") ? Int(id.dropFirst(3)).flatMap { $0 > 0 ? $0 : nil } : nil }
        return number.flatMap { $0 > 0 ? $0 : nil }
    }

    /// Without VMware Tools ESXi can only reset it, as with its power button.
    public var restartsHard: Bool { on == .esxi && tools == false }

    /// Restarts it, on the host it runs on. Only a number of its own goes in.
    public func restartCommand(user: String) -> String? {
        guard isUp, kind == .machine || kind == .container, let n = commandNumber else { return nil }
        if on == .esxi { return kind == .machine ? "vim-cmd vmsvc/power.\(restartsHard ? "reset" : "reboot") \(n)" : nil }
        return (["", "root"].contains(user) ? "" : "sudo ") + "\(kind == .machine ? "qm" : "pct") reboot \(n)"
    }
}

extension ProxmoxReading {
    /// The person's own Terminal host for the node or host that a machine runs
    /// on: the one of its name, or else the one at the address they gave for
    /// the connection, when that can only be this node.
    public func host(ofNode name: String, at address: String, in all: [HostList.Host]) -> HostList.Host? {
        let nodes = self.all(.node)
        guard let n = nodes.first(where: { $0.name == name }) else { return nil }
        if let h = n.host(in: all) { return h }
        guard nodes.count == 1 else { return nil }
        let l = all.filter { $0.server.host.lowercased() == address.lowercased() }
        return Set(l.map { ServerKey(host: $0.server.host, port: $0.server.port) }).count == 1 ? l[0] : nil
    }
}

extension Proxmox.Ask {
    public static func traffic(of i: ProxmoxReading.Item) -> Proxmox.Ask? {
        if i.kind == .node { return .traffic(node: i.name, vm: nil, container: false) }
        guard i.kind != .storage, let n = i.number else { return nil }
        return .traffic(node: i.node, vm: n, container: i.kind == .container)
    }
}

extension Proxmox {
    private struct Card: Decodable {
        struct IP: Decodable {
            var ip: String?
            enum CodingKeys: String, CodingKey { case ip = "ip-address" }
        }
        var name: String?, inet: String?, inet6: String?, ips: [IP]?
        enum CodingKeys: String, CodingKey { case name, inet, inet6, ips = "ip-addresses" }
        var all: [(on: String?, ip: String)] { ((ips ?? []).map(\.ip) + [inet, inet6]).compactMap { $0 }.map { (name, $0) } }
    }

    /// From the guest agent in a machine.
    static func machineAddresses(_ d: Data) -> [ProxmoxReading.Address]? {
        struct Answer: Decodable { struct Result: Decodable { let result: [Card] }; let data: Result }
        guard d.count <= mostBytes, let a = OthersJSON.decode(Answer.self, from: d) else { return nil }
        return ProxmoxReading.addresses(a.data.result.flatMap(\.all))
    }

    static func containerAddresses(_ d: Data) -> [ProxmoxReading.Address]? {
        struct Answer: Decodable { let data: [Card] }
        guard d.count <= mostBytes, let a = OthersJSON.decode(Answer.self, from: d) else { return nil }
        return ProxmoxReading.addresses(a.data.flatMap(\.all))
    }

    /// The addresses in a node's own settings.
    static func nodeAddresses(_ d: Data) -> [ProxmoxReading.Address]? {
        struct Answer: Decodable { struct Card: Decodable { var iface: String?, address: String?, address6: String? }; let data: [Card] }
        guard d.count <= mostBytes, let a = OthersJSON.decode(Answer.self, from: d) else { return nil }
        return ProxmoxReading.addresses(a.data.flatMap { c in [c.address, c.address6].compactMap { $0 }.map { (c.iface, $0) } })
    }

    /// The last hour, a point a minute, in bytes a second.
    public static func traffic(_ d: Data) -> ProxmoxReading.Traffic? {
        struct Row: Decodable {
            var time: Double?, netin: Double?, netout: Double?
            enum CodingKeys: String, CodingKey { case time, netin, netout }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                func n(_ k: CodingKeys) -> Double? { (try? c.decodeIfPresent(Double.self, forKey: k)) ?? nil }
                (time, netin, netout) = (n(.time), ProxmoxReading.rate(n(.netin)), ProxmoxReading.rate(n(.netout)))
            }
        }
        struct Answer: Decodable { let data: [Row] }
        guard d.count <= mostBytes, let a = OthersJSON.decode(Answer.self, from: d) else { return nil }
        var rows = a.data.prefix(2_000).filter { $0.time?.isFinite == true }.sorted { $0.time! < $1.time! }
        // The minute that isn't over has no numbers yet, and neither has the
        // time before it was made.
        while let l = rows.last, l.netin == nil, l.netout == nil { rows.removeLast() }
        while let f = rows.first, f.netin == nil, f.netout == nil { rows.removeFirst() }
        guard let first = rows.first?.time, let last = rows.last?.time else { return nil }
        return .init(points: rows.map { .init(into: $0.netin ?? 0, out: $0.netout ?? 0) }, span: last - first)
    }
}

extension Wording {
    /// "95 Mbit/s", as people know the speed of a network.
    public static func bits(_ bytesPerSecond: Double) -> String {
        let b = max(0, bytesPerSecond) * 8
        func n(_ v: Double) -> String { v < 9.95 ? String(format: "%.1f", v) : "\(Int(v.rounded()))" }
        if b < 999.5 { return "\(Int(b.rounded())) bit/s" }
        if b < 999_500 { return "\(Int((b / 1_000).rounded())) kbit/s" }
        return b < 999_500_000 ? n(b / 1_000_000) + " Mbit/s" : n(b / 1_000_000_000) + " Gbit/s"
    }

    /// Where the graph begins: "1 h ago", "20 min ago".
    public static func trafficStart(_ t: ProxmoxReading.Traffic) -> String {
        t.span >= 3_300 ? "1 h ago" : "\(max(1, Int((t.span / 60).rounded()))) min ago"
    }
}

#if canImport(Darwin)
extension ESXi.Ask {
    public static func traffic(of i: ProxmoxReading.Item, _ a: ESXi.About, _ n: ESXi.Counters) -> ESXi.Ask? {
        guard let e = ESXi.entity(i), let received = n.received, let sent = n.sent else { return nil }
        return .traffic(a, type: e.type, id: e.id, received: received, sent: sent)
    }
}

extension ESXi {
    /// The numbers of the host's counters, as they differ between hosts.
    public struct Counters: Equatable, Sendable {
        public var load: Int?, received: Int?, sent: Int?
        public init(load: Int? = nil, received: Int? = nil, sent: Int? = nil) { (self.load, self.received, self.sent) = (load, received, sent) }
    }

    /// The object that a row is, to ask for its traffic.
    static func entity(_ i: ProxmoxReading.Item) -> (type: String, id: String)? {
        for (start, type) in [("vm/", "VirtualMachine"), ("node/", "HostSystem")] where i.on == .esxi && i.id.hasPrefix(start) { return (type, String(i.id.dropFirst(start.count))) }
        return nil
    }

    /// A machine's cards. One that ESXi didn't give it is a bridge inside.
    static func addresses(_ net: Part?) -> [ProxmoxReading.Address] {
        ProxmoxReading.addresses((net?.all("GuestNicInfo") ?? []).prefix(100).flatMap { c -> [(on: String?, ip: String)] in
            if let n = c["deviceConfigId"]?.number, n < 0 { return [] }
            return c.all("ipAddress").map { (c["network"]?.word(40), $0.text) }
        })
    }

    /// The host's own cards, "vmk0".
    static func hostAddresses(_ net: Part?) -> [ProxmoxReading.Address] {
        ProxmoxReading.addresses((net?.all("HostVirtualNic") ?? []).prefix(100).compactMap { c in c["spec"]?["ip"]?["ipAddress"].map { (c["device"]?.word(40), $0.text) } })
    }

    /// The last hour, in steps of a minute. The host says kilobytes a second,
    /// every 20 seconds, and -1 where it has none.
    public static func traffic(_ d: Data, _ n: Counters) -> ProxmoxReading.Traffic? {
        guard let r = body(d)?["returnval"], let received = n.received, let sent = n.sent else { return nil }
        func values(_ id: Int) -> [Double?]? {
            r.all("value").first { $0["id"]?["counterId"]?.text == String(id) }?.all("value").suffix(180).map { ProxmoxReading.rate($0.number.map { $0 * 1_024 }) }
        }
        guard let a = values(received), let b = values(sent), !a.isEmpty, a.count == b.count else { return nil }
        func mean(_ l: ArraySlice<Double?>) -> Double { let k = l.compactMap { $0 }; return k.isEmpty ? 0 : k.reduce(0, +) / Double(k.count) }
        // The last step is a whole one.
        var points: [ProxmoxReading.Traffic.Point] = [], end = a.count
        while end >= 3 { points.append(.init(into: mean(a[(end - 3)..<end]), out: mean(b[(end - 3)..<end]))); end -= 3 }
        return .init(points: points.reversed(), span: Double(a.count) * 20)
    }
}
#endif
