import CTunnelsGTK
import Foundation
import TunnelsCore

/// One terminal, and the ssh that runs in it. Tunnels reads ssh's output
/// itself and passes it on to VTE, so it can see where commands start and
/// end, and hold back a server that sends more than can be shown.
final class Term {
    /// The terminal with its background, marks and scroll bar.
    let root: W
    let vte: W
    private(set) var stream = TerminalStream()
    private(set) var pid: pid_t = -1
    private(set) var fd: Int32 = -1
    private(set) var running = false

    var onOutput: ((String) -> Void)?
    var onEnd: ((Int32?) -> Void)?
    var onSignal: ((SessionSignal) -> Void)?
    /// Return, with the line it was pressed in.
    var onReturn: ((String) -> Void)?
    var onTyped: (([UInt8]) -> Void)?
    var onPaste: ((String) -> Bool)?
    var onFocusIn: (() -> Void)?
    var onTitle: ((String) -> Void)?
    var onFolder: ((String?) -> Void)?
    var onMenu: ((Double, Double) -> Void)?
    var onCopied: (() -> Bool)?

    /// How many lines are kept above the screen.
    static let keptLines = 25_000

    private var theme = TerminalTheme.appDark
    var sendsControlH = false
    /// What this sends goes to this session only.
    private var alone = false

    init() {
        vte = tg_terminal()
        g_object_ref_sink(vte)
        tg_terminal_setup(vte, Self.keptLines)
        tg_terminal_links(vte)
        named(vte, "Terminal")
        var back: ((OpaquePointer, Double, Double) -> Void)!
        let ground = canvas(-1, -1) { cr, w, h, _ in back(cr, w, h) }
        root = tall(wide(tg_overlay(ground)))
        g_object_ref_sink(root)
        gtk_widget_set_overflow(root, GTK_OVERFLOW_HIDDEN)
        bar = tg_scrollbar(tg_terminal_adjustment(vte))
        inner = hbox(0, tall(wide(vte)), bar)
        tg_overlay_add(root, inner)
        tools = top(end(css("s", hbox(6))))
        back = { [unowned self] cr, w, h in
            ink(cr, theme.background)
            cairo_paint(cr)
        }
        layer = canvas(-1, -1) { [unowned self] cr, w, h, _ in drawMarks(cr, w, h) }
        gtk_widget_set_can_target(layer, 0)
        tg_overlay_add(root, layer)
        // The buttons of the command in the frame.
        visible(tools, false)
        tg_overlay_add(root, tools)
        setMargins()

        onCommit(vte) { [unowned self] b in committed(b) }
        on(vte, "window-title-changed") { [unowned self] in onTitle?(tg_terminal_title(vte).map { String(cString: $0) } ?? "") }
        on(vte, "current-directory-uri-changed") { [unowned self] in onFolder?(tg_terminal_folder(vte).map { String(cString: $0) }) }
        onFocus(vte) { [unowned self] in onFocusIn?() }
        on(tg_terminal_adjustment(vte)!, "value-changed") { [unowned self] in refresh() }
        on(tg_terminal_adjustment(vte)!, "changed") { [unowned self] in
            // Nothing above the screen: no bar.
            let a = tg_terminal_adjustment(vte)
            gtk_widget_set_opacity(bar, gtk_adjustment_get_upper(a) - gtk_adjustment_get_lower(a) > gtk_adjustment_get_page_size(a) ? 1 : 0)
            refresh()
        }
        let resize: @convention(c) (gpointer?, gint, gint, gpointer?) -> Void = { _, _, _, d in
            let t = Unmanaged<Term>.fromOpaque(d!).takeUnretainedValue()
            onMain { [weak t] in t?.fit() }
        }
        g_signal_connect_data(layer, "resize", unsafeBitCast(resize, to: GCallback.self), Unmanaged.passUnretained(self).toOpaque(), nil, GConnectFlags(rawValue: 0))
        // The middle button pastes what was selected: through the same check
        // as any other paste.
        let middle = tg_click(vte, 2, 1)!
        on2(middle, "pressed") { [unowned self] in tg_claim(middle); pasted(primary: true) { [weak self] s in if let s { self?.paste(s) } } }
        onPress(vte, button: 3, first: true) { [unowned self] _, x, y in onMenu?(x, y) }
        onRelease(vte, first: true) { [unowned self] x, y, m in
            guard m.ctrl, let p = tg_terminal_link_at(vte, x, y) else { return }
            defer { g_free(p) }
            guard let u = ServerSays.link(String(cString: p)) else { return MainWindow.shared.toast("Only web pages open from here.") }
            openLink(u.absoluteString)
        }
    }

    deinit {
        let v = vte, r = root
        onMain { g_object_unref(v); g_object_unref(r) }
    }

    private let inner: W
    private var layer: W!
    private let bar: W
    private let tools: W

    private func setMargins() {
        pad(inner, 10, 2, 8, heard ? 28 : 14)
        after(0.05) { [weak self] in self?.fit() }
    }

    // MARK: ssh

    func start(_ path: String, _ args: [String], _ env: [String: String]) {
        var fd: Int32 = -1
        let argv = ([path] + args).map { strdup($0) } + [nil], envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        let c = max(20, tg_terminal_columns(vte)), r = max(5, tg_terminal_rows(vte))
        let p = tg_spawn(path, argv, envp, Int32(c), Int32(r), &fd)
        guard p > 0 else { onMain { [weak self] in self?.onEnd?(nil) }; return }
        (pid, self.fd, running, size) = (p, fd, true, (c, r))
        tg_nonblocking(fd)
        read()
        watchChild(p) { [weak self] status in
            guard let self else { return }
            // What it said last is still there to read.
            while self.take() {}
            running = false
            closeFD()
            onEnd?(TabReconnect.exitCode(waitStatus: status))
        }
    }

    func terminate() {
        guard running else { return }
        let p = pid
        kill(p, SIGHUP)
        after(3) { [weak self] in if let self, running, pid == p { kill(p, SIGKILL) } }
        // It keeps itself until ssh is gone, so nothing is left unwatched.
        let me = self
        every(1) { me.running }
    }

    private func closeFD() {
        guard fd >= 0 else { return }
        close(fd)
        fd = -1
    }

    /// Nil when ssh is gone; true from when a shell is open on the server.
    var isRaw: Bool? { let r = tg_is_raw(fd); return r < 0 ? nil : r == 1 }

    // MARK: Output

    private var reading = false
    /// Bytes given to the terminal since it last said it got that far.
    private var ahead = 0
    private var paused = false

    private func read() {
        guard !reading, fd >= 0 else { return }
        reading = true
        watch(fd: fd) { [weak self] in
            guard let self, fd >= 0, !paused, take() else { self?.reading = false; return false }
            return true
        }
    }

    private var buffer = [UInt8](repeating: 0, count: 65_536)

    /// Reads once. False when there is nothing more now, or ever.
    private func take() -> Bool {
        guard fd >= 0 else { return false }
        let n = Foundation.read(fd, &buffer, buffer.count)
        if n < 0, errno == EAGAIN || errno == EINTR { return running && !paused }
        guard n > 0 else { return false }
        show(Array(buffer[0..<n]))
        return true
    }

    /// Asked of the terminal after a mark: a mode nobody has. Its answer says
    /// that everything before it was shown, so the cursor is at the mark.
    private static let probe = Array("\u{1b}[?48133$p".utf8), answer = Array("\u{1b}[?48133;".utf8)
    private enum Due { case mark(SessionSignal, Date), input, room }
    private var due: [Due] = []

    /// The end of what ssh sent. The terminal shows words a moment after it
    /// gets them, so when ssh stops at once they aren't on screen yet.
    private var tail: [UInt8] = []
    var lastLines: [String] { String(decoding: tail, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init) }

    private func show(_ b: [UInt8]) {
        tail = Array((tail + b.suffix(8192)).suffix(8192))
        var from = 0, rang = false
        for (end, e) in stream.scan(b) {
            switch e {
            case .signal(.attention): rang = true
            case .clipboard(let s):
                // Only for the session in use, and only writing.
                if gtk_widget_has_focus(vte) != 0, MainWindow.shared.isActive { tg_copy(s) }
            case .signal(let s):
                feed(b[from..<end]); from = end
                if !stopped, !stream.alternate { ask(.mark(s, Date())); onSignal?(s) }
            case .input:
                feed(b[from..<end]); from = end
                if !stopped, !stream.alternate { ask(.input) }
            }
        }
        feed(b[from...])
        ahead += b.count
        if ahead > 400_000, stream.isBetween {
            ahead = 0
            paused = true
            ask(.room)
            after(2) { [weak self] in if let self, paused { paused = false; read() } }
        }
        if rang { onSignal?(.attention) }
        onOutput?(String(decoding: b, as: UTF8.self))
    }

    private func feed(_ b: ArraySlice<UInt8>) {
        guard !b.isEmpty else { return }
        b.withUnsafeBytes { p in tg_terminal_feed(vte, p.baseAddress!.assumingMemoryBound(to: CChar.self), p.count) }
    }
    private func ask(_ d: Due) { due.append(d); feed(Self.probe[...]) }

    private func committed(_ b: [UInt8]) {
        if b.starts(with: Self.answer), !due.isEmpty {
            var c = 0, r = 0
            tg_terminal_cursor(vte, &c, &r)
            switch due.removeFirst() {
            case .mark(let s, let at): mark(s, row: r, at: at)
            case .input: typedFrom = (r, c)
            case .room: paused = false; read()
            }
            return
        }
        if !alone, !TerminalStream.isReply(b) { onTyped?(b) }
        // Before it goes: the line is still what the person saw.
        if b.contains(13) { onReturn?(lineToCursor) }
        send(b)
    }

    // MARK: Input

    private var out: [UInt8] = []

    private func send(_ b: [UInt8]) {
        guard fd >= 0 else { return }
        let waiting = !out.isEmpty
        out += b
        if !waiting, !flush() { watch(fd: fd, writing: true) { [weak self] in !(self?.flush() ?? true) } }
    }
    /// True when all of it is written.
    private func flush() -> Bool {
        while !out.isEmpty {
            guard fd >= 0 else { out = []; return true }
            let n = write(fd, out, out.count)
            if n < 0 {
                if errno == EAGAIN || errno == EINTR { return false }
                out = []
                return true
            }
            out.removeFirst(n)
        }
        return true
    }

    func sendAlone(_ b: [UInt8]) { send(b) }
    func sendAlone(_ s: String) { send(Array(s.utf8)) }

    func paste(_ s: String) {
        if onPaste?(s) == true { return }
        alone = true
        tg_terminal_paste(vte, s)
        alone = false
    }
    func pasteFromClipboard() { pasted { [weak self] s in if let s, !s.isEmpty { self?.paste(s) } } }

    /// The selected text, or nil for none.
    var selection: String? {
        guard let p = tg_terminal_selected(vte) else { return nil }
        defer { g_free(p) }
        let s = String(cString: p)
        return s.isEmpty ? nil : ServerSays.copied(s)
    }
    func copySelection() -> Bool {
        guard let s = selection else { return false }
        copy(s)
        return true
    }

    func focus() { gtk_widget_grab_focus(vte) }

    // MARK: Size and look

    private var size = (columns: 0, rows: 0)

    /// Tells ssh the new size, and finds the commands again when lines were
    /// broken elsewhere.
    func fit() {
        let c = tg_terminal_columns(vte), r = tg_terminal_rows(vte)
        refresh()
        guard c != size.columns || r != size.rows, c > 1, r > 1 else { return }
        let wider = c != size.columns
        size = (c, r)
        if fd >= 0 { tg_resize(fd, Int32(c), Int32(r)) }
        if wider, heard { findAgain() }
    }

    func style(_ t: TerminalTheme, font: String, size: Double, controlH: Bool) {
        theme = t
        var fg = rgba(t.foreground), bg = rgba(t.background), cur = rgba(t.cursor)
        let ansi = t.ansi.map(rgba)
        tg_terminal_colors(vte, &fg, &bg, &cur, ansi)
        // Points on a desktop are 4/3 of a pixel: the sizes here are the
        // window's own, as all its text is.
        tg_terminal_font(vte, font.isEmpty ? "JetBrains Mono, Adwaita Mono, Ubuntu Mono, monospace" : font, size)
        sendsControlH = controlH
        tg_terminal_backspace(vte, controlH ? 1 : 0)
        gtk_widget_queue_draw(root)
        gtk_widget_queue_draw(gtk_widget_get_first_child(root))
        onMain { [weak self] in self?.fit() }
    }

    // MARK: Text

    private func rows(_ a: Int, _ b: Int) -> String {
        guard b >= a, let p = tg_terminal_range(vte, a, 0, b, tg_terminal_columns(vte)) else { return "" }
        defer { g_free(p) }
        return String(cString: p)
    }
    private func row(_ r: Int) -> String {
        let s = rows(r, r)
        return s.hasSuffix("\n") ? String(s.dropLast()) : s
    }
    private var range: (low: Int, high: Int) {
        let a = tg_terminal_adjustment(vte)!
        return (Int(gtk_adjustment_get_lower(a)), Int(gtk_adjustment_get_upper(a)))
    }
    private var topRow: Double { gtk_adjustment_get_value(tg_terminal_adjustment(vte)) }

    /// The session's last lines, for an AI that may read them. "" while a
    /// program such as vim fills the window.
    var recentText: String {
        guard !stream.alternate else { return "" }
        // The scroll range can be a row behind the cursor.
        var c = 0, r = 0
        tg_terminal_cursor(vte, &c, &r)
        return ServerSays.copied(rows(max(range.low, range.high - 800), max(range.high, r)))
    }

    /// The end of what `recentText` has, for the last command.
    var lastRows: String { stream.alternate ? "" : ServerSays.copied(rows(max(range.low, range.high - 200), range.high)) }
    var isFull: Bool { stream.alternate }

    /// The text from the start of the line to the cursor.
    var lineToCursor: String {
        var c = 0, r = 0
        tg_terminal_cursor(vte, &c, &r)
        guard let p = tg_terminal_range(vte, max(range.low, r - 3), 0, r, c) else { return "" }
        defer { g_free(p) }
        return String(String(cString: p).split(separator: "\n", omittingEmptySubsequences: false).last ?? "")
    }

    // MARK: Find

    private var found = (query: "", count: 0, at: 0)

    /// "3 of 12"; nil for nothing typed.
    func find(_ q: String, up: Bool = true) -> String? {
        guard !q.isEmpty else { stopFinding(); return nil }
        if q != found.query {
            tg_terminal_unselect(vte)
            _ = tg_terminal_search(vte, NSRegularExpression.escapedPattern(for: q))
            let all = rows(range.low, range.high)
            var n = 0, from = all.startIndex
            while let r = all.range(of: q, options: .caseInsensitive, range: from..<all.endIndex) { n += 1; from = r.upperBound }
            found = (q, n, 0)
            let a = tg_terminal_adjustment(vte)!
            gtk_adjustment_set_value(a, gtk_adjustment_get_upper(a))
            guard n > 0 else { return "Not found" }
            guard tg_terminal_find(vte, 1) != 0 else { return "Not found" }
            found.at = n
        } else {
            guard found.count > 0, tg_terminal_find(vte, up ? 1 : 0) != 0 else { return "Not found" }
            found.at += up ? -1 : 1
            if found.at < 1 { found.at = found.count }
            if found.at > found.count { found.at = 1 }
        }
        return "\(found.at) of \(found.count)"
    }
    func stopFinding() {
        found = ("", 0, 0)
        _ = tg_terminal_search(vte, nil)
        tg_terminal_unselect(vte)
    }

    // MARK: The commands
    //
    // Anything on the server can write these marks. So a mark only says
    // where to look, and a command is shown only while the line it was
    // marked on still says the same: no frame is better than a wrong one.

    /// A prompt's line, and how it began when its command started.
    final class Line: Equatable {
        var row: Int
        var text = ""
        /// Where what was typed begins.
        var typed: (row: Int, column: Int)?
        init(_ r: Int) { row = r }
        static func == (a: Line, b: Line) -> Bool { a === b }
    }
    private var log = CommandLog<Line>()
    private(set) var heard = false
    private(set) var stopped = false
    private(set) var framed: Int?
    private var typedFrom: (row: Int, column: Int)?
    var onHeard: (() -> Void)?

    func stopMarks() {
        stopped = true
        log.clear()
        due = []
        framed = nil
        heard = false
        setMargins()
        refresh()
    }

    private func mark(_ s: SessionSignal, row r: Int, at now: Date) {
        guard !stopped else { return }
        switch s {
        case .attention: return
        case .prompt:
            log.take(s, line: Line(r), at: now)
            if !heard { heard = true; setMargins(); onHeard?() }
        case .started:
            guard let p = log.commands.last?.prompt else { return }
            p.text = row(p.row)
            p.typed = typedFrom.flatMap { $0.row >= p.row && $0.row <= r ? $0 : nil }
            typedFrom = nil
            if framed != nil { framed = nil }
            log.take(s, line: Line(r), at: now)
        case .ended: log.take(s, line: Line(r), at: now)
        }
        refresh()
    }

    private func isThere(_ l: Line) -> Bool { !l.text.isEmpty && l.row >= range.low && row(l.row) == l.text }

    /// The commands that ran and whose line is still there, top to bottom.
    private var there: [CommandLog<Line>.Command] { log.ran.filter { isThere($0.prompt) } }

    /// The last row that belongs to `c`.
    private func lastRow(_ c: CommandLog<Line>.Command) -> Int {
        if let i = log.commands.firstIndex(where: { $0.id == c.id }), i + 1 < log.commands.count { return max(c.prompt.row, log.commands[i + 1].prompt.row - 1) }
        var x = 0, r = 0
        tg_terminal_cursor(vte, &x, &r)
        return max(c.prompt.row, r)
    }

    /// The width changed, so lines are on other rows: looks for each command
    /// from the last one up.
    private func findAgain() {
        let (low, high) = range, cols = tg_terminal_columns(vte)
        let all = (low..<high).map(row)
        var below = all.count
        let old = log.commands
        for (i, c) in old.enumerated().reversed() {
            let want = c.prompt.text.isEmpty ? "" : String(c.prompt.text.prefix(cols))
            if want.isEmpty {
                // The prompt that waits now is where the cursor is.
                var x = 0, r = 0
                tg_terminal_cursor(vte, &x, &r)
                if i == old.count - 1 { c.prompt.row = r; below = min(below, r - low) }
                continue
            }
            guard let at = all[..<max(0, below)].lastIndex(where: { $0.hasPrefix(want) || (!$0.isEmpty && want.hasPrefix($0) && $0.count == cols) }) else { c.prompt.text = ""; continue }
            let out = c.output.map { $0.row - c.prompt.row } ?? 1
            c.prompt.row = low + at
            c.prompt.text = all[at]
            c.prompt.typed = nil
            c.output?.row = low + at + max(1, out)
            below = at
        }
        framed = nil
        refresh()
    }

    private var drawing = false
    func refresh() {
        guard heard || stopped, !drawing else { return }
        drawing = true
        after(0.03) { [weak self] in
            guard let self else { return }
            drawing = false
            gtk_widget_queue_draw(layer)
            placeTools()
        }
    }

    private var cell: Double { Double(tg_terminal_cell_height(vte)) }
    private func y(_ r: Int) -> Double { 10 + (Double(r) - topRow) * cell }

    private func drawMarks(_ cr: OpaquePointer, _ w: Double, _ h: Double) {
        guard heard, !stream.alternate, cell > 1 else { return }
        let p = Style.shared.palette, dark = theme.isDark
        let ok = dark ? "#8ddba4" : "#1b7540", bad = dark ? "#ff9a9f" : "#b3182a"
        let bottom = topRow + h / cell
        for c in there where Double(c.prompt.row) >= topRow - 1 && Double(c.prompt.row) < bottom && c.endedAt != nil {
            let y0 = y(c.prompt.row) + cell / 2
            // A tick or a cross: told by shape, not only by colour.
            ink(cr, c.failed ? bad : ok)
            cairo_set_line_width(cr, 2)
            cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND)
            if c.failed {
                cairo_move_to(cr, 9, y0 - 4); cairo_line_to(cr, 17, y0 + 4)
                cairo_move_to(cr, 17, y0 - 4); cairo_line_to(cr, 9, y0 + 4)
            } else {
                cairo_move_to(cr, 8, y0); cairo_line_to(cr, 12, y0 + 4); cairo_line_to(cr, 19, y0 - 4)
            }
            cairo_stroke(cr)
            guard c.id != framed else { continue }
            var words = c.seconds.flatMap { $0 < 0.05 ? nil : Wording.took($0) } ?? ""
            if c.failed, let code = c.code { words = "exit \(code)" + (words.isEmpty ? "" : ", " + words) }
            // Only where the line leaves room for it.
            guard !words.isEmpty, Double(tg_terminal_columns(vte) - c.prompt.text.count) * (w - 40) / Double(max(1, tg_terminal_columns(vte))) > 110 else { continue }
            ink(cr, theme.foreground, 0.75)
            tg_draw_words(cr, layer, words, w - 18, y0)
        }
        if let id = framed, let c = there.first(where: { $0.id == id }) {
            ink(cr, p.acc)
            cairo_set_line_width(cr, 1.5)
            let a = y(c.prompt.row) - 3, b = y(lastRow(c) + 1) + 2
            tg_round_rect(cr, 3.5, a, w - 14, b - a, 8)
            cairo_stroke(cr)
        }
    }

    private func placeTools() {
        guard let id = framed, let c = there.first(where: { $0.id == id }), !stream.alternate else { return visible(tools, false) }
        let took = c.seconds.flatMap { $0 < 0.05 ? nil : Wording.took($0) }
        fill(tools, [took.map { tag($0) }, button("Copy output", .copy, small: true) { [weak self] in self?.copyOutput() },
                     button("Copy command", small: true) { [weak self] in self?.copyCommand() }])
        pad(tools, Int(max(6, y(c.prompt.row) - 3)), 18, 0, 0)
        visible(tools, true)
    }

    /// The command before (`up`) or after. Past the last one the frame goes.
    func jump(up: Bool) {
        guard heard, !stream.alternate else { return }
        let all = there
        let at = framed.flatMap { id in all.firstIndex { $0.id == id } }
        let next = at.map { up ? $0 - 1 : $0 + 1 } ?? (up ? all.count - 1 : all.count)
        guard next >= 0 else { return }
        let a = tg_terminal_adjustment(vte)!
        guard all.indices.contains(next) else {
            framed = nil
            gtk_adjustment_set_value(a, gtk_adjustment_get_upper(a))
            return refresh()
        }
        let c = all[next], r = Double(c.prompt.row), page = gtk_adjustment_get_page_size(a)
        framed = c.id
        if r < topRow || min(Double(lastRow(c)), r + page / 2) >= topRow + page { gtk_adjustment_set_value(a, max(gtk_adjustment_get_lower(a), r - 2)) }
        refresh()
    }

    func copyOutput() {
        guard let id = framed, let c = there.first(where: { $0.id == id }) else { return MainWindow.shared.toast("Go to a command first, with Ctrl Shift ↑") }
        let from = c.output?.row ?? c.prompt.row + 1, to = lastRow(c)
        let s = from <= to ? ServerSays.copied(rows(from, to)) : ""
        guard !s.isEmpty else { return MainWindow.shared.toast("That command printed nothing") }
        copy(s, toast: "Copied the output")
    }
    func copyCommand() {
        guard let id = framed, let c = there.first(where: { $0.id == id }), let at = c.prompt.typed, let out = c.output,
              let p = tg_terminal_range(vte, at.row, at.column, max(at.row, out.row - 1), tg_terminal_columns(vte)) else { return MainWindow.shared.toast("Can't tell what was typed there") }
        defer { g_free(p) }
        let s = ServerSays.copiedCommand(String(cString: p))
        guard !s.isEmpty else { return MainWindow.shared.toast("Can't tell what was typed there") }
        copy(s, toast: "Copied the command")
    }
}
