import Foundation

// On Linux the background service has the receiver, so that it goes on
// without a window and on servers without a desktop. The window and the
// `tunnels` command reach it over the control socket, which only its user
// can open. AI agents get none of this: `tunnels mcp` has no such command.

extension Incoming {
    /// The numbers and names that a command needs.
    public struct Change: Codable, Equatable, Sendable {
        public var id: UUID?
        /// The computer that waits, as it was shown to the person.
        public var request: PairingRequest?
        public var name: String?
        /// A service of that computer.
        public var service: ConnectService?
        /// Approving: the port here for each service, 0 for no. Allowing: one
        /// port, 0 for no; none: a free one is chosen.
        public var ports: [Int]?
        /// Where to listen, or this computer as the invited one sees it.
        public var address: String?
        public var port: Int?
        public var everyNetwork: Bool?
        /// Only with post-quantum encryption, or not.
        public var postQuantum: Bool?

        public init(id: UUID? = nil, request: PairingRequest? = nil, name: String? = nil, service: ConnectService? = nil, ports: [Int]? = nil,
                    address: String? = nil, port: Int? = nil, everyNetwork: Bool? = nil, postQuantum: Bool? = nil) {
            self.id = id
            self.request = request
            self.name = name
            self.service = service
            self.ports = ports
            self.address = address
            self.port = port
            self.everyNetwork = everyNetwork
            self.postQuantum = postQuantum
        }
    }

    public struct Report: Codable, Equatable, Sendable {
        public var now: Snapshot
        /// Free ports for what the computer that waits offers.
        public var suggested: [Int]?
        /// For "incoming-activity", the newest last.
        public var activity: [ConnectActivity]?
    }

    public static let commands = ["status", "on", "off", "address", "invite", "cancel", "approve", "refuse", "revoke", "allow", "rename", "encryption", "new-key", "activity"]
        .map { "incoming-" + $0 }

    public func handle(_ r: ControlRequest) -> ControlResponse {
        // `tunnels connect devices` only looks.
        if r.command == "connect-devices" { return devicesResponse() }
        let c = r.incoming ?? Change()
        var out = ControlResponse(ok: true)
        do {
            switch r.command {
            case "incoming-status", "incoming-activity": break
            case "incoming-on": try turnOn()
            case "incoming-off": try turnOff()
            case "incoming-address":
                guard let a = c.address, let p = c.port else { throw Problem.badPorts }
                try setAddress(a, port: p, everyNetwork: c.everyNetwork == true)
            case "incoming-invite":
                guard let a = c.address, ConnectService.isHost(a), (1...65535).contains(c.port ?? 1) else {
                    return ControlResponse(ok: false, message: "That is not an address another computer can use: \(SafeText.line(c.address ?? "")).")
                }
                out.invitation = try invite(host: a, port: c.port).text
            case "incoming-cancel": cancelInvitation()
            case "incoming-approve":
                guard let r = c.request, let ports = c.ports else { throw Problem.noSuchRequest }
                try approve(r, name: c.name, ports: ports)
            case "incoming-refuse":
                guard let r = c.request else { throw Problem.noSuchRequest }
                try refuse(r)
            case "incoming-revoke":
                guard let id = c.id else { throw Problem.notFound }
                try revoke(id)
            case "incoming-allow":
                guard let id = c.id, let s = c.service else { throw Problem.notFound }
                let port = c.ports?.first ?? IncomingPorts.suggest(for: s, taken: snapshot.takenPorts.union(otherPorts()).union(offeredPorts))
                if c.ports == nil && port == 0 { throw Problem.badPorts }
                try allow(s, of: id, at: port)
            case "incoming-rename":
                guard let id = c.id, let n = c.name else { throw Problem.badName }
                try rename(id, to: n)
            case "incoming-encryption":
                guard let id = c.id, let on = c.postQuantum else { throw Problem.notFound }
                try requirePostQuantum(id, on)
            case "incoming-new-key": try newIdentity()
            default: return ControlResponse(ok: false, message: "Unknown command.")
            }
        } catch {
            out.ok = false
            out.message = (error as? Problem).map(Wording.incoming) ?? "The change could not be made. Try again."
        }
        var report = Report(now: snapshot)
        if let a = report.now.asking { report.suggested = IncomingPorts.suggest(for: a.services, taken: report.now.takenPorts.union(otherPorts()).union(offeredPorts)) }
        if r.command == "incoming-activity" { report.activity = activity }
        out.incoming = report
        return out
    }

    private func devicesResponse() -> ControlResponse {
        let s = snapshot
        guard s.on else { return ControlResponse(ok: false, message: s.problem ?? Self.offHelp) }
        return ControlResponse(ok: true, connect: s.computers.map { c in
            ConnectStatus(id: c.id, name: c.name, address: "", state: s.connected.contains(c.id) ? "up" : "offline",
                          status: s.connected.contains(c.id) ? "Connected" : "Not connected",
                          services: s.list(c).map { .init(service: $0.service, macPort: $0.localPort ?? 0, answers: $0.look == .available ? true : $0.look == .noAnswer ? false : nil) })
        })
    }

    #if os(macOS)
    static let offHelp = "Incoming connections are off. Turn them on in Tunnels, under Incoming."
    #else
    static let offHelp = "No computer can connect here: it is off. To let one in: tunnels connect invite"
    #endif
}
