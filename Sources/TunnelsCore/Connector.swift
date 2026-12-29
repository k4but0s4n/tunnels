import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// What a connector and its receiver tell each other over the connection
/// that carries the services.
enum ConnectorMessage {
    static let name = "tunnels-connect-services"

    private struct Offer: Encodable {
        let version = ReceiverEvent.version
        let services: [ConnectService]
    }
    private struct News: Decodable { let services: [ReceiverSettings.ApprovedService] }

    /// The command to run. It runs nothing on the Mac: it carries the offer,
    /// in base64 so that nothing in it means anything to a shell.
    static func command(offering s: [ConnectService]) -> String {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return name + " " + ((try? e.encode(Offer(services: s))) ?? Data()).base64EncodedString()
    }

    /// How a line with a part of the setup starts.
    static let setupStart = "{\"setup\":"
    private struct Setup: Codable { let setup: String }
    static func setupPart(_ line: String) -> Data? {
        (try? JSONDecoder().decode(Setup.self, from: Data(line.utf8))).flatMap { Data(base64Encoded: $0.setup) }
    }
    static func setupLine(_ part: Data) -> Data { Data("\(setupStart)\"\(part.base64EncodedString())\"}\n".utf8) }
    /// The receiver said that its app can keep the same setup.
    static func canSetup(_ line: String) -> Bool {
        struct Can: Decodable { let setup: Int? }
        return (try? JSONDecoder().decode(Can.self, from: Data(line.utf8)))?.setup == 1
    }

    /// The services that are allowed now, from a line the receiver wrote.
    static func news(_ line: String) -> [ReceiverSettings.ApprovedService]? {
        guard let n = try? JSONDecoder().decode(News.self, from: Data(line.utf8)), n.services.count <= ConnectService.most,
              n.services.allSatisfy(\.isValid) else { return nil }
        return n.services
    }
}

/// A paired Mac, as `tunnels connect status` shows it.
public struct ConnectStatus: Codable, Equatable, Sendable {
    public struct Service: Codable, Equatable, Sendable {
        public var service: ConnectService
        /// The port on the Mac, 0 while it isn't allowed there.
        public var macPort: Int
        /// Whether something answers here. Nil: not looked at.
        public var answers: Bool?
    }
    public var id: UUID
    public var name: String
    public var address: String
    /// As in "list": up, connecting, waiting, offline, failed or paused.
    public var state: String
    public var status: String
    public var problem: String?
    public var services: [Service]
    /// Turned off here: the Mac is not told about them.
    public var off: [ConnectService]?
    public var upSince: Double?
    public var logins: LoginBudget?
    /// For "connect-log".
    public var log: [String]?
}

/// The connections from this computer to the Macs it is paired with. The
/// supervisor that runs the tunnels runs these too.
///
/// What may be reached is decided here, by this computer's own list. The
/// Mac's news can only say on which port there an offered service appears,
/// or that it isn't allowed.
public final class Connector: @unchecked Sendable {
    private let store: ConnectStore
    private let pairing: Pairing
    private let supervisor: Supervisor
    private let queue = DispatchQueue(label: "tunnels.connector")
    private var macs: [ConnectFile.PairedMac] = []
    private var made: [Tunnel] = []
    private var problem: String?

    /// The connections changed: they need to be applied again.
    public var onChange: (() -> Void)?
    public var onLog: ((String) -> Void)?
    /// The setup, over the same connection: the computer can take it, and a
    /// part of its own. Called on the connector's queue.
    public var onSetupReady: ((UUID) -> Void)?
    public var onSetupPart: ((UUID, Data) -> Void)?
    public func sendSetup(_ parts: [Data], to id: UUID) -> Bool {
        parts.allSatisfy { supervisor.send(ConnectorMessage.setupLine($0), to: id) }
    }

    public init(directory: URL = AppPaths.directory, supervisor: Supervisor) {
        store = ConnectStore(url: directory.appendingPathComponent("connect.json"))
        pairing = Pairing(directory: directory)
        self.supervisor = supervisor
        supervisor.onReceiverLine = { [weak self] id, line in
            // Off the supervisor's queue: applying waits for it.
            self?.queue.async { self?.heard(id, line) }
        }
        queue.sync { load() }
    }

    /// For the supervisor, next to the other tunnels.
    public var tunnels: [Tunnel] { queue.sync { made } }

    /// Reads the file again: the `tunnels` command changed it.
    public func reload() {
        queue.sync { load() }
        onChange?()
    }

    /// Stops or starts the connection to one Mac, or to all.
    public func setStopped(_ id: UUID?, _ stopped: Bool) throws {
        try queue.sync {
            try store.change { f in
                for i in f.macs.indices where id == nil || f.macs[i].id == id { f.macs[i].stopped = stopped ? true : nil }
            }
            load()
        }
        onChange?()
        // One that gave up is tried again, and one that waits is tried now.
        guard !stopped else { return }
        for t in tunnels where id == nil || t.id == id {
            switch supervisor.info(t.id)?.state {
            case .failed?, .waiting?: supervisor.reconnect(t.id)
            default: break
            }
        }
    }

    public func status(probe: Bool = true) -> [ConnectStatus] {
        let macs = queue.sync { self.macs }
        return macs.map { m in
            let info = supervisor.info(m.id), state = info?.state ?? .paused
            var since: Double?
            if case .up(let d) = state { since = d.timeIntervalSince1970 }
            let b = supervisor.loginBudget(for: ServerKey(host: m.host, port: m.port))
            return ConnectStatus(
                id: m.id, name: m.name, address: SSHCommandBuilder.bracket(m.host) + ":\(m.port)", state: state.key,
                status: Wording.statusLine(state), problem: info?.lastProblem,
                services: m.services.map { s in
                    var answers: Bool?
                    if probe, s.service.isAtTheUsualAddress {
                        let fd = DemandRelay.connectLocal(port: s.service.port)
                        answers = fd != nil
                        if let fd { close(fd) }
                    }
                    return .init(service: s.service, macPort: s.localPort, answers: answers)
                },
                off: m.off, upSince: since, logins: LoginBudget(used: b.used, limit: b.limit, freesAt: b.freesAt))
        }
    }

    /// Answers `tunnels connect …`.
    public func handle(_ r: ControlRequest) -> ControlResponse {
        let id = r.name.flatMap(UUID.init(uuidString:))
        if r.name != nil && id == nil { return ControlResponse(ok: false, message: "Not a paired computer.") }
        switch r.command {
        case "connect-reload": reload()
        case "connect-start", "connect-stop":
            do { try setStopped(id, r.command == "connect-stop") } catch {
                return ControlResponse(ok: false, message: Wording.connectSettings(error))
            }
        // `tunnels connect pair` and the window log in themselves, once.
        case "connect-login":
            guard let t = r.tunnel else { return ControlResponse(ok: false, message: "Say which computer.") }
            let wait = supervisor.pairingLogin(to: ServerKey(host: t.host, port: t.port))
            return ControlResponse(ok: wait == nil, message: wait)
        // The list is the status without a connection to every service.
        case "connect-status", "connect-list", "connect-log": break
        default: return ControlResponse(ok: false, message: "Unknown command.")
        }
        if let p = queue.sync(execute: { problem }) { return ControlResponse(ok: false, message: p) }
        var s = status(probe: r.command == "connect-status")
        if r.command == "connect-log" { for i in s.indices { s[i].log = supervisor.info(s[i].id)?.log } }
        return ControlResponse(ok: true, connect: s)
    }

    // MARK: On the queue

    private func load() {
        do {
            macs = try store.load().macs
            made = try macs.map(pairing.tunnel)
            problem = nil
        } catch {
            // Nothing is guessed: without its settings, nothing connects.
            macs = []
            made = []
            problem = Wording.connectSettings(error)
            onLog?("Tunnels Connect: \(problem!)")
        }
    }

    private func heard(_ id: UUID, _ line: String) {
        guard let m = macs.first(where: { $0.id == id }) else { return }
        if line.hasPrefix(ConnectorMessage.setupStart) {
            if let p = ConnectorMessage.setupPart(line) { onSetupPart?(id, p) }
            return
        }
        guard let news = ConnectorMessage.news(line) else { return }
        if ConnectorMessage.canSetup(line) { onSetupReady?(id) }
        let want = Self.merge(m.services, news)
        guard want != m.services else { return }
        do {
            try store.change { f in
                guard let i = f.macs.firstIndex(where: { $0.id == id }) else { return }
                f.macs[i].services = Self.merge(f.macs[i].services, news)
            }
        } catch { onLog?("Tunnels Connect: could not save what \(SafeText.line(m.name)) allows: \(error.localizedDescription)"); return }
        load()
        DispatchQueue.global().async { [weak self] in self?.onChange?() }
    }

    /// This computer's services with the ports from the Mac. One that isn't
    /// offered here is never added, whatever the Mac says.
    static func merge(_ mine: [ConnectFile.ApprovedService], _ news: [ReceiverSettings.ApprovedService]) -> [ConnectFile.ApprovedService] {
        mine.map { s in .init(service: s.service, localPort: news.first { $0.service == s.service }?.at ?? 0) }
    }
}
