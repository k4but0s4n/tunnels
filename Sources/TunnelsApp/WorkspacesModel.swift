import AppKit
import SwiftUI
import TunnelsCore

/// The saved workspaces, and the sessions of last time.
@MainActor
final class WorkspacesModel: ObservableObject {
    static let shared = WorkspacesModel()

    @Published private(set) var book = WorkspaceBook()
    /// The file can't be read: nothing is written over it.
    private(set) var broken = false
    /// In the sheet: a new one, or one to change.
    @Published var draft: Workspace?
    /// The question after a restart.
    @Published var pickUp: LastSessions?
    @AppStorage("afterRestart") var choice = LastSessions.Choice.ask

    private let store = WorkspaceStore()
    /// Read at the start, until it is answered. Until then nothing is kept.
    private var last: LastSessions?
    private var kept: [Workspace.View] = []
    /// The open sessions that a new workspace is made from, by its own ids.
    private var madeFrom: (workspace: UUID, tabs: [UUID: UUID]) = (UUID(), [:])
    private var keptAt = Date.distantPast

    private init() {
        if let b = store.load() { book = b } else { broken = true }
        last = store.loadLast()
    }

    // MARK: Saving

    /// A problem in words when it can't be saved.
    func save(_ w: Workspace) -> String? {
        var w = w
        w.name = w.name.trimmingCharacters(in: .whitespacesAndNewlines)
        for v in w.views.indices {
            for s in w.views[v].sessions.indices {
                func clean(_ t: String?) -> String? { t.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } }
                w.views[v].sessions[s].folder = clean(w.views[v].sessions[s].folder)
                w.views[v].sessions[s].command = clean(w.views[v].sessions[s].command)
            }
        }
        if let p = w.problem(among: book.list) { return p }
        if broken { return "workspaces.json can\u{2019}t be read, so nothing is written over it. Move it away first." }
        if book.list.count >= WorkspaceBook.most, !book.list.contains(where: { $0.id == w.id }) { return "\(WorkspaceBook.most) workspaces are enough. Delete one first." }
        var next = book
        next.put(w)
        if let p = write(next) { return p }
        // What it was made from is this workspace, open now.
        if madeFrom.workspace == w.id {
            for s in w.sessions { if let t = TerminalModel.shared.tab(madeFrom.tabs[s.id]), t.workspace.flatMap(find) == nil { t.workspace = w.id } }
            madeFrom.tabs = [:]
        }
        MainNav.shared.workspace = w.id
        return nil
    }

    private func write(_ next: WorkspaceBook) -> String? {
        guard !broken else { return "workspaces.json can\u{2019}t be read." }
        do { try store.save(next) } catch { return "Couldn\u{2019}t save workspaces.json: \(error.localizedDescription)" }
        book = next
        PanelHotkey.shared.applyWorkspaces(next.list.compactMap(\.key))
        return nil
    }

    func delete(_ w: Workspace) {
        let alert = NSAlert()
        alert.messageText = "Delete the workspace \u{201C}\(w.name)\u{201D}?"
        alert.informativeText = "Its tunnels, hosts and folder stay, and what is open stays open."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        var next = book
        next.list.removeAll { $0.id == w.id }
        if let p = write(next) { AppModel.shared.showToast(p) }
    }

    /// The tunnels that are on, as members of a workspace.
    var tunnelsOn: [Tunnel] { AppModel.shared.tunnels.filter { Self.fits($0) && !$0.paused } }

    static func fits(_ t: Tunnel) -> Bool { !t.isShare && t.shareRelay == nil && t.receiver == nil }

    func newFromOpen() {
        let open = TerminalModel.shared.openPlaces()
        let new = Workspace(name: "", tunnels: tunnelsOn.map { .init(id: $0.id, name: $0.name) }, views: open.map(\.view), key: book.freeKey)
        madeFrom = (new.id, Dictionary(open.flatMap { zip($0.view.sessions.map(\.id), $0.sessions) }, uniquingKeysWith: { a, _ in a }))
        draft = new
    }

    func newEmpty() { draft = Workspace(name: "", key: book.freeKey) }

    // MARK: Opening

    func tunnels(_ w: Workspace) -> [Tunnel] { w.tunnels.compactMap { m in AppModel.shared.tunnels.first { $0.id == m.id && Self.fits($0) } } }

    private func find(_ id: UUID) -> Workspace? { book.list.first { $0.id == id } }

    /// Its sessions that are open: those opened from it, or a view that has
    /// the same hosts in the same places (see `Workspace.found`).
    func openSessions(_ w: Workspace) -> [TerminalTab] {
        let model = TerminalModel.shared, own = model.tabs.filter { $0.workspace == w.id && $0.isLive }
        guard own.isEmpty else { return own }
        let open = model.openPlaces().map { o in var o = o; o.owner = o.owner.flatMap(find)?.id; return o }
        return w.found(in: open, others: book.list).compactMap { model.tab($0) }
    }

    /// The workspace that a view in the sidebar belongs to.
    func workspace(of tabs: [TerminalTab]) -> Workspace? {
        if let w = tabs.lazy.compactMap({ $0.workspace.flatMap(self.find) }).first { return w }
        let ids = Set(tabs.map(\.id))
        return book.list.first { openSessions($0).contains { ids.contains($0.id) } }
    }

    /// Everything of a view: with a workspace, all that is open of it.
    func closeAll(_ tabs: [TerminalTab]) {
        if let w = workspace(of: tabs) { close(w, with: tabs) } else { TerminalModel.shared.askToClose(tabs) }
    }

    private func hosts(_ sessions: [Workspace.Session]) -> [UUID: HostList.Host] {
        let list = TerminalModel.shared.hostList().all
        return Dictionary(sessions.compactMap { s in s.find(in: list).map { (s.id, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    private func plan(_ sessions: [Workspace.Session], tunnels: [Tunnel]) -> OpenPlan {
        let h = hosts(sessions), sup = AppModel.shared.supervisor
        return OpenPlan(sessions: sessions.map { h[$0.id] }, tunnels: tunnels, running: Set(tunnels.filter { !$0.paused }.map(\.id))) {
            sup.openWay(for: $0.server, saved: $0.saved)
        }
    }

    /// What opening it costs now. One that is open costs only its paused tunnels.
    func plan(_ w: Workspace) -> OpenPlan { plan(openSessions(w).isEmpty ? w.sessions : [], tunnels: tunnels(w)) }

    /// `seen`: the number of logins was on the screen when it was pressed.
    func open(_ w: Workspace, seen: Bool = false) {
        let p = plan(w), cost = Wording.openCost(p)
        if p.logins > 0, !seen {
            NSApp.activate()
            let alert = NSAlert()
            alert.messageText = "Open \u{201C}\(w.name)\u{201D} with \(cost.title)?"
            alert.informativeText = cost.body
            alert.addButton(withTitle: "Open")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let app = AppModel.shared, already = openSessions(w)
        for id in p.starting { app.resume(id) }
        // Finder shows a folder. It never starts what is in it.
        if let f = w.folder {
            var folder: ObjCBool = false
            if FileManager.default.fileExists(atPath: f, isDirectory: &folder), folder.boolValue { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: f) }
        }
        var opened = 0
        if already.isEmpty { opened = start(w.views, p) { _ in w.id } } else {
            // From now on it is this workspace, whatever moves in it.
            for t in already { t.workspace = w.id }
            // Where the person was in it, if anywhere.
            if !already.contains(where: { $0.id == TerminalModel.shared.selected }) { TerminalModel.shared.selected = already[0].id }
            if let t = TerminalModel.shared.current, TerminalModel.shared.isInOwnWindow(t) { DispatchQueue.main.async { TerminalModel.shared.raiseWindow(t) } }
        }
        var next = book
        if let i = next.list.firstIndex(where: { $0.id == w.id }) {
            next.list[i].used = Date()
            _ = write(next)
        }
        let gone = p.ways.filter { $0 == .gone }.count + w.tunnels.count - tunnels(w).count
        if gone > 0 { app.showToast("\(Wording.count(gone, "part")) of \(w.name) \(gone == 1 ? "isn\u{2019}t" : "aren\u{2019}t") in Tunnels any more") }
        app.show(.main(opened > 0 || !already.isEmpty ? .session : .workspaces))
    }

    private func start(_ views: [Workspace.View], _ p: OpenPlan, from: (Int) -> UUID?) -> Int {
        let sessions = views.flatMap(\.sessions)
        let after = Dictionary(uniqueKeysWithValues: p.waitsFor.map { (sessions[$0.key].id, $0.value) })
        return TerminalModel.shared.open(views, hosts: hosts(sessions), after: after, from: from)
    }

    /// ⌃⌥1 to ⌃⌥9.
    func pressed(_ key: Int) { if let w = book.list.first(where: { $0.key == key }) { open(w) } }

    /// Its tunnels that can pause: not those another session goes over.
    private func closable(_ w: Workspace) -> [Tunnel] {
        let own = Set(openSessions(w).map(\.id))
        let others = TerminalModel.shared.tabs.filter { !own.contains($0.id) && $0.isLive }.map { $0.host.server.connectionIdentity(saved: $0.host.saved) }
        return tunnels(w).filter { !$0.paused && !others.contains($0.connectionIdentity()) }
    }

    func canClose(_ w: Workspace) -> Bool { !openSessions(w).isEmpty || !closable(w).isEmpty }

    /// `with`: sessions that were put beside its own.
    func close(_ w: Workspace, with more: [TerminalTab] = []) {
        let own = openSessions(w), tabs = own + more.filter { t in !own.contains { $0 === t } }, pause = closable(w)
        let kept = tunnels(w).filter { !$0.paused }.count - pause.count
        TerminalModel.shared.askToClose(tabs, of: w.name, pausing: pause, staying: kept)
    }

    // MARK: After a restart

    /// The window is there: the time to ask, or to bring them back.
    func windowOpened() {
        guard let l = last, pickUp == nil else { return }
        // Sessions were opened already: they are the new ones.
        guard TerminalModel.shared.tabs.isEmpty else { last = nil; return }
        switch choice {
        case .ask: pickUp = l
        case .bringBack: bringBack(l)
        case .startEmpty: last = nil
        }
    }

    func plan(_ l: LastSessions) -> OpenPlan { plan(l.views.flatMap(\.sessions), tunnels: tunnelsOn) }

    func bringBack(_ l: LastSessions) {
        let n = start(l.views, plan(l)) { l.workspace($0).flatMap(self.find)?.id }
        pickUp = nil
        last = nil
        if n > 0 { MainNav.shared.go(.session) }
    }

    func startEmpty() {
        pickUp = nil
        last = nil
    }

    /// Every second, from the app's own clock.
    func tick(_ now: Date) {
        guard Int(now.timeIntervalSince1970) % 5 == 0 else { return }
        let views = TerminalModel.shared.openViews()
        // A new id each time, so what is compared is what counts.
        let same = views.map(Self.plain) == kept.map(Self.plain)
        if !same || (!views.isEmpty && now.timeIntervalSince(keptAt) > 60) { remember(at: now) }
    }

    private static func plain(_ v: Workspace.View) -> [String] { v.sessions.map { $0.host + "\n" + ($0.folder ?? "") } + ["\(v.shape)"] }

    /// Hosts, folders and layout of the open sessions. Never what they printed.
    func remember(at: Date) {
        let open = TerminalModel.shared.openPlaces(), views = open.map(\.view)
        // Not answered yet: what was open then is still the one to ask about.
        guard last == nil || !views.isEmpty && pickUp == nil else { return }
        last = nil
        kept = views
        keptAt = at
        try? store.saveLast(LastSessions(at: at, views: views, from: open.map(\.owner)))
    }
}
