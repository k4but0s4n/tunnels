import Foundation

/// What is typed over the Tunnels page, and what its Filter button is set to.
public struct TunnelFilter: Equatable, Sendable {
    public enum State: Int, CaseIterable, Sendable {
        case up, down, paused
        public var title: String { ["Up", "Not up", "Paused"][rawValue] }
    }

    public var text = ""
    public var states: Set<State> = []
    /// Lowercased, as groups are the same whatever their case.
    public private(set) var groups: Set<String> = []

    public init(text: String = "", states: Set<State> = [], groups: [String] = []) {
        (self.text, self.states, self.groups) = (text, states, Set(groups.map { $0.lowercased() }))
    }

    private var hasText: Bool { !text.trimmingCharacters(in: .whitespaces).isEmpty }
    /// How many boxes are ticked, without the text.
    public var count: Int { states.count + groups.count }
    public var isOn: Bool { count > 0 || hasText }

    public func has(group: String) -> Bool { groups.contains(group.lowercased()) }
    public mutating func toggle(_ s: State) { if states.remove(s) == nil { states.insert(s) } }
    public mutating func toggle(group: String) { if groups.remove(group.lowercased()) == nil { groups.insert(group.lowercased()) } }

    /// Without the groups that are gone: they couldn't be switched off, and
    /// would empty the page.
    public func kept(in all: [String]) -> TunnelFilter {
        var f = self
        f.groups.formIntersection(all.map { $0.lowercased() })
        return f
    }

    public static func state(of s: TunnelState) -> State { s.isUp ? .up : s == .paused ? .paused : .down }

    public func matches(_ t: Tunnel, group: String, state: State) -> Bool {
        guard (states.isEmpty || states.contains(state)) && (groups.isEmpty || has(group: group)) else { return false }
        return !hasText || FindText.matches(text, Self.own(t, group) + t.forwards.flatMap(Self.words))
    }

    /// The text is about ports of it, and not about the tunnel itself: its
    /// ports show.
    public func findsPort(in t: Tunnel, group: String) -> Bool { hasText && !FindText.matches(text, Self.own(t, group)) }

    private static func own(_ t: Tunnel, _ group: String) -> [String] { [t.name, t.host, t.user, group] }
    private static func words(_ f: Forward) -> [String] {
        [Wording.portName(f), Wording.portHere(f), Wording.portThere(f), f.service, f.container, f.localName].compactMap { $0 }
    }
}

extension Wording {
    /// Ports whose name everyone knows, beside the services in `OpenWith`.
    private static let knownPorts = [21: "FTP", 22: "SSH", 25: "Mail", 53: "DNS", 80: "Web", 389: "LDAP", 443: "Web", 445: "Files (SMB)", 1433: "SQL Server",
                                     3389: "Remote Desktop", 5672: "RabbitMQ", 5900: "Screen Sharing", 9092: "Kafka", 11211: "Memcached"]

    /// What a forward is called in the list: its own name, else its
    /// container's, else what listens there, else its port.
    public static func portName(_ f: Forward) -> String {
        if let l = f.label, !l.isEmpty { return l }
        switch f.kind {
        case .dynamic: return "SOCKS proxy"
        case .remote: return knownPorts[f.targetPort] ?? "Port \(f.targetPort)"
        case .local:
            if let c = f.container, !c.isEmpty { return SafeText.line(c, limit: 60) }
            let s = OpenWith.service(of: f)
            if s != .web, s != .other { return s.title }
            if let k = knownPorts[f.targetPort] { return k }
            if let p = f.service, !p.isEmpty { return SafeText.line(p, limit: 60) }
            return f.targetSocket.map { ($0 as NSString).lastPathComponent } ?? "Port \(f.targetPort)"
        }
    }

    /// Its end on this computer.
    public static func portHere(_ f: Forward) -> String {
        guard f.kind == .remote else { return f.localName.map { "\($0).localhost:\(f.listenPort)" } ?? "localhost:\(f.listenPort)" }
        return (isLoopbackHost(f.targetHost) ? "localhost" : f.targetHost) + ":\(f.targetPort)"
    }

    /// Its end on the server, or on what the server reaches.
    public static func portThere(_ f: Forward) -> String {
        switch f.kind {
        case .dynamic: return "Anywhere"
        case .remote: return "Port \(f.listenPort)"
        case .local: return f.targetSocket ?? (isLoopbackHost(f.targetHost) ? "Port \(f.targetPort)" : "\(f.targetHost):\(f.targetPort)")
        }
    }

    /// Who can connect to it.
    public static func portUsers(_ f: Forward) -> String {
        guard f.kind == .remote else { return "Only \(here)" }
        if f.publicURL != nil { return "Anyone with its link" }
        return f.bindAddress.map(isLoopbackHost) ?? true ? "Only the server" : "Who can reach the server"
    }

    /// "2 connections"; "Not now"; nil when it isn't known.
    public static func portUse(_ n: Int?) -> String? { n.map { $0 == 0 ? "Not now" : count($0, "connection") } }

    /// "3 ports" and their names, or a single one's address and name.
    public static func portsCell(_ t: Tunnel) -> (line: String, under: String) {
        guard t.forwards.count != 1, !t.forwards.isEmpty else { return t.forwards.first.map { (portHere($0), portName($0)) } ?? ("No ports", "") }
        return (count(t.forwards.count, "port"), t.forwards.map(portName).joined(separator: ", "))
    }

    /// "No drops", "1 drop", over its bar.
    public static func dropsCell(_ n: Int, known: Bool) -> String { !known ? "No history" : n == 0 ? "No drops" : count(n, "drop") }

    /// "4 tunnels, 3 up".
    public static func tunnelsLine(_ n: Int, up: Int) -> String { count(n, "tunnel") + ", \(up) up" }

    public static let portsNote = "All ports of a tunnel share one connection. Adding or stopping one doesn\u{2019}t interrupt the others."
}
