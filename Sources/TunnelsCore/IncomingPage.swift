import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// What the Incoming page shows and proposes. The page itself only draws it.

/// One service of a paired computer.
public struct IncomingService: Identifiable, Equatable, Sendable {
    public enum Look: Equatable, Sendable {
        /// Something answered on the other computer.
        case available
        /// The port is open, or about to be; no answer yet.
        case checking
        /// Connected, but nothing answers there.
        case noAnswer
        /// The port could not be opened here: port-in-use and the like.
        case refused(String)
        case notConnected
        /// Offered, and the owner hasn't answered.
        case asks
        /// The owner said no.
        case off
    }
    public struct ID: Hashable, Sendable { public let computer: UUID, service: ConnectService }

    public let id: ID
    public var service: ConnectService { id.service }
    /// The port on 127.0.0.1 here; nil while it isn't allowed.
    public let localPort: Int?
    public let look: Look
    /// An SSH server answered, or it is the usual SSH port.
    public let isSSH: Bool
    /// It can be allowed now: only what is offered at this moment can.
    public let canAllow: Bool
}

extension Incoming.Snapshot {
    /// A computer's services: the allowed ones, those that wait for an
    /// answer, then those that were turned off.
    public func list(_ c: ConnectFile.PairedComputer) -> [IncomingService] {
        let up = connected.contains(c.id)
        let allowed = c.services.map { s -> IncomingService in
            let state = services[c.id]?[s.localPort]
            var ssh = s.service.port == 22
            let look: IncomingService.Look
            switch state {
            case _ where !up: look = .notConnected
            case .available(let isSSH)?: look = .available; ssh = isSSH
            case .unreachable?: look = .noAnswer
            case .refused(let r)?: look = .refused(r)
            case .open?, .closed?, nil: look = .checking
            }
            return .init(id: .init(computer: c.id, service: s.service), localPort: s.localPort, look: look, isSSH: ssh, canAllow: true)
        }
        let asks = waiting(c)
        let offered = offers[c.id] ?? []
        let off = (c.refused ?? []).filter { !up || offered.contains($0) }
        return allowed
            + asks.map { .init(id: .init(computer: c.id, service: $0), localPort: nil, look: .asks, isSSH: $0.port == 22, canAllow: true) }
            + off.map { .init(id: .init(computer: c.id, service: $0), localPort: nil, look: .off, isSSH: $0.port == 22, canAllow: offered.contains($0)) }
    }

    /// Ports that a new service can't have: the receiver's own and those of
    /// the other services.
    public var takenPorts: Set<Int> { Set(computers.flatMap { $0.services.map(\.localPort) } + [port]) }

    /// The computer that a port here leads to, when Connect opened it.
    public func leads(_ s: ConnectService) -> String? { ConnectFile.leads(s, computers) }

    /// What the owner should know of a computer's encryption, if anything.
    public func encryptionNote(_ c: ConnectFile.PairedComputer) -> String? {
        let name = SafeText.line(c.name)
        if tooWeak?.contains(c.id) == true, c.postQuantum == true {
            return "\(name) was kept out: you require post-quantum encryption, and its ssh didn\u{2019}t offer the NIST standard. Update OpenSSH there to 9.9 or later."
        }
        guard connected.contains(c.id), let x = exchanges?[c.id], !KeyExchange(x).isPostQuantum else { return nil }
        return "\(name) connects with standard encryption. Someone who records it today could read it later with a quantum computer. Update OpenSSH there to 9.9 or later, and connect again."
    }

    /// "Post-quantum, ML-KEM-768 with X25519". Nil while it isn't connected.
    public func encryptionLine(_ c: ConnectFile.PairedComputer) -> String? {
        guard connected.contains(c.id), let x = exchanges?[c.id] else { return nil }
        return (KeyExchange(x).isPostQuantum ? "Post-quantum, " : "Standard, ") + KeyExchange.words(x)
    }

    /// "2 of 3", or "" with nobody paired.
    public var countLine: String { computers.isEmpty ? "" : "\(connected.count) of \(computers.count)" }
}

public enum IncomingPorts {
    /// A program that has the port on every address counts too.
    public static func isFree(_ port: Int) -> Bool {
        TunnelValidator.isLocalPortFree(port) && TunnelValidator.isPortFree(port, on: "0.0.0.0")
    }

    /// A port here for a service: its own number when that is free, 2223 and
    /// up for SSH, so that it isn't taken for this computer's own.
    public static func suggest(for s: ConnectService, taken: Set<Int>, isFree: (Int) -> Bool = Self.isFree) -> Int {
        let first = s.port == 22 ? 2223 : s.port < 1024 ? s.port + 8000 : s.port
        for p in first...65535 where !taken.contains(p) && isFree(p) { return p }
        for p in 1024..<first where !taken.contains(p) && isFree(p) { return p }
        return 0
    }

    /// One for each service, none twice.
    public static func suggest(for all: [ConnectService], taken: Set<Int>, isFree: (Int) -> Bool = Self.isFree) -> [Int] {
        var taken = taken
        return all.map { s in
            let p = suggest(for: s, taken: taken, isFree: isFree)
            taken.insert(p)
            return p
        }
    }
}

/// A network this computer is on.
public struct LocalNetwork: Hashable, Sendable {
    /// "en0"
    public let interface: String
    public let address: String
    /// How many bits of it name the network: 24 for 255.255.255.0.
    public var bits = 24

    /// "192.168.1.0/24"
    public var range: String {
        let n = address.split(separator: ".").reduce(UInt32(0)) { $0 << 8 | (UInt32($1) ?? 0) } & (bits == 0 ? 0 : ~UInt32(0) << UInt32(32 - bits))
        return [24, 16, 8, 0].map { String(n >> UInt32($0) & 255) }.joined(separator: ".") + "/\(bits)"
    }

    /// Whether an address is on one of these networks. Nil when that can't be
    /// told: a name, IPv6, or a public address.
    public static func has(_ host: String, _ all: [LocalNetwork]) -> Bool? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard parts.count == 4, host.split(separator: ".").count == 4 else { return nil }
        if all.contains(where: { LocalNetwork(interface: "", address: host, bits: $0.bits).range == $0.range }) { return true }
        let own = parts[0] == 10 || parts[0] == 192 && parts[1] == 168 || parts[0] == 172 && (16...31).contains(parts[1]) || parts[0] == 100 && (64...127).contains(parts[1])
        return own ? false : nil
    }

    /// The IPv4 addresses that others could reach, without this computer's
    /// own and those that only mean "no network".
    public static func list() -> [LocalNetwork] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var out: [LocalNetwork] = []
        var next = first
        while let i = next {
            next = i.pointee.ifa_next
            guard let a = i.pointee.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET), i.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(a, socklen_t(MemoryLayout<sockaddr_in>.size), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let bits = i.pointee.ifa_netmask.map { m in m.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr.nonzeroBitCount } }
            let n = LocalNetwork(interface: String(cString: i.pointee.ifa_name), address: String(cString: name), bits: bits ?? 24)
            if !n.address.hasPrefix("127."), !n.address.hasPrefix("169.254."), !out.contains(n) { out.append(n) }
        }
        // Networks made for containers and virtual machines come last.
        let inner = ["docker", "br-", "veth", "virbr", "podman", "lxc"]
        return out.filter { n in !inner.contains { n.interface.hasPrefix($0) } } + out.filter { n in inner.contains { n.interface.hasPrefix($0) } }
    }
}

extension Invitation {
    /// The same invitation for another way to this computer.
    public func at(host: String, port: Int) throws -> Invitation { try Invitation(host: host, port: port, hostKey: hostKey, token: token) }
}
