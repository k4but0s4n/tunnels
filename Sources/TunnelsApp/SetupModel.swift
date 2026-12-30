import AppKit
import SwiftUI
import TunnelsCore

/// The same setup on all of the person's computers, for the Connect page.
/// It goes over the connections of Connect and never makes one.
@MainActor
final class SetupModel: ObservableObject {
    static let shared = SetupModel()

    struct Computer: Identifiable, Equatable {
        let id: UUID
        let name: String
        let connected: Bool
        let seen: Date?
        var system = ""
        var status = SetupSync.Status.off
        var last: Date?
        var new = 0
        /// Said no to it here, or stopped sharing.
        var declined = false
        /// It says that it can do this.
        var can = false
    }
    struct Asked: Identifiable, Equatable {
        let from: Computer
        let question: SetupMerge.Question
        var id: String { from.id.uuidString + question.key }
    }
    struct Change: Identifiable, Equatable {
        let change: SetupChange
        let canUndo: Bool
        var id: UUID { change.id }
    }
    /// What the sheet shows: new items from a computer, or from a file.
    struct Offer: Identifiable, Equatable {
        let id = UUID()
        let peer: UUID?
        let name: String
        let items: [SetupItem]
    }

    /// The page's second half is shown.
    @Published var shown = false
    @Published private(set) var computers: [Computer] = []
    @Published private(set) var asked: [Asked] = []
    @Published private(set) var changes: [Change] = []
    @Published private(set) var kinds: Set<SetupKind> = []
    @Published private(set) var counts: [SetupKind: Int] = [:]
    @Published private(set) var problem: String?
    @Published var offer: Offer?

    static let name: String = {
        let n = Host.current().localizedName ?? "Mac"
        return ConnectService.isLabel(n, max: 64) ? n : "Mac"
    }()

    private var sync: SetupSync?
    private var lists: SetupLists?
    private var connected: Set<UUID> = [], known: Set<UUID>?
    /// The lists at the last look, and since when they are as they are.
    private var seen: SetupLists.All?, changing = false
    private var ticks = 0
    /// Offered since Tunnels started, so it doesn't ask twice.
    private var offered: Set<UUID> = []

    func start(_ manager: TunnelManager) {
        let lists = SetupLists(manager: manager, settings: { MainActor.assumeIsolated { SetupModel.settings } })
        self.lists = lists
        let s = SetupSync(here: .init(name: Self.name, system: "Mac", read: { lists.read() },
                                      put: { take in MainActor.assumeIsolated { SetupModel.shared.put(take) } },
                                      look: { lists.look($0, $1) }, keys: .inFolder(), portUser: { lists.portUser($0) }),
                          send: { id, parts in MainActor.assumeIsolated { SetupModel.send(parts, to: id) } })
        s.onChange = { MainActor.assumeIsolated { SetupModel.shared.refresh() } }
        sync = s
        let incoming = IncomingModel.shared.incoming
        incoming.sharesSetup = true
        incoming.onSetupPart = { id, part in DispatchQueue.main.async { MainActor.assumeIsolated { SetupModel.shared.got(part, from: id) } } }
        refresh()
    }

    // MARK: The connection

    private static func send(_ parts: [Data], to id: UUID) -> Bool {
        IncomingModel.shared.now.computers.contains { $0.id == id } ? IncomingModel.shared.incoming.sendSetup(parts, to: id) : OutgoingModel.shared.sendSetup(parts, to: id)
    }

    private func name(_ id: UUID) -> String? {
        IncomingModel.shared.now.computers.first { $0.id == id }?.name ?? OutgoingModel.shared.macs.first { $0.id == id }?.name
            // It connected before the list of the page was made.
            ?? (try? ConnectStore().load())?.macs.first { $0.id == id }?.name
    }

    func ready(_ id: UUID) {
        guard let n = name(id) else { return }
        sync?.linked(id, name: n)
    }

    func got(_ part: Data, from id: UUID) {
        guard let n = name(id) else { return }
        sync?.got(part, from: id, name: n)
    }

    /// Every second, from the app's clock.
    func tick() {
        guard let sync else { return }
        ticks += 1
        let inc = IncomingModel.shared.now, out = OutgoingModel.shared
        let on = inc.connected.union(out.macs.filter { $0.state == "up" }.map(\.id))
        for id in connected.subtracting(on) { sync.unlinked(id) }
        let ids = Set(inc.computers.map(\.id)).union(out.macs.map(\.id))
        if ids != known {
            // Only a file that can be read says who is no longer paired.
            if let f = try? ConnectStore().load() { sync.forget(allBut: Set(f.incoming.computers.map(\.id) + f.macs.map(\.id))) }
            known = ids
            refresh()
        } else if on != connected { connected = on; refresh() }
        connected = on
        guard ticks % 2 == 0, let now = lists?.all() else { return }
        // Once they stopped changing, so half-typed work isn't sent.
        if seen != nil, now != seen { changing = true } else if changing { changing = false; sync.changedHere(); refresh() }
        seen = now
        if ticks % 10 == 0 { sync.tick() }
    }

    // MARK: This Mac

    private static let shortcutKeys = ["hotkeyOn", "quickShareHotkeyOn", "terminalHotkeyOn"]

    private static var settings: SetupSettings {
        let h = PanelHotkey.shared
        return SetupSettings(openWith: AppModel.shared.openWith, textSize: TerminalModel.shared.fontSize,
                             shortcuts: ["hotkeyOn": h.isOn ? "on" : "off", "hotkeyChoice": h.choice.rawValue,
                                         "quickShareHotkeyOn": h.quickShareOn ? "on" : "off", "terminalHotkeyOn": h.terminalOn ? "on" : "off"])
    }

    private static func use(_ s: SetupSettings) {
        if let o = s.openWith, o != AppModel.shared.openWith { AppModel.shared.openWith = o; try? o.save() }
        if let t = s.textSize, TerminalModel.shared.fontSize != TerminalFont.clamp(t) { TerminalModel.shared.fontSize = TerminalFont.clamp(t) }
        let h = PanelHotkey.shared, k = s.shortcuts ?? [:]
        func isOn(_ key: String) -> Bool? { k[key] == "on" ? true : k[key] == "off" ? false : nil }
        if let c = k["hotkeyChoice"].flatMap(PanelHotkey.Choice.init), c != h.choice { h.choiceRaw = c.rawValue }
        if let v = isOn("hotkeyOn"), v != h.isOn { h.isOn = v }
        if let v = isOn("quickShareHotkeyOn"), v != h.quickShareOn { h.quickShareOn = v }
        if let v = isOn("terminalHotkeyOn"), v != h.terminalOn { h.terminalOn = v }
    }

    private func put(_ take: [String: SetupItem?]) -> Bool {
        guard let done = lists?.put(take) else { return false }
        // The passwords of what is gone go too, after those who still need one.
        for l in done.goneLogins {
            if l.auth == .password, let p = TerminalKeychain.read(l.id.uuidString) {
                for h in done.heirs[l.id] ?? [] { TerminalKeychain.save(p, account: h.uuidString) }
            }
            TerminalKeychain.delete(l.id.uuidString)
        }
        for h in done.goneHosts where h.identityID == nil { TerminalKeychain.delete(h.id.uuidString) }
        if let s = done.settings { Self.use(s) }
        HostsModel.shared.reload()
        TerminalModel.shared.snippets = SnippetStore().load()
        return true
    }

    // MARK: For the page

    private func refresh() {
        guard let sync else { return }
        let inc = IncomingModel.shared.now, out = OutgoingModel.shared
        var list = inc.computers.map { Computer(id: $0.id, name: $0.name, connected: inc.connected.contains($0.id), seen: $0.lastSeen) }
        list += out.macs.map { Computer(id: $0.id, name: $0.name, connected: $0.state == "up", seen: nil) }
        for i in list.indices {
            let id = list[i].id, p = sync.peer(id)
            list[i].status = sync.status(id)
            list[i].system = p?.system ?? ""
            list[i].last = p?.last
            list[i].new = sync.arrivals[id]?.count ?? 0
            list[i].can = sync.isLinked(id)
            list[i].declined = p?.declined ?? false
        }
        // Those that are connected first, in the order they were paired.
        list = list.filter(\.connected) + list.filter { !$0.connected }
        let questions = list.flatMap { c in (sync.questions[c.id] ?? []).map { Asked(from: c, question: $0) } }
        let can = sync.undoable(sync.state.changes)
        let done = sync.state.changes.map { Change(change: $0, canUndo: can.contains($0.id)) }
        let items = lists?.read()?.items ?? []
        let n = Dictionary(grouping: items, by: \.value.kind).mapValues(\.count)
        var why = sync.problem
        if sync.broken { why = "setup.json in Tunnels\u{2019} folder can\u{2019}t be read, so nothing is shared. Your own lists are fine." }
        else if lists?.read() == nil { why = "One of your lists can\u{2019}t be read, so nothing is shared until it can." }
        if computers != list { computers = list }
        if asked != questions { asked = questions }
        if changes != done { changes = done }
        if counts != n { counts = n }
        if kinds != sync.state.kinds { kinds = sync.state.kinds }
        if problem != why { problem = why }
        if offer == nil, let c = list.first(where: { $0.status == .asks && !offered.contains($0.id) && sync.peer($0.id)?.declined != true }) {
            offered.insert(c.id)
            look(at: c)
        }
    }

    var isOn: Bool { sync?.isOn ?? false }

    /// "studio": the first of several.
    func look(at c: Computer) { offer = Offer(peer: c.id, name: c.name, items: sync?.arrivals[c.id] ?? []) }

    /// Asks once here, and the other computer asks too.
    func turnOn(_ c: Computer) {
        let alert = NSAlert()
        alert.messageText = "Keep the same setup on \(c.name)?"
        alert.informativeText = "It gets what is turned on under \u{201C}What they share\u{201D}, such as your tunnels and hosts, but never a key or a password. \(c.name) asks for a yes there too. Do this only with a computer of your own."
        alert.addButton(withTitle: "Use the same setup")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        sync?.turnOn(c.id, name: c.name)
    }

    func turnOff(_ c: Computer) { sync?.turnOff(c.id) }
    func share(_ k: SetupKind, _ on: Bool) { sync?.share(k, on) }
    func undo(_ c: SetupChange) { sync?.undo(c) }
    func choose(_ a: Asked, mine: Bool) { sync?.choose(a.from.id, a.question.key, mine: mine) }

    func decline(_ o: Offer) {
        offer = nil
        if let id = o.peer { sync?.decline(id, name: o.name) }
    }

    func add(_ o: Offer, _ items: [SetupItem]) {
        offer = nil
        if let id = o.peer, sync?.peer(id)?.on != true {
            sync?.turnOn(id, name: o.name, adding: items, asked: o.items)
        } else { sync?.add(items, asked: o.items, from: o.peer) }
        if sync?.problem == nil, !items.isEmpty { AppModel.shared.showToast("Added \(Wording.setupCount(items))") }
    }

    // MARK: The sheet

    func missingKeys(_ i: SetupItem) -> [String] { sync?.missingKeys(i) ?? [] }
    func needsLook(_ i: SetupItem) -> Bool { sync?.needsLook(i) ?? true }
    func portInUse(_ i: SetupItem) -> (port: Int, by: String, free: Int?)? { sync?.portInUse(i) }

    // MARK: A file

    func saveCopy() {
        guard let d = sync?.copy() else { AppModel.shared.showToast("One of your lists can\u{2019}t be read"); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "tunnels-setup.json"
        panel.message = "It holds addresses, user names and snippets, but no key and no password."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try d.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            AppModel.shared.showToast("Saved the copy")
        } catch { AppModel.shared.showToast("Couldn\u{2019}t save it: \(error.localizedDescription)") }
    }

    func openCopy() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 2 << 20, let d = try? Data(contentsOf: url), let r = sync?.read(d) else {
            AppModel.shared.showToast("That isn\u{2019}t a copy of a setup")
            return
        }
        guard !r.items.isEmpty else { AppModel.shared.showToast("Everything in it is here already"); return }
        offer = Offer(peer: nil, name: r.name, items: r.items)
    }
}
