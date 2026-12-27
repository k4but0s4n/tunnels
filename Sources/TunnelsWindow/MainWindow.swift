import CTunnelsGTK
import Foundation
import TunnelsCore

/// Where the window is.
enum Page: Equatable {
    case tunnels, terminal, session(UUID), shared, connect, keys, snippets, known, settings(SettingsTab)

    var isTerminal: Bool { switch self { case .terminal, .session: return true; default: return false } }
}

/// How much room the window has: at `narrow` the sidebar slides over the
/// page, at `slim` a tunnel's details do too.
enum Room: Int { case wide, narrow, slim }

final class MainWindow {
    static let shared = MainWindow()

    private(set) var window: W!
    private(set) var page = Page.tunnels
    private(set) var room = Room.wide
    private var side: W!, holder: W!, overlay: W!, shade: W!, toastBox: W!
    private var sideOpen = false
    private var pages: [String: Pane] = [:]
    private var toasts = 0
    private(set) var dialogs: [W] = []

    func build(_ app: UnsafeMutablePointer<GtkApplication>) {
        let s = WindowSettings.shared
        window = tg_window(app, "Tunnels", gint(s.width), gint(s.height))
        size(window, 360, 320)
        side = css("side", size(vbox(0), 236))
        holder = tall(wide(vbox(0)))
        let body = hbox(0, side, holder)
        overlay = tg_overlay(body)
        shade = css("shade", hbox(0))
        visible(shade, false)
        tg_overlay_add(overlay, shade)
        onPress(shade) { [self] _, _, _ in openSide(false) }
        toastBox = pad(bottom(center(vbox(0))), 0, 0, 22, 0)
        gtk_widget_set_can_target(toastBox, 0)
        tg_overlay_add(overlay, toastBox)
        tg_window_content(window, overlay)

        for (px, r) in [(900, Room.narrow), (680, Room.slim)] {
            let b = tg_breakpoint(window, gint(px))!
            on(b, "apply") { [self] in resized(r) }
            on(b, "unapply") { MainWindow.shared.resized(.wide) }
        }
        onKey(window, first: true) { [self] k, m in shortcut(k, m) }
        onAsk(window, "close-request") { [self] in !mayClose() }

        Service.shared.onChange.append { [self] in refresh(); Agents.shared.look() }
        Sessions.shared.onChange.append { [self] in refresh() }
        Style.shared.onChange.append { [self] in gtk_widget_queue_draw(window) }
        MacLinks.shared.start()
        Receive.shared.start()
        every(1) { [self] in if isShown { pane.tick() }; return true }
        every(3) { [self] in if isShown { Projects.shared.look() }; return true }
        rebuildSide()
        show(page)
        tg_present(window)
        if !WindowSettings.shared.welcomed { after(0.6) { welcomeIfNew() } }
    }

    var isShown: Bool { window != nil && gtk_widget_get_mapped(window) != 0 }
    var isActive: Bool { window != nil && tg_window_active(window) != 0 }

    func present() { gtk_widget_set_visible(window, 1); tg_present(window) }

    // MARK: Pages

    var pane: Pane {
        let key: String
        switch page {
        case .tunnels: key = "tunnels"
        case .terminal: key = "terminal"
        case .session: key = "session"
        case .shared: key = "shared"
        case .keys: key = "keys"
        case .connect: key = "connect"
        case .snippets: key = "snippets"
        case .known: key = "known"
        case .settings: key = "settings"
        }
        if let p = pages[key] { return p }
        let p: Pane
        switch page {
        case .tunnels: p = TunnelsPage()
        case .terminal: p = HostsPage()
        case .session: p = SessionPage()
        case .shared: p = SharedPage()
        case .keys: p = KeysPage()
        case .connect: p = ConnectPage()
        case .snippets: p = SnippetsPage()
        case .known: p = KnownPage()
        case .settings: p = SettingsPane()
        }
        pages[key] = p
        g_object_ref_sink(p.root)
        return p
    }

    func show(_ p: Page) {
        if case .session(let id) = p { Sessions.shared.visited(id) }
        let same = page == p
        page = p
        let v = pane
        if gtk_widget_get_parent(v.root) == nil {
            tg_clear(holder)
            tg_append(holder, v.root)
        }
        if sideOpen { openSide(false) }
        rebuildSide()
        v.update(force: !same)
        v.focus()
        tg_window_title(window, v.windowTitle)
    }

    /// The keyboard went to another session of the view.
    func focused(_ id: UUID) {
        if case .session(let p) = page, p != id, Sessions.shared.view(p)?.contains(id) == true { page = .session(id) }
    }

    func refresh() {
        guard window != nil else { return }
        rebuildSide()
        if case .session(let id) = page, !Sessions.shared.has(id) { return show(Sessions.shared.views.first.map { .session($0.focus) } ?? .terminal) }
        pane.update(force: false)
        tg_window_title(window, pane.windowTitle)
    }

    private func resized(_ r: Room) {
        room = r
        onMain { [self] in
            if room == .wide { openSide(false) }
            rebuildSide()
            pane.update(force: true)
        }
    }

    // MARK: The sidebar

    var sideHidden: Bool { room != .wide || WindowSettings.shared.sidebarHidden }

    func toggleSide() {
        if room != .wide { return openSide(!sideOpen) }
        WindowSettings.shared.sidebarHidden.toggle()
        rebuildSide()
        pane.update(force: true)
    }

    private func openSide(_ open: Bool) {
        sideOpen = open && room != .wide
        visible(shade, sideOpen)
        rebuildSide()
    }

    private var sideSignature = ""

    private func rebuildSide() {
        visible(side, !sideHidden || sideOpen)
        // Over the page when narrow, beside it when there is room.
        let over = sideOpen
        let parent = gtk_widget_get_parent(side)
        if over, parent != overlay {
            g_object_ref(side); tg_remove(parent, side); tg_overlay_add(overlay, side); g_object_unref(side)
            start(side)
        } else if !over, parent == overlay {
            let body = gtk_widget_get_parent(holder)!
            g_object_ref(side); tg_overlay_remove(overlay, side); gtk_box_prepend(tg_box(body), side); g_object_unref(side)
            gtk_widget_set_halign(side, GTK_ALIGN_FILL)
        }
        let sessions = Sessions.shared
        let rows = sessions.rows
        let sig = "\(page) \(Service.shared.upLine) \(Service.shared.liveLine) \(rows) \(SnippetStore().load().count) \(over) \(Service.shared.update ?? "") \(connectHint) \(Agents.shared.state.waiting.map(\.id))"
        guard sig != sideSignature else { return }
        sideSignature = sig

        keepingFocus(side) {
            let head = hbox(2, pad(wide(text("Tunnels", "b")), 0, 0, 0, 8),
                            iconButton(.sidebar, "Hide the sidebar (F9)") { [self] in toggleSide() },
                            menuButton(.menu, "Menu") { [self] in appMenu() })
            if case .settings(let tab) = page { return settingsSide(tab) }
            var kids: [W?] = [hbox(0, tg_window_controls(0)), size(head, -1, 48)]
            kids.append(nav(.tunnel, "Tunnels", Service.shared.upLine, .tunnels, on: page == .tunnels))
            kids.append(nav(.terminal, "Terminal", rows.isEmpty ? "" : "\(sessions.count) open", .terminal, on: page == .terminal))
            if !rows.isEmpty { kids.append(sessionCard(rows)) }
            kids.append(nav(.laptop, "Connect", connectHint, .connect, on: page == .connect))
            kids.append(nav(.globe, "Shared links", Service.shared.liveLine, .shared, on: page == .shared))
            kids.append(css("group", text("Library")))
            kids.append(nav(.key, "Keys", "", .keys, on: page == .keys))
            let n = SnippetStore().load().count
            kids.append(nav(.code, "Snippets", n == 0 ? "" : "\(n)", .snippets, on: page == .snippets))
            kids.append(nav(.shield, "Known servers", "", .known, on: page == .known))
            kids.append(vspacer())
            if let r = Agents.shared.state.waiting.first {
                kids.append(pad(note("\(SafeText.line(r.client, limit: 40)) waits for your answer.", .warn, button("Answer", nil, .link) { Agents.shared.open() }), 0, 0, 8, 0))
            }
            if let v = Service.shared.update {
                kids.append(pad(note(Wording.updateReady(v), .info, button("See it", nil, .link) { openLink(UpdateCheck.releasePage(v)) }), 0, 0, 8, 0))
            }
            kids.append(nav(.gear, "Settings", "Ctrl ,", .settings(.general), on: false))
            fill(side, kids)
        }
    }

    /// In Settings the sidebar lists its pages.
    private func settingsSide(_ now: SettingsTab) {
        let list = vbox(0)
        func draw(_ q: String) {
            let found = SettingsTab.allCases.filter { FindText.matches(q, [$0.title] + $0.items) }
            fill(list, found.isEmpty ? [pad(para("Nothing matches.", "dim s"), 8, 11, 0, 11)] : found.map { nav($0.glyph, $0.title, "", .settings($0), on: $0 == now) })
        }
        draw("")
        let e = entry("", hint: "Search settings") { draw($0) }
        gtk_widget_set_name(e, "search")
        named(e, "Search settings")
        fill(side, [hbox(0, tg_window_controls(0)), size(pressable(hbox(8, drawn(.left, 15), text("Back to Tunnels", "sb")), "nav", name: "Back to Tunnels") { [self] in show(.tunnels) }, -1, 48), pad(e, 0, 0, 8, 0), list])
    }

    private func nav(_ g: Glyph, _ name: String, _ more: String, _ to: Page, on: Bool) -> W {
        let b = pressable(hbox(11, drawn(g, 17), wide(tg_label(name)), more.isEmpty ? nil : text(more, "dim s")), "nav", name: name) { [self] in show(to) }
        css(b, "sel", on)
        gtk_widget_set_name(b, "nav:" + name)
        return pad(b, 1, 0, 1, 0)
    }

    private func sessionCard(_ rows: [Sessions.Row]) -> W {
        let list = vbox(0)
        for r in rows {
            let mark: W? = r.mark.map { css("tag " + ($0 == Wording.markDone ? "done" : "needs"), middle(tg_label($0))) }
            let b = pressable(hbox(9, top(pad(dot(r.tone), 6, 0, 0, 0)), wide(vbox(1, text(r.title, "sb s"), text(r.sub, "dim xs"))), mark), "ses",
                              name: r.title + ", " + r.sub + (r.mark.map { ", " + $0 } ?? "")) { [self] in show(.session(r.id)) }
            gtk_widget_set_name(b, "ses:" + r.id.uuidString)
            tg_drag_text(b, "session:" + r.id.uuidString)
            onPress(b, button: 3) { _, x, y in openMenu(b, Sessions.shared.menu(r.id), at: (x, y)) }
            let x = iconButton(.close, "Close \(r.title) (Ctrl Shift W in it)", small: true) {
                onMain { if let s = Sessions.shared.get(r.id) { Sessions.shared.close(s) } }
            }
            css(x, "shut")
            gtk_widget_set_name(x, "shut:" + r.id.uuidString)
            let row = css("sesrow", hbox(0, wide(b), pad(x, 0, 6, 0, 0)))
            css(row, "sel", page == .session(r.id))
            tg_append(list, row)
        }
        let c = css("card", hbox(0, wide(tg_scroll(list, 0))))
        gtk_widget_set_overflow(c, GTK_OVERFLOW_HIDDEN)
        tg_scroll_natural(gtk_widget_get_first_child(c), 260)
        return pad(c, 3, 0, 4, 16)
    }

    private func appMenu() -> [MenuItem] {
        [.item("New tunnel", hint: "Ctrl N") { editTunnel() },
         .item("Paste an ssh command…") { pasteCommand() },
         .item("Tunnels from a project…") { addProject() },
         .item("Share a port…") { sharePort() },
         .item("Quick share…", hint: "Ctrl Shift S") { quickShare() },
         .item("New session", hint: "Ctrl Shift T") { [self] in show(.terminal) },
         .line,
         .item("Import tunnels…") { importTunnels() },
         .item("Export tunnels…") { exportTunnels() },
         .line,
         .item("Keyboard shortcuts", hint: "Ctrl ?") { showShortcuts() },
         .item("Documentation") { openLink("https://github.com/\(UpdateCheck.repository)#readme") },
         .item("Report a problem…") { [self] in show(.settings(.about)) },
         .line,
         .item("Quit", hint: "Tunnels stay up") { [self] in quit() }]
    }

    /// The bar over a page: its name, what is there, and its buttons.
    func bar(_ title: String, _ sub: String = "", back: (() -> Void)? = nil, find: Bool = true, _ right: W?...) -> W {
        let b = css("bar", hbox(10))
        if sideHidden {
            tg_append(b, tg_window_controls(0))
            if back == nil { tg_append(b, iconButton(.sidebar, "Show the sidebar (F9)") { [self] in toggleSide() }) }
        }
        if let back { tg_append(b, iconButton(.left, "Back", .flat, back)) }
        let name = text(title, "b l")
        tg_append(b, name)
        if !sub.isEmpty { tg_append(b, text(sub, "dim s")) }
        tg_append(b, spacer())
        if find {
            if room == .slim {
                tg_append(b, iconButton(.search, "Connect or find (Ctrl Shift K)", .soft) { Finder.open() })
            } else {
                let f = pressable(css("find", hbox(9, drawn(.search, 15), wide(tg_label("Connect or find")), text("Ctrl Shift K", "xs"))), name: "Connect or find") { Finder.open() }
                gtk_widget_set_name(f, "find")
                tg_append(b, middle(size(f, 250)))
            }
        }
        for r in right { if let r { tg_append(b, r) } }
        tg_append(b, middle(tg_window_controls(1)))
        return tg_handle(size(b, -1, 56))
    }

    // MARK: Keys

    private func shortcut(_ k: UInt32, _ m: Mods) -> Bool {
        guard dialogs.isEmpty else { return false }
        if k == 0xffc6 { toggleSide(); return true } // F9
        if m.ctrl, m.shift, !m.alt {
            switch Key.letter(k) {
            case "k": Finder.open(); return true
            case "t": show(.terminal); return true
            case "?", "/": showShortcuts(); return true
            default: break
            }
        }
        if case .session = page { return (pane as? SessionPage)?.keys(k, m) ?? false }
        if m.ctrl, m.shift, !m.alt, Key.letter(k) == "s" { quickShare(); return true }
        // Split, which only a session has. GTK would open its developer tool.
        if m.ctrl, m.shift, !m.alt, Key.letter(k) == "d" { return true }
        guard m.ctrl, !m.alt else { return pane.key(k, m) }
        switch Key.letter(k) {
        case "n": editTunnel(); return true
        case ",": show(.settings(.general)); return true
        case "1": show(.tunnels); return true
        case "2": show(.terminal); return true
        case "3": show(.snippets); return true
        case "4": show(.shared); return true
        case "?": showShortcuts(); return true
        case "f": if pane.find() { return true }; Finder.open(); return true
        case "k": Finder.open(); return true
        case "w": tg_window_close(window); return true
        case "q": quit(); return true
        default: return pane.key(k, m)
        }
    }

    // MARK: Closing

    /// Tunnels run on without the window. Sessions are the window's own, so
    /// it asks what to do with them.
    private func mayClose() -> Bool {
        remember()
        let n = Sessions.shared.running
        guard n > 0 else { return true }
        askSessions(n) { [self] in gtk_widget_set_visible(window, 0) } end: { [self] in
            Sessions.shared.endAll()
            tg_window_destroy(window)
        }
        return false
    }

    func quit() {
        remember()
        let n = Sessions.shared.running
        if n == 0 { return g_application_quit(theApp) }
        askSessions(n, keep: nil) { Sessions.shared.endAll(); g_application_quit(theApp) }
    }

    private func askSessions(_ n: Int, keep: (() -> Void)?, end: @escaping () -> Void) {
        let d = Dialog("End \(n) session\(n == 1 ? "" : "s")?", width: 440)
        d.add(para("What runs in \(n == 1 ? "it" : "them") stops, unless it is kept with tmux or zellij. Your tunnels stay up either way.", "dim"))
        d.foot(button("Cancel") { d.close() }, keep.map { k in button("Keep running, hide the window") { d.close(); k() } },
               button("End \(n == 1 ? "it" : "them")", nil, .danger) { d.close(); end() })
        d.open()
    }

    private func remember() {
        var a: gint = 0, b: gint = 0
        tg_window_size(window, &a, &b)
        if a > 0, b > 0 { WindowSettings.shared.width = Int(a); WindowSettings.shared.height = Int(b) }
    }

    // MARK: Messages

    func toast(_ s: String) {
        guard window != nil, !s.isEmpty else { return }
        toasts += 1
        let mine = toasts
        let t = css("toast", para(s, chars: 70))
        tg_label_center(t)
        fill(toastBox, [t])
        tg_announce(window, s)
        after(min(9, 2.5 + Double(s.count) / 18)) { [self] in if toasts == mine { tg_clear(toastBox) } }
    }

    func opened(_ d: W) { dialogs.append(d) }
    func closed(_ d: W) {
        dialogs.removeAll { $0 == d }
        if dialogs.isEmpty { pane.focus(); onMain { Agents.shared.look(); Receive.shared.askIfNew() } }
    }
}

/// One of the window's pages.
class Pane {
    let root = tall(wide(vbox(0)))
    private var signature: String?
    /// Texts that change with the clock.
    var ticks: [() -> Void] = []

    var windowTitle: String { "Tunnels" }
    /// What the page shows, in a string: it is built again when this changes.
    func content() -> String { "" }
    func build() {}
    func focus() {}
    func find() -> Bool { false }
    func key(_ k: UInt32, _ m: Mods) -> Bool { false }
    func tick() { ticks.forEach { $0() } }

    func update(force: Bool) {
        let s = content()
        guard force || s != signature else { return tick() }
        signature = s
        ticks = []
        keepingFocus(root) { build() }
    }

    /// A text that follows the clock.
    func live(_ classes: String = "", _ f: @escaping () -> String) -> W {
        let l = text(f(), classes)
        ticks.append { setText(l, f()) }
        return l
    }
}

/// Builds a part of the window again, and puts the keyboard and the
/// scrolling back where they were.
func keepingFocus(_ part: W, _ build: () -> Void) {
    var name: String?
    if let win = MainWindow.shared.window, let f = tg_window_focus(win), gtk_widget_is_ancestor(f, part) != 0 {
        name = String(cString: gtk_widget_get_name(f))
        // In a field it is the text inside that has the keyboard.
        if name == "GtkText", let p = gtk_widget_get_parent(f) { name = String(cString: gtk_widget_get_name(p)) }
    }
    let kept = ["scroll", "answer"].map { (n: String) in (n, tg_find(part, n).map { tg_scroll_value($0) } ?? 0) }
    build()
    if let name, !name.hasPrefix("Gtk"), !name.hasPrefix("Vte"), let w = tg_find(part, name) { tg_focus_on(w) }
    for (n, at) in kept where at > 0 { if let s = tg_find(part, n) { onMain { tg_scroll_to(s, at) } } }
}

/// The part of a page whose scrolling is kept.
func keptScroll(_ w: W) -> W { let s = scroll(w); gtk_widget_set_name(s, "scroll"); return s }

// MARK: Dialogs

/// A dialog in the window: a title, its rows, and buttons under them.
final class Dialog {
    let body = css("sheetbody", vbox(12))
    private let footer = css("foot", hbox(8))
    private(set) var widget: W!
    private var after: (() -> Void)?
    private let title: String
    /// Its words can change while it is open.
    let heading: W
    private let width: Int, height: Int
    /// Without the title and the edges: the rows are all there is.
    private let bare: Bool
    private var onClose: [() -> Void] = []
    private var isOpen = false

    init(_ title: String, width: Int = 560, height: Int = 0, bare: Bool = false) {
        self.bare = bare
        self.title = title
        heading = text(title, "b l")
        self.width = width
        self.height = height
        visible(footer, false)
    }

    func add(_ w: W?...) { for x in w { if let x { tg_append(body, x) } } }
    /// The buttons: the first at the start, the others at the end.
    func foot(_ first: W?, _ more: W?...) {
        fill(footer, [first, spacer()] + more)
        visible(footer, true)
    }
    func closing(_ f: @escaping () -> Void) { onClose.append(f) }

    func open(focus: W? = nil, enter: W? = nil) {
        let head = size(css("bar", hbox(8, wide(heading), iconButton(.close, "Close") { [self] in close() })), -1, 56)
        if !bare { pad(body, 2, 20, 18, 20) }
        let s = bare ? body : tg_scroll(body, 0)!
        tall(s)
        if bare { gtk_box_set_spacing(tg_box(body), 0) }
        widget = tg_dialog(title, bare ? body : vbox(0, head, s, footer), gint(width), gint(height))
        isOpen = true
        // As high as its rows, also when they change while it is open.
        if height == 0 {
            var high: Int32 = -1
            let fit = { [self] in
                func want(_ w: W) -> Int32 {
                    var least: Int32 = 0, natural: Int32 = 0
                    gtk_widget_measure(w, GTK_ORIENTATION_VERTICAL, gint(width), &least, &natural, nil, nil)
                    return natural
                }
                let h = min(want(body), 640) + 56 + (gtk_widget_get_visible(footer) != 0 ? want(footer) : 0)
                if h != high { high = h; tg_dialog_height(widget, h) }
            }
            fit()
            every(0.1) { [self] in if isOpen { fit() }; return isOpen }
        }
        // Else GTK starts at the close button. Never at one that deletes.
        var last = gtk_widget_get_last_child(footer)
        while let b = last, gtk_widget_has_css_class(b, "danger") != 0 || gtk_widget_get_focusable(b) == 0 || gtk_widget_get_sensitive(b) == 0 { last = gtk_widget_get_prev_sibling(b) }
        if let focus = focus ?? last { tg_dialog_focus(widget, focus) }
        if let enter { tg_dialog_default(widget, enter) }
        // It holds itself while it is open.
        on(widget, "closed") { [self] in
            guard isOpen else { return }
            isOpen = false
            MainWindow.shared.closed(widget)
            onClose.forEach { $0() }
            onClose = []
        }
        MainWindow.shared.opened(widget)
        tg_dialog_open(widget, MainWindow.shared.window)
    }
    /// Scrolls to a row, once it has its place: words below the fold are
    /// words nobody reads.
    func reveal(_ row: W) {
        every(0.15) { [self] in
            guard isOpen, let s = gtk_widget_get_parent(body).flatMap({ gtk_widget_get_parent($0) }) else { return false }
            tg_scroll_into(s, row)
            return false
        }
    }
    /// Closes without telling: it was answered, or another one takes over.
    func quiet() { onClose = []; close() }
    func close() { if isOpen { tg_dialog_close(widget) } }
    var showing: Bool { isOpen }
}

/// "Remove web-1?" with one button that does it.
func confirm(_ title: String, _ body: String, _ yes: String, danger: Bool = true, _ f: @escaping () -> Void) {
    let d = Dialog(title, width: 420)
    d.add(para(body, "dim"))
    d.foot(button("Cancel") { d.close() }, button(yes, nil, danger ? .danger : .primary) { d.close(); f() })
    d.open()
}

/// One line to fill in.
func askLine(_ title: String, _ label: String, _ value0: String = "", yes: String = "Save", _ f: @escaping (String) -> Void) {
    let d = Dialog(title, width: 420)
    let e = entry(value0)
    d.add(field(label, e))
    let ok = button(yes, nil, .primary) { let v = value(e); d.close(); f(v) }
    tg_enter_presses_default(e)
    d.foot(button("Cancel") { d.close() }, ok)
    d.open(focus: e, enter: ok)
}
