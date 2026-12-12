import Foundation

/// One line of `tunnels list`, and what the control socket sends.
public struct TunnelSummary: Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var paused: Bool
    public var status: String
    public var description: String
    /// Machine-readable state: up, connecting, waiting, offline, failed, paused.
    public var state: String?
    /// The short route, as on the Mac panel: "This Mac :9443 → cloud :9443".
    public var route: String?
    /// Forward, Reverse, SOCKS, or a mix.
    public var kind: String?
    /// The service check's result in words, when the tunnel has one.
    public var service: String?
    /// The first web page on this Mac, for "open".
    public var url: String?

    public init(id: UUID, name: String, paused: Bool, status: String, description: String,
                state: String? = nil, route: String? = nil, kind: String? = nil, service: String? = nil, url: String? = nil) {
        self.id = id
        self.name = name
        self.paused = paused
        self.status = status
        self.description = description
        self.state = state
        self.route = route
        self.kind = kind
        self.service = service
        self.url = url
    }
}

extension TunnelState {
    /// up, connecting, waiting, offline, failed or paused.
    public var key: String {
        switch self {
        case .paused: return "paused"
        case .connecting: return "connecting"
        case .up: return "up"
        case .waiting: return "waiting"
        case .offline: return "offline"
        case .failed: return "failed"
        }
    }
}

public enum ManagerError: Error, CustomStringConvertible, Equatable {
    case notFound(String)
    case ambiguous(String, [String])
    public var description: String {
        switch self {
        case .notFound(let n): return "No tunnel is called \"\(n)\". See `tunnels list`."
        case .ambiguous(let n, let all): return "\"\(n)\" matches several tunnels: \(all.joined(separator: ", ")). Use the full name."
        }
    }
}

/// The saved tunnel list plus the supervisor that runs it. Every change is
/// saved at once, including paused/running.
public final class TunnelManager {
    public let store: TunnelStore
    public let supervisor: Supervisor
    private let lock = NSLock()
    private var list: [Tunnel]
    public private(set) var loadWarning: String?
    /// Called after the list changes (any thread).
    public var onListChange: (() -> Void)?

    public init(store: TunnelStore = TunnelStore(), supervisor: Supervisor) {
        self.store = store
        self.supervisor = supervisor
        let loaded = store.load()
        list = loaded.tunnels
        loadWarning = loaded.warning
    }

    /// Starts every tunnel that is not paused.
    public func start() { supervisor.apply(tunnels) }

    public var tunnels: [Tunnel] {
        lock.lock(); defer { lock.unlock() }
        return list
    }

    public func tunnel(_ id: UUID) -> Tunnel? { tunnels.first { $0.id == id } }

    private func mutate(_ body: (inout [Tunnel]) -> Void) {
        lock.lock()
        body(&list)
        let snapshot = list
        lock.unlock()
        try? store.save(snapshot)
        supervisor.apply(snapshot)
        onListChange?()
    }

    public func upsert(_ t: Tunnel) {
        mutate { list in
            if let i = list.firstIndex(where: { $0.id == t.id }) { list[i] = t } else { list.append(t) }
        }
    }

    public func remove(_ id: UUID) { mutate { $0.removeAll { $0.id == id } } }

    public func move(fromOffsets: IndexSet, toOffset: Int) {
        mutate { list in
            let moving = fromOffsets.map { list[$0] }
            var rest = list.enumerated().filter { !fromOffsets.contains($0.offset) }.map(\.element)
            let insertAt = min(toOffset - fromOffsets.filter { $0 < toOffset }.count, rest.count)
            rest.insert(contentsOf: moving, at: max(0, insertAt))
            list = rest
        }
    }

    public func setPaused(_ id: UUID, _ paused: Bool) {
        mutate { list in
            if let i = list.firstIndex(where: { $0.id == id }) { list[i].paused = paused }
        }
    }

    public func setAllPaused(_ paused: Bool) {
        mutate { list in for i in list.indices { list[i].paused = paused } }
    }

    /// Reconnect now; resumes a paused tunnel.
    public func reconnect(_ id: UUID) {
        if tunnel(id)?.paused == true { setPaused(id, false) } else { supervisor.reconnect(id) }
    }

    public func importTunnels(from url: URL) throws -> Int {
        let new = try TunnelStore.importTunnels(from: url)
        mutate { list in
            for var t in new {
                // Imported tunnels start paused so nothing logs in by surprise.
                t.paused = true
                list.append(t)
            }
        }
        return new.count
    }

    public func export(to url: URL) throws { try TunnelStore.export(tunnels, to: url) }

    /// Finds a tunnel by exact name (any case), id, or a unique name prefix.
    public func find(_ query: String) throws -> Tunnel {
        try Self.find(query, in: tunnels)
    }

    public static func find(_ query: String, in list: [Tunnel]) throws -> Tunnel {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if let t = list.first(where: { $0.name.lowercased() == q || $0.id.uuidString.lowercased() == q }) { return t }
        let pre = list.filter { $0.name.lowercased().hasPrefix(q) }
        if pre.count == 1 { return pre[0] }
        if pre.count > 1 { throw ManagerError.ambiguous(query, pre.map(\.name)) }
        throw ManagerError.notFound(query)
    }

    /// The service check's result for a tunnel, filled in by whoever runs
    /// the checks (the Linux daemon).
    public var serviceStatus: ((UUID) -> String?)?

    public func summaries(now: Date = Date()) -> [TunnelSummary] {
        let info = supervisor.allInfo()
        return tunnels.map { t in
            let state = info[t.id]?.state ?? (t.paused ? .paused : .connecting)
            return TunnelSummary(id: t.id, name: t.name, paused: t.paused,
                                 status: Wording.statusLine(state, now: now), description: Wording.describe(t),
                                 state: state.key, route: Wording.route(t), kind: Wording.kind(t),
                                 service: state.isUp ? serviceStatus?(t.id) : nil,
                                 url: t.forwards.lazy.compactMap(\.localURL).first?.absoluteString)
        }
    }

    public func details(_ t: Tunnel) -> TunnelDetails {
        let info = supervisor.info(t.id)
        let state = info?.state ?? (t.paused ? .paused : .connecting)
        return TunnelDetails(tunnel: t, state: state, lastProblem: info?.lastProblem, log: info?.log ?? [],
                             events: info?.events ?? [], service: state.isUp ? serviceStatus?(t.id) : nil,
                             command: supervisor.builder.commandLine(for: t))
    }

    /// Answers a control-socket request.
    public func handle(_ req: ControlRequest) -> ControlResponse {
        switch req.command {
        case "list":
            return ControlResponse(ok: true, message: nil, tunnels: summaries())
        case "pause", "resume", "reconnect":
            guard let name = req.name else { return ControlResponse(ok: false, message: "Say which tunnel: tunnels \(req.command) NAME", tunnels: nil) }
            do {
                let t = try find(name)
                switch req.command {
                case "pause": setPaused(t.id, true)
                case "resume": setPaused(t.id, false)
                default: reconnect(t.id)
                }
                let verb = ["pause": "Paused", "resume": "Resumed", "reconnect": "Reconnecting"][req.command]!
                return ControlResponse(ok: true, message: "\(verb) \(t.name).", tunnels: nil)
            } catch {
                return ControlResponse(ok: false, message: "\(error)", tunnels: nil)
            }
        case "ping":
            return ControlResponse(ok: true)
        case "get":
            guard let name = req.name else { return ControlResponse(ok: false, message: "Say which tunnel.") }
            do { return ControlResponse(ok: true, details: details(try find(name))) } catch {
                return ControlResponse(ok: false, message: "\(error)")
            }
        case "add", "update":
            guard var t = req.tunnel else { return ControlResponse(ok: false, message: "No tunnel was sent.") }
            let others = tunnels.filter { $0.id != t.id }
            if req.command == "add", others.contains(where: { $0.name.lowercased() == t.name.lowercased() }) {
                return ControlResponse(ok: false, message: "A tunnel called \"\(t.name)\" already exists. Pick another name.")
            }
            if req.command == "update", tunnel(t.id) == nil {
                return ControlResponse(ok: false, message: "That tunnel no longer exists.")
            }
            var held = Set<Int>()
            if let old = tunnel(t.id), !old.paused { held = Set(old.forwards.filter { $0.kind != .remote }.map(\.listenPort)) }
            let problems = TunnelValidator.validate(t, others: others, portsHeldByThisTunnel: held).filter { !$0.isWarning }
            if !problems.isEmpty {
                return ControlResponse(ok: false, message: problems.map(\.message).joined(separator: "\n"))
            }
            if req.command == "add" { t.paused = false }
            upsert(t)
            return ControlResponse(ok: true, message: req.command == "add" ? "Added \(t.name). Starting…" : "Saved \(t.name).")
        case "remove":
            guard let name = req.name else { return ControlResponse(ok: false, message: "Say which tunnel.") }
            do {
                let t = try find(name)
                remove(t.id)
                return ControlResponse(ok: true, message: "Removed \(t.name).")
            } catch {
                return ControlResponse(ok: false, message: "\(error)")
            }
        case "pause-all", "resume-all":
            setAllPaused(req.command == "pause-all")
            return ControlResponse(ok: true, message: req.command == "pause-all" ? "Paused all tunnels." : "Resumed all tunnels.")
        default:
            return ControlResponse(ok: false, message: "Unknown command \(req.command).", tunnels: nil)
        }
    }
}
