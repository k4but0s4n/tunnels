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
    /// Unix time the tunnel came up (state "up"), for a live "Up for…".
    public var upSince: Double?
    /// Unix time of the next try (state "waiting"), for a live countdown.
    public var retryAt: Double?
    /// "retry" or "loginLimit" while waiting.
    public var waitReason: String?
    /// What went wrong last, in plain words (failed, waiting).
    public var problem: String?
    /// user@host:port, for the detail line.
    public var server: String?
    /// The tunnel's group, if it has one.
    public var group: String?
    /// On demand: connections open through it right now.
    public var connections: Int?
    /// How it connects, in words, when that's not "all the time": "Connects
    /// when used, stops after 10 min unused", "Only on Home, Studio".
    public var mode: String?
    /// The project folder, for a tunnel from a `.tunnels.toml`.
    public var project: String?
    /// A share: when it stops by itself (seconds since 1970).
    public var stopsAt: Double?
    /// True for a share (through a server or a relay).
    public var share: Bool?
    /// The first port on this computer ("localhost:5433" to copy).
    public var localPort: Int?
    /// Ports that started listening on the server while it was up, not
    /// forwarded yet ("3000 node").
    public var newPorts: [SeenPort]?

    public init(id: UUID, name: String, paused: Bool, status: String, description: String,
                state: String? = nil, route: String? = nil, kind: String? = nil, service: String? = nil, url: String? = nil,
                group: String? = nil) {
        self.group = group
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
        case .standby: return "standby"
        }
    }
}

public enum ManagerError: Error, CustomStringConvertible, Equatable {
    case notFound(String)
    case ambiguous(String, [String])
    case noGroup(String)
    public var description: String {
        switch self {
        case .notFound(let n): return "No tunnel is called \"\(n)\". See `tunnels list`."
        case .ambiguous(let n, let all): return "\"\(n)\" matches several: \(all.joined(separator: ", ")). Use the full name."
        case .noGroup(let n): return "No group is called \"\(n)\". See `tunnels list`."
        }
    }
}

/// The saved tunnel list plus the supervisor that runs it. Every change is
/// saved at once, including paused/running.
public final class TunnelManager {
    public let store: TunnelStore
    public let supervisor: Supervisor
    /// Tunnels removed in the last 30 days, next to the tunnel list.
    public let removedStore: RemovedStore
    private let lock = NSLock()
    private var list: [Tunnel]
    public private(set) var loadWarning: String?
    /// Called after the list changes (any thread).
    public var onListChange: (() -> Void)?

    /// What AI agents may do through `tunnels mcp`.
    public let agents: AgentGate

    public init(store: TunnelStore = TunnelStore(), supervisor: Supervisor,
                agents: AgentGate = AgentGate()) {
        self.agents = agents
        self.store = store
        self.supervisor = supervisor
        self.removedStore = RemovedStore(url: store.url.deletingLastPathComponent().appendingPathComponent("removed.json"))
        let loaded = store.load()
        list = loaded.tunnels
        loadWarning = loaded.warning
        // Started by entering a project's folder, and the shell is gone.
        let folders = store.url.deletingLastPathComponent().appendingPathComponent("folders.json")
        if FileManager.default.fileExists(atPath: folders.path),
           let off = try? FolderTunnels.change(at: folders, { $0.leftOver(alive: FolderTunnels.isAlive) }), !off.isEmpty {
            for i in list.indices where off.contains(list[i].id) { list[i].paused = true }
            try? store.save(list)
        }
        agents.perform = { [weak self] r in self?.performAgent(r) ?? (false, "Tunnels stopped.") }
        supervisor.onPortsSeen = { [weak self] id, listing in
            // Off the supervisor's queue: saving applies the list to it.
            DispatchQueue.global().async { self?.followContainers(id, listing) }
        }
    }

    /// A forward to a Docker container moves to the port the container
    /// publishes now (it came back on another one). Saves, which restarts
    /// the tunnel.
    func followContainers(_ id: UUID, _ listing: ServerPorts.Listing) {
        guard let t = tunnel(id) else { return }
        let moves = DockerFollow.moves(t, listing: listing)
        guard !moves.isEmpty else { return }
        upsert(DockerFollow.apply(moves, to: t))
    }

    /// "New on Cloud: 3000 · Ignore": never offer this port again.
    public func ignoreNewPort(_ id: UUID, port: Int) {
        guard var t = tunnel(id) else { return }
        t.ignoredPorts = Array(Set((t.ignoredPorts ?? []) + [port])).sorted()
        upsert(t)
    }

    /// "New on Cloud: 3000 · Forward".
    public func forwardNewPort(_ id: UUID, _ p: SeenPort) -> ControlResponse {
        guard let t = tunnel(id) else { return ControlResponse(ok: false, message: "This tunnel was removed.") }
        return addForward(t, remote: p.port, local: nil, service: p.process, container: p.container)
    }

    /// Runs what the person allowed an agent to do.
    func performAgent(_ r: AgentGate.Request) -> (ok: Bool, message: String) {
        switch r.action {
        case .start(let name):
            guard let t = try? find(name) else { return (false, "No tunnel is called \"\(name)\".") }
            setPaused(t.id, false)
            let ports = t.forwards.filter { $0.kind != .remote }.map { "localhost:\($0.listenPort)" }
            return (true, "Starting \(t.name)." + (ports.isEmpty ? "" : " It will reach \(ports.joined(separator: ", ")).")
                + " Check list_tunnels for when it's up.")
        case .share(let port):
            let key: String
            do { key = try ShareRelay.ensureKey() } catch { return (false, "\(error)") }
            let t = Share.make(relay: .defaultRelay, localPort: port, keyPath: key, stopsAt: Date().addingTimeInterval(3600),
                               name: Share.freeName(port: port, among: tunnels))
            let problems = TunnelValidator.validate(t, others: tunnels).filter { !$0.isWarning }
            if let p = problems.first { return (false, p.message) }
            upsert(t)
            return (true, "Sharing port \(port) as \"\(t.name)\" for 1 hour through \(ShareRelay.defaultRelay.name). Its address shows in list_tunnels once it's up.")
        case .suggest(let s):
            // The window opened the form. Nothing is added from here.
            return (true, "The person is looking at the filled-in form for \"\(s.name)\" and chooses the key. When they save it, list_tunnels shows it.")
        }
    }

    /// Serves forwards' `NAME.localhost` names (the app and the Linux
    /// service set it; nil in tests and the command line).
    public var localNames: LocalNames?

    /// Tunnels that are not in the list but share its supervisor, and with it
    /// the login limit and the clean-up: the connections to paired Macs.
    public var others: (() -> [Tunnel])?
    private let applying = NSLock()

    /// Hands the newest list to the supervisor.
    public func applyAll() {
        applying.lock(); defer { applying.unlock() }
        supervisor.apply(tunnels + (others?() ?? []))
    }

    /// Starts every tunnel that is not paused.
    public func start() {
        applyAll()
        localNames?.update(LocalNames.routes(for: tunnels))
    }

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
        applyAll()
        localNames?.update(LocalNames.routes(for: snapshot))
        onListChange?()
    }

    public func upsert(_ t: Tunnel) {
        var t = t
        t.group = Tunnel.cleanGroup(t.group)
        mutate { list in
            if let i = list.firstIndex(where: { $0.id == t.id }) { list[i] = t } else { list.append(t) }
        }
    }

    /// Saves a checked new key in these tunnels, and only then uses it. What
    /// is up stays connected.
    public func takeKeys(_ changed: [Tunnel], ways: WaysBook) throws {
        lock.lock()
        var next = list
        for t in changed { if let i = next.firstIndex(where: { $0.id == t.id }) { next[i].takeKeys(of: t) } }
        do { if next != list { try store.save(next) } } catch { lock.unlock(); throw error }
        list = next
        lock.unlock()
        supervisor.takeKeys(next, ways: ways)
        applyAll()
        onListChange?()
    }

    /// The setup from another computer: new, changed and removed tunnels,
    /// saved before anything is used. The removed ones can be put back.
    func take(_ changed: [Tunnel], removing gone: Set<UUID>) throws {
        lock.lock()
        let old = list
        var next = old.filter { !gone.contains($0.id) }
        for t in changed { if let i = next.firstIndex(where: { $0.id == t.id }) { next[i] = t } else { next.append(t) } }
        do { try store.save(next) } catch { lock.unlock(); throw error }
        list = next
        lock.unlock()
        for t in old where gone.contains(t.id) { removedStore.add(t) }
        // Put back: it isn't among the removed ones any more.
        for t in changed where !old.contains(where: { $0.id == t.id }) { _ = removedStore.take(t.id) }
        applyAll()
        localNames?.update(LocalNames.routes(for: next))
        onListChange?()
    }

    /// Removes a tunnel. It is kept for 30 days, so it can be put back with
    /// `restore`.
    public func remove(_ id: UUID) {
        if let t = tunnel(id) { removedStore.add(t) }
        mutate { $0.removeAll { $0.id == id } }
    }

    /// The tunnels removed in the last 30 days, newest first.
    public func recentlyRemoved(now: Date = Date()) -> [RemovedTunnel] { removedStore.load(now: now) }

    /// Puts a removed tunnel back, paused so nothing logs in by surprise. A
    /// name that is taken by now gets " (restored)"; local ports now used
    /// by another tunnel are left for the person to change before resuming.
    /// With `asItWas` (the panel's Undo, seconds after the remove) it comes
    /// back running if it was running.
    @discardableResult
    public func restore(_ id: UUID, asItWas: Bool = false) -> Tunnel? {
        guard let entry = removedStore.takeEntry(id) else { return nil }
        var t = entry.tunnel
        let names = Set(tunnels.map { $0.name.lowercased() })
        if names.contains(t.name.lowercased()) {
            var n = "\(t.name) (restored)"
            var i = 2
            while names.contains(n.lowercased()) { n = "\(t.name) (restored \(i))"; i += 1 }
            t.name = n
        }
        if tunnel(t.id) != nil { t.id = UUID() }
        t.paused = asItWas ? (entry.wasPaused ?? true) : true
        upsert(t)
        return t
    }

    /// Finds a removed tunnel by name, like `find`.
    public func findRemoved(_ query: String) throws -> RemovedTunnel {
        let removed = recentlyRemoved()
        let t = try Self.find(query, in: removed.map(\.tunnel))
        return removed.first { $0.tunnel.id == t.id }!
    }

    /// The group names in use, in list order.
    public var groups: [String] { Self.groups(in: tunnels) }

    public static func groups(in list: [Tunnel]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for t in list {
            if let g = t.group, seen.insert(g.lowercased()).inserted { out.append(g) }
        }
        return out
    }

    /// Finds a group by exact name (any case) or a unique start of it, with
    /// or without a leading "@".
    public static func findGroup(_ query: String, in list: [Tunnel]) throws -> String {
        var q = query.trimmingCharacters(in: .whitespaces)
        if q.hasPrefix("@") { q.removeFirst() }
        let all = groups(in: list)
        if let g = all.first(where: { $0.lowercased() == q.lowercased() }) { return g }
        let pre = all.filter { $0.lowercased().hasPrefix(q.lowercased()) }
        if pre.count == 1 { return pre[0] }
        if pre.count > 1 { throw ManagerError.ambiguous(query, pre) }
        throw ManagerError.noGroup(q)
    }

    /// Pauses or resumes every tunnel in a group.
    public func setGroupPaused(_ group: String, _ paused: Bool) {
        mutate { list in for i in list.indices where list[i].isIn(group: group) { list[i].paused = paused } }
    }

    /// Puts a tunnel in a group (nil: no group).
    public func setGroup(_ id: UUID, _ group: String?) {
        mutate { list in
            if let i = list.firstIndex(where: { $0.id == id }) { list[i].group = Tunnel.cleanGroup(group) }
        }
    }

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
    /// When it answered last.
    public var serviceAnswered: ((UUID) -> Date?)?

    public func summaries(now: Date = Date()) -> [TunnelSummary] {
        let info = supervisor.allInfo()
        return tunnels.map { t in
            let state = info[t.id]?.state ?? (t.paused ? .paused : .connecting)
            var s = TunnelSummary(id: t.id, name: t.name, paused: t.paused,
                                  status: Wording.statusLine(state, now: now), description: Wording.describe(t),
                                  state: state.key, route: Wording.route(t), kind: Wording.kind(t),
                                  service: state.isUp ? serviceStatus?(t.id) : nil,
                                  url: info[t.id]?.publicURL ?? t.publicURL ?? t.forwards.lazy.compactMap(\.localURL).first?.absoluteString)
            switch state {
            case .up(let since): s.upSince = since.timeIntervalSince1970
            case .waiting(let until, let reason):
                s.retryAt = until.timeIntervalSince1970
                s.waitReason = reason.rawValue
                s.problem = info[t.id]?.lastProblem
            case .failed(let m): s.problem = m
            case .offline: s.problem = info[t.id]?.lastProblem
            case .standby(.network):
                if let rule = t.networkRule { s.problem = Wording.heldByNetwork(rule, current: supervisor.currentNetworkName) }
            default: break
            }
            s.group = t.group
            s.project = t.project
            s.stopsAt = t.stopsAt?.timeIntervalSince1970
            s.share = t.isShare ? true : nil
            s.localPort = t.forwards.first { $0.kind != .remote }?.listenPort
            s.connections = info[t.id]?.connections
            if let fresh = info[t.id]?.newPorts, !fresh.isEmpty { s.newPorts = fresh }
            s.mode = Wording.modeLine(t, now: now)
            s.server = (t.user.isEmpty ? "" : t.user + "@") + t.host + (t.port == 22 ? "" : ":\(t.port)")
            return s
        }
    }

    /// The look of the bar icon for the whole list.
    public func overall() -> OverallState {
        let info = supervisor.allInfo()
        return OverallState.from(tunnels.map { info[$0.id]?.state ?? ($0.paused ? .paused : .connecting) })
    }

    /// A newer version to offer in the status (the Linux service's daily check).
    public var updateAvailable: (() -> String?)?
    /// Commands the service adds on top of these (tunnelsd: "update-reload").
    /// Whether `tunnels agents allow` may answer an AI agent's question. The
    /// Mac app turns it off: there only its own window can say yes, since an
    /// agent with a shell could run the command itself. "No" always works.
    public var agentsAnsweredByCommand = true
    public var extraCommands: [String: (ControlRequest) -> ControlResponse] = [:]

    /// What "list", "status" and "watch" send.
    public func statusResponse() -> ControlResponse {
        ControlResponse(ok: true, tunnels: summaries(), overall: overall().rawValue, update: updateAvailable?())
    }

    /// Reads tunnels.json again (after `tunnels edit` changed it on disk).
    public func reload() -> String? {
        let loaded = store.load()
        if let w = loaded.warning { return w }
        mutate { $0 = loaded.tunnels }
        return nil
    }

    // MARK: Server identity ("scan", then "trust")

    private var scanned: [String: [ScannedHostKey]] = [:]
    private let scanLock = NSLock()

    /// The server whose identity a tunnel needs: its jump host when that is
    /// unknown, else the server itself. Nil when both are known.
    public static func unknownServer(of t: Tunnel, known: (String, Int) -> Bool = {
        !HostKeys.knownFingerprints(host: $0, port: $1).isEmpty }) -> ServerKey? {
        if let j = t.jump, !known(j.host, j.port) { return ServerKey(host: j.host, port: j.port) }
        if !known(t.host, t.port) { return ServerKey(host: t.host, port: t.port) }
        return nil
    }

    func scan(_ t: Tunnel) -> ControlResponse {
        guard let server = Self.unknownServer(of: t) else {
            return ControlResponse(ok: false, message: "\(Wording.thisComputer) already knows the servers \(t.name) uses. If it still stops, press Reconnect; a changed key is never replaced here.")
        }
        if t.jump != nil && server.host == t.host {
            return ControlResponse(ok: false, message: Wording.hostKeyUnknown(t))
        }
        var keys: [ScannedHostKey] = []
        if let wait = supervisor.reserveConnection(to: [server]) {
            keys = HostKeys.lastRead(host: server.host, port: server.port)
            if keys.isEmpty {
                return ControlResponse(ok: false, message: "Not asking now: " + Wording.loginLimitWait(wait, now: Date(), servers: [server],
                                                                                                limit: supervisor.loginLimit(for: server)))
            }
        } else { keys = HostKeys.scan(host: server.host, port: server.port) }
        if keys.isEmpty {
            return ControlResponse(ok: false, message: Wording.noHostKey(server.description, host: server.host))
        }
        scanLock.lock(); scanned[server.description] = keys; scanLock.unlock()
        return ControlResponse(ok: true, message: server.description,
                               hostKeys: keys.map { HostKeyInfo(type: $0.shortType, fingerprint: $0.fingerprint) })
    }

    /// The keys a server sends now, to show beside the ones known here. Only
    /// to look at: nothing here can be trusted from it.
    func seen(_ t: Tunnel) -> ControlResponse {
        let server = ServerKey(host: t.host, port: t.port)
        guard t.jump == nil else { return ControlResponse(ok: false, message: "It is behind a jump host, so it can't be read from here.") }
        if let wait = supervisor.reserveConnection(to: [server]) {
            return ControlResponse(ok: false, message: "Not asking now: " + Wording.loginLimitWait(wait, now: Date(), servers: [server],
                                                                                            limit: supervisor.loginLimit(for: server)))
        }
        let keys = HostKeys.scan(host: server.host, port: server.port)
        guard !keys.isEmpty else { return ControlResponse(ok: false, message: "\(server.description) did not answer with a key.") }
        return ControlResponse(ok: true, hostKeys: keys.map { HostKeyInfo(type: $0.shortType, fingerprint: $0.fingerprint) })
    }

    func trust(_ t: Tunnel, fingerprint: String) -> ControlResponse {
        guard let server = Self.unknownServer(of: t) else {
            return ControlResponse(ok: false, message: "\(Wording.thisComputer) already knows the servers \(t.name) uses.")
        }
        scanLock.lock(); let keys = scanned[server.description] ?? []; scanLock.unlock()
        guard let key = keys.first(where: { $0.fingerprint == fingerprint }) else {
            return ControlResponse(ok: false, message: "That fingerprint is not the one \(server.description) showed. Run the check again.")
        }
        do { try HostKeys.trust(key, host: server.host, port: server.port) } catch {
            return ControlResponse(ok: false, message: "\(error)")
        }
        scanLock.lock(); scanned[server.description] = nil; scanLock.unlock()
        let info = supervisor.allInfo()
        for other in tunnels where other.servers.contains(server) && info[other.id]?.state.isFailed == true {
            reconnect(other.id)
        }
        return ControlResponse(ok: true, message: "Trusted \(server.description).")
    }

    /// One login that runs `true`, within the login limit. Blocks.
    func test(_ t: Tunnel) -> ControlResponse {
        let done = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var outcome: TestOutcome? }
        let box = Box()
        supervisor.test(t) { box.outcome = $0; done.signal() }
        _ = done.wait(timeout: .now() + 45)
        guard let o = box.outcome else { return ControlResponse(ok: false, message: "The test did not finish.") }
        var r = ControlResponse(ok: o.ok, message: o.message, logins: loginBudget(t))
        r.stage = o.stage.rawValue
        r.reason = o.reason?.word
        r.output = o.lines
        return r
    }

    /// "What's on this server?" Blocks for at most 45 s.
    func ports(_ t: Tunnel) -> ControlResponse {
        let done = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var outcome: TestOutcome?; var listing: ServerPorts.Listing? }
        let box = Box()
        supervisor.serverPorts(t) { box.outcome = $0; box.listing = $1; done.signal() }
        _ = done.wait(timeout: .now() + 45)
        guard let o = box.outcome else { return ControlResponse(ok: false, message: "The server did not answer in time.") }
        guard o.ok, let l = box.listing else { return ControlResponse(ok: false, message: o.message) }
        let note = o.reused ? " " + Wording.overOpenConnection(t) : ""
        return ControlResponse(ok: true, message: Wording.serverPortsSummary(l, host: t.host) + note, serverPorts: l)
    }

    /// The server check for sharing. Blocks for at most 45 s.
    func shareCheck(_ t: Tunnel) -> ControlResponse {
        let done = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable { var outcome: TestOutcome?; var check: Share.Check? }
        let box = Box()
        supervisor.shareCheck(t) { box.outcome = $0; box.check = $1; done.signal() }
        _ = done.wait(timeout: .now() + 45)
        guard let o = box.outcome else { return ControlResponse(ok: false, message: "The server did not answer in time.") }
        guard o.ok, let c = box.check else { return ControlResponse(ok: false, message: o.message) }
        let note = o.reused ? " " + Wording.overOpenConnection(t) : ""
        return ControlResponse(ok: true, message: Wording.shareCheckSummary(c, host: t.host) + note, shareCheck: c)
    }

    /// The requests that reached a share, for a window in another process:
    /// the list or one of them (`port`: its number), Clear, Pause (kept with
    /// the share), and one sent to the port again.
    private func inspect(_ req: ControlRequest) -> ControlResponse {
        guard let name = req.name else { return ControlResponse(ok: false, message: "Say which share.") }
        let t: Tunnel
        do { t = try find(name) } catch { return ControlResponse(ok: false, message: "\(error)") }
        guard t.isShare else { return ControlResponse(ok: false, message: "\(t.name) isn't a share of a port on this computer.") }
        if req.command == "inspect-pause" || req.command == "inspect-resume" {
            mutate { list in
                if let i = list.firstIndex(where: { $0.id == t.id }) { list[i].shareInspect = req.command == "inspect-pause" ? false : nil }
            }
            return ControlResponse(ok: true)
        }
        guard let s = supervisor.inspector(t.id) else { return ControlResponse(ok: false, message: "\(t.name) isn't running, so nothing is recorded.") }
        var out = ControlResponse(ok: true)
        switch req.command {
        case "inspect-clear":
            s.inspector.clear()
        case "replay":
            guard let r = req.request else { return ControlResponse(ok: false, message: "No request was sent.") }
            if let p = r.problem { return ControlResponse(ok: false, message: p) }
            final class Box: @unchecked Sendable { var e: ShareInspector.Exchange? }
            let box = Box(), done = DispatchSemaphore(value: 0)
            s.inspector.send(r, toPort: s.port) { box.e = $0; done.signal() }
            guard done.wait(timeout: .now() + 40) == .success, let e = box.e else {
                return ControlResponse(ok: false, message: "Nothing answered on port \(s.port).")
            }
            out.inspector = ShareInspector.View(recording: !s.inspector.paused, port: s.port, rows: [], exchange: e)
        default:
            out.inspector = s.inspector.view(port: s.port, of: req.port)
        }
        return out
    }

    /// Pauses every tunnel whose `stopsAt` has passed (a share that should
    /// end). Returns them, for a notification.
    @discardableResult
    public func expireShares(now: Date = Date()) -> [Tunnel] {
        var ended: [Tunnel] = []
        for t in tunnels {
            guard let at = t.stopsAt, at <= now else { continue }
            var u = t
            u.stopsAt = nil
            if !u.paused { u.paused = true; ended.append(t) }
            upsert(u)
        }
        return ended
    }

    /// Local ports used by every tunnel's forwards here.
    public var localPortsInUse: Set<Int> {
        Set(tunnels.flatMap { $0.forwards.filter { $0.kind != .remote }.map(\.listenPort) })
    }

    /// Adds a forward to `remote` on the tunnel's server, on `local` or a
    /// suggested free port. A tunnel that is up takes it on as it is; any
    /// other that runs starts again. `as`: one that was stopped, to have it
    /// back as it was.
    public func addForward(_ t: Tunnel, remote: Int, local: Int?, service: String? = nil, container: String? = nil, as old: Forward? = nil) -> ControlResponse {
        guard (1...65535).contains(remote) else { return ControlResponse(ok: false, message: "A port is a number from 1 to 65535.") }
        if let f = ServerPorts.existingForward(in: t, to: remote) {
            return ControlResponse(ok: true, message: "\(t.name) already reaches port \(remote) on localhost:\(f.listenPort).")
        }
        let port = old?.listenPort ?? local ?? ServerPorts.suggestedLocalPort(for: remote, taken: localPortsInUse)
        var updated = ServerPorts.adding(remote, local: port, to: t)
        if let old {
            updated = t
            updated.forwards.append(old)
        } else if let i = updated.forwards.lastIndex(where: { $0.kind == .local && $0.targetPort == remote }) {
            updated.forwards[i].service = service
            updated.forwards[i].container = container
        }
        let others = tunnels.filter { $0.id != t.id }
        let held = Set(t.forwards.filter { $0.kind != .remote }.map(\.listenPort))
        if let p = TunnelValidator.validate(updated, others: others, portsHeldByThisTunnel: held).first(where: { !$0.isWarning }) {
            return ControlResponse(ok: false, message: p.message)
        }
        let stays = supervisor.keepsConnection(t)
        upsert(updated)
        return ControlResponse(ok: true, message: Wording.forwardAdded(remote: remote, local: port, tunnel: t, stays: stays))
    }

    /// Takes the forward to `remote` on the server away again. The tunnel's
    /// last one stays: without any there is no tunnel.
    public func stopForward(_ t: Tunnel, remote: Int) -> ControlResponse {
        guard let f = ServerPorts.existingForward(in: t, to: remote) else {
            return ControlResponse(ok: false, message: "\(t.name) has no forward to port \(remote).")
        }
        return stopForward(t, f)
    }

    /// The same for one that goes anywhere: to a container, a socket or
    /// another machine, or from the server to here.
    public func stopForward(_ t: Tunnel, _ f: Forward) -> ControlResponse {
        // As it is now: a menu can be older than the last change.
        guard let t = tunnel(t.id), t.forwards.contains(where: { $0.id == f.id }) else {
            return ControlResponse(ok: false, message: "\(t.name) has no such forward any more.")
        }
        guard t.forwards.count > 1 else { return ControlResponse(ok: false, message: Wording.onlyForward(t)) }
        var updated = t
        updated.forwards.removeAll { $0.id == f.id }
        let stays = supervisor.keepsConnection(t)
        upsert(updated)
        return ControlResponse(ok: true, message: Wording.forwardStopped(f, tunnel: t, stays: stays))
    }

    /// Undo after a stop: the same forward, where it was.
    public func putBack(_ f: Forward, in id: UUID, at i: Int) -> ControlResponse {
        guard let t = tunnel(id) else { return ControlResponse(ok: false, message: "That tunnel is gone.") }
        guard !t.forwards.contains(where: { $0.id == f.id }) else { return ControlResponse(ok: true, message: nil) }
        var updated = t
        updated.forwards.insert(f, at: min(max(i, 0), t.forwards.count))
        // Its own port too: ssh may not have let go of it yet.
        let held = Set(updated.forwards.filter { $0.kind != .remote }.map(\.listenPort))
        if let p = TunnelValidator.validate(updated, others: tunnels.filter { $0.id != id }, portsHeldByThisTunnel: held).first(where: { !$0.isWarning }) {
            return ControlResponse(ok: false, message: p.message)
        }
        upsert(updated)
        return ControlResponse(ok: true, message: nil)
    }

    public func details(_ t: Tunnel) -> TunnelDetails {
        let info = supervisor.info(t.id)
        let state = info?.state ?? (t.paused ? .paused : .connecting)
        var d = TunnelDetails(tunnel: t, state: state, lastProblem: info?.lastProblem, log: info?.log ?? [],
                              events: info?.events ?? [], service: state.isUp ? serviceStatus?(t.id) : nil,
                              command: supervisor.builder.commandLine(for: t), pid: info?.pid, logins: loginBudget(t))
        d.answered = state.isUp ? serviceAnswered?(t.id) : nil
        return d
    }

    private func loginBudget(_ t: Tunnel) -> LoginBudget {
        let b = supervisor.loginBudget(for: ServerKey(host: t.host, port: t.port))
        return LoginBudget(used: b.used, limit: b.limit, freesAt: b.freesAt)
    }

    /// A session of the Linux app's terminal. The app runs ssh itself, but
    /// only with what this answers: here is the one count of logins that
    /// tunnels and sessions share, and a login is recorded before it is
    /// handed out.
    private func session(_ req: ControlRequest) -> ControlResponse {
        guard let server = req.tunnel else { return ControlResponse(ok: false, message: "Say which server.") }
        guard let reattach = Reattach(rawValue: req.reattach ?? "off") else {
            return ControlResponse(ok: false, message: "Reattach to tmux or zellij, or leave it out.")
        }
        if let why = req.saved?.problem { return ControlResponse(ok: false, message: why) }
        // The saved host decides where it goes, not what was sent beside it.
        let t = req.saved?.server ?? server
        switch supervisor.terminalPlan(for: t, command: reattach.command, saved: req.saved) {
        case .reuse(let args, let via, let cp):
            return ControlResponse(ok: true, message: reattach.note + "over " + via, arguments: args, controlPath: cp, login: false, logins: loginBudget(t))
        case .login(let args, let cp):
            return ControlResponse(ok: true, message: reattach.note + "one login (" + Wording.countsToward(supervisor.loginLimit(for: t)) + ")",
                                   arguments: args, controlPath: cp, login: true, logins: loginBudget(t))
        case .refused(let why):
            return ControlResponse(ok: false, message: why, logins: loginBudget(t))
        }
    }

    /// One of the two logins that put a key on a server: with today's login,
    /// to add the key, then with only the key, to see that it works. Never
    /// over an open connection, and counted before it is handed out. What it
    /// runs on the server is fixed here, not sent.
    private func keyLogin(_ req: ControlRequest) -> ControlResponse {
        guard let h = req.saved else { return ControlResponse(ok: false, message: "Say which server.") }
        if let why = h.problem { return ControlResponse(ok: false, message: why) }
        var command = "true"
        if let k = req.publicKey {
            guard let c = SSHKeys.installCommand(publicKey: k) else { return ControlResponse(ok: false, message: "That isn't one ssh public key.") }
            command = c
        }
        let t = h.server
        switch supervisor.singleLogin(for: t, command: command, saved: h) {
        case .login(let args, _), .reuse(let args, _, _):
            return ControlResponse(ok: true, arguments: args, login: true, logins: loginBudget(t))
        case .refused(let why):
            return ControlResponse(ok: false, message: why, logins: loginBudget(t))
        }
    }

    /// The bug-report text (see `Diagnostics`).
    public func diagnostics(showNames: Bool, now: Date = Date()) -> String {
        let snaps = tunnels.map { t -> Diagnostics.TunnelSnapshot in
            let budget = supervisor.loginBudget(for: ServerKey(host: t.host, port: t.port))
            return Diagnostics.TunnelSnapshot(tunnel: t, info: supervisor.info(t.id), service: serviceStatus?(t.id),
                                              loginsUsed: budget.used, loginLimit: budget.limit)
        }
        return Diagnostics.report(snaps, environment: .current(appVersion: TunnelsVersion.string), showNames: showNames, now: now)
    }

    /// Answers a control-socket request.
    public func handle(_ req: ControlRequest) -> ControlResponse {
        switch req.command {
        case "list", "status":
            return statusResponse()
        case "reload":
            if let w = reload() { return ControlResponse(ok: false, message: w) }
            return ControlResponse(ok: true, message: "Reloaded \(tunnels.count) tunnel\(tunnels.count == 1 ? "" : "s").")
        case "share-check":
            guard let name = req.name else { return ControlResponse(ok: false, message: "Say which tunnel.") }
            do { return shareCheck(try find(name)) } catch { return ControlResponse(ok: false, message: "\(error)") }
        case "ignore-port":
            guard let name = req.name, let port = req.port else { return ControlResponse(ok: false, message: "Say which tunnel and port.") }
            let t: Tunnel
            do { t = try find(name) } catch { return ControlResponse(ok: false, message: "\(error)") }
            ignoreNewPort(t.id, port: port)
            return ControlResponse(ok: true, message: Wording.portIgnored(port, tunnel: t))
        case "ports", "forward":
            guard let name = req.name else { return ControlResponse(ok: false, message: "Say which tunnel.") }
            let t: Tunnel
            do { t = try find(name) } catch { return ControlResponse(ok: false, message: "\(error)") }
            if req.command == "ports" { return ports(t) }
            guard let remote = req.port else { return ControlResponse(ok: false, message: "Say which port on the server.") }
            // A port the watch found carries its program and container.
            let seen = supervisor.info(t.id)?.newPorts.first { $0.port == remote }
            return addForward(t, remote: remote, local: req.localPort, service: seen?.process, container: seen?.container)
        case "terminal":
            guard let name = req.name else { return ControlResponse(ok: false, message: "Say which tunnel: tunnels ssh NAME") }
            let t: Tunnel
            do { t = try find(name) } catch { return ControlResponse(ok: false, message: "\(error)") }
            guard let reattach = Reattach(rawValue: req.reattach ?? "off") else {
                return ControlResponse(ok: false, message: "Reattach to tmux or zellij, or leave it out.")
            }
            switch supervisor.terminalPlan(for: t, command: reattach.command) {
            case .reuse(let args, let via, _):
                return ControlResponse(ok: true, message: reattach.note + "reused " + via, arguments: args)
            case .login(let args, _):
                return ControlResponse(ok: true, message: reattach.note + "one login (" + Wording.countsToward(supervisor.loginLimit(for: t)) + ")", arguments: args)
            case .refused(let why):
                return ControlResponse(ok: false, message: why)
            }
        case "session":
            return session(req)
        case "key-login":
            return keyLogin(req)
        case "logins":
            guard let t = req.tunnel else { return ControlResponse(ok: false, message: "Say which server.") }
            return ControlResponse(ok: true, logins: loginBudget(t))
        case "scan", "trust", "test", "seen":
            // `tunnel`: one that isn't saved yet (the app's editor), or a
            // terminal host's server.
            let t: Tunnel
            if let sent = req.tunnel { t = sent } else {
                guard let name = req.name else { return ControlResponse(ok: false, message: "Say which tunnel.") }
                do { t = try find(name) } catch { return ControlResponse(ok: false, message: "\(error)") }
            }
            switch req.command {
            case "scan": return scan(t)
            case "test": return test(t)
            case "seen": return seen(t)
            default:
                guard let fp = req.fingerprint else { return ControlResponse(ok: false, message: "Say which fingerprint you checked.") }
                return trust(t, fingerprint: fp)
            }
        case "pause", "resume", "reconnect":
            guard let name = req.name else { return ControlResponse(ok: false, message: "Say which tunnel: tunnels \(req.command) NAME", tunnels: nil) }
            if name.hasPrefix("@"), req.command != "reconnect" {
                do {
                    let g = try Self.findGroup(name, in: tunnels)
                    setGroupPaused(g, req.command == "pause")
                    return ControlResponse(ok: true, message: Wording.groupPaused(g, paused: req.command == "pause",
                                                                                   count: tunnels.filter { $0.isIn(group: g) }.count))
                } catch {
                    return ControlResponse(ok: false, message: "\(error)")
                }
            }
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
        case let c where extraCommands[c] != nil:
            return extraCommands[c]!(req)
        case "agent-ask":
            let action: AgentGate.Action
            if let s = req.suggestion {
                if let p = s.problem(others: tunnels) { return ControlResponse(ok: false, message: p) }
                action = .suggest(s)
            } else if let p = req.port {
                guard (1...65535).contains(p) else { return ControlResponse(ok: false, message: "Port \(p) isn't a port.") }
                action = .share(p)
            } else if let name = req.name {
                guard let t = try? find(name) else { return ControlResponse(ok: false, message: "No tunnel is called \"\(name)\".") }
                if !t.paused && supervisor.info(t.id)?.state.isUp == true {
                    return ControlResponse(ok: true, message: "\(t.name) is already up.", agentStatus: "allowed")
                }
                action = .start(t.name)
            } else {
                return ControlResponse(ok: false, message: "Say which tunnel or port.")
            }
            let id = agents.ask(client: req.client ?? "", action: action, directory: req.directory ?? "")
            let (st, m) = agents.status(id)
            return ControlResponse(ok: true, message: m, agentRequest: id, agentStatus: st.word)
        case "agent-saw":
            agents.saw(SafeText.line(req.client ?? "", limit: 40), directory: SafeText.line(req.directory ?? "", limit: 400))
            return ControlResponse(ok: true)
        case "agent-status":
            guard let id = req.name else { return ControlResponse(ok: false, message: "Say which request.") }
            let (st, m) = agents.status(id)
            return ControlResponse(ok: st != .denied && st != .expired, message: m, agentRequest: id, agentStatus: st.word)
        case "agent-answer":
            guard let id = req.name, let a = req.answer.flatMap(AgentGate.Answer.init(rawValue:)) else {
                return ControlResponse(ok: false, message: "Say which request, and once, always or deny.")
            }
            guard a == .deny || agentsAnsweredByCommand else {
                return ControlResponse(ok: false, message: Wording.answerAgentInWindow)
            }
            guard agents.answer(id, a) else { return ControlResponse(ok: false, message: "That request isn't waiting any more.") }
            return ControlResponse(ok: true, message: a == .deny ? "Denied." : a == .always ? "Allowed, and always in that project." : "Allowed once.")
        case "agent-forget":
            agents.forgetAllowances(in: req.directory)
            if let d = req.directory { return ControlResponse(ok: true, message: "AI agents in \(SafeText.line((d as NSString).lastPathComponent)) ask again before starting a tunnel.") }
            return ControlResponse(ok: true, message: "AI agents now ask again before starting any tunnel.")
        case "agents":
            let w = agents.waiting
            if w.isEmpty { return ControlResponse(ok: true, message: "No AI agent is waiting for an answer.") }
            return ControlResponse(ok: true, message: w.map { r in
                "\(r.id.prefix(8))  " + SafeText.line("\(r.client) wants to \(r.what)") + "\n          from " + SafeText.line(r.directory)
            }.joined(separator: "\n"))
        case "requests":
            guard let name = req.name else { return ControlResponse(ok: false, message: "Say which share.") }
            let t: Tunnel
            do { t = try find(name) } catch { return ControlResponse(ok: false, message: "\(error)") }
            guard t.isShare else { return ControlResponse(ok: false, message: "\(t.name) isn't a share of a port on this computer.") }
            guard let s = supervisor.inspector(t.id) else {
                return ControlResponse(ok: true, message: "\(t.name) isn't running, so nothing is recorded.")
            }
            let list = s.inspector.exchanges
            return ControlResponse(ok: true, message: list.isEmpty ? "No requests to \(t.name) yet." : ShareInspector.listing(list))
        case "inspect", "inspect-clear", "inspect-pause", "inspect-resume", "replay":
            return inspect(req)
        case "diagnostics":
            // name "names" keeps tunnel, server and user names in.
            return ControlResponse(ok: true, message: diagnostics(showNames: req.name == "names"))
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
            // "add" keeps the paused flag it was sent: imported tunnels
            // arrive paused, so nothing logs in by surprise.
            upsert(t)
            let added = t.paused ? "Added \(t.name), paused." : "Added \(t.name). Starting…"
            return ControlResponse(ok: true, message: req.command == "add" ? added : "Saved \(t.name).")
        case "remove":
            guard let name = req.name else { return ControlResponse(ok: false, message: "Say which tunnel.") }
            do {
                let t = try find(name)
                remove(t.id)
                return ControlResponse(ok: true, message: Wording.removed(t.name))
            } catch {
                return ControlResponse(ok: false, message: "\(error)")
            }
        case "removed":
            return ControlResponse(ok: true, removed: recentlyRemoved().map(RemovedSummary.init))
        case "restore":
            guard let name = req.name else { return ControlResponse(ok: false, message: "Say which tunnel to put back.") }
            do {
                let r = try findRemoved(name)
                guard let t = restore(r.tunnel.id) else { return ControlResponse(ok: false, message: "That tunnel can no longer be put back.") }
                return ControlResponse(ok: true, message: Wording.restored(t.name))
            } catch {
                return ControlResponse(ok: false, message: "\(error)")
            }
        case "group":
            // name: the tunnel; fingerprint field is not used; the group
            // travels in `group`.
            guard let name = req.name else { return ControlResponse(ok: false, message: "Say which tunnel.") }
            do {
                let t = try find(name)
                setGroup(t.id, req.group)
                let g = Tunnel.cleanGroup(req.group)
                return ControlResponse(ok: true, message: g.map { "Moved \(t.name) to \($0)." } ?? "\(t.name) is in no group now.")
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
