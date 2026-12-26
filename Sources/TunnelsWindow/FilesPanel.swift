import CTunnelsGTK
import Foundation
import TunnelsCore

/// The files of one session, beside its terminal. Everything goes over the
/// session's own connection, so browsing never logs in again. What it does is
/// FileSession's; this draws it, and only the parts that changed.
final class FilesPanel {
    let session: FileSession
    let root = css("files", vbox(0))
    /// Over the terminal instead of beside it.
    var covers = false
    /// The keyboard was here last, so a dialog that closes gives it back.
    private(set) var hadKeyboard = false

    private unowned var of: Session
    private let head = pad(hbox(7), 0, 8, 0, 8), pathRow = pad(hbox(4), 0, 10, 9, 8), band = vbox(0), columns: W, list = css("flist", vbox(0)), scroller: W, empty = tall(vbox(0)), foot = vbox(0), moves = css("moves", vbox(9))
    private let rows = vbox(0), movesTitle = text("", "sb xs"), clear: W, movesRows = vbox(9), movesScroll: W
    private var field: W!, upButton: W!, hereButton: W!, readButton: W!
    private var rowOf: [String: W] = [:]
    private var moveRows: [Int: MoveRow] = [:]
    private var signs: [String: String] = [:]
    private var over: String?
    private var dragged = 0
    private var limit = 300
    private var dialog: Dialog?

    init(_ s: Session) {
        of = s
        session = FileSession(server: s.host.name, user: s.host.server.user, computer: "this computer", main: onMain)
        columns = css("frow", FilesPanel.cells(css("headcell", text("Name")), css("headcell", text("Size")), css("headcell", text("Changed"))))
        scroller = scroll(vbox(0, rows))
        clear = button("Clear finished", nil, .flat, small: true) {}
        movesScroll = tg_scroll(movesRows, 0)
        g_object_ref_sink(root)
        g_object_ref_sink(moves)
        size(root, 436)
        gtk_widget_set_overflow(root, GTK_OVERFLOW_HIDDEN)
        named(root, "Files on \(s.host.name)")
        session.onChange = { [weak self] in self?.update() }
        session.tell = { MainWindow.shared.toast($0) }
        session.terminalFolder = { [weak self] in self?.of.says.folder }

        session.isAtTransfers = { [weak self] in
            guard let self else { return false }
            func has(_ w: W, _ f: GtkStateFlags) -> Bool { gtk_widget_get_state_flags(w).rawValue & f.rawValue != 0 }
            return has(moves, GTK_STATE_FLAG_PRELIGHT) || (focusInMoves.map { has($0, GTK_STATE_FLAG_FOCUS_VISIBLE) } ?? false)
        }
        on(clear, "clicked") { [unowned self] in session.clearFinished() }
        tg_scroll_natural(movesScroll, 216)
        fill(moves, [size(hbox(8, wide(movesTitle), clear), -1, 26), movesScroll])
        buildPathRow()
        gtk_widget_set_focusable(list, 1)
        named(list, "Files")
        fill(list, [columns, scroller])
        tall(list)
        fill(root, [size(head, -1, 46), pathRow, rule(), band, list, empty, foot])

        onFocus(root) { [unowned self] in hadKeyboard = true }
        onKey(list) { [unowned self] k, m in key(k, m) }
        // The menu belongs to the list, not to a row: it would move the list to
        // that row when it closes.
        onPress(list, button: 3) { [unowned self] _, x, y in
            let f = rowName(list, x, y).flatMap { n in session.items.first { $0.name == n } }
            session.selected = f?.name
            gtk_widget_grab_focus(list)
            openMenu(list, f.map(menu) ?? groundMenu(), at: (x, y))
        }
        onDropFiles(root) { [unowned self] files, x, y in
            let to = dropFolder(x, y)
            hover(nil, 0)
            guard ready, !files.isEmpty else { return false }
            session.upload(files, to: to.isEmpty ? nil : RemoteFiles.join(session.path, to))
            return true
        } over: { [unowned self] n, x, y in
            guard ready else { return false }
            hover(dropFolder(x, y), n)
            return true
        } left: { [unowned self] in hover(nil, 0) }
    }

    deinit { g_object_unref(moves); g_object_unref(root) }

    func connect() { if let f = of.remoteFiles, !session.isConnected { session.connected(f) } }

    /// The session was opened again, in the same place.
    func move(to fresh: Session) {
        session.ended()
        of = fresh
        update()
    }

    var hasKeyboard: Bool {
        guard let f = tg_window_focus(MainWindow.shared.window) else { return false }
        return gtk_widget_is_ancestor(f, root) != 0
    }
    func focus() { hadKeyboard = true; gtk_widget_grab_focus(gtkVisible(list) ? list : root) }
    /// The terminal has it now.
    func lostKeyboard() { hadKeyboard = false }

    private var ready: Bool { session.isConnected && !session.path.isEmpty }

    // MARK: Drawing what changed

    private func part(_ name: String, _ sign: String, _ draw: () -> Void) {
        guard signs[name] != sign else { return }
        signs[name] = sign
        draw()
    }

    func update() {
        guard gtk_widget_get_parent(root) != nil || session.ask != nil else { return }
        let s = session, slim = MainWindow.shared.room == .slim
        size(root, covers ? -1 : 436)
        gtk_widget_set_hexpand(root, covers ? 1 : 0)
        part("head", "\(covers) \(slim) \(ready)") { buildHead(slim) }
        part("path", "\(s.path)") { tg_text_set(field, s.path) }
        enabled(upButton, ready && s.path != "/")
        enabled(hereButton, ready)
        enabled(readButton, s.isConnected && !s.isReading)
        enabled(field, ready)
        let nothing = s.path.isEmpty && s.problem == nil
        let warn = nothing ? nil : !s.isConnected && !s.path.isEmpty ? Wording.filesOldList : s.problem
        part("band", warn ?? "") { fill(band, [warn.map { css("band", hbox(10, middle(css("warn", drawn(.warning, 18))), wide(para($0, "s")))) }]) }
        visible(list, !nothing)
        visible(empty, nothing)
        if nothing { part("empty", "\(of.phase) \(of.controlPath == nil)") { buildEmpty() } }
        part("rows", "\(s.path) \(limit) \(s.isReading && s.items.isEmpty) \(s.editing.keys.sorted()) \(s.items.map { "\($0.name)/\($0.size)/\($0.modified)/\($0.isDirectory)" })") { buildRows() }
        markRows()
        updateMoves()
        let f = s.selectedFile
        part("foot", "\(over ?? "-") \(dragged) \(f.map { "\($0)" } ?? "") \(s.isConnected) \(s.items.count) \(s.isChecking) \(s.transfers.isEmpty) \(s.path)") { buildFoot(f) }
        part("ask", s.ask.map { "\($0)" } ?? "") { ask() }
    }

    private func buildHead(_ slim: Bool) {
        let up = button("Upload", .upload, .primary, small: true) { [unowned self] in pick(folders: false) }
        help(up, "Upload files to this folder")
        let new = iconButton(.newFolder, "New folder", .soft, small: true) { [unowned self] in newFolder() }
        enabled(up, ready); enabled(new, ready)
        for b in [up, new] { size(b, -1, 30) }
        size(new, 30, 30)
        fill(head, [covers ? iconButton(.back, "Back to the terminal", small: true) { [unowned self] in Sessions.shared.closeFiles(of) } : pad(css("acc", drawn(.folder, 17)), 0, 0, 0, 6),
                    text("Files", "b"), wide(text("on \(of.host.name)", "dim s")), new, up,
                    covers ? nil : iconButton(.close, "Close Files (Ctrl Shift O)", small: true) { [unowned self] in Sessions.shared.closeFiles(of) }])
    }

    private func buildPathRow() {
        upButton = iconButton(.up, "Up one folder (Backspace)", small: true) { [unowned self] in session.up() }
        hereButton = iconButton(.here, "Go to the terminal's folder", small: true) { [unowned self] in session.goToTerminalFolder() }
        readButton = iconButton(.retry, "Read the folder again (F5)", small: true) { [unowned self] in session.reload() }
        field = css("path mono", wide(tg_entry("", "")!))
        named(field, "Folder")
        on(field, "activate") { [unowned self] in
            let p = value(field).trimmingCharacters(in: .whitespaces)
            if p.hasPrefix("/") { session.open(p) } else { tg_text_set(field, session.path) }
            focus()
        }
        fill(pathRow, [upButton, field, hereButton, readButton])
    }

    private func buildEmpty() {
        let n = of.host.name
        let b: W
        switch of.phase {
        case .connected where of.controlPath == nil: b = blank(.folder, "off", "No files over this session", Wording.filesNoSharing)
        case .connected: b = blank(.folder, "acc", "Reading the folder…", "")
        case .connecting: b = blank(.folder, "acc", "Connecting to \(n)…", Wording.filesWaiting)
        case .ended, .refused:
            b = blank(.folder, "off", "Not connected", Wording.filesNoSession(n), button("Connect again", .retry, .primary) { [unowned self] in Sessions.shared.reconnect(of, byHand: true) })
        }
        fill(empty, [b])
    }

    // MARK: The list

    /// Name, Size and Changed. The first takes what the others leave.
    private static func cells(_ name: W, _ size0: W, _ date: W) -> W {
        hbox(0, pad(wide(name), 0, 8, 0, 12), size(pad(size0, 0, 0, 0, 4), 74), size(pad(date, 0, 8, 0, 4), 118))
    }

    private func buildRows() {
        rowOf = [:]
        let s = session
        var kids: [W?] = []
        for f in s.items.prefix(limit) {
            let name = hbox(8, css(f.isDirectory ? "acc" : "dim", drawn(f.isDirectory ? .folder : .file, 15)), text(f.name, f.isDirectory ? "sb s" : "medium s", middle: true),
                            s.editing[s.whole(f)] == nil ? nil : middle(css("tag done xxs", tg_label("Editing"))))
            let r = css("frow", Self.cells(name, text(f.isDirectory ? "" : Wording.fileSize(f.size), "dim xs"), text(Wording.fileDate(f.date), "dim xs")))
            gtk_widget_set_name(r, "file:" + f.name)
            // The whole name, when there may be no room for it.
            if f.name.count > 24 { help(r, f.name) }
            named(r, f.name + (f.isDirectory ? ", folder" : ", " + Wording.fileSize(f.size)) + ", " + Wording.fileDate(f.date))
            onPress(r) { [unowned self] n, _, _ in
                session.selected = f.name
                gtk_widget_grab_focus(list)
                if n == 2 { onMain { [weak self] in self?.open(f) } }
            }
            rowOf[f.name] = r
            kids.append(r)
        }
        if s.items.isEmpty, !s.isReading, s.problem == nil { kids.append(pad(center(text(Wording.filesEmpty, "dim s")), 24, 0, 24, 0)) }
        if s.items.count > limit {
            kids.append(pad(center(button("Show more of \(s.items.count)", nil, .link) { [unowned self] in onMain { [weak self] in self?.limit += 300; self?.update() } }), 8, 0, 8, 0))
        }
        fill(rows, kids)
    }

    private func markRows() {
        css(list, "picked", session.selected != nil)
        for (n, r) in rowOf { css(r, "sel", n == session.selected || n == over) }
    }

    private func rowName(_ w: W, _ x: Double, _ y: Double) -> String? { tg_named_at(w, x, y, "file:").map { String(String(cString: $0).dropFirst(5)) } }
    private func dropFolder(_ x: Double, _ y: Double) -> String {
        guard let n = rowName(root, x, y), session.items.contains(where: { $0.name == n && $0.isDirectory }) else { return "" }
        return n
    }
    private func hover(_ to: String?, _ n: Int) {
        guard over != to || dragged != n else { return }
        (over, dragged) = (to, n)
        css(root, "over", to != nil)
        update()
    }

    private func key(_ k: UInt32, _ m: Mods) -> Bool {
        let s = session, all = s.items, at = all.firstIndex { $0.name == s.selected }
        func pick(_ i: Int) -> Bool {
            guard !all.isEmpty else { return true }
            let i = max(0, min(i, all.count - 1))
            if i >= limit { limit = i + 300; update() }
            s.selected = all[i].name
            if let r = rowOf[all[i].name] { onMain { [weak self] in if let self { tg_scroll_into(scroller, r) } } }
            return true
        }
        switch k {
        case Key.up where m.alt: s.up(); return true
        case Key.up where m.none: return pick((at ?? 1) - 1)
        case Key.down where m.none: return pick((at ?? -1) + 1)
        case Key.home: return pick(0)
        case Key.end: return pick(all.count - 1)
        case Key.backspace: s.up(); return true
        case Key.f5: s.reload(); return true
        case Key.escape:
            if s.selected != nil { s.selected = nil } else { Sessions.shared.closeFiles(of) }
            return true
        default: break
        }
        guard s.isConnected, let f = s.selectedFile else { return false }
        if Key.isEnter(k) { open(f); return true }
        if k == Key.delete { s.delete(f); return true }
        if k == Key.f2 { rename(f); return true }
        if m.ctrl, !m.shift, Key.letter(k) == "d" { download(f); return true }
        return false
    }

    // MARK: What can be done

    /// A folder opens; a file opens in the editor.
    private func open(_ f: RemoteFile) { session.open(f) { [weak self] in if let self, session.canEdit(f) { edit(f) } } }

    /// Always the text editor, never the file's own program: that could run a
    /// script the server sent.
    private func edit(_ f: RemoteFile) {
        guard let n = tg_text_editor() else { return MainWindow.shared.toast("No text editor was found on this computer. Download the file instead.") }
        defer { g_free(n) }
        session.edit(f, app: String(cString: n)) { if tg_edit($0.path) == 0 { MainWindow.shared.toast("The text editor couldn't be started.") } }
    }

    private var downloads: URL { tg_downloads().map { URL(fileURLWithPath: String(cString: $0)) } ?? URL(fileURLWithPath: NSHomeDirectory() + "/Downloads") }
    private func download(_ f: RemoteFile) {
        try? FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        session.download(f, to: downloads)
    }
    private func downloadTo(_ f: RemoteFile) {
        let w = MainWindow.shared.window!
        if f.isDirectory { pickFiles(w, "Download \(f.name) to", "Download here", folders: true) { [weak self] u in if let d = u.first { self?.session.download(f, to: d) } } }
        else { pickFile(w, "Download \(f.name)", name: f.name, folder: downloads.path, save: true) { [weak self] in self?.session.download(f, as: URL(fileURLWithPath: $0)) } }
    }
    private func pick(folders: Bool) {
        pickFiles(MainWindow.shared.window, folders ? "Folders to upload" : "Files to upload", "Upload", folders: folders) { [weak self] in self?.session.upload($0) }
    }
    private func newFolder() { askLine("New folder", "Name", yes: "Create") { [weak self] in if !$0.isEmpty { self?.session.newFolder($0) } } }
    private func rename(_ f: RemoteFile) { askLine("Rename \(f.name)", "Name", f.name, yes: "Rename") { [weak self] in if !$0.isEmpty, $0 != f.name { self?.session.rename(f, to: $0) } } }

    private func menu(_ f: RemoteFile) -> [MenuItem] {
        let on = session.isConnected
        return [f.isDirectory ? .item("Open", hint: "Enter", enabled: on) { [unowned self] in open(f) } : .item("Open in editor", hint: "Enter", enabled: on && session.canEdit(f)) { [unowned self] in edit(f) },
                ] + (f.isDirectory ? editorItems(of.host, folder: session.whole(f), enabled: on) : []) + [
                .item("Download", hint: "Ctrl D", enabled: on) { [unowned self] in download(f) },
                .item("Download to…", enabled: on) { [unowned self] in downloadTo(f) },
                .line,
                .item("Rename…", hint: "F2", enabled: on) { [unowned self] in rename(f) },
                .item("Copy path") { [unowned self] in copy(session.whole(f)) },
                // Only the path, as one word for the shell: nothing runs.
                .item("Type path in the terminal", enabled: of.phase == .connected) { [unowned self] in of.term?.sendAlone(shellQuote(session.whole(f)) + " "); of.term?.focus() },
                .line] + groundMenu() + [.item("Delete…", hint: "Delete", danger: true, enabled: on) { [unowned self] in session.delete(f) }]
    }
    private func groundMenu() -> [MenuItem] {
        [.item("New folder…", enabled: ready) { [unowned self] in newFolder() }, .item("Upload a folder…", enabled: ready) { [unowned self] in pick(folders: true) }]
    }

    // MARK: Under the list

    private func buildFoot(_ f: RemoteFile?) {
        func bar(_ l: [W?]) -> W { css("ffoot", hbox(6, list: l)) }
        let s = session
        if let over {
            let to = over.isEmpty ? (s.path as NSString).lastPathComponent : over
            return fill(foot, [bar([css("acc", drawn(.upload, 16)), wide(text(Wording.filesLetGo(max(1, dragged), to: to.isEmpty ? "/" : to), "sb s"))])])
        }
        if let f, s.isConnected {
            let edits = button(f.isDirectory ? "Open" : "Open in editor", f.isDirectory ? .folder : .edit, small: true) { [unowned self] in if f.isDirectory { open(f) } else { edit(f) } }
            enabled(edits, f.isDirectory || s.canEdit(f))
            let down = help(button("Download", .download, small: true) { [unowned self] in download(f) }, "Download to \(downloads.lastPathComponent) (Ctrl D)")
            for b in [edits, down] { size(b, -1, 30) }
            let size0 = text(f.isDirectory ? "" : Wording.fileSize(f.size), "dim xs")
            return fill(foot, [bar([text(f.name, "sb s", middle: true), wide(size0), edits, down])])
        }
        guard s.transfers.isEmpty, !s.path.isEmpty else { return fill(foot, []) }
        fill(foot, [bar([wide(text(s.isChecking ? Wording.filesChecking : Wording.filesCount(s.items.count), "dim xs")), s.isConnected ? text(Wording.filesDropHere, "dim xs") : nil])])
    }

    // MARK: Uploads and downloads

    /// One line of the list. It stays while its numbers change, so its button
    /// can be pressed.
    private final class MoveRow {
        let root = vbox(3)
        private let words = text("", "xs"), bar: W
        private var share = 0.0
        private var kind = ""

        init() {
            var draw: (OpaquePointer, Double, Double) -> Void = { _, _, _ in }
            bar = canvas(-1, 5) { cr, w, h, _ in draw(cr, w, h) }
            draw = { [unowned self] cr, w, h in
                let p = Style.shared.palette
                ink(cr, p.line); tg_round_rect(cr, 0, 0, w, h, h / 2); cairo_fill(cr)
                if share > 0 { ink(cr, p.acc); tg_round_rect(cr, 0, 0, max(h, w * share), h, h / 2); cairo_fill(cr) }
            }
            tg_label_ellipsis_off(words)
            // They are taken out of a box and put into the next one.
            for w in [root, words, bar] { g_object_ref_sink(w) }
        }
        deinit { for w in [root, words, bar] { g_object_unref(w) } }

        func show(_ t: Transfer, _ s: FileSession) {
            let look: (Glyph, String, String, String?)
            let go: Glyph = t.direction == .up ? .upload : .download
            switch t.state {
            case .waiting: look = (go, "dim", "Waiting", nil)
            case .running(let x):
                look = (go, "acc", x.map { "\(Int($0 * 100))%" } ?? "", nil)
                share = x ?? 0
            case .done(let w): look = (.check, "ok", w, nil)
            case .stopped: look = (.pause, "dim", "Stopped", nil)
            case .failed(let w, let why): look = (.warning, "bad", w, why)
            }
            setText(words, look.2)
            gtk_widget_queue_draw(bar)
            var running = false
            if case .running = t.state { running = true }
            let k = "\(look.1) \(running) \(t.isOver) \(t.name) \(look.3 ?? "") \(s.isConnected) \(t.local?.path ?? "")"
            guard k != kind else { return }
            kind = k
            css(words, "bad", t.hasFailed); css(words, "dim", !t.hasFailed)
            var act: W?
            if !t.isOver { act = iconButton(.close, "Stop \(t.name)", small: true) { s.stop(t.id) } }
            else if t.canRetry { act = button("Try again", nil, small: true) { onMain { s.retry(t.id) } }; enabled(act!, s.isConnected) }
            else if let u = t.local { act = button("Show", nil, small: true) { tg_show_file(MainWindow.shared.window, u.path) } }
            for w in [words, bar] { if let p = gtk_widget_get_parent(w) { tg_remove(p, w) } }
            let top = size(hbox(10, css(look.1, drawn(look.0, 16)), middle(wide(vbox(5, hbox(8, wide(help(text(t.name, "medium s", middle: true), t.name)), words), running ? bar : nil))), act), -1, 30)
            fill(root, [top, look.3.map { pad(para($0, "dim xs"), 0, 0, 0, 26) }])
        }
    }

    /// What has the keyboard in the list of transfers.
    private var focusInMoves: W? {
        guard let f = tg_window_focus(MainWindow.shared.window), gtk_widget_is_ancestor(f, moves) != 0 else { return nil }
        return f
    }

    private func updateMoves() {
        let all = session.transfers
        // The keyboard must not be left on something that goes away.
        if all.isEmpty, focusInMoves != nil { focus() }
        if all.isEmpty { if gtk_widget_get_parent(moves) != nil { tg_remove(root, moves); moveRows = [:]; tg_clear(movesRows); signs["moves"] = nil }; return }
        if gtk_widget_get_parent(moves) == nil {
            tg_append(root, moves)
            // Over the picked file's buttons, as they come and go.
            g_object_ref(foot); tg_remove(root, foot); tg_append(root, foot); g_object_unref(foot)
        }
        setText(movesTitle, session.transfersTitle)
        visible(clear, all.contains(where: \.isOver))
        part("moves", "\(all.map(\.id))") {
            let old = moveRows
            moveRows = [:]
            for t in all { moveRows[t.id] = old[t.id] ?? MoveRow() }
            var c = gtk_widget_get_first_child(movesRows)
            while let w = c { c = gtk_widget_get_next_sibling(w); tg_remove(movesRows, w) }
            for t in all { tg_append(movesRows, moveRows[t.id]!.root) }
        }
        for t in all { moveRows[t.id]?.show(t, session) }
    }

    // MARK: The questions

    private func ask() {
        dialog?.quiet()
        dialog = nil
        guard let a = session.ask else { return }
        let d: Dialog
        switch a {
        case .files(let q): d = q.isOne ? one(q) : several(q)
        case .folder(let q):
            d = Dialog(q.title, width: 520)
            d.add(para(q.intro, "dim"), q.next.map(info))
            let go = q.canMerge ? button(q.mergeTitle, nil, .primary) { [unowned self] in session.answerFolder(merge: true) } : nil
            d.foot(button("Cancel") { [unowned self] in session.cancel() }, button(q.secondTitle, nil, q.canMerge ? .soft : .primary) { [unowned self] in session.answerFolder(merge: false) }, go)
        case .delete(let q):
            d = Dialog(q.title, width: 520)
            d.add(para(q.text, "dim"))
            d.foot(nil, button("Cancel") { [unowned self] in session.cancel() }, button("Delete", nil, .danger) { [unowned self] in session.answerDelete() })
        case .edited(let q):
            d = Dialog(q.title, width: 520)
            d.add(para(q.text, "dim"))
            d.foot(nil, button(q.keepTitle) { [unowned self] in session.answerEdited(replace: false) }, button(q.replaceTitle, nil, .danger) { [unowned self] in session.answerEdited(replace: true) })
        }
        dialog = d
        // Closed with Escape or ×: like Cancel.
        d.closing { [weak self] in
            guard let self, dialog === d else { return }
            dialog = nil
            session.cancel()
        }
        d.open()
    }

    private func info(_ s: String) -> W { css("well", hbox(10, middle(css("dim", drawn(.info, 16))), wide(para(s, "s")))) }

    private func side(_ a: String, _ b: String, hot: Bool) -> W { vbox(2, text(a, "s"), text(b, hot ? "warn sb xs" : "dim xs")) }

    private func one(_ q: TakenQuestion) -> Dialog {
        let d = Dialog(q.title, width: 520), f = q.rows[0]
        func box(_ title: String, _ size0: String, _ when: String, _ hot: Bool) -> W {
            wide(css("compare", vbox(3, text(title, "dim sb xs"), text(size0, "sb"), text(when, hot ? "warn sb xs" : "dim xs"))))
        }
        let two = hbox(10, box(q.thereTitle, f.there?.sizeWords ?? "", q.when(f), f.isOlder), box(q.comingTitle, Wording.fileSize(f.size), Wording.fileDate(f.date), false))
        gtk_box_set_homogeneous(tg_box(two), 1)
        d.add(para(q.intro, "dim"), two, para(q.keepBothLine, "dim s"))
        func say(_ c: TakenChoice, _ l: Look = .soft) -> W {
            button(c.title, nil, l) { [unowned self] in var r = q.rows; r[0].choice = c; session.answer(r) }
        }
        let replace = say(.replace, .danger)
        enabled(replace, f.canReplace)
        d.foot(say(.skip), say(.keepBoth), replace)
        return d
    }

    private func several(_ q0: TakenQuestion) -> Dialog {
        var q = q0
        let d = Dialog(q.title, width: 760), slim = MainWindow.shared.room == .slim
        let table = css("card", vbox(0)), sum = para("", "s"), goes = tg_label("")!
        gtk_widget_set_overflow(table, GTK_OVERFLOW_HIDDEN)
        let go = button(q.goTitle, nil, .primary) { [unowned self] in session.answer(q.rows) }
        tg_button_child(go, goes)
        func cells(_ a: W, _ b: W, _ c: W, _ e: W) -> W { hbox(0, pad(wide(a), 0, 14, 0, 14), size(pad(b, 0, 14, 0, 0), 150), size(pad(c, 0, 14, 0, 0), 128), size(pad(e, 0, 10, 0, 0), 252)) }
        func words() {
            setText(sum, q.summary)
            setText(goes, q.goTitle)
            named(go, q.goTitle)
        }
        func draw() {
            let list = q.rows.indices.map { i -> W in
                let f = q.rows[i]
                let seg = css("pick", segments(TakenChoice.allCases.map(\.title), at: TakenChoice.allCases.firstIndex(of: f.choice)!) { q.rows[i].choice = TakenChoice.allCases[$0]; words() })
                if !f.canReplace { enabled(gtk_widget_get_first_child(seg), false) }
                named(seg, "What to do with \(f.name)")
                let a = side(f.there?.sizeWords ?? "", q.when(f), hot: f.isOlder), b = side(Wording.fileSize(f.size), Wording.fileDate(f.date), hot: false)
                let name = help(text(f.path, "sb s", middle: true), f.path)
                if slim {
                    let two = hbox(10, wide(vbox(2, text(q.thereTitle, "dim sb xs"), a)), wide(vbox(2, text(q.comingTitle, "dim sb xs"), b)))
                    gtk_box_set_homogeneous(tg_box(two), 1)
                    return css("row", vbox(8, name, two, hbox(0, seg)))
                }
                return size(cells(name, middle(a), middle(b), hbox(0, seg)), -1, 58)
            }
            let lines = vbox(0)
            for (i, r) in list.enumerated() { if i > 0 { tg_append(lines, rule()) }; tg_append(lines, r) }
            let many = tg_scroll(lines, 0)!
            tg_scroll_natural(many, 320)
            fill(table, [slim ? nil : size(cells(text("File", "headcell"), text(q.thereTitle, "headcell"), text(q.comingTitle, "headcell"), text("What to do", "headcell")), -1, 32), slim ? nil : rule(), many])
            words()
        }
        draw()
        let all = hbox(8, text(q.allTitle, "dim s"), list: TakenChoice.allCases.map { c in button(c.title, nil, .link, small: true) { q.all(c); onMain(draw) } })
        d.add(para(q.intro, "dim"), table, q.allTitle.isEmpty ? nil : all, css("well", hbox(10, middle(css("dim", drawn(.info, 16))), wide(sum))))
        d.foot(nil, button("Cancel") { [unowned self] in session.cancel() }, go)
        return d
    }
}

private func hbox(_ gap: Int, _ first: W, list: [W]) -> W { hbox(gap, list: [first] + list) }
