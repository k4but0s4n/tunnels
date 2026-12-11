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

    @Published private(set) var tunnels: [Tunnel] = []
    @Published private(set) var info: [UUID: RuntimeInfo] = [:]
    /// Ticks every second so "Up for…" and "Reconnecting in…" stay current.
    @Published private(set) var now = Date()
    @Published private(set) var openAtLogin = false
    /// A message to show once (for example: the saved list was unreadable).
    @Published var notice: String?

    private var server: ControlServer?
    private var pathMonitor: NWPathMonitor?
    private var timer: Timer?
    private var refreshPending = false
    private var started = false

    private init() {
        // A crash in an earlier run may have left ssh children behind.
        Supervisor.killLeftovers(pidFile: AppPaths.pidFile)
        supervisor = Supervisor(pidFile: AppPaths.pidFile)
        manager = TunnelManager(supervisor: supervisor)
        notice = manager.loadWarning
        tunnels = manager.tunnels
        openAtLogin = SMAppService.mainApp.status == .enabled

        supervisor.onChange = { [weak self] _ in
            Task { @MainActor in self?.scheduleRefresh() }
        }
        supervisor.onNotice = { notice in
            Task { @MainActor in Notifier.post(notice) }
        }
        manager.onListChange = { [weak self] in
            Task { @MainActor in self?.scheduleRefresh() }
        }
    }

    func start() {
        guard !started else { return }
        started = true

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

        Notifier.requestPermission()
        watchNetworkAndSleep()
        manager.start()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
        refresh()
    }

    func shutdown() {
        server?.stop()
        pathMonitor?.cancel()
        supervisor.shutdown()
    }

    // MARK: Reading state

    func state(_ id: UUID) -> TunnelState {
        info[id]?.state ?? (tunnels.first { $0.id == id }?.paused == true ? .paused : .connecting)
    }

    func statusLine(_ id: UUID) -> String { Wording.statusLine(state(id), now: now) }

    var overall: OverallState { OverallState.from(tunnels.map { state($0.id) }) }

    var anyRunning: Bool { tunnels.contains { !$0.paused } }
    var anyPaused: Bool { tunnels.contains { $0.paused } }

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
        tunnels = manager.tunnels
        info = supervisor.allInfo()
        now = Date()
    }

    // MARK: Actions

    func pause(_ id: UUID) { manager.setPaused(id, true) }
    func resume(_ id: UUID) { manager.setPaused(id, false) }
    func reconnect(_ id: UUID) { manager.reconnect(id) }
    func pauseAll() { manager.setAllPaused(true) }
    func resumeAll() { manager.setAllPaused(false) }
    func save(_ t: Tunnel) { manager.upsert(t) }

    func remove(_ id: UUID) {
        guard let t = manager.tunnel(id) else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Remove \(t.name)?"
        alert.informativeText = "The tunnel stops and is removed from the list. Your key file is not touched."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { manager.remove(id) }
    }

    func copyCommand(_ id: UUID) {
        guard let t = manager.tunnel(id) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(supervisor.builder.commandLine(for: t), forType: .string)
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

    private func watchNetworkAndSleep() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [supervisor] path in
            supervisor.setNetwork(online: path.status == .satisfied)
        }
        monitor.start(queue: DispatchQueue(label: "tunnels.network"))
        pathMonitor = monitor

        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: nil) { [supervisor] _ in
            supervisor.willSleep()
        }
        nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: nil) { [supervisor] _ in
            supervisor.didWake()
        }
    }
}

/// macOS notifications: only when a tunnel fails for good, or comes back
/// after a long time down (the supervisor decides).
enum Notifier {
    static func requestPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(_ n: Notice) {
        let content = UNMutableNotificationContent()
        content.title = n.title
        content.body = n.body
        let req = UNNotificationRequest(identifier: "\(n.tunnelID)-\(Date().timeIntervalSince1970)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }
}
