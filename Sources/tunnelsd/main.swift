import Foundation
import TunnelsCore
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

// tunnelsd: the Linux background service. It owns every ssh child (through
// TunnelsCore's supervisor, with the same anti-ban rules as the Mac app),
// answers the control socket for `tunnels`, the TUI and the Omarchy bar
// plugin, watches the network and wake from sleep, runs the optional service
// checks, and sends desktop notifications. Run it as a systemd user service:
// `systemctl --user enable --now tunnels`.

func log(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
}

let args = Array(CommandLine.arguments.dropFirst())
if args.contains("--version") || args.contains("-v") {
    print("tunnelsd \(TunnelsVersion.string)")
    exit(0)
}
if args.contains("--help") || args.contains("-h") {
    print("""
    Usage: tunnelsd
    Runs your tunnels in the background. Start it with
      systemctl --user enable --now tunnels
    and control it with `tunnels` or `tunnels ui`.
    Files: \(AppPaths.tunnelsFile.path)
    Socket: \(AppPaths.socket.path)
    """)
    exit(0)
}

signal(SIGPIPE, SIG_IGN)
setvbuf(stdout, nil, _IOLBF, 0)

// A crash in an earlier run may have left ssh children behind.
Supervisor.killLeftovers(pidFile: AppPaths.pidFile)
let supervisor = Supervisor(pidFile: AppPaths.pidFile)
// If tunnelsd is killed with SIGKILL, its ssh children are ended too.
let orphanGuard = OrphanGuard.start(pidFile: AppPaths.pidFile)
let manager = TunnelManager(supervisor: supervisor)
manager.localNames = LocalNames.shared
if let w = manager.loadWarning { log(w) }

// Tunnels Connect: the connections out to paired Macs.
let connector = Connector(supervisor: supervisor)
connector.onLog = { log($0) }
manager.others = { connector.tunnels }
for c in ["reload", "start", "stop", "status", "list", "log", "login"] { manager.extraCommands["connect-" + c] = { connector.handle($0) } }

// And the computers that connect to this one. Nothing listens until the
// person turns it on.
let incoming = Incoming(program: Receiver.installedPath(), identities: FileIdentityStore(), macName: ProcessInfo.processInfo.hostName)
let tunnelPorts = { Set(manager.tunnels.flatMap { $0.forwards.filter { $0.kind != .remote }.map(\.listenPort) }) }
for c in Incoming.commands + ["connect-devices"] { manager.extraCommands[c] = { incoming.handle($0) } }

// Networks reached through their own OpenVPN server.
let vpnPrograms = VPNNetworks.installedPrograms()
let networks = VPNNetworks(networkProgram: vpnPrograms.network, openvpn: vpnPrograms.openvpn, profiles: FileVPNProfileStore())
networks.otherPorts = { tunnelPorts().union(incoming.snapshot.takenPorts) }
incoming.otherPorts = { tunnelPorts().union(networks.takenPorts) }
for c in VPNNetworks.commands { manager.extraCommands[c] = { networks.handle($0) } }

let server = ControlServer(handler: { manager.handle($0) })
server.snapshot = {
    var r = manager.statusResponse()
    r.agents = manager.agents.state
    return r
}

// Many small changes (each ssh log line is one) become one update for the
// watchers, at most every 150 ms.
let updates = Coalescer(delay: 0.15) { server.broadcast() }

let health = HealthChecker()
health.onChange = { updates.poke() }
manager.serviceStatus = { health.status($0) }
manager.serviceAnswered = { health.answered($0) }

let notifier = Notifier()

// "A new version is available": GitHub is asked at most once a day (a few
// seconds after start, then whenever a day has passed), only while
// Settings → Check for updates is on. Each new version is announced once.
let updateQueue = DispatchQueue(label: "tunnelsd.update")
var updateState = UpdateState.load()
manager.updateAvailable = {
    guard Preferences.load().checkUpdates else { return nil }
    return updateQueue.sync { updateState.available() }
}
func checkForUpdate() {
    updateQueue.async {
        updateState = UpdateState.load()   // `tunnels update --check` may have written it
        guard Preferences.load().checkUpdates, updateState.due() else { return }
        let found = UpdateCheck.fetchLatest()
        if found == nil { log("Update check: GitHub could not be reached; trying again in an hour.") }
        let announce = updateState.record(latest: found)
        updateState.save()
        if let v = announce, Preferences.load().checkUpdates {
            log("Tunnels \(v) is available.")
            notifier.sendUpdate(v)
        }
        updates.poke()
    }
}
// `tunnels update --check` saved a fresh result: show it.
manager.extraCommands["update-reload"] = { _ in
    updateQueue.async { updateState = UpdateState.load(); updates.poke() }
    checkForUpdate()   // if it's on and due (just turned on, say)
    return ControlResponse(ok: true)
}

supervisor.onChange = { _ in updates.poke() }
supervisor.onNotice = { notifier.send($0, tunnel: manager.tunnel($0.tunnelID)) }
manager.agents.onAsk = { r in
    if case .start(let name) = r.action { notifier.ask(r, tunnel: manager.tunnels.first { $0.name == name }) } else { notifier.ask(r, tunnel: nil) }
}
manager.agents.onChange = { updates.poke() }
manager.onListChange = { updates.poke() }
let asked = LastAsked()
let offered = Offered()
incoming.onChange = { s in
    if let r = asked.new(s.asking) { notifier.ask(r) }
    offered.new(s).forEach(notifier.offered)
    updates.poke()
}
networks.onChange = { updates.poke() }
connector.onChange = { manager.applyAll(); updates.poke() }

do {
    try server.start()
} catch ControlServer.StartError.alreadyRunning {
    log("tunnelsd is already running (\(AppPaths.socket.path) answers).")
    exit(0)
} catch {
    log("Could not open the control socket: \(error)")
    exit(1)
}

// The Wi-Fi name, for network rules ("only at home"). Read when the network
// changes, and every 20 s (a new Wi-Fi with the same route sends nothing).
let wifiQueue = DispatchQueue(label: "tunnelsd.wifi")
var lastWiFi: String??
func readWiFiName() {
    wifiQueue.async {
        let name = WiFiName.current()
        if lastWiFi != .some(name) {
            if lastWiFi != nil { log("Wi-Fi: \(name ?? "none")") }
            lastWiFi = .some(name)
            supervisor.setNetworkName(name)
            updates.poke()
        }
    }
}

let network = NetworkWatcher { online in
    log(online ? "Network is back." : "Network is gone; waiting.")
    supervisor.setNetwork(online: online)
    if online { networks.retryNow() }
    readWiFiName()
    updates.poke()
}
supervisor.setNetwork(online: network.isOnline)
// Before the tunnels start, so a rule holds them from the first second.
supervisor.setNetworkName(WiFiName.current())
network.start()

let wake = WakeWatcher {
    log("Woke from sleep.")
    supervisor.didWake()
    networks.retryNow()
    // ssh children may sit on dead connections now; ServerAlive notices
    // within 90 s. The network watcher catches a changed network at once.
    updates.poke()
}
wake.start()

manager.start()
do { try incoming.startIfOn() } catch { log("Tunnels Connect: \((error as? Incoming.Problem).map(Wording.incoming) ?? "\(error)")") }
networks.start()
log("tunnelsd \(TunnelsVersion.string): \(manager.tunnels.count) tunnel(s), socket \(AppPaths.socket.path)")

// Every second: service checks. Every 15 s: refresh watchers, so "Up for…"
// texts stay current for clients that show them as sent.
let tickQueue = DispatchQueue(label: "tunnelsd.tick")
let awake = Awake()
let ticker = DispatchSource.makeTimerSource(queue: tickQueue)
var ticks = 0
var asking = 0
// The "Last 24 hours" bar: a mark each time a tunnel goes up, down or
// paused, saved every 30 s (and on stop) to history.json.
var history = UptimeLog.load()
history.markGap()
ticker.schedule(deadline: .now() + 1, repeating: 1)
ticker.setEventHandler {
    let info = supervisor.allInfo()
    health.tick(manager.tunnels) { info[$0]?.state ?? .paused }
    let list = manager.tunnels
    for t in list { history.record(t.id, info[t.id]?.state ?? (t.paused ? .paused : .connecting)) }
    history.forget(except: Set(list.map(\.id)))
    ticks += 1
    if ticks % 30 == 0 && history.dirty { history.save() }
    // A question that nobody answered goes away by itself.
    let waiting = manager.agents.waiting.count
    if waiting != asking { asking = waiting; updates.poke() }
    if ticks % 15 == 0 { updates.poke() }
    if ticks % 20 == 0 && manager.tunnels.contains(where: { $0.networkRule != nil }) { readWiFiName() }
    if ticks % 3 == 0 {
        let up = list.contains { $0.isShare && info[$0.id]?.state.isUp == true }
        awake.keep(up && Preferences.load().keepAwakeWhileSharing)
    }
    if ticks % 5 == 0 && manager.tunnels.contains(where: { $0.stopsAt != nil }) {
        for t in manager.expireShares() { notifier.send(.shareEnded(t), tunnel: t) }
    }
    if ticks == 20 || ticks % 3600 == 0 { checkForUpdate() }
}
ticker.resume()

// systemd stops the service with SIGTERM: stop every ssh child cleanly.
func handleStop(_ sig: Int32) -> DispatchSourceSignal {
    signal(sig, SIG_IGN)
    let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    s.setEventHandler {
        log("Stopping: closing every tunnel.")
        server.stop()
        tickQueue.sync { history.save() }
        incoming.shutdown()
        networks.shutdown()
        supervisor.shutdown()
        exit(0)
    }
    s.resume()
    return s
}
let stopSources = [handleStop(SIGTERM), handleStop(SIGINT)]

// SIGHUP (systemctl --user reload tunnels): read tunnels.json again.
signal(SIGHUP, SIG_IGN)
let reloadSource = DispatchSource.makeSignalSource(signal: SIGHUP, queue: .main)
reloadSource.setEventHandler { log(manager.reload() ?? "Reloaded \(manager.tunnels.count) tunnel(s).") }
reloadSource.resume()

dispatchMain()
