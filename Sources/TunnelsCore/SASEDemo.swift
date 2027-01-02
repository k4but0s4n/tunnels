import Foundation
// Only on the branch that takes pictures. Made-up tenants.
public enum SASEDemo {
    typealias R = SASEReading
    static func tun(_ n: String, _ kind: String, _ leads: [String], _ end: String, _ s: R.Gateway.Status = .ok) -> R.Tunnel {
        var t: [String: Any] = ["rightSubnets": leads, "leftSubnets": ["10.60.0.0/16"], "right": end]
        if kind == "ipsec" {
            t["authType"] = "psk"; t["keyExchange"] = "ikev2"; t["ikeLifeTime"] = "8h"; t["lifetime"] = "1h"; t["dpdDelay"] = "10s"; t["dpdTimeout"] = "30s"; t["dpdAction"] = "restart"
            let p: [String: Any] = ["encryption": ["aes256"], "auth": ["sha256"], "dh": ["14"]]
            t["phase1"] = p; t["phase2"] = p
        }
        return R.Tunnel(id: UUID().uuidString, name: n, kind: kind, leads: leads, facts: R.facts(t), status: s)
    }
    static func reg(_ net: String, _ sub: String, _ city: String, _ ip: String, _ s: R.Gateway.Status = .ok, _ t: [R.Tunnel] = []) -> R.Region {
        R.Region(id: net + city, name: city, network: net, subnet: sub, networkID: net + sub, gateways: [.init(id: net + city + ip, ip: ip, name: "", status: s, tunnels: t)])
    }
    public static func book(_ n: Int) -> SASEBook {
        var b = SASEBook()
        let all: [(String, SASETenant.Region, String?, [R.Region])] = [
            ("Corp", .eu, "Example Group", [
                reg("Europe", "10.60.0.0/16", "Madrid", "203.0.113.20", .ok, [tun("Branch", "ipsec", ["10.140.0.0/16", "10.141.0.0/16"], "198.51.100.7", .failed), tun("DataCenter", "ipsec", ["10.130.0.0/16"], "198.51.100.40")]),
                reg("Europe", "10.60.0.0/16", "Oslo", "203.0.113.41", .ok, [tun("Laptops", "openvpn", [], "")]),
                reg("Services", "10.61.0.0/16", "Dublin", "203.0.113.61", .ok, [tun("CloudVPC", "wireguard", ["10.150.0.0/20"], "198.51.100.90")])]),
            ("Retail", .us, "Example Group", [reg("Stores", "10.61.0.0/16", "Denver", "203.0.113.80", .ok, [tun("Warehouse", "ipsec", ["192.168.40.0/24"], "198.51.100.121")]), reg("Head office", "10.64.0.0/16", "Phoenix", "203.0.113.82")]),
            ("Logistics", .au, "Example Group", [reg("Harbour", "10.70.0.0/16", "Perth", "203.0.113.90", .unknown)]),
            ("Partner Labs", .us, nil, [reg("Lab", "10.60.0.0/16", "Toronto", "203.0.113.99", .ok, [tun("Bench", "ipsec", ["172.20.0.0/16"], "198.51.100.200")])]),
            ("Nordics", .eu, nil, [reg("Main", "10.80.0.0/16", "Helsinki", "203.0.113.130")]),
        ]
        for (name, r, o, regions) in all.prefix(n) {
            var t = SASETenant(name: name, source: .web("https://mcp.example.com/mcp"), region: r, workspace: name.lowercased().replacingOccurrences(of: " ", with: ""))
            t.organization = n > 1 ? o : nil
            t.changes = name == "Nordics" ? nil : true
            b.tenants.append(t)
            b.last[t.id.uuidString] = .init(reading: SASEReading(regions: regions, applications: []), at: Date())
        }
        return b
    }
    public static func more(_ r: SASEReading) -> SASEMore {
        var m = SASEMore()
        let g = ["All Employees", "Engineering", "Finance", "Administrators"]
        for n in r.byNetwork {
            var x = SASEMore.Network()
            x.enhanced = false
            x.firewall = .init(on: true, allows: false, rules: [])
            m.networks[n.id] = x
        }
        m.groups = g.map { .init(id: $0, name: $0, isDefault: false, users: [], networks: r.byNetwork.map(\.name), applications: []) }
        return m
    }
}
