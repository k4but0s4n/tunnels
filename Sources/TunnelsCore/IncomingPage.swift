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
            let n = LocalNetwork(interface: String(cString: i.pointee.ifa_name), address: String(cString: name))
            if !n.address.hasPrefix("127."), !n.address.hasPrefix("169.254."), !out.contains(n) { out.append(n) }
        }
        return out
    }
}

extension Invitation {
    /// The same invitation for another way to this Mac.
    public func at(host: String, port: Int) throws -> Invitation { try Invitation(host: host, port: port, hostKey: hostKey, token: token) }
}

extension Incoming {
    /// For `tunnels connect devices`. It only looks: approving and revoking
    /// are for the person at the window.
    public func handle(_ r: ControlRequest) -> ControlResponse {
        guard r.command == "connect-devices" else { return ControlResponse(ok: false, message: "Unknown command.") }
        let s = snapshot
        guard s.on else { return ControlResponse(ok: false, message: s.problem ?? "Incoming connections are off. Turn them on in Tunnels, under Incoming.") }
        return ControlResponse(ok: true, connect: s.computers.map { c in
            ConnectStatus(id: c.id, name: c.name, address: "", state: s.connected.contains(c.id) ? "up" : "offline",
                          status: s.connected.contains(c.id) ? "Connected" : "Not connected",
                          services: s.list(c).map { .init(service: $0.service, macPort: $0.localPort ?? 0, answers: $0.look == .available ? true : $0.look == .noAnswer ? false : nil) })
        })
    }
}
