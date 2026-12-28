import CTunnelsGTK
import Foundation
import TunnelsCore

/// Up to four sessions in one view, with the edges between them.
final class SessionPage: Pane {
    static weak var current: SessionPage?

    /// The panes, by session. A terminal is never made again while others
    /// come, go and move.
    private final class Box {
        let session: Session
        let root = vbox(0), head = css("panehead", hbox(8)), body = tall(wide(vbox(0))), row = tall(hbox(0)), more = vbox(8), ai = vbox(0), beside = vbox(0), zone: W
        var signature = "", aiSignature = ""
        /// What the pane has; "Ask" goes beside the terminal when it is wide.
        var width = 0, height = 0
        var isWide: Bool { width >= 820 }
        init(_ s: Session) { session = s; zone = css("drophere", hbox(0)) }
    }
    private var boxes: [UUID: Box] = [:]
    private var bar: W, strip = vbox(0), foot = css("dim s", hbox(12)), fixed = tg_fixed()!, area: W!, beside = hbox(10), body: W!, filesAt: W?, findBar: W!, findEntry: W!, findWords: W!
    private var dividers: [UUID: W] = [:]
    private var barSignature = ""
    private var viewID: UUID?
    private var finding = false
    private static var sizes: [UUID: (Double, Double)] = [:]
    private static let gap = 8.0

    override init() {
        bar = vbox(0)
        super.init()
        SessionPage.current = self
        let ground = canvas(-1, -1) { _, _, _, _ in }
        area = tall(wide(tg_overlay(ground)))
        gtk_widget_set_overflow(area, GTK_OVERFLOW_HIDDEN)
        tg_overlay_add(area, fixed)
        let resize: @convention(c) (gpointer?, gint, gint, gpointer?) -> Void = { _, _, _, _ in onMain { SessionPage.current?.place() } }
        g_signal_connect_data(ground, "resize", unsafeBitCast(resize, to: GCallback.self), nil, nil, GConnectFlags(rawValue: 0))

        findEntry = tg_entry("", "Find in this session")
        named(findEntry, "Find in this session")
        tg_text_width(findEntry, 18)
        findWords = text("", "dim s")
        tg_label_ellipsis_off(findWords)
        on(findEntry, "changed") { [unowned self] in find(up: true) }
        on(findEntry, "activate") { [unowned self] in find(up: true) }
        onKey(findEntry, first: true) { [unowned self] k, m in
            if k == Key.escape { stopFinding(); return true }
            if Key.isEnter(k) { find(up: !m.shift); return true }
            return false
        }
        findBar = pad(top(end(css("findbar", hbox(6, drawn(.search, 15), findEntry, findWords, iconButton(.up, "The one before (Enter)", small: true) { [unowned self] in find(up: true) },
                                                   iconButton(.fall, "The one after (Shift Enter)", small: true) { [unowned self] in find(up: false) },
                                                   iconButton(.close, "Close (Esc)", small: true) { [unowned self] in stopFinding() })))), 10, 18, 0, 0)
        visible(findBar, false)
        tg_overlay_add(area, findBar)
        // Laid over an empty ground, the terminals and Files never keep the
        // window from getting smaller.
        let floor = canvas(-1, -1) { _, _, _, _ in }
        g_signal_connect_data(floor, "resize", unsafeBitCast(resize, to: GCallback.self), nil, nil, GConnectFlags(rawValue: 0))
        body = tall(wide(tg_overlay(floor)))
        gtk_widget_set_overflow(body, GTK_OVERFLOW_HIDDEN)
        fill(beside, [area])
        tg_overlay_add(body, beside)
        fill(root, [bar, strip, pad(body, 0, 14, 8, 14), pad(foot, 0, 18, 12, 18)])
    }

    private var sessions: Sessions { Sessions.shared }
    private var view: PaneLayout? { if case .session(let id) = MainWindow.shared.page { return sessions.view(id) }; return nil }
    override var windowTitle: String { (sessions.current?.host.name).map { $0 + " · Tunnels" } ?? "Tunnels" }

    /// A split goes to the right of a wide pane, under a narrow one.
    static func roomiest(_ s: UUID, in v: PaneLayout) -> PaneLayout.Edge {
        let (w, h) = sizes[v.id] ?? (1000, 680)
        guard let r = v.frames(width: w, height: h, gap: gap)[s] else { return .right }
        return r.width / 2 < 300 && r.height / 2 >= 110 ? .bottom : .right
    }

    override func focus() { onMain { [self] in 
        guard !finding, MainWindow.shared.dialogs.isEmpty else { return }
        if let v = view, let f = sessions.filesSession(in: v)?.files, f.hadKeyboard || !gtkVisible(area) { f.focus() } else { sessions.current?.term?.focus() }
    } }

    override func content() -> String { "\(Date().timeIntervalSince1970)" }

    /// Called for every change: only what differs is drawn again.
    override func build() {
        guard let v = view, let now = sessions.get(v.focus) else { return }
        if viewID != v.id { viewID = v.id; if finding { stopFinding() } }
        buildBar(now, v)
        buildStrip(now, v)
        let want = v.sessions
        for (id, b) in boxes where !want.contains(id) {
            if let r = b.session.term?.root, gtk_widget_get_parent(r) == b.body { tg_remove(b.body, r) }
            tg_fixed_remove(fixed, b.root)
            boxes[id] = nil
        }
        for id in want { if let s = sessions.get(id) { show(s, v) } }
        showFiles(v)
        place()
        let u = now.host.server
        let left = Wording.showsLogins(u) ? now.logins.map { Wording.loginsLeft(used: $0.used, limit: $0.limit, freesAt: $0.freesAt, now: Date()) } : nil
        let state = now.phase == .connected ? "Connected" : now.phase == .connecting ? "Connecting…" : "Not connected"
        fill(foot, [dot(now.tone), css("sb", tg_label(state)), text(now.host.address), MainWindow.shared.room == .slim ? nil : text(now.host.saved?.auth == .password ? "password" : u.keyDescription),
                    MainWindow.shared.room == .slim ? nil : text(now.note), spacer(), left.map { text("Logins left: " + $0) }])
    }

    private func buildBar(_ s: Session, _ v: PaneLayout) {
        let w = MainWindow.shared
        let heard = s.term?.heard == true, up = s.phase == .connected
        let marks = heard || up && s.controlPath != nil && !WindowSettings.shared.noMarks.contains(s.host.id)
        // "Ask" would leave no room for the name.
        let asks = AI.shared.settings.canUseTerminal, short = asks && gtk_widget_get_width(w.window) < 1400
        let sig = "\(s.id) \(s.host.name) \(up) \(marks) \(w.room) \(w.sideHidden) \(v.isFull) \(v.isSplit) \(s.showsFiles) \(s.remoteFiles != nil) \(asks) \(short) \(s.ai != nil)"
        guard sig != barSignature else { return }
        barSignature = sig
        let jump = { (up: Bool) in { if s.term?.heard == true { s.term?.jump(up: up); s.term?.focus() } else { askMarks(s) } } }
        let arrows: W? = marks ? hbox(4, iconButton(.up, "The command before (Ctrl Shift ↑)", .soft, jump(true)), iconButton(.fall, "The command after (Ctrl Shift ↓)", .soft, jump(false))) : nil
        let tight = w.room != .wide || v.isSplit && gtk_widget_get_width(w.window) < 1360
        func tool(_ n: String, _ g: Glyph, _ tip: String, _ look: Look = .soft, small: Bool = false, _ f: @escaping () -> Void) -> W { tight || small ? iconButton(g, n + " " + tip, look, f) : help(button(n, g, look, f), n + " " + tip) }
        var snip: W!
        snip = tool("Snippets", .code, "(Ctrl Shift S)") { [self] in snippets(from: snip) }
        let sp = tool("Split", .split, "(Ctrl Shift D)", small: short) { [self] in if let s = sessions.current { sessions.split(s) } }
        enabled(sp, up && !v.isFull)
        let tunnel = s.host.tunnel(in: Service.shared.tunnels)
        let ports = tunnel.map { t in tool("Ports", .ports, "on the server") { showPorts(t) } }
        let filesLook: Look = .soft, canFiles = s.showsFiles || s.remoteFiles != nil
        let files = tool("Files", .folder, "(Ctrl Shift O)", filesLook) { [self] in if let s = sessions.current { sessions.toggleFiles(s) } }
        css(files, "on", s.showsFiles)
        enabled(files, canFiles)
        let several = v.isSplit ? tool("Type in several", .keyboard, "sessions at once") { [self] in chooseTogether() } : nil
        let ask = asks ? tool(Wording.AI.ask, .spark, "about this session", s.ai == nil ? .soft : .primary) { if let a = s.ai { a.close() } else { SessionAI.ask(s) } } : nil
        ask.map { enabled($0, up || s.ai != nil) }
        if w.room == .slim {
            // One menu instead of a row of buttons.
            var more: W!
            more = menuButton(.dots, "What this session can do", .soft) { [self] in
                (marks ? [.item("The command before", hint: "Ctrl Shift ↑", jump(true)), .item("The command after", hint: "Ctrl Shift ↓", jump(false)), .line] : [])
                    + [.item("Snippets", hint: "Ctrl Shift S") { [self] in snippets(from: more) }, .item("Split", hint: "Ctrl Shift D", enabled: up && !v.isFull) { [self] in if let s = sessions.current { sessions.split(s) } },
                       .item("Find", hint: "Ctrl Shift F") { [self] in startFinding() }]
                    + (tunnel.map { t in [.item("Server's ports") { showPorts(t) }] } ?? []) + (v.isSplit ? [.item("Type in several sessions…") { [self] in chooseTogether() }] : [])
            }
            return fill(bar, [w.bar(s.host.name, find: false, ask, files, more, iconButton(.plus, "New session (Ctrl Shift T)", .primary) { MainWindow.shared.show(.terminal) })])
        }
        fill(bar, [w.bar(s.host.name, find: false, ask, arrows, files, w.room == .slim ? nil : ports, several, snip, sp,
                         tool("Find", .search, "(Ctrl Shift F)", small: short) { [self] in startFinding() },
                         tool("New session", .plus, "(Ctrl Shift T)", .primary) { MainWindow.shared.show(.terminal) })])
    }

    /// Ports that opened, and typing in several sessions.
    private func buildStrip(_ s: Session, _ v: PaneLayout) {
        var rows: [W] = []
        if let t = sessions.together, t.layout == v.id {
            let names = t.receiving.compactMap { sessions.get($0)?.host.name }
            let out = t.leftOut.compactMap { sessions.get($0)?.host.name }
            rows.append(note("Typing in \(names.count) sessions: \(Wording.sessionNames(names))." + (out.isEmpty ? "" : " \(Wording.sessionNames(out)) \(out.count == 1 ? "is" : "are") left out: a password is asked there."), .warn,
                             button("Stop", nil, .danger) { [self] in sessions.stopTyping(); focus() }))
        }
        for id in v.sessions { if let x = sessions.get(id) { for p in x.offers {
            rows.append(hbox(6, wide(note("A program on \(x.host.name) listens on port \(p). Use it on this computer?")),
                             button("Forward and open", nil, .primary) { [self] in sessions.forward(p, x) }, button("Not now") { [self] in x.offers.removeAll { $0 == p }; sessions.changed(); focus() }))
        } } }
        fill(strip, rows.map { pad($0, 0, 14, 8, 14) })
    }

    private func show(_ s: Session, _ v: PaneLayout) {
        let b: Box
        if let have = boxes[s.id] { b = have } else {
            b = Box(s)
            boxes[s.id] = b
            gtk_widget_set_overflow(b.root, GTK_OVERFLOW_HIDDEN)
            css(b.root, "pane")
            fill(b.row, [b.body, b.beside])
            let o = tall(tg_overlay(vbox(0, b.head, b.row, b.more, b.ai))!)
            visible(b.zone, false)
            tg_overlay_add(o, b.zone)
            gtk_widget_set_can_target(b.zone, 0)
            tg_append(b.root, o)
            tg_drag_text(b.head, "session:" + s.id.uuidString)
            onPress(b.head) { [self] _, _, _ in sessions.focus(s.id); s.term?.focus() }
            onPress(b.head, button: 3) { [self] _, x, y in openMenu(b.head, sessions.menu(s.id), at: (x, y)) }
            onDrop(b.root) { [self] t, x, y in
                visible(b.zone, false)
                guard t.hasPrefix("session:"), let id = UUID(uuidString: String(t.dropFirst(8))), let from = sessions.get(id), from !== s else { return false }
                return sessions.show(from, beside: s, edge: edge(b, x, y))
            } over: { [self] x, y in
                let w = Int(gtk_widget_get_width(b.root)), h = Int(gtk_widget_get_height(b.root)), e = edge(b, x, y)
                visible(b.zone, true)
                pad(b.zone, e == .bottom ? h / 2 : 6, e == .left ? w / 2 : 6, e == .top ? h / 2 : 6, e == .right ? w / 2 : 6)
            } left: { visible(b.zone, false) }
            tg_fixed_put(fixed, b.root, 0, 0)
        }
        showAI(b)
        let t = sessions.together.flatMap { $0.layout == v.id ? $0 : nil }
        let gets = t?.receiving.contains(s.id) == true, out = t?.leftOut.contains(s.id) == true
        let focused = v.focus == s.id
        css(b.root, "focus", focused && v.isSplit && !gets)
        css(b.root, "also", gets)
        css(b.root, "alone", !v.isSplit)
        let sig = "\(MainWindow.shared.room) \(s.phase) \(s.note) \(focused) \(v.isSplit) \(gets) \(out) \(s.host.name) \(s.showsFiles) \(s.remoteFiles != nil) \(s.term.map { ObjectIdentifier($0).hashValue } ?? 0)"
        guard sig != b.signature else { return }
        b.signature = sig
        visible(b.head, v.isSplit)
        let role = gets ? (focused ? "Typing here" : "Typing here too") : out ? Wording.typingLeftOut : t != nil ? "Not included" : ""
        let files = iconButton(.folder, "Files on \(s.host.name)", small: true) { [self] in sessions.toggleFiles(s) }
        css(files, "on", s.showsFiles)
        enabled(files, s.showsFiles || s.remoteFiles != nil)
        fill(b.head, [dot(s.tone), text(s.host.name, "sb s"), wide(text(MainWindow.shared.room == .slim ? "" : s.host.server.host, "dim xs")), role.isEmpty ? nil : middle(css(gets ? "warn sb xs" : "dim xs", tg_label(role))),
                      files, iconButton(.open, "Take \(s.host.name) out of the split", small: true) { [self] in sessions.takeOut(s) },
                      iconButton(.close, "Close \(s.host.name)", small: true) { [self] in sessions.close(s) }])
        // The terminal stays in place, with what it said, also when it ended.
        if let r = s.term?.root, gtk_widget_get_parent(r) == nil {
            tg_clear(b.body)
            tg_append(b.body, r)
            if focused { focus() }
        }
        if case .refused(let why) = s.phase {
            if let r = s.term?.root, gtk_widget_get_parent(r) == b.body { visible(r, false) }
            fill(b.more, [])
            var kids: [W] = []
            var c = gtk_widget_get_first_child(b.body)
            while let k = c { c = gtk_widget_get_next_sibling(k); if k != s.term?.root { kids.append(k) } }
            kids.forEach { tg_remove(b.body, $0) }
            let unknown = TunnelManager.unknownServer(of: s.host.server) != nil
            tg_append(b.body, blank(unknown ? .shield : .clock, unknown ? "acc" : "warn", "Not connected", why,
                                    unknown ? button("Check its identity", nil, .primary) { [self] in showTrust(s.host.server) { [self] in sessions.reconnect(s, byHand: true) } } : button("Try again", .retry, .primary) { [self] in sessions.reconnect(s, byHand: true) },
                                    button("Edit host", .edit) { editHost(s.host) }, button("Close") { [self] in sessions.close(s) }))
        } else if case .ended = s.phase, let r = s.stopped {
            let key = r != .loginRefused
            let words = r == .hostKeyChanged ? "\(s.host.name) has a different identity than before, so Tunnels didn't log in."
                : key ? "This computer doesn't know \(s.host.name) yet." : "\(s.host.name) refused the login. Check the user and the \(s.host.saved?.auth == .password ? "password" : "key")."
            fill(b.more, [pad(note(words, r == .hostKeyChanged ? .bad : .warn,
                                   key ? button("Check its identity", nil, .primary, small: true) { [self] in showTrust(s.host.server) { [self] in sessions.reconnect(s, byHand: true) } }
                                       : button("Edit host", .edit, .primary, small: true) { editHost(s.host) },
                                   key ? nil : button("Open again", .retry, small: true) { [self] in sessions.reconnect(s, byHand: true) },
                                   button("Close", small: true) { [self] in sessions.close(s) }), 0, 8, 8, 8)])
        } else if case .ended(let code) = s.phase {
            let words = s.note.isEmpty ? (code == 0 ? "The session ended." : code == 255 ? "The connection ended." : "The session ended with exit code \(code ?? -1).") : s.note
            fill(b.more, [pad(note(words, s.note.isEmpty ? .info : .warn, button("Open again", .retry, .primary, small: true) { [self] in sessions.reconnect(s, byHand: true) }, button("Close", small: true) { [self] in sessions.close(s) }), 0, 8, 8, 8)])
        } else {
            fill(b.more, s.phase == .connecting && !s.note.isEmpty && s.asking == false && s.term?.running == false ? [pad(note(s.note), 0, 8, 8, 8)] : [])
        }
    }

    /// Built again only when it changed: someone may be typing in it.
    private func showAI(_ b: Box) {
        let sig = b.session.ai.map { "\(ObjectIdentifier($0).hashValue) \($0.version) \(b.isWide)" } ?? ""
        guard sig != b.aiSignature else { return }
        b.aiSignature = sig
        let had = [b.ai, b.beside].contains { gtk_widget_get_state_flags($0).rawValue & GTK_STATE_FLAG_FOCUS_WITHIN.rawValue != 0 }
        let box = b.session.ai?.box(b.isWide ? nil : Int(Double(b.height) * 0.65), had: had)
        fill(b.ai, [b.isWide ? nil : box])
        // Laid over a strip of its width: long words don't make it wider.
        fill(b.beside, [b.isWide ? box.map { x in
            let strip = tall(tg_overlay(size(vbox(0), 392))!)
            gtk_widget_set_hexpand(strip, 0)
            tg_overlay_add(strip, wide(x))
            return strip
        } : nil])
        gtk_widget_set_hexpand(b.beside, 0)
    }

    private func edge(_ b: Box, _ x: Double, _ y: Double) -> PaneLayout.Edge {
        PaneLayout.edge(atX: x, y: y, width: Double(gtk_widget_get_width(b.root)), height: Double(gtk_widget_get_height(b.root)))
    }

    // MARK: Files

    /// The panel at the end of the row, or over the terminals when there is
    /// no room for both.
    private func showFiles(_ v: PaneLayout) {
        let p = sessions.filesSession(in: v)?.files
        if filesAt != p?.root {
            if let old = filesAt { tg_remove(beside, old) }
            filesAt = p?.root
            if let p { tg_append(beside, p.root) }
        }
        let covers = p != nil && gtk_widget_get_width(body) > 1 && gtk_widget_get_width(body) < 760
        if gtkVisible(area) == covers { visible(area, !covers) }
        p?.covers = covers
        p?.update()
    }

    // MARK: Where each one is

    private func place() {
        if let v = view { showFiles(v) }
        guard let v = view else { return }
        let w = Double(gtk_widget_get_width(area)), h = Double(gtk_widget_get_height(area))
        guard w > 1, h > 1 else { return }
        Self.sizes[v.id] = (w, h)
        for (id, r) in v.frames(width: w, height: h, gap: Self.gap) {
            guard let b = boxes[id] else { continue }
            size(b.root, Int(r.width), Int(r.height))
            (b.width, b.height) = (Int(r.width), Int(r.height))
            showAI(b)
            tg_fixed_move(fixed, b.root, r.x.rounded(), r.y.rounded())
        }
        let want = v.dividers(width: w, height: h, gap: Self.gap)
        for (id, d) in dividers where !want.contains(where: { $0.id == id }) { tg_fixed_remove(fixed, d); dividers[id] = nil }
        for d in want {
            let x: W
            if let have = dividers[d.id] { x = have } else {
                x = help(named(hbox(0), "Edge between two sessions"), "Drag to resize, double-click to even out")
                tg_cursor(x, d.axis == .across ? "col-resize" : "row-resize")
                var from = 0.5
                onDrag(x) { [self] in from = view?.dividers(width: 1000, height: 1000, gap: Self.gap).first { $0.id == d.id }?.fraction ?? 0.5 } move: { [self] dx, dy in
                    let w = Double(gtk_widget_get_width(area)), h = Double(gtk_widget_get_height(area))
                    guard let now = view else { return }
                    sessions.change(now.id) { $0.drag(d.id, from: from, by: d.axis == .across ? dx : dy, width: w, height: h, gap: Self.gap, minWidth: 180, minHeight: 110) }
                    place()
                }
                onPress(x) { [self] n, _, _ in if n == 2, let now = view { sessions.change(now.id) { $0.evenOut(d.id) }; place() } }
                dividers[d.id] = x
                tg_fixed_put(fixed, x, 0, 0)
            }
            size(x, Int(d.rect.width), Int(d.rect.height))
            tg_fixed_move(fixed, x, d.rect.x, d.rect.y)
        }
    }

    // MARK: Keys

    /// From the window, so they work wherever the keyboard is, also in the
    /// sidebar.
    func keys(_ k: UInt32, _ m: Mods) -> Bool {
        guard let s = sessions.current, let t = s.term, !m.alt, m.ctrl else { return false }
        // Copying and the others below are the terminal's: not in Files.
        if let v = view, let f = sessions.filesSession(in: v)?.files, f.hasKeyboard, Key.letter(k) != "o" { return false }
        if !m.shift {
            if Key.letter(k) == "0" { sessions.usualText(s); return true }
            guard let c = Key.letter(k), let step = TerminalFont.Step(key: String(c)) else { return false }
            sessions.resizeText(step, s)
            return true
        }
        let split = view?.isSplit == true
        switch k {
        case Key.up, Key.down:
            if split, t.framed == nil, !t.heard { return go(k == Key.up ? .top : .bottom) }
            t.jump(up: k == Key.up)
            return true
        case Key.left: return go(.left)
        case Key.right: return go(.right)
        default: break
        }
        switch Key.letter(k) {
        case "c": if !t.copySelection() { if t.framed != nil { t.copyOutput() } }
        case "v": t.pasteFromClipboard()
        case "f": startFinding()
        case "d": sessions.split(s, edge: .right)
        case "e": sessions.split(s, edge: .bottom)
        case "w": sessions.close(s)
        case "s": snippets(from: bar)
        case "o": if s.showsFiles || s.remoteFiles != nil { sessions.toggleFiles(s) }
        case "+", "=": sessions.resizeText(.larger, s)
        case "_": sessions.resizeText(.smaller, s)
        default: return false
        }
        return true
    }

    /// The pane at a side of the one with the keyboard.
    private func go(_ e: PaneLayout.Edge) -> Bool {
        guard let v = view, v.isSplit else { return false }
        let f = v.frames(width: 1000, height: 1000, gap: 0)
        guard let a = f[v.focus] else { return true }
        let side = f.filter { id, r in
            guard id != v.focus else { return false }
            switch e {
            case .left: return r.x + r.width <= a.x + 1 && r.y < a.y + a.height && r.y + r.height > a.y
            case .right: return r.x >= a.x + a.width - 1 && r.y < a.y + a.height && r.y + r.height > a.y
            case .top: return r.y + r.height <= a.y + 1 && r.x < a.x + a.width && r.x + r.width > a.x
            case .bottom: return r.y >= a.y + a.height - 1 && r.x < a.x + a.width && r.x + r.width > a.x
            }
        }
        let best = side.min { abs($0.value.x - a.x) + abs($0.value.y - a.y) < abs($1.value.x - a.x) + abs($1.value.y - a.y) }
        if let id = best?.key { sessions.focus(id); sessions.get(id)?.term?.focus() }
        return true
    }

    // MARK: Find

    override func find() -> Bool { startFinding(); return true }
    func startFinding() {
        finding = true
        visible(findBar, true)
        gtk_widget_grab_focus(findEntry)
    }
    private func find(up: Bool) { setText(findWords, sessions.current?.term?.find(value(findEntry), up: up) ?? "") }
    private func stopFinding() {
        finding = false
        visible(findBar, false)
        tg_text_set(findEntry, "")
        sessions.all.forEach { $0.term?.stopFinding() }
        focus()
    }

    // MARK: Snippets, and typing in several

    private func snippets(from w: W) {
        guard let s = sessions.current else { return }
        let list = Snippet.offered(own: SnippetStore().load(), projects: Projects.shared.snippets, host: s.host.server.host)
        openMenu(w, list.map { n in .item(n.name, hint: n.asksFirst ? "Asks first" : "", enabled: s.phase == .connected) { [self] in sessions.send(n, to: s) } }
            + (list.isEmpty ? [] : [.line]) + [.item("New snippet…") { editSnippet(nil) }, .item("All snippets") { MainWindow.shared.show(.snippets) }])
    }

    private func chooseTogether() {
        guard let v = view, v.isSplit else { return }
        let list = v.inReadingOrder.compactMap { sessions.get($0) }
        var picked: Set<UUID> = sessions.together.map { Set($0.receiving) } ?? [v.focus]
        let d = Dialog("Type in several sessions", width: 480)
        let ok = button("Type", nil, .primary) { [self] in d.close(); sessions.typeTogether(v.id, picked) }
        func count() {
            let n = picked.filter { sessions.get($0)?.phase == .connected }.count
            tg_button_child(ok, tg_label(n > 1 ? "Type in \(n) sessions" : "Tick two or more"))
            enabled(ok, n > 1)
        }
        count()
        d.add(para("Every key you press goes to all the sessions you tick, until you stop. Only sessions in this view can be ticked, so you always see what happens in each.", "dim"),
              card(list.map { s in
                  let c = named(checkbox(nil, picked.contains(s.id)) { v in if v { picked.insert(s.id) } else { picked.remove(s.id) }; count() }, s.host.name)
                  enabled(c, s.phase == .connected)
                  return line(s.host.name, s.phase == .connected ? s.host.address : "Not connected", left: middle(c), sessions.asksForPassword(s) ? text("Asks for a password", "warn s") : nil)
              }))
        d.foot(nil, button("Cancel") { d.close() }, ok)
        d.open()
    }
}
