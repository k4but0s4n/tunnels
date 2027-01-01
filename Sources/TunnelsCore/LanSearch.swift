import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// "Find on your network": the machines on the network that this computer is
/// on. It runs only when the person presses it. It opens a connection to three
/// ports of each address and closes it again: nothing is sent, and nobody is
/// logged in. No address outside a home or office network can be asked, nor
/// one behind a VPN. Another network behind the same router is asked only when
/// the person typed or ticked it.
public enum LanSearch {
    public static let ssh = 22, proxmox = 8006
    /// Where ESXi says what it is by itself.
    public static let esxi = 902
    /// Connections at a time, seconds for each, and seconds between searches.
    static let together = 32
    static let wait: TimeInterval = 1
    public static let pause: TimeInterval = 60

    static func number(_ address: String) -> UInt32? {
        ServerKey.ipv4(address).map { $0.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
    }
    static func address(_ n: UInt32) -> String { [24, 16, 8, 0].map { String(n >> UInt32($0) & 255) }.joined(separator: ".") }

    /// 10.x, 172.16 to 172.31 and 192.168.x. Not 100.64.x, which Tailscale
    /// and phone companies use, and not 169.254.x.
    static func isHome(_ n: UInt32) -> Bool { n >> 24 == 10 || n >> 20 == 0xAC1 || n >> 16 == 0xC0A8 }

    /// A network that can be searched.
    public struct Place: Hashable, Sendable, Identifiable {
        public let interface: String
        /// This computer's own address there.
        public let own: String
        let first: UInt32, bits: Int
        /// Only the part around this computer, as the whole is too big.
        public let isPart: Bool
        /// Another network, that the router of this one leads to.
        public var isRouted = false
        public var id: String { isRouted ? "over " + interface + " " + range : interface + " " + own }
        /// "192.168.1.0/24"
        public var range: String { "\(LanSearch.address(first))/\(bits)" }
        var last: UInt32 { first | (bits >= 32 ? 0 : UInt32.max >> UInt32(bits)) }
        /// Each address in it, without the network's own two and this computer's.
        public var addresses: [String] { (first...last).map(LanSearch.address).filter(may) }

        /// Whether an address may be asked. Looked at again right before each
        /// connection.
        public func may(_ address: String) -> Bool {
            guard let n = LanSearch.number(address), LanSearch.isHome(n), n > first, n < last, address != own else { return false }
            return true
        }
    }

    /// Those of this computer's networks that can be searched: on its own
    /// Wi-Fi or cable, never a VPN's, a container's or a virtual machine's.
    public static func places(_ all: [LocalNetwork]) -> [Place] {
        var seen = Set<String>()
        return all.compactMap { n in
            guard n.interface.hasPrefix("en"), !n.interface.dropFirst(2).isEmpty, n.interface.dropFirst(2).allSatisfy(\.isNumber),
                  (1...30).contains(n.bits), let own = number(n.address), isHome(own) else { return nil }
            let bits = max(24, n.bits), first = own & (UInt32.max << UInt32(32 - bits))
            let p = Place(interface: n.interface, own: n.address, first: first, bits: bits, isPart: n.bits < 24)
            // On cable and Wi-Fi at once: the same network, searched once.
            return seen.insert(p.range).inserted ? p : nil
        }
    }

    /// Networks that one search asks at most.
    public static let most = 8

    /// What the person typed for another network: "10.40.20.0/24", "10.40.20.x",
    /// "10.40.20." or an address in it. Nil: words say why not.
    public static func range(_ typed: String) -> (range: String?, problem: String?) {
        let t = typed.trimmingCharacters(in: .whitespaces).lowercased()
        let parts = t.split(separator: "/", omittingEmptySubsequences: false)
        let wrong = "Type a network such as 10.40.20.0/24 or 10.40.20.x."
        guard (1...2).contains(parts.count) else { return (nil, wrong) }
        var a = String(parts[0])
        if a.hasSuffix(".x") || a.hasSuffix(".*") { a = String(a.dropLast()) + "0" } else if a.hasSuffix(".") { a += "0" } else if a.filter({ $0 == "." }).count == 2 { a += ".0" }
        guard let n = number(a) else { return (nil, wrong) }
        var bits = 24
        if parts.count == 2 { guard let b = Int(parts[1]), (1...32).contains(b), String(b) == parts[1] else { return (nil, wrong) }; bits = b }
        guard isHome(n) else { return (nil, "Only home and office networks can be searched: those that start with 10, 172.16 to 172.31, or 192.168.") }
        guard bits >= 24 else { return (nil, "That is too big for one search. Add a part of it, such as \(address(n & 0xFFFF_FF00))/24.") }
        guard bits <= 30 else { return (nil, wrong) }
        return ("\(address(n & (UInt32.max << UInt32(32 - bits))))/\(bits)", nil)
    }

    /// Another network, over the Wi-Fi or cable that `here` is on. Nil when it
    /// can't be searched, or is one that this computer is on itself.
    public static func routed(_ range: String, over here: [Place]) -> Place? {
        guard let via = here.first, let r = self.range(range).range, r == range else { return nil }
        let p = r.split(separator: "/")
        guard let n = number(String(p[0])), let bits = Int(p[1]), !here.contains(where: { $0.first <= n && $0.last >= n | (UInt32.max >> UInt32(bits)) }) else { return nil }
        return Place(interface: via.interface, own: via.own, first: n, bits: bits, isPart: false, isRouted: true)
    }

    /// Networks of servers in the person's lists that this computer isn't on,
    /// with the servers they come from. `servers`: address and name.
    public static func suggested(_ servers: [(address: String, name: String)], here: [Place], typed: [String]) -> [(range: String, names: [String])] {
        var out: [String: [String]] = [:]
        for s in servers {
            guard let n = number(s.address), isHome(n), let r = range(s.address).range, !typed.contains(r), !here.contains(where: { $0.first <= n && n <= $0.last }) else { continue }
            if out[r]?.contains(s.name) != true { out[r, default: []].append(s.name) }
        }
        return out.sorted { number(String($0.key.split(separator: "/")[0])) ?? 0 < number(String($1.key.split(separator: "/")[0])) ?? 0 }.map { ($0.key, $0.value.sorted()) }
    }

    /// Whether the network that a search goes over is still there.
    static func isHere(_ p: Place, _ now: [LocalNetwork]) -> Bool {
        let l = places(now)
        return p.isRouted ? l.contains { $0.interface == p.interface && $0.own == p.own } : l.contains(p)
    }

    /// The connections that a search of these will open.
    public static func count(_ p: Place, known: Set<String>, asked: Set<String>) -> Int { p.addresses.reduce(0) { $0 + (known.contains($1) || asked.contains($1) ? 2 : 3) } }

    public struct Machine: Equatable, Sendable, Identifiable {
        public let address: String
        public var name: String?
        /// Something answers on port 22, and what it says it is.
        public var hasSSH = false
        public var system: String?
        public var hasProxmox = false, hasESXi = false
        /// Something of its own answers.
        public var isKnown: Bool { hasSSH || hasProxmox || hasESXi }
        public var id: String { address }
        public init(address: String, name: String? = nil, hasSSH: Bool = false, system: String? = nil, hasProxmox: Bool = false, hasESXi: Bool = false) {
            (self.address, self.name, self.hasSSH, self.system, self.hasProxmox, self.hasESXi) = (address, name, hasSSH, system, hasProxmox, hasESXi)
        }
        /// "192.168.1.20, SSH, Ubuntu"
        public var line: String {
            ([name == nil ? nil : address] + (hasSSH ? ["SSH"] : []) + [system] + (hasProxmox ? ["Proxmox"] : []) + (hasESXi ? ["ESXi"] : []) + (isKnown ? [] : ["No SSH"])).compactMap { $0 }.joined(separator: ", ")
        }
    }

    /// With SSH, Proxmox or ESXi first, then by address.
    public static func sorted(_ l: some Sequence<Machine>) -> [Machine] {
        l.sorted { a, b in (a.isKnown ? 0 : 1, number(a.address) ?? 0) < (b.isKnown ? 0 : 1, number(b.address) ?? 0) }
    }

    /// The system in an SSH server's first line. Only words from this list
    /// are ever shown, whatever the line says. Nil: it isn't SSH at all.
    static func system(_ line: String) -> (isSSH: Bool, name: String?) {
        guard line.hasPrefix("SSH-") else { return (false, nil) }
        let l = line.lowercased()
        let known = [("ubuntu", "Ubuntu"), ("raspbian", "Raspberry Pi OS"), ("debian", "Debian"), ("freebsd", "FreeBSD"), ("openssh_for_windows", "Windows"), ("dropbear", "a small device")]
        return (true, known.first { l.contains($0.0) }?.1)
    }

    /// "220 VMware Authentication Daemon Version 1.10: SSL Required, …"
    static func isESXi(_ line: String) -> Bool { line.hasPrefix("220 VMware Authentication Daemon") }

    /// A name from the network's name server. Anyone there may have chosen
    /// it, so only a plain one counts, and it is only a label.
    static func plainName(_ s: String) -> String? {
        let n = Wording.shortHost(s)
        let fine = n.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == 0x2D || $0 == 0x5F }
        return fine && (1...63).contains(n.utf8.count) && !n.hasPrefix("-") && !n.allSatisfy(\.isNumber) ? n : nil
    }

    /// The machines in `arp -an` that answered on this network. One without
    /// any open port is only found this way.
    static func neighbours(_ text: String, in place: Place) -> [String] {
        text.split(separator: "\n").prefix(5000).compactMap { l in
            let w = l.split(separator: " ")
            guard w.count >= 6, w[1].hasPrefix("("), w[1].hasSuffix(")"), w[2] == "at", w[3].contains(":"), w[3] != "ff:ff:ff:ff:ff:ff",
                  w[4] == "on", w[5] == place.interface else { return nil }
            let a = String(w[1].dropFirst().dropLast())
            return place.may(a) ? a : nil
        }
    }

    public enum Reply: Equatable, Sendable {
        /// `line`: what an SSH server, or an ESXi, said first.
        case open(line: String)
        /// It said no: a machine is there.
        case refused
        case silent
        /// This computer didn't let the connection out.
        case blocked
    }

    #if canImport(Darwin)
    /// Opens a connection to each address and port once. Blocks until all are
    /// done or `stop` says so. `may` is asked right before each connection.
    static func ask(_ jobs: [(address: String, port: Int)], over interface: String, wait: TimeInterval = LanSearch.wait, reads: Set<Int> = [ssh, esxi], may: (String) -> Bool,
                    stop: () -> Bool, got: (String, Int, Reply) -> Void) {
        struct Open { var fd: Int32, address: String, port: Int, began: Date, until: Date, reads = false, bytes: [UInt8] = [] }
        let index = if_nametoindex(interface)
        guard index != 0 else { return }
        var next = jobs.startIndex, now: [Open] = []
        defer { now.forEach { close($0.fd) } }
        func why(_ e: Int32, _ began: Date) -> Reply {
            if e == ECONNREFUSED || e == ECONNRESET { return .refused }
            // An address with nobody behind it takes a while to say so.
            return [EHOSTUNREACH, EPERM, EACCES, ENETUNREACH].contains(e) && Date().timeIntervalSince(began) < 0.02 ? .blocked : .silent
        }
        while !stop(), next < jobs.endIndex || !now.isEmpty {
            while now.count < together, next < jobs.endIndex {
                let j = jobs[next]
                next += 1
                guard may(j.address), let ip = number(j.address) else { continue }
                let fd = socket(AF_INET, SOCK_STREAM, 0)
                guard fd >= 0 else { got(j.address, j.port, .silent); continue }
                var i = index
                // Only out of this network's own interface, never into a VPN.
                guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
                      setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &i, socklen_t(MemoryLayout<UInt32>.size)) == 0 else { close(fd); got(j.address, j.port, .silent); continue }
                var a = sockaddr_in()
                a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                a.sin_family = sa_family_t(AF_INET)
                a.sin_port = in_port_t(UInt16(clamping: j.port).bigEndian)
                a.sin_addr.s_addr = ip.bigEndian
                let began = Date()
                let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
                if r != 0, errno != EINPROGRESS { let e = errno; close(fd); got(j.address, j.port, why(e, began)); continue }
                now.append(Open(fd: fd, address: j.address, port: j.port, began: began, until: began.addingTimeInterval(wait)))
            }
            var p = now.map { pollfd(fd: $0.fd, events: Int16($0.reads ? POLLIN : POLLOUT), revents: 0) }
            _ = poll(&p, nfds_t(p.count), 100)
            for i in p.indices.reversed() {
                var o = now[i]
                var done: Reply?
                if p[i].revents == 0 {
                    // One that is open and says nothing is still a machine.
                    if Date() >= o.until { done = o.reads ? .open(line: "") : .silent }
                } else if !o.reads {
                    var e: Int32 = 0, n = socklen_t(MemoryLayout<Int32>.size)
                    if getsockopt(o.fd, SOL_SOCKET, SO_ERROR, &e, &n) != 0 { e = errno }
                    if e != 0 { done = why(e, o.began) } else if !reads.contains(o.port) { done = .open(line: "") } else { (o.reads, o.until) = (true, Date().addingTimeInterval(wait)) }
                } else {
                    var b = [UInt8](repeating: 0, count: 255)
                    let n = recv(o.fd, &b, b.count, 0)
                    if n > 0 { o.bytes += b.prefix(n) }
                    if n <= 0 && errno != EAGAIN || n == 0 || o.bytes.contains(10) || o.bytes.count >= 255 { done = .open(line: String(decoding: o.bytes.prefix(255).prefix { $0 != 10 && $0 != 13 }, as: UTF8.self)) }
                }
                if let done { close(o.fd); now.remove(at: i); got(o.address, o.port, done) } else { now[i] = o }
            }
        }
    }

    /// What a search asks of this computer and the network. The tests and
    /// nothing else put something else in.
    public struct Wire: Sendable {
        public var networks: @Sendable () -> [LocalNetwork]
        public var ask: @Sendable (_ jobs: [(address: String, port: Int)], _ place: Place, _ stop: @Sendable () -> Bool, _ got: (String, Int, Reply) -> Void) -> Void
        /// `arp -an`
        public var table: @Sendable () -> String
        public var name: @Sendable (String) -> String?
        public init(networks: @escaping @Sendable () -> [LocalNetwork], ask: @escaping @Sendable ([(address: String, port: Int)], Place, @Sendable () -> Bool, (String, Int, Reply) -> Void) -> Void,
                    table: @escaping @Sendable () -> String, name: @escaping @Sendable (String) -> String?) {
            (self.networks, self.ask, self.table, self.name) = (networks, ask, table, name)
        }

        public static let real = Wire(
            networks: { LocalNetwork.list() },
            ask: { jobs, place, stop, got in LanSearch.ask(jobs, over: place.interface, may: place.may, stop: stop, got: got) },
            table: { Spawn.run("/usr/sbin/arp", ["-an"]).map(\.stdout) ?? "" },
            name: { LanSearch.lookUp($0) })
    }

    /// The name that the network's name server has for an address.
    static func lookUp(_ address: String) -> String? {
        guard let ip = number(address), isHome(ip) else { return nil }
        var a = sockaddr_in(), name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        a.sin_family = sa_family_t(AF_INET)
        a.sin_addr.s_addr = ip.bigEndian
        let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getnameinfo($0, socklen_t(MemoryLayout<sockaddr_in>.size), &name, socklen_t(name.count), nil, 0, NI_NAMEREQD) } }
        return r == 0 ? plainName(String(cString: name)) : nil
    }

    /// The address on a home or office network that a saved name stands for.
    public static func resolve(_ host: String) -> String? {
        if let n = number(host) { return isHome(n) ? host : nil }
        guard ServerKey(host: host, port: ssh).isPrivate, ConnectService.isHost(host), !host.contains(":") else { return nil }
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_STREAM
        guard getaddrinfo(host, nil, &hints, &list) == 0, let a = list?.pointee.ai_addr else { return nil }
        defer { freeaddrinfo(list) }
        let n = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
        return isHome(n) ? address(n) : nil
    }

    public enum Ending: Equatable, Sendable {
        case done, stopped
        /// This computer is on another network now.
        case moved
        /// macOS lets nothing out to the network.
        case blocked
        /// Another network, and nothing there answered: a firewall may be
        /// between the two, or there is no such network.
        case nothing
    }

    /// One search. Blocks: not for the main thread. `known`: the addresses of
    /// servers in the person's lists, whose port 22 is left alone. `asked`:
    /// what port 22 said a moment ago, which isn't asked again.
    public static func run(_ place: Place, known: Set<String>, asked: [String: Reply] = [:], wire: Wire = .real, stop: @escaping @Sendable () -> Bool,
                           step: (_ done: Int, _ of: Int, _ found: [Machine]) -> Void) -> (ending: Ending, found: [Machine], asked: [String: Reply]) {
        var found: [String: Machine] = [:], said = asked, count = 0, blocked = 0, answers = 0
        func here() -> Bool { isHere(place, wire.networks()) }
        func take(_ a: String, _ port: Int, _ r: Reply) {
            switch r {
            case .open(let line):
                var m = found[a] ?? Machine(address: a)
                if port == proxmox { m.hasProxmox = true } else if port == esxi { m.hasESXi = isESXi(line) } else {
                    let s = system(line)
                    m.hasSSH = s.isSSH
                    m.system = s.name
                    said[a] = r
                }
                found[a] = m
            case .refused: if found[a] == nil { found[a] = Machine(address: a) }
            case .blocked: blocked += 1
            case .silent: break
            }
        }
        guard here() else { return (.moved, [], asked) }
        for (a, r) in asked where place.may(a) && !known.contains(a) { take(a, ssh, r) }
        let all = place.addresses
        let jobs = all.filter { !known.contains($0) && asked[$0] == nil }.map { (address: $0, port: ssh) } + [proxmox, esxi].flatMap { p in all.map { (address: $0, port: p) } }
        // In parts, to see in time that this computer has moved.
        for start in stride(from: 0, to: jobs.count, by: 64) {
            if stop() { return (.stopped, sorted(found.values), said) }
            guard here() else { return (.moved, sorted(found.values), said) }
            wire.ask(Array(jobs[start..<min(jobs.count, start + 64)]), place, stop) { a, p, r in
                guard place.may(a) else { return }
                count += 1
                take(a, p, r)
                if r != .silent, r != .blocked { answers += 1 }
                step(count, jobs.count, sorted(found.values))
            }
        }
        if stop() { return (.stopped, sorted(found.values), said) }
        guard here() else { return (.moved, sorted(found.values), said) }
        if place.isRouted {
            // A firewall that says no for each address isn't a machine on each.
            let no = found.values.filter { !$0.isKnown }
            if no.count * 10 >= all.count * 8 { for m in no { found[m.address] = nil } }
        } else {
            // Only of the own network: through a router nobody else is known.
            for a in neighbours(wire.table(), in: place) where found[a] == nil { found[a] = Machine(address: a) }
        }
        let names = Names(), group = DispatchGroup(), q = DispatchQueue(label: "tunnels.names", attributes: .concurrent), room = DispatchSemaphore(value: 8)
        let until = DispatchTime.now() + 4
        for a in found.keys {
            guard room.wait(timeout: until) == .success else { break }
            q.async(group: group) { names.set(a, wire.name(a).flatMap(plainName)); room.signal() }
        }
        // A name server that is slow costs names, not the result.
        _ = group.wait(timeout: until)
        for (a, n) in names.all { found[a]?.name = n }
        if place.isRouted { return (found.isEmpty ? .nothing : .done, sorted(found.values), said) }
        return (answers == 0 && !jobs.isEmpty && blocked * 10 >= jobs.count * 8 ? .blocked : .done, sorted(found.values), said)
    }

    private final class Names: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String: String] = [:]
        func set(_ a: String, _ n: String?) { lock.lock(); list[a] = n; lock.unlock() }
        var all: [String: String] { lock.lock(); defer { lock.unlock() }; return list }
    }
    #endif
}
