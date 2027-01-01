import AppKit
import Carbon.HIToolbox
import SwiftUI
import TunnelsCore

/// A global keyboard shortcut that opens the panel from any app, like
/// Super + Ctrl + U on Omarchy. Carbon's RegisterEventHotKey needs no
/// Accessibility permission, and fails quietly when another app holds the
/// same keys, which Settings then says.
@MainActor
final class PanelHotkey: ObservableObject {
    static let shared = PanelHotkey()

    /// The choices offered in Settings, with the default first.
    enum Choice: String, CaseIterable, Identifiable {
        case controlOptionT, controlOptionSpace, commandShiftT
        var id: String { rawValue }

        var label: String {
            switch self {
            case .controlOptionT: return "⌃⌥T"
            case .controlOptionSpace: return "⌃⌥Space"
            case .commandShiftT: return "⇧⌘T"
            }
        }

        var keyCode: UInt32 {
            switch self {
            case .controlOptionT, .commandShiftT: return UInt32(kVK_ANSI_T)
            case .controlOptionSpace: return UInt32(kVK_Space)
            }
        }

        var modifiers: UInt32 {
            switch self {
            case .controlOptionT, .controlOptionSpace: return UInt32(controlKey | optionKey)
            case .commandShiftT: return UInt32(cmdKey | shiftKey)
            }
        }
    }

    @AppStorage("hotkeyOn") var isOn = true { didSet { apply() } }
    @AppStorage("hotkeyChoice") var choiceRaw = Choice.controlOptionT.rawValue { didSet { apply() } }
    /// False when another app already holds the chosen keys.
    @Published private(set) var registered = false

    var choice: Choice { Choice(rawValue: choiceRaw) ?? .controlOptionT }

    /// ⌃⌥S: Quick share, from any app.
    @AppStorage("quickShareHotkeyOn") var quickShareOn = true { didSet { applyQuickShare() } }
    @Published private(set) var quickShareRegistered = false

    /// ⌃⌥K: the window with ⌘K open, from any app.
    @AppStorage("terminalHotkeyOn") var terminalOn = true { didSet { applyTerminal() } }
    @Published private(set) var terminalRegistered = false

    private var ref: EventHotKeyRef?
    private var quickRef: EventHotKeyRef?
    private var terminalRef: EventHotKeyRef?
    private var handler: EventHandlerRef?

    func start() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        PanelOpener.start()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let which = hk.id
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    switch which {
                    case 2: AppModel.shared.show(.quickShare)
                    case 3: AppModel.shared.show(.quickConnect)
                    case 101...109: WorkspacesModel.shared.pressed(Int(which) - 100)
                    default: PanelOpener.toggle()
                    }
                }
            }
            return noErr
        }, 1, &spec, nil, &handler)
        apply()
        applyQuickShare()
        applyTerminal()
        applyWorkspaces(WorkspacesModel.shared.book.list.compactMap(\.key))
    }

    /// ⌃⌥1 to ⌃⌥9: a workspace each, from any app.
    private var workspaceRefs: [Int: EventHotKeyRef] = [:]
    /// Those another app holds already.
    @Published private(set) var workspacesTaken: Set<Int> = []

    func applyWorkspaces(_ keys: [Int]) {
        guard handler != nil else { return }
        for r in workspaceRefs.values { UnregisterEventHotKey(r) }
        workspaceRefs = [:]
        var taken = Set<Int>()
        let codes = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for k in Set(keys) where (1...9).contains(k) {
            var r: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x544E_4C53), id: UInt32(100 + k))
            if RegisterEventHotKey(UInt32(codes[k - 1]), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &r) == noErr, let r {
                workspaceRefs[k] = r
            } else { taken.insert(k) }
        }
        workspacesTaken = taken
    }

    private func applyTerminal() {
        if let terminalRef { UnregisterEventHotKey(terminalRef); self.terminalRef = nil }
        terminalRegistered = false
        guard terminalOn else { return }
        let id = EventHotKeyID(signature: OSType(0x544E_4C53), id: 3)
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_K), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &newRef)
        if status == noErr, let newRef {
            terminalRef = newRef
            terminalRegistered = true
        }
    }

    private func applyQuickShare() {
        if let quickRef { UnregisterEventHotKey(quickRef); self.quickRef = nil }
        quickShareRegistered = false
        guard quickShareOn else { return }
        let id = EventHotKeyID(signature: OSType(0x544E_4C53), id: 2)
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(controlKey | optionKey), id, GetApplicationEventTarget(), 0, &newRef)
        if status == noErr, let newRef {
            quickRef = newRef
            quickShareRegistered = true
        }
    }

    private func apply() {
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        registered = false
        guard isOn else { return }
        let id = EventHotKeyID(signature: OSType(0x544E_4C53), id: 1) // "TNLS"
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(choice.keyCode, choice.modifiers, id, GetApplicationEventTarget(), 0, &newRef)
        if status == noErr, let newRef {
            ref = newRef
            registered = true
        }
    }
}

/// Opens or closes the menu bar panel as if its icon were clicked.
/// `MenuBarExtra` has no API for this, so it presses the status item's button.
@MainActor
enum PanelOpener {
    /// Set while the menu opens from here, not from a click on the icon.
    private static var asked = false
    private static var clicks: Any?

    /// Without the menu bar icon there is no menu: the window opens instead.
    static func toggle() {
        guard Presence.shared.menuIcon, let button = statusButton() else { AppModel.shared.show(.main(nil)); return }
        asked = true
        NSApp.activate()
        press(button)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { asked = false } }
    }

    /// "Clicking the menu bar icon: Opens the window". ⌥-click and the
    /// shortcut still open the menu.
    static func start() {
        clicks = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { e in
            let window = MainActor.assumeIsolated {
                Presence.shared.click == .window && !e.modifierFlags.contains(.option)
                    && e.window.map { String(describing: type(of: $0)).contains("NSStatusBarWindow") } == true
            }
            guard window else { return e }
            DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.shared.show(.main(nil)) } }
            return nil
        }
    }

    /// The menu appeared. If the click got past `start` (macOS may draw the
    /// icon in another process), it closes again and the window opens.
    static func menuAppeared() {
        guard Presence.shared.click == .window, !asked, !NSEvent.modifierFlags.contains(.option) else { return }
        if let button = statusButton() { press(button) }
        closing = true
        AppModel.shared.show(.main(nil))
        DispatchQueue.main.async { MainActor.assumeIsolated { closing = false } }
    }

    /// Set while the menu is already on its way out.
    private static var closing = false

    /// Closes the menu if it is open: every choice in it that opens a window
    /// goes through here, so the menu never stays in front of that window.
    static func close() {
        guard !closing, let button = statusButton() else { return }
        if let open = session(of: button) {
            open.perform(NSSelectorFromString("cancel"))
        } else if NSApp.windows.contains(where: { $0.isVisible && $0.className.contains("MenuBarExtra") }) {
            button.performClick(nil)
        }
    }

    private static func item(of button: NSStatusBarButton) -> NSStatusItem? {
        guard let window = button.window, window.responds(to: NSSelectorFromString("statusItem")) else { return nil }
        return window.value(forKey: "statusItem") as? NSStatusItem
    }

    /// The open menu, on macOS 27 and later.
    private static func session(of button: NSStatusBarButton) -> NSObject? {
        guard let item = item(of: button), item.responds(to: NSSelectorFromString("expandedInterfaceSession")) else { return nil }
        return item.value(forKey: "expandedInterfaceSession") as? NSObject
    }

    /// Opens the menu, or closes it when it is open. Since macOS 27 the icon's
    /// button has no action: the menu is a session of the status item. AppKit
    /// has public API to end one, but not to begin one.
    static func press(_ button: NSStatusBarButton) {
        let begin = NSSelectorFromString("_requestExpandedInterfaceSession")
        guard let item = item(of: button), item.responds(to: begin),
              item.responds(to: NSSelectorFromString("expandedInterfaceSession")) else { button.performClick(nil); return }
        if let open = session(of: button) {
            open.perform(NSSelectorFromString("cancel"))
        } else {
            item.perform(begin)
        }
    }

    static func statusButton() -> NSStatusBarButton? {
        for window in NSApp.windows where String(describing: type(of: window)).contains("NSStatusBarWindow") {
            if let b = find(in: window.contentView) { return b }
        }
        return nil
    }

    private static func find(in view: NSView?) -> NSStatusBarButton? {
        guard let view else { return nil }
        if let b = view as? NSStatusBarButton { return b }
        for sub in view.subviews { if let b = find(in: sub) { return b } }
        return nil
    }
}

/// `tunnels://` links, for Shortcuts ("Open URLs"), Raycast, Alfred or a
/// browser bookmark:
///
///     tunnels://pause/Cloud%20web     tunnels://resume/@Work
///     tunnels://toggle/NAME           tunnels://reconnect/NAME
///     tunnels://pause-all             tunnels://resume-all
///     tunnels://open                  (the panel)
///     tunnels://copy-link/NAME        (a share's public address)
///     tunnels://open-forward/NAME     (the first forward, in its app)
///     tunnels://shell/NAME            (a terminal tab on its server)
///     tunnels://terminal              tunnels://quick-share
///     tunnels://networks              tunnels://servers
///     tunnels://network-on/ID         tunnels://network-off/ID
///
/// Each goes through the same control requests as the `tunnels` command, so
/// the login limit and every other rule still apply.
@MainActor
enum TunnelsURL {
    static func handle(_ url: URL) {
        let model = AppModel.shared
        guard url.scheme?.lowercased() == "tunnels", let action = url.host?.lowercased() else { return }
        let name = url.pathComponents.dropFirst().joined(separator: "/").removingPercentEncoding
            ?? url.pathComponents.dropFirst().joined(separator: "/")
        switch action {
        case "open", "panel":
            PanelOpener.toggle()
            return
        case "pause-all", "resume-all":
            report(model.manager.handle(ControlRequest(command: action)), model: model)
            return
        case "terminal":
            model.show(.terminal(nil))
            return
        case "quick-share":
            model.show(.quickShare)
            return
        case "servers":
            model.show(.main(.health))
            return
        case "networks":
            NetworksModel.shared.openWindow()
            return
        case "network-on", "network-off":
            // By its id only, from the widgets: another app or a web page doesn't know it.
            guard let n = UUID(uuidString: name).flatMap({ NetworksModel.shared.network($0) }) else { model.showToast("Tunnels has no such network"); return }
            if (action == "network-on") != n.isOn { NetworksModel.shared.turnFromMenu(n, on: !n.isOn) }
        case "open-forward", "shell":
            guard let t = try? model.manager.find(name) else { model.showToast("Tunnels has no tunnel called \(name)"); return }
            if action == "shell" { model.show(.terminal(t.id)); return }
            guard model.state(t.id).isUp, let f = t.forwards.first(where: { $0.kind == .local }) else {
                model.showToast("\(t.name) isn't up, so there's nothing to open"); return
            }
            model.openInApp(f)
        case "copy-link":
            guard let t = try? model.manager.find(name) else { model.showToast("Tunnels has no tunnel called \(name)"); return }
            guard let address = model.shareAddress(t) else { model.showToast("\(t.name) has no public address right now"); return }
            model.copy(address, toast: "Copied \(address)")
        case "pause", "resume", "reconnect", "toggle":
            guard !name.isEmpty else { model.showToast("Say which tunnel: tunnels://\(action)/NAME"); return }
            var command = action
            if action == "toggle" {
                if name.hasPrefix("@"), let g = try? TunnelManager.findGroup(name, in: model.tunnels) {
                    command = model.groupIsRunning(g) ? "pause" : "resume"
                } else if let t = try? model.manager.find(name) {
                    command = t.paused ? "resume" : "pause"
                }
            }
            report(model.manager.handle(ControlRequest(command: command, name: name)), model: model)
        default:
            model.showToast("Tunnels doesn't know the link tunnels://\(action)")
        }
    }

    private static func report(_ r: ControlResponse, model: AppModel) {
        guard let m = r.message else { return }
        if r.ok { model.showToast(m) } else { model.notice = m }
    }
}
