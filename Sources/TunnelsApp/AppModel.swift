import AppKit
import Network
import ServiceManagement
import SwiftUI
import TunnelsCore
import UserNotifications

/// The app's state for SwiftUI. The real work happens in TunnelsCore.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let supervisor: Supervisor
    let manager: TunnelManager
    let history = UptimeHistory()
    let healthMonitor = HealthMonitor()
    /// The same results for the `tunnels` command, which asks on its own thread.
    private let services = ServiceWords()

    @Published private(set) var tunnels: [Tunnel] = []
    @Published private(set) var info: [UUID: RuntimeInfo] = [:]
    /// The optional service checks, per tunnel.
    @Published private(set) var health: [UUID: ServiceHealth] = [:]
    /// Ticks every second so "Up · 2 h" and "Reconnecting in 12 s" stay current.
    @Published private(set) var now = Date()
    @Published private(set) var openAtLogin = false
    /// A message to show once (for example: the saved list was unreadable).
    @Published var notice: String?
    /// A short confirmation at the bottom of the panel ("Copied the ssh command").
    @Published var toast: String?
    /// The card that is open in the panel.
    @Published var expanded: UUID?
    /// The tunnel just removed, while the panel offers Undo.
    @Published private(set) var justRemoved: Tunnel?
    /// Tunnels removed in the last 30 days (the ⋯ menu's Recently removed).
    @Published private(set) var recentlyRemoved: [RemovedTunnel] = []
    /// Groups folded shut in the panel, lowercased, kept across launches.
    @AppStorage("collapsedGroups") private var collapsedGroupsText = ""

    @AppStorage("notifyStops") var notifyStops = true
    @AppStorage("notifyBack") var notifyBack = true
    @AppStorage("notifyCommands") var notifyCommands = true
    @AppStorage("notifyCommandsAfter") var notifyCommandsAfter = 30.0
    @AppStorage("notifyNeedsYou") var notifyNeedsYou = true
    var watchSettings: SessionWatch.Settings { .init(commands: notifyCommands, longerThan: notifyCommandsAfter, attention: notifyNeedsYou) }
    @AppStorage("didOnboard") var didOnboard = false
    @AppStorage("keepAwakeWhileSharing") var keepAwakeWhileSharing = true { didSet { refreshAwake() } }
    /// Which app each kind of forward opens in (Settings › Open with).
    @Published var openWith = OpenWith.Settings.load()
    /// Connections and speed on each card, read every 2 s while a tunnel is up.
    @Published private(set) var traffic: [UUID: TrafficMeter.Reading] = [:]
    private let meter = TrafficMeter()
    private var trafficBusy = false
    /// New ports on the server are offered (listed over the tunnel's own
    /// connection every 30 s).
    @AppStorage("watchPorts") var watchPorts = true { didSet { supervisor.watchPorts = watchPorts } }
    /// Held while a share is up, so the Mac doesn't fall asleep under it.
    private var awake: NSObjectProtocol?

    /// Set by the app's menus, which are alive for the whole run.
    private(set) var openWindow: OpenWindowAction?
    /// The window opens with the app, but not when it starts at login.
    var opensAtStart = true

    private var server: ControlServer?
    private var pathMonitor: NWPathMonitor?
    private var timer: Timer?
    private var wifiTimer: Timer?
    private var refreshPending = false
    private var started = false
    private var toastTask: Task<Void, Never>?
    private var undoTask: Task<Void, Never>?

    /// Ends this run's ssh children if the app is killed rather than quit.
    private var orphanGuard: OrphanGuard?

    private init() {
        // A crash in an earlier run may have left ssh children behind.
        Supervisor.killLeftovers(pidFile: AppPaths.pidFile)
        orphanGuard = OrphanGuard.start(pidFile: AppPaths.pidFile)
        supervisor = Supervisor(pidFile: AppPaths.pidFile)
        manager = TunnelManager(supervisor: supervisor)
        manager.localNames = LocalNames.shared
        manager.agentsAnsweredByCommand = false
        notice = manager.loadWarning
        tunnels = manager.tunnels
        recentlyRemoved = manager.recentlyRemoved()
        openAtLogin = SMAppService.mainApp.status == .enabled
        supervisor.watchPorts = watchPorts

        supervisor.onChange = { [weak self] _ in
            Task { @MainActor in self?.scheduleRefresh() }
        }
        supervisor.onNotice = { notice in
            Task { @MainActor in Notifier.shared.post(notice) }
        }
        // Written down, so that a restart doesn't try it again.
        supervisor.onPasswordStop = { id, why in
            Task { @MainActor in MonitorModel.shared.passwordStopped(id, why) }
        }
        manager.onListChange = { [weak self] in
            Task { @MainActor in self?.scheduleRefresh() }
        }
        manager.agents.onAsk = { [weak self] _ in
            Task { @MainActor in
                self?.agentQuestions = self?.manager.agents.waiting ?? []
                NSSound.beep()
                self?.show(.agentApproval)
            }
        }
        healthMonitor.onChange = { [weak self] in
            guard let self else { return }
            self.health = self.healthMonitor.results
            self.services.set(self.healthMonitor.results, answered: self.healthMonitor.answered)
        }
    }

    func start() {
        guard !started else { return }
        started = true

        let incoming = IncomingModel.shared.incoming
        manager.extraCommands["connect-devices"] = { incoming.handle($0) }
        let engine = AIModel.shared.engine
        manager.extraCommands["explain"] = { [manager] in AIModel.command($0, manager, engine) }
        manager.extraCommands["proxmox"] = { _ in ProxmoxModel.command() }
        manager.serviceStatus = { [services] in services.words($0) }
        manager.serviceAnswered = { [services] in services.answered($0) }
        WaysModel.shared.start(supervisor)
        // Before the tunnels start: the connections out run next to them.
        OutgoingModel.shared.start(supervisor, manager)
        NetworksModel.shared.start(manager, incoming)
        let server = ControlServer(handler: { [manager] req in manager.handle(req) })
        do {
            try server.start()
            self.server = server
        } catch ControlServer.StartError.alreadyRunning {
            let alert = NSAlert()
            alert.messageText = "Tunnels is already running"
            alert.informativeText = "Look for its icon in the menu bar."
            alert.runModal()
            NSApp.terminate(nil)
            return
        } catch {
            notice = "The `tunnels` command will not work this session: the app could not open its control socket (\(error))."
        }

        Notifier.shared.setUp()
        watchNetworkAndSleep()
        watchWiFi()
        manager.start()
        SetupModel.shared.start(manager)
        IncomingModel.shared.start()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.now = Date()
                OutgoingModel.shared.tick()
                SetupModel.shared.tick()
                HealthModel.shared.tick(self.now)
                ProxmoxModel.shared.tick(self.now)
                SASEModel.shared.tick(self.now)
                WorkspacesModel.shared.tick(self.now)
                self.healthMonitor.tick(self.tunnels, state: { self.state($0) }, now: self.now)
                if Int(self.now.timeIntervalSince1970) % 2 == 0 { self.sampleTraffic(); WidgetBridge.shared.record(self) }
                if Int(self.now.timeIntervalSince1970) % 60 == 0 { WidgetBridge.shared.update(self) }
                if self.tunnels.contains(where: { $0.stopsAt != nil }) {
                    for t in self.manager.expireShares(now: self.now) { Notifier.shared.post(.shareEnded(t)) }
                }
            }
        }
        refresh()
    }

    /// Called once the app's menus or its menu bar icon exist (so windows can
    /// be opened).
    func canOpenWindows(_ open: OpenWindowAction) {
        let first = openWindow == nil
        openWindow = open
        guard first else { return }
        // Someone new walks through the introduction first; the window opens after it.
        let new = Introduction.opensItself(seen: didOnboard, tunnels: tunnels.count, savedServers: HostsModel.shared.hosts.count)
        if new || opensAtStart {
            DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.shared.show(new ? .introduction : .main(nil)) } }
        }
    }

    func shutdown() {
        server?.stop()
        pathMonitor?.cancel()
        history.save()
        HealthModel.shared.save()
        ProxmoxModel.shared.saveBook()
        SASEModel.shared.save()
        WorkspacesModel.shared.remember(at: Date())
        supervisor.shutdown()
        IncomingModel.shared.shutdown()
        NetworksModel.shared.networks.shutdown()
    }

    // MARK: Windows

    enum Destination {
        case editor(EditorTarget)
        case log(UUID?)
        /// The introduction, from its first page.
        case introduction
        /// Its last page: the servers from ~/.ssh/config.
        case onboarding
        case test(UUID?)
        case ports(UUID)
        case share(UUID)
        case relayShare
        case inspector(UUID)
        case quickShare
        case agentApproval
        /// The app's window, on a page; nil: where it was.
        case main(MainNav.Place?)
        case trust(TrustTarget)
        case forwardEditor(ForwardTarget)
        /// A new session on a tunnel's server; nil: the Terminal page.
        case terminal(UUID?)
        /// A tunnel's server's files.
        case terminalFiles(UUID)
        /// The window with ⌘K open.
        case quickConnect
        /// A host from the open sessions.
        case shell(HostList.Host)

        /// The id of its window in `TunnelsApp`.
        var windowID: String {
            switch self {
            case .editor: return "editor"
            case .log: return "log"
            case .introduction, .onboarding: return "onboarding"
            case .test: return "test"
            case .ports: return "ports"
            case .share: return "share"
            case .relayShare: return "relay-share"
            case .inspector: return "inspector"
            case .quickShare: return "quick-share"
            case .agentApproval: return "agent-approval"
            case .trust: return "trust"
            case .forwardEditor: return "forward-editor"
            case .main, .terminal, .terminalFiles, .quickConnect, .shell: return "main"
            }
        }
    }

    func show(_ d: Destination) {
        PanelOpener.close()
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        guard let openWindow else { return }
        // A window that is already open does not appear again: raise it.
        defer {
            let id = d.windowID
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { MainActor.assumeIsolated { WindowRaiser.raise(matching: id) } }
        }
        let nav = MainNav.shared
        let terminal = TerminalModel.shared
        if d.windowID == "main" { openWindow(id: "main") }
        switch d {
        case .main(let place): if let place { nav.go(place) }
        case .editor(let t): openWindow(id: "editor", value: t)
        case .log(let id): openWindow(id: "log", value: id ?? tunnels.first?.id ?? UUID())
        case .introduction, .onboarding:
            if case .introduction = d { IntroductionModel.shared.step = .welcome } else { IntroductionModel.shared.step = .yours }
            openWindow(id: "onboarding")
        case .test(let id): if let id { openWindow(id: "test", value: id) }
        case .ports(let id): openWindow(id: "ports", value: id)
        case .share(let id): openWindow(id: "share", value: id)
        case .relayShare: openWindow(id: "relay-share")
        case .inspector(let id): openWindow(id: "inspector", value: id)
        case .quickShare: openWindow(id: "quick-share")
        case .agentApproval: openWindow(id: "agent-approval")
        case .trust(let t): openWindow(id: "trust", value: t)
        case .forwardEditor(let t): openWindow(id: "forward-editor", value: t)
        case .terminal(let id):
            if let h = id.flatMap(server) {
                terminal.open(h)
                nav.go(.session)
            } else {
                nav.go(terminal.current == nil ? .terminal : .session)
            }
        case .terminalFiles(let id): if let h = server(id) { terminal.showFiles(h) }
        case .quickConnect: nav.finding = true
        case .shell(let h):
            terminal.reopen(h)
            nav.go(.session)
        }
    }

    /// The tunnel is up, but nothing answers behind it.
    func serviceDown(_ id: UUID) -> Bool {
        if state(id).isUp, case .down? = health[id] { return true }
        return false
    }

    /// Opens a new session on the tunnel's server with `command` at its
    /// prompt. Not in one that is open: something may be running there.
    func openTyping(_ command: String, on id: UUID) {
        guard let h = server(id) else { return }
        show(.main(nil))
        TerminalModel.shared.open(h).typed = command
        MainNav.shared.go(.session)
    }

    /// The same for a host. With a question, Ask opens beside it.
    func openTyping(_ command: String, on h: HostList.Host, asking question: String? = nil) {
        show(.main(nil))
        let tab = TerminalModel.shared.open(h)
        (tab.typed, tab.question) = (command, question)
        MainNav.shared.go(.session)
    }

    /// A shell in a container, at the prompt. The person pressed Shell and
    /// Tunnels wrote it, from a plain name, so it doesn't go the way above:
    /// there an AI's words come too, and a command like this one is refused.
    func openShell(in c: ServerHealth.Container, on h: HostList.Host) {
        guard let command = c.shellCommand else { return }
        openWaiting(command, on: h)
    }

    /// The restart of a machine, on the host it runs on. Tunnels wrote it too,
    /// from the machine's number, and only the person presses Return.
    func openRestart(_ i: ProxmoxReading.Item, on h: HostList.Host) {
        guard let command = i.restartCommand(user: h.server.user) else { return }
        // Said before, so it can't be missed at the prompt.
        if i.restartsHard {
            let a = NSAlert()
            a.messageText = "\(i.name) can only be reset"
            a.informativeText = "VMware Tools doesn\u{2019}t run in it, so ESXi can\u{2019}t ask it to restart. The command is a hard reset, like the button on a computer: what isn\u{2019}t saved in it is lost. It waits at the prompt until you press Return."
            a.addButton(withTitle: "Open Terminal")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        openWaiting(command, on: h, saying: "Press Return to \(i.restartsHard ? "reset" : "restart") \(i.name).")
    }

    private func openWaiting(_ command: String, on h: HostList.Host, saying text: String? = nil) {
        show(.main(nil))
        let terminal = TerminalModel.shared
        terminal.open(h).waits = command
        MainNav.shared.go(.session)
        // Something may run in a session that was kept: nothing is typed there.
        if terminal.reattach(for: h) != .off { showToast("This host keeps its sessions, so type it yourself: \(command)") } else if let text { showToast(text) }
    }

    /// The window showing this tunnel, or this share.
    func reveal(_ t: Tunnel) {
        if t.isShare { MainNav.shared.share = t.id } else {
            MainNav.shared.tunnel = t.id
            TunnelRows.shared.port = nil
            // Not hidden by what was typed before.
            TunnelRows.shared.filter = TunnelFilter()
        }
        show(.main(t.isShare ? .shares : .tunnels))
    }

    /// A tunnel's server as a terminal host (over the tunnel's login when
    /// it's up).
    private func server(_ id: UUID) -> HostList.Host? {
        guard let t = tunnels.first(where: { $0.id == id }) else { return nil }
        let list = TerminalModel.shared.hostList().all
        return list.first { $0.server.host == t.host && $0.server.port == t.port && $0.server.user == t.user }
            ?? HostList.Host(id: t.id.uuidString, name: t.name, detail: "\(t.user)@\(t.host)", tunnelUp: nil, server: t)
    }

    // MARK: Reading state

    func state(_ id: UUID) -> TunnelState {
        info[id]?.state ?? (tunnels.first { $0.id == id }?.paused == true ? .paused : .connecting)
    }

    /// Reads the open connections of every tunnel that is up, off the main
    /// thread. An on-demand tunnel's forwards are listened on by this app.
    private func sampleTraffic() {
        guard !trafficBusy else { return }
        var jobs: [(Tunnel, Int32)] = []
        for t in tunnels where t.forwards.contains(where: { $0.kind != .remote }) {
            guard state(t.id).isUp, let pid = t.onDemand != nil ? getpid() : info[t.id]?.pid else {
                if traffic[t.id] != nil { traffic[t.id] = nil; meter.forget(t.id) }
                continue
            }
            jobs.append((t, pid))
        }
        guard !jobs.isEmpty else { return }
        trafficBusy = true
        let meter = self.meter
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var got: [UUID: TrafficMeter.Reading] = [:]
            for (t, pid) in jobs { got[t.id] = meter.sample(t, pid: pid) }
            Task { @MainActor in
                guard let self else { return }
                self.trafficBusy = false
                for (id, r) in got { self.traffic[id] = r }
            }
        }
    }

    func statusLine(_ id: UUID) -> String { Wording.statusLine(state(id), now: now) }

    var overall: OverallState { OverallState.from(tunnels.map { state($0.id) }) }
    var iconStatus: IconStatus { IconStatus.from(tunnels.map { state($0.id) }, networks: NetworksModel.shared.list.map(\.state)) }

    /// "5 of 6 up"; "" without tunnels. Shares are counted on their own page.
    var upLine: String {
        let mine = tunnels.filter { !$0.isShare }
        return mine.isEmpty ? "" : "\(mine.filter { state($0.id).isUp }.count) of \(mine.count) up"
    }

    /// The server refused this tunnel's key twice.
    func keyRefused(_ id: UUID) -> Bool { state(id) == .failed(message: Wording.refusedStop) }

    var anyRunning: Bool { tunnels.contains { !$0.paused } }
    var anyPaused: Bool { tunnels.contains { $0.paused } }

    /// "2 up · 1 reconnecting · 1 needs you", or "All 3 up".
    var summary: String {
        let states = tunnels.map { state($0.id) }
        let up = states.filter(\.isUp).count
        let failed = states.filter(\.isFailed).count
        let paused = states.filter { $0 == .paused }.count
        let ready = states.filter { if case .standby = $0 { return true }; return false }.count
        let other = states.count - up - failed - paused - ready
        if states.isEmpty { return "No tunnels yet" }
        if up == states.count { return states.count == 1 ? "Up" : "All \(up) up" }
        if paused == states.count { return "All paused" }
        var parts: [String] = []
        if up > 0 { parts.append("\(up) up") }
        if ready > 0 { parts.append("\(ready) ready") }
        if other > 0 { parts.append("\(other) reconnecting") }
        if paused > 0 { parts.append("\(paused) paused") }
        if failed > 0 { parts.append("\(failed) need\(failed == 1 ? "s" : "") you") }
        return parts.joined(separator: " · ")
    }

    /// The kind of host-key problem a failed tunnel has, if any.
    func hostKeyProblem(_ id: UUID) -> TrustTarget.Kind? {
        guard let t = tunnels.first(where: { $0.id == id }), case .failed(let m) = state(id) else { return nil }
        if m == Wording.hostKeyUnknown(t) { return .unknown }
        if m == Wording.hostKeyChanged(t) { return .changed }
        return nil
    }

    private func scheduleRefresh() {
        guard !refreshPending else { return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            MainActor.assumeIsolated {
                self?.refreshPending = false
                self?.refresh()
            }
        }
    }

    private func refresh() {
        let before = tunnels.count
        tunnels = manager.tunnels
        // A tunnel removed or put back from the `tunnels` command.
        if tunnels.count != before { recentlyRemoved = manager.recentlyRemoved() }
        info = supervisor.allInfo()
        now = Date()
        for t in tunnels {
            let s = state(t.id)
            history.record(t.id, s, at: now)
        }
        history.forget(except: Set(tunnels.map(\.id)))
        refreshAwake()
        if !tunnels.isEmpty { didOnboard = true }
        WidgetBridge.shared.update(self)
    }

    // MARK: Actions

    func pause(_ id: UUID) { manager.setPaused(id, true) }
    func resume(_ id: UUID) { manager.setPaused(id, false) }
    func reconnect(_ id: UUID) { manager.reconnect(id) }

    /// The key `id` is stopped for, when it is stopped because one is locked.
    func lockedKey(_ id: UUID) -> String? {
        guard let t = tunnels.first(where: { $0.id == id }), case .failed(let m) = state(id) else { return nil }
        return Wording.lockedKey(of: t, said: m)
    }

    /// Opens Terminal to unlock the key, then starts the tunnel once the
    /// agent holds it. Gives up after 3 minutes.
    func unlockKey(for id: UUID) {
        guard let path = lockedKey(id) else { return }
        PassphraseTerminal.unlock(path)
        Task {
            for _ in 0..<90 {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                // Started, paused or removed in the meantime: nothing to do.
                guard lockedKey(id) == path else { return }
                if await Task.detached(operation: { SSHKeys.isUnlocked(path) }).value {
                    reconnect(id)
                    return
                }
            }
        }
    }
    func pauseAll() { manager.setAllPaused(true) }
    func resumeAll() { manager.setAllPaused(false) }
    /// Adds a forward to `remote` on the tunnel's server (What's on this server?).
    func addForward(_ t: Tunnel, remote: Int, service: String? = nil, container: String? = nil, as old: Forward? = nil) -> ControlResponse {
        let r = manager.addForward(t, remote: remote, local: nil, service: service, container: container, as: old)
        refresh()
        return r
    }

    func stopForward(_ t: Tunnel, remote: Int) -> ControlResponse {
        let r = manager.stopForward(t, remote: remote)
        refresh()
        return r
    }

    /// "Stop this forward", in the menus of a tunnel.
    func stopForward(_ t: Tunnel, _ f: Forward) {
        let i = manager.tunnel(t.id)?.forwards.firstIndex { $0.id == f.id } ?? 0
        let r = manager.stopForward(t, f)
        refresh()
        if r.ok {
            justStopped = Stopped(tunnel: t.id, forward: f, at: i, text: r.message ?? "Stopped \(Wording.portName(f)).")
            stoppedTask?.cancel()
            stoppedTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                if !Task.isCancelled { justStopped = nil }
            }
            // The Tunnels page says it, with Undo.
            if MainNav.shared.place == .tunnels, NSApp.keyWindow?.identifier?.rawValue.hasPrefix("main") == true { return }
        }
        if let m = r.message { showToast(m) }
    }

    struct Stopped { var tunnel: UUID, forward: Forward, at: Int, text: String }
    /// The forward that was stopped last, for Undo.
    @Published private(set) var justStopped: Stopped?
    private var stoppedTask: Task<Void, Never>?

    func undoStop() {
        guard let s = justStopped else { return }
        dismissStopped()
        let r = manager.putBack(s.forward, in: s.tunnel, at: s.at)
        refresh()
        if !r.ok, let m = r.message { showToast(m) }
    }

    func dismissStopped() { stoppedTask?.cancel(); justStopped = nil }

    /// AI agents' questions waiting for an answer, oldest first.
    @Published var agentQuestions: [AgentGate.Request] = []

    func answerAgent(_ id: String, _ a: AgentGate.Answer) {
        manager.agents.answer(id, a)
        agentQuestions = manager.agents.waiting
        refresh()
    }

    /// "Review and add…": the form, filled in, with no key.
    func review(_ r: AgentGate.Request, _ s: AgentGate.Suggestion) {
        answerAgent(r.id, .once)
        show(.editor(EditorTarget(suggested: s)))
    }

    func refreshAgentQuestions() { agentQuestions = manager.agents.waiting }

    /// Whether a share is up right now.
    var sharing: Bool { tunnels.contains { $0.isShare && state($0.id).isUp } }

    /// Keeps the Mac from idle sleep while a share is up (the screen may
    /// still turn off), when the setting is on.
    private func refreshAwake() {
        let want = keepAwakeWhileSharing && sharing
        if want && awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled],
                                                          reason: "Tunnels is sharing a port")
        } else if !want, let a = awake {
            ProcessInfo.processInfo.endActivity(a)
            awake = nil
        }
    }

    /// The public address of a share, once there is one.
    func shareAddress(_ t: Tunnel) -> String? { t.shareRelay != nil ? relayURL(t.id) : t.publicURL }

    /// Quick share: a relay share of `port`, or one of the person's own
    /// shares pointed at it, for an hour. Returns the share's id, or a
    /// problem in words.
    func quickShare(port: Int, through existing: UUID?) -> Result<UUID, QuickShareError> {
        let lasts: TimeInterval = 3600
        if let id = existing, let share = tunnels.first(where: { $0.id == id }) {
            let t = Share.repointed(share, toLocalPort: port, lasts: lasts)
            let problems = TunnelValidator.validate(t, others: tunnels).filter { !$0.isWarning }
            if let p = problems.first { return .failure(.init(message: p.message)) }
            manager.upsert(t)
            refresh()
            return .success(t.id)
        }
        // Already shared through the relay: use that one, for another hour.
        if var t = tunnels.first(where: { $0.shareRelay != nil && $0.forwards.first?.targetPort == port }) {
            t.paused = false
            t.stopsAt = Date().addingTimeInterval(lasts)
            manager.upsert(t)
            refresh()
            askWhoItIs(t)
            return .success(t.id)
        }
        let relay = ShareRelay.defaultRelay
        let key: String
        do { key = try ShareRelay.ensureKey() } catch { return .failure(.init(message: "\(error)")) }
        var name = "Share :\(port)"
        var n = 2
        while tunnels.contains(where: { $0.name.lowercased() == name.lowercased() }) { name = "Share :\(port) (\(n))"; n += 1 }
        let t = Share.make(relay: relay, localPort: port, keyPath: key, stopsAt: Date().addingTimeInterval(lasts), name: name)
        if let e = addShare(t) { return .failure(.init(message: e)) }
        askWhoItIs(t)
        return .success(t.id)
    }

    /// A relay this Mac doesn't know yet shows its identity first.
    private func askWhoItIs(_ t: Tunnel) {
        guard HostKeys.knownFingerprints(host: t.host, port: t.port).isEmpty else { return }
        show(.trust(TrustTarget(kind: .unknown, host: t.host, port: t.port, tunnelID: t.id)))
    }

    struct QuickShareError: Error { let message: String }

    /// A relay share's address, once the relay has given it.
    func relayURL(_ id: UUID) -> String? { info[id]?.publicURL }

    /// A share's own settings from the Share window: when it stops, its
    /// password and whether requests are recorded for the inspector.
    func adjustShare(_ id: UUID, stopsAt: Date?, password: String?, inspect: Bool) {
        guard var t = manager.tunnel(id) else { return }
        t.stopsAt = stopsAt
        t.sharePassword = password
        t.shareInspect = inspect ? nil : false
        manager.upsert(t)
        refresh()
    }

    /// Adds a share tunnel (Share a port from this Mac).
    func addShare(_ t: Tunnel) -> String? {
        let problems = TunnelValidator.validate(t, others: tunnels).filter { !$0.isWarning }
        if let p = problems.first { return p.message }
        manager.upsert(t)
        refresh()
        return nil
    }

    func save(_ t: Tunnel) {
        manager.upsert(t)
        if t.networkRule != nil { readWiFi() }
    }

    /// Removes a tunnel at once. The panel offers Undo for a few seconds,
    /// and the ⋯ menu keeps it under Recently removed for 30 days.
    func remove(_ id: UUID) {
        guard let t = manager.tunnel(id) else { return }
        manager.remove(id)
        if expanded == id { expanded = nil }
        recentlyRemoved = manager.recentlyRemoved()
        justRemoved = t
        undoTask?.cancel()
        undoTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if !Task.isCancelled { justRemoved = nil }
        }
    }

    /// Puts a removed tunnel back: paused from Recently removed, as it was
    /// from Undo.
    func restore(_ id: UUID, asItWas: Bool = false) {
        undoTask?.cancel()
        justRemoved = nil
        if let t = manager.restore(id, asItWas: asItWas) { showToast(Wording.restored(t.name, paused: t.paused)) }
        recentlyRemoved = manager.recentlyRemoved()
    }

    func dismissUndo() {
        undoTask?.cancel()
        justRemoved = nil
    }

    // MARK: Groups

    /// The group names in use, in list order.
    var groups: [String] { TunnelManager.groups(in: tunnels) }

    /// Tunnels under their groups, as the panel shows them.
    /// Tunnels that aren't from a project file, in their groups.
    var sections: [GroupSection<Tunnel>] { GroupSections.make(tunnels.filter { $0.project == nil }, group: \.group) }

    /// Projects with tunnels here, the one used last first.
    var projects: [ProjectSection] {
        let dirs = Set(tunnels.compactMap(\.project))
        let used = ProjectApprovals.load().lastUsed
        return dirs.sorted { (used[$0] ?? .distantPast, $1) > (used[$1] ?? .distantPast, $0) }.map { dir in
            let file = projectFiles[dir] ?? loadProject(dir)
            return ProjectSection(directory: dir, file: file, tunnels: tunnels.filter { $0.project == dir },
                                  command: ProjectFile.suggestedCommand(in: dir))
        }
    }

    struct ProjectSection: Identifiable {
        let directory: String
        let file: ProjectFile?
        let tunnels: [Tunnel]
        let command: String
        var id: String { directory }
        var name: String { (directory as NSString).lastPathComponent }
        /// "DATABASE_URL set for tunnels run"
        func envLine(_ t: Tunnel) -> String? {
            guard let keys = file?.entries.first(where: { $0.name == t.name })?.env.keys.sorted(), !keys.isEmpty else { return nil }
            return keys.joined(separator: ", ") + " set for tunnels run"
        }
    }

    private var projectFiles: [String: ProjectFile] = [:]

    private func loadProject(_ dir: String) -> ProjectFile? {
        let path = (dir as NSString).appendingPathComponent(ProjectFile.fileName)
        let f = try? ProjectFile.load(path)
        if let f { projectFiles[dir] = f }
        return f
    }

    func members(of group: String) -> [Tunnel] { tunnels.filter { $0.isIn(group: group) } }

    func groupIsRunning(_ group: String) -> Bool { members(of: group).contains { !$0.paused } }

    func setGroupPaused(_ group: String, _ paused: Bool) {
        manager.setGroupPaused(group, paused)
        let n = members(of: group).count
        showToast(Wording.groupPaused(group, paused: paused, count: n))
    }

    private var collapsedGroups: Set<String> {
        get { Set(collapsedGroupsText.split(separator: "\n").map(String.init)) }
        set { collapsedGroupsText = newValue.sorted().joined(separator: "\n") }
    }

    func isCollapsed(_ group: String) -> Bool { collapsedGroups.contains(group.lowercased()) }

    func toggleCollapsed(_ group: String) {
        objectWillChange.send()
        var c = collapsedGroups
        if !c.insert(group.lowercased()).inserted { c.remove(group.lowercased()) }
        collapsedGroups = c
    }

    func copyCommand(_ id: UUID) {
        guard let t = manager.tunnel(id) else { return }
        copy(supervisor.builder.commandLine(for: t), toast: "Copied the ssh command")
    }

    func copy(_ text: String, toast message: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if let message { showToast(message) }
    }

    func showToast(_ m: String) {
        toast = m
        toastTask?.cancel()
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if !Task.isCancelled { toast = nil }
        }
    }

    /// Opens a local forward in the browser (https or http, as set or guessed).
    func open(_ f: Forward) {
        if let url = LocalNames.shared.url(for: f) ?? f.localURL { NSWorkspace.shared.open(url) }
    }

    /// The forward a tunnel's "Open" button opens: the first web page on this Mac.
    func webForward(_ t: Tunnel) -> Forward? {
        t.forwards.first { $0.localURL != nil }
    }

    /// Its first service, in its app; a tunnel that isn't up says so.
    func openFirst(_ t: Tunnel) {
        guard let f = t.forwards.first(where: { $0.kind == .local }) else { return }
        guard state(t.id).isUp else { showToast("\(t.name) isn't up, so there's nothing to open"); return }
        openInApp(f)
    }

    func copyAddress(_ f: Forward) {
        let text = OpenWith.address(for: f)
        copy(text, toast: "Copied \(text)")
    }

    /// Copies the diagnostics report (see `Diagnostics`).
    func copyDiagnostics(showNames: Bool = false) {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? TunnelsVersion.string
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        let snaps = tunnels.map { t -> Diagnostics.TunnelSnapshot in
            let budget = supervisor.loginBudget(for: ServerKey(host: t.host, port: t.port))
            var service: String?
            switch health[t.id] {
            case .ok?: service = "answers"
            case .down(let m, _)?: service = "not answering: " + m
            case .checking?: service = "checking"
            case nil: service = nil
            }
            return Diagnostics.TunnelSnapshot(tunnel: t, info: info[t.id], service: service,
                                              loginsUsed: budget.used, loginLimit: budget.limit)
        }
        let now = self.now
        Task.detached {
            let env = Diagnostics.Environment.current(appVersion: version + (build.map { " (\($0))" } ?? ""))
            let text = Diagnostics.report(snaps, environment: env, showNames: showNames, now: now)
            await MainActor.run {
                self.copy(text, toast: showNames ? "Copied diagnostics" : "Copied diagnostics (names hidden)")
            }
        }
    }

    func checkServiceNow(_ id: UUID) {
        if let t = tunnels.first(where: { $0.id == id }) { healthMonitor.checkNow(t) }
    }

    func setOpenAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            notice = "Could not change Open at login: \(error.localizedDescription)"
        }
        let status = SMAppService.mainApp.status
        openAtLogin = status == .enabled
        if status == .requiresApproval {
            notice = "macOS needs your approval: turn Tunnels on under Login Items in System Settings."
            SMAppService.openSystemSettingsLoginItems()
        }
    }

    func importTunnels(from url: URL) {
        do {
            let n = try manager.importTunnels(from: url)
            notice = "Imported \(n) tunnel\(n == 1 ? "" : "s"). They start paused: check each one, then press Resume."
        } catch {
            notice = "\(error)"
        }
    }

    func exportTunnels(to url: URL) {
        do {
            try manager.export(to: url)
            notice = "Exported \(tunnels.count) tunnel\(tunnels.count == 1 ? "" : "s"). The file holds key paths, never keys."
        } catch {
            notice = "Could not export: \(error.localizedDescription)"
        }
    }

    // MARK: Network and sleep

    /// Reads the Wi-Fi name for tunnels with a network rule: now, when
    /// permission changes, and every 20 s (macOS sends no reliable notice
    /// when only the network's name changes).
    private func watchWiFi() {
        let wifi = MacWiFi.shared
        wifi.onPermissionChange = { [weak self] in self?.readWiFi() }
        if usesWiFi {
            wifi.askIfNeeded()
            supervisor.setNetworkName(wifi.current())
            WaysModel.shared.saw(wifi.seen())
        }
        wifiTimer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.readWiFi() }
        }
    }

    private var usesWiFi: Bool { tunnels.contains { $0.networkRule != nil } || manager.tunnels.contains { $0.networkRule != nil } || WaysModel.shared.usesWiFi }

    func readWiFi() {
        WaysModel.shared.lookForVPN()
        guard usesWiFi else { return }
        MacWiFi.shared.askIfNeeded()
        let supervisor = supervisor
        DispatchQueue.global().async {
            supervisor.setNetworkName(MacWiFi.shared.current())
            let seen = MacWiFi.shared.seen()
            DispatchQueue.main.async { MainActor.assumeIsolated { WaysModel.shared.saw(seen) } }
        }
    }

    private func watchNetworkAndSleep() {
        let monitor = NWPathMonitor()
        let networks = NetworksModel.shared.networks, incoming = IncomingModel.shared.incoming
        monitor.pathUpdateHandler = { [supervisor] path in
            supervisor.setNetwork(online: path.status == .satisfied)
            if path.status == .satisfied {
                networks.retryNow()
                incoming.retryNow()
            }
            supervisor.setNetworkName(MacWiFi.shared.current())
            // Just joined, the name can come a moment after the network does.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated { AppModel.shared.readWiFi() } }
            let seen = MacWiFi.shared.seen()
            DispatchQueue.main.async { MainActor.assumeIsolated { WaysModel.shared.saw(seen); WaysModel.shared.lookForVPN() } }
        }
        monitor.start(queue: DispatchQueue(label: "tunnels.network"))
        pathMonitor = monitor

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [supervisor] _ in
            supervisor.willSleep()
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [supervisor] _ in
            supervisor.didWake()
            networks.retryNow()
            incoming.retryNow()
        }
    }
}

// MARK: - Words for the panel

enum Route {
    /// "cloud-01" from "cloud-01.example.net"; addresses stay whole.
    static func short(_ host: String) -> String { Wording.shortHost(host) }

    static func isLoopback(_ h: String) -> Bool {
        ["localhost", "127.0.0.1", "::1", "[::1]"].contains(h.lowercased())
    }

    /// "This Mac :9443 → cloud-01 :9443"
    static func line(_ f: Forward, in t: Tunnel) -> String {
        let server = short(t.host)
        switch f.kind {
        case .local:
            let target = isLoopback(f.targetHost) ? server : short(f.targetHost)
            return "This Mac :\(f.listenPort) → \(target) :\(f.targetPort)"
        case .remote:
            let target = isLoopback(f.targetHost) ? "this Mac" : short(f.targetHost)
            return "\(server) :\(f.listenPort) → \(target) :\(f.targetPort)"
        case .dynamic:
            return "Web proxy on this Mac :\(f.listenPort)"
        }
    }

    /// The card's route: the first forward, "+ 1 more", and "via bastion".
    static func line(_ t: Tunnel) -> String {
        guard let first = t.forwards.first else { return t.host }
        var s = line(first, in: t)
        if t.forwards.count > 1 { s += "  + \(t.forwards.count - 1) more" }
        if let j = t.jump { s += " via \(short(j.host))" }
        return s
    }

    static func kind(_ t: Tunnel) -> String {
        let kinds = Set(t.forwards.map(\.kind))
        if kinds.count > 1 { return "Mixed" }
        switch kinds.first {
        case .local: return "Forward"
        case .remote: return "Reverse"
        case .dynamic: return "SOCKS"
        case nil: return "Empty"
        }
    }
}

// MARK: - Uptime history

/// When each tunnel was up, down or paused over the last 24 hours. Kept in
/// `history.json` beside the tunnel list, so the bar survives a restart.
/// Time when the app was not running shows as "no data".
@MainActor
final class UptimeHistory {
    struct Mark: Codable, Equatable {
        var date: Date
        var kind: String   // up, down, paused, unknown
    }

    private var marks: [UUID: [Mark]] = [:]
    private var dirty = false
    private var lastSave = Date.distantPast
    private let url = AppPaths.directory.appendingPathComponent("history.json")

    init() {
        if let data = try? Data(contentsOf: url) {
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            marks = (try? dec.decode([UUID: [Mark]].self, from: data)) ?? [:]
        }
        // The app was not running between the last mark and now.
        let now = Date()
        for id in marks.keys { append(id, Mark(date: now.addingTimeInterval(-0.001), kind: "unknown")) }
    }

    static func kind(_ s: TunnelState) -> String {
        switch s {
        case .up: return "up"
        case .paused: return "paused"
        // This Mac had no network: nothing the tunnel did, so no drop.
        case .offline: return "unknown"
        default: return "down"
        }
    }

    func record(_ id: UUID, _ s: TunnelState, at date: Date) {
        append(id, Mark(date: date, kind: Self.kind(s)))
        if dirty && date.timeIntervalSince(lastSave) > 30 { save() }
    }

    private func append(_ id: UUID, _ m: Mark) {
        var list = marks[id] ?? []
        if list.last?.kind == m.kind { return }
        list.append(m)
        let cutoff = Date().addingTimeInterval(-25 * 3600)
        if let firstKept = list.lastIndex(where: { $0.date < cutoff }), firstKept > 0 {
            list.removeFirst(firstKept)
        }
        marks[id] = list
        dirty = true
    }

    func forget(except ids: Set<UUID>) {
        for id in marks.keys where !ids.contains(id) { marks[id] = nil; dirty = true }
    }

    func save() {
        guard dirty else { return }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(marks) {
            try? AppPaths.writePrivate(data, to: url)
        }
        dirty = false
        lastSave = Date()
    }

    private func kind(_ id: UUID, at date: Date) -> UptimeSegment {
        guard let list = marks[id], let m = list.last(where: { $0.date <= date }) else { return .unknown }
        switch m.kind {
        case "up": return .up
        case "down": return .down
        case "paused": return .paused
        default: return .unknown
        }
    }

    /// The last 24 hours in `count` slices, oldest first.
    func segments(_ id: UUID, now: Date, count: Int = 48) -> [UptimeSegment] {
        let slice = 24 * 3600 / Double(count)
        return (0..<count).map { i in
            kind(id, at: now.addingTimeInterval(-24 * 3600 + (Double(i) + 0.5) * slice))
        }
    }

    /// When it went from up to down, in the last 24 hours.
    func drops(_ id: UUID, now: Date) -> [Date] {
        let list = marks[id] ?? []
        return zip(list, list.dropFirst())
            .filter { $0.kind == "up" && $1.kind == "down" && now.timeIntervalSince($1.date) < 86_400 }
            .map { $1.date }
    }

    struct Summary {
        var percentUp: Int?
        var drops: Int
        var longestDown: TimeInterval
    }

    /// "96% up · 3 drops · longest 7 min" for the last 24 hours. Paused time
    /// and time without data are left out of the percentage.
    func summary(_ id: UUID, now: Date) -> Summary {
        let start = now.addingTimeInterval(-24 * 3600)
        let list = marks[id] ?? []
        var up: TimeInterval = 0, down: TimeInterval = 0, longest: TimeInterval = 0
        var drops = 0
        for (i, m) in list.enumerated() {
            let from = max(m.date, start)
            let to = i + 1 < list.count ? list[i + 1].date : now
            guard to > from else { continue }
            let d = to.timeIntervalSince(from)
            if m.kind == "up" { up += d }
            if m.kind == "down" {
                down += d
                longest = max(longest, d)
                if i > 0, list[i - 1].kind == "up", m.date >= start { drops += 1 }
            }
        }
        let total = up + down
        return Summary(percentUp: total > 0 ? Int((up / total * 100).rounded(.down)) : nil, drops: drops, longestDown: longest)
    }
}

// MARK: - Notifications

/// macOS notifications: only when a tunnel stops for good, or comes back
/// after more than 5 minutes down (the supervisor decides). Several at once
/// become one. "Reconnect" and "Show log" work from the notification.
@MainActor
final class Notifier: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    /// What macOS allows. Neither is true until the person has answered.
    @Published private(set) var allowed = false
    @Published private(set) var blocked = false
    private var pending: [Notice] = []
    private var flushScheduled = false

    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let reconnect = UNNotificationAction(identifier: "reconnect", title: "Reconnect")
        let log = UNNotificationAction(identifier: "log", title: "Show log", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "stopped", actions: [reconnect, log], intentIdentifiers: []),
            UNNotificationCategory(identifier: "locked",
                                   actions: [UNNotificationAction(identifier: "unlock", title: "Unlock key", options: [.foreground]), log],
                                   intentIdentifiers: []),
            UNNotificationCategory(identifier: "back", actions: [log], intentIdentifiers: []),
            UNNotificationCategory(identifier: "update",
                                   actions: [UNNotificationAction(identifier: "install", title: "Install…", options: [.foreground])],
                                   intentIdentifiers: []),
            UNNotificationCategory(identifier: "session",
                                   actions: [UNNotificationAction(identifier: "show", title: "Show", options: [.foreground])],
                                   intentIdentifiers: []),
        ])
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { Notifier.shared.refreshPermission() } }
        }
        refreshPermission()
        // Back from System Settings, the answer may be another one.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { Notifier.shared.refreshPermission() }
        }
    }

    /// Asks macOS whether it lets Tunnels' notifications through, then sends
    /// the update's notification if that one is still due.
    func refreshPermission() {
        UNUserNotificationCenter.current().getNotificationSettings { s in
            let status = s.authorizationStatus
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let me = Notifier.shared
                    let allowed = status == .authorized || status == .provisional
                    if me.allowed != allowed { me.allowed = allowed }
                    if me.blocked != (status == .denied) { me.blocked = status == .denied }
                    Updates.shared.notifyIfDue()
                }
            }
        }
    }

    /// System Settings, at Tunnels' own notifications.
    func openSystemSettings() {
        let id = Bundle.main.bundleIdentifier ?? ""
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)")!)
    }

    func post(_ n: Notice) {
        WidgetBridge.shared.event(n.title)
        let back = n.title.hasSuffix(" is back up")
        let model = AppModel.shared
        if back ? !model.notifyBack : !model.notifyStops { return }
        pending.append(n)
        guard !flushScheduled else { return }
        flushScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    private func flush() {
        flushScheduled = false
        let batch = pending
        pending = []
        // One notification for each share, however often its address changes.
        for (id, news) in Dictionary(grouping: batch.filter { $0.kind != .state }, by: \.tunnelID) {
            guard let n = news.last else { continue }
            deliver(title: n.title, body: n.body, category: "back", id: id, replacing: "share-" + id.uuidString, quiet: news.allSatisfy { $0.kind == .moved })
        }
        let stops = batch.filter { $0.kind == .state && !$0.title.hasSuffix(" is back up") }
        let backs = batch.filter { $0.title.hasSuffix(" is back up") }
        if stops.count > 1 {
            let names = stops.compactMap { n in AppModel.shared.tunnels.first { $0.id == n.tunnelID }?.name }
            deliver(title: "\(stops.count) tunnels stopped", body: names.joined(separator: ", ") + ". Open Tunnels to see why.",
                    category: "stopped", id: nil)
        } else if let n = stops.first {
            let tunnel = AppModel.shared.tunnels.first { $0.id == n.tunnelID }
            if let path = tunnel.flatMap({ Wording.lockedKey(of: $0, said: n.body) }) {
                deliver(title: n.title, body: "Its key \((path as NSString).lastPathComponent) is locked. Unlock it to start the tunnel.",
                        category: "locked", id: n.tunnelID)
            } else {
                deliver(title: n.title, body: n.body, category: "stopped", id: n.tunnelID)
            }
        }
        if backs.count > 1 {
            deliver(title: "\(backs.count) tunnels are back up", body: "They were down for more than 5 minutes.", category: "back", id: nil)
        } else if let n = backs.first {
            deliver(title: n.title, body: n.body, category: "back", id: n.tunnelID)
        }
    }

    /// A paired computer asks to have a service used on this Mac.
    func post(_ news: OfferNews.Item) {
        let w = Wording.offered(news)
        deliver(title: w.title, body: w.body, category: "offer", id: nil, extra: ["connect": news.computer])
    }

    /// "Tunnels 1.2.0 is available": once per version (see Updates.notifyIfDue).
    func postUpdate(version: String) {
        deliver(title: Wording.updateReady(version),
                body: "Click to see what's new and install it. Your tunnels restart for a few seconds.",
                category: "update", id: nil, extra: ["update": version])
    }

    /// A command is done, or a program needs the person: the host's name in
    /// the person's own list and the time, and nothing the server wrote. A
    /// newer one takes the place of the last one from the same session.
    func post(_ n: SessionWatch.Notice, session: UUID, host: String) {
        let w = Wording.session(n, host: host)
        deliver(title: w.title, body: w.body, category: "session", id: nil, extra: ["session": session.uuidString], replacing: Self.request(session))
    }

    /// A server's disk, a container or a restart: told once.
    func post(_ a: HealthBook.Alert, name: String, _ h: ServerHealth) {
        let w = Wording.health(a, name: name, h)
        deliver(title: w.title, body: w.body, category: "health", id: nil, extra: ["health": a.server.host, "port": String(a.server.port)],
                replacing: "health-\(a.server)-\(a.kind.rawValue)")
    }

    /// A server that was deleted.
    func withdraw(server s: ServerKey) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: HealthBook.Kind.allCases.map { "health-\(s)-\($0.rawValue)" })
    }

    /// The person is looking at the session: its notification has done its job.
    func withdraw(session: UUID) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.request(session)])
    }

    private static func request(_ session: UUID) -> String { "session-" + session.uuidString }

    private func deliver(title: String, body: String, category: String, id: UUID?, extra: [String: String] = [:], replacing: String? = nil, quiet: Bool = false) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = category
        var info: [String: String] = extra
        if let id { info["tunnel"] = id.uuidString }
        content.userInfo = info
        // Only in the list: no banner, no sound.
        if quiet { content.interruptionLevel = .passive }
        let req = UNNotificationRequest(identifier: replacing ?? UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(notification.request.content.interruptionLevel == .passive ? [.list] : [.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let action = response.actionIdentifier
        let id = (response.notification.request.content.userInfo["tunnel"] as? String).flatMap(UUID.init(uuidString:))
        let isUpdate = response.notification.request.content.userInfo["update"] != nil
        let session = response.notification.request.content.userInfo["session"] as? String
        let isOffer = response.notification.request.content.userInfo["connect"] != nil
        let info = response.notification.request.content.userInfo
        let server = (info["health"] as? String).flatMap { h in (info["port"] as? String).flatMap(Int.init).map { ServerKey(host: h, port: $0) } }
        Task { @MainActor in
            let model = AppModel.shared
            if let server {
                MainNav.shared.show(server: server)
                model.show(.main(.health))
                completionHandler()
                return
            }
            if isOffer {
                NetworksModel.shared.shown = false
                model.show(.main(.connect))
                completionHandler()
                return
            }
            if isUpdate {
                // The notification itself or its Install… button: Sparkle's update window.
                Updates.shared.checkNow()
                completionHandler()
                return
            }
            if let session {
                if let id = UUID(uuidString: session) { TerminalModel.shared.reveal(session: id) }
                completionHandler()
                return
            }
            switch action {
            case "reconnect":
                if let id { model.reconnect(id) }
            case "unlock":
                if let id { model.unlockKey(for: id) }
            default:
                model.show(.log(id))
            }
            completionHandler()
        }
    }
}
