import CTunnelsGTK
import Foundation
import TunnelsCore

// A thin layer over GTK: every widget is a `W`, made by a function that
// takes what it shows. Everything here runs on the main thread.

typealias W = UnsafeMutablePointer<GtkWidget>

// MARK: The main thread

private final class Call {
    let run: () -> Bool
    init(_ f: @escaping () -> Bool) { run = f }
}

private let runCall: @convention(c) (gpointer?) -> gboolean = { p in
    Unmanaged<Call>.fromOpaque(p!).takeUnretainedValue().run() ? 1 : 0
}
private let dropCall: @convention(c) (gpointer?) -> Void = { p in Unmanaged<Call>.fromOpaque(p!).release() }

/// Runs `f` on the main thread, soon. Safe from any thread.
func onMain(_ f: @escaping () -> Void) {
    tg_idle(runCall, Unmanaged.passRetained(Call { f(); return false }).toOpaque(), dropCall)
}

func after(_ seconds: Double, _ f: @escaping () -> Void) {
    _ = tg_timeout(guint(seconds * 1000), runCall, Unmanaged.passRetained(Call { f(); return false }).toOpaque(), dropCall)
}

/// Runs `f` every so often, until it returns false.
func every(_ seconds: Double, _ f: @escaping () -> Bool) {
    _ = tg_timeout(guint(seconds * 1000), runCall, Unmanaged.passRetained(Call(f)).toOpaque(), dropCall)
}

/// Work that may take a while, then its result on the main thread.
func background<T>(_ work: @escaping () -> T, then: @escaping (T) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
        let r = work()
        onMain { then(r) }
    }
}

// MARK: Signals

/// What GTK calls back into. Each kind of signal has its own shape.
private final class Hook {
    var plain: () -> Void = {}
    var pointer: (UnsafeMutableRawPointer?) -> Void = { _ in }
    var asks: () -> Bool = { false }
    var key: (UInt32, UInt32) -> Bool = { _, _ in false }
    var press: (Int32, Double, Double) -> Void = { _, _, _ in }
    var at: (Double, Double) -> Void = { _, _ in }
    var bytes: ([UInt8]) -> Void = { _ in }
    var drop: (String, Double, Double) -> Bool = { _, _, _ in false }
    var files: ([URL], Double, Double) -> Bool = { _, _, _ in false }
    var over: (Int, Double, Double) -> Bool = { _, _, _ in false }
}

private func hook(_ p: gpointer?) -> Hook { Unmanaged<Hook>.fromOpaque(p!).takeUnretainedValue() }
private let dropHook: @convention(c) (gpointer?, UnsafeMutablePointer<GClosure>?) -> Void = { p, _ in Unmanaged<Hook>.fromOpaque(p!).release() }

private func connect(_ o: UnsafeMutableRawPointer, _ signal: String, _ cb: GCallback, _ set: (Hook) -> Void) {
    let h = Hook()
    set(h)
    tg_connect(o, signal, cb, Unmanaged.passRetained(h).toOpaque(), dropHook)
}

/// "clicked", "changed", "activate": a signal that only says it happened.
func on(_ w: UnsafeMutableRawPointer, _ signal: String, _ f: @escaping () -> Void) {
    let cb: @convention(c) (gpointer?, gpointer?) -> Void = { _, d in hook(d).plain() }
    connect(w, signal, unsafeBitCast(cb, to: GCallback.self)) { $0.plain = f }
}

/// "notify::…" and others with one argument that isn't needed.
func onNotify(_ w: UnsafeMutableRawPointer, _ signal: String, _ f: @escaping () -> Void) {
    let cb: @convention(c) (gpointer?, gpointer?, gpointer?) -> Void = { _, _, d in hook(d).plain() }
    connect(w, signal, unsafeBitCast(cb, to: GCallback.self)) { $0.plain = f }
}

/// "close-request": true keeps the window.
func onAsk(_ w: UnsafeMutableRawPointer, _ signal: String, _ f: @escaping () -> Bool) {
    let cb: @convention(c) (gpointer?, gpointer?) -> gboolean = { _, d in hook(d).asks() ? 1 : 0 }
    connect(w, signal, unsafeBitCast(cb, to: GCallback.self)) { $0.asks = f }
}

/// Keys pressed in `w`: true when it was used. `first`: before the widget
/// that has the keyboard sees it.
func onKey(_ w: W, first: Bool = false, _ f: @escaping (_ key: UInt32, _ mods: Mods) -> Bool) {
    let cb: @convention(c) (gpointer?, guint, guint, GdkModifierType, gpointer?) -> gboolean = { _, k, _, m, d in hook(d).key(k, m.rawValue) ? 1 : 0 }
    connect(tg_keys(w, first ? 1 : 0), "key-pressed", unsafeBitCast(cb, to: GCallback.self)) { $0.key = { f($0, Mods(raw: $1)) } }
}

func onPress(_ w: W, button: UInt32 = 1, first: Bool = false, _ f: @escaping (_ count: Int, _ x: Double, _ y: Double) -> Void) {
    let cb: @convention(c) (gpointer?, gint, Double, Double, gpointer?) -> Void = { _, n, x, y, d in hook(d).press(n, x, y) }
    connect(tg_click(w, button, first ? 1 : 0), "pressed", unsafeBitCast(cb, to: GCallback.self)) { $0.press = { f(Int($0), $1, $2) } }
}

/// A gesture's signal, when only that it happened matters.
func on2(_ g: UnsafeMutableRawPointer, _ signal: String, _ f: @escaping () -> Void) {
    let cb: @convention(c) (gpointer?, gint, Double, Double, gpointer?) -> Void = { _, _, _, _, d in hook(d).plain() }
    connect(g, signal, unsafeBitCast(cb, to: GCallback.self)) { $0.plain = f }
}

/// A click with the modifier keys held at the time.
func onRelease(_ w: W, first: Bool = false, _ f: @escaping (_ x: Double, _ y: Double, _ mods: Mods) -> Void) {
    let g = tg_click(w, 1, first ? 1 : 0)!
    let cb: @convention(c) (gpointer?, gint, Double, Double, gpointer?) -> Void = { _, n, x, y, d in hook(d).press(n, x, y) }
    connect(g, "released", unsafeBitCast(cb, to: GCallback.self)) { $0.press = { f($1, $2, Mods(raw: tg_event_state(g))) } }
}

func onFocus(_ w: W, _ f: @escaping () -> Void) { on(tg_focus(w), "enter", f) }

func onDrag(_ w: W, begin: @escaping () -> Void, move: @escaping (Double, Double) -> Void) {
    let g = tg_drag_gesture(w)!
    let cb: @convention(c) (gpointer?, Double, Double, gpointer?) -> Void = { _, x, y, d in hook(d).at(x, y) }
    connect(g, "drag-begin", unsafeBitCast(cb, to: GCallback.self)) { $0.at = { _, _ in begin() } }
    connect(g, "drag-update", unsafeBitCast(cb, to: GCallback.self)) { $0.at = move }
}

/// Text dropped on `w`, and where.
func onDrop(_ w: W, _ f: @escaping (String, Double, Double) -> Bool, over: @escaping (Double, Double) -> Void, left: @escaping () -> Void) {
    let t = tg_drop_text(w)!
    let drop: @convention(c) (gpointer?, UnsafePointer<GValue>?, Double, Double, gpointer?) -> gboolean = { _, v, x, y, d in
        guard let v, let s = tg_value_string(v) else { return 0 }
        return hook(d).drop(String(cString: s), x, y) ? 1 : 0
    }
    connect(t, "drop", unsafeBitCast(drop, to: GCallback.self)) { $0.drop = f }
    let motion: @convention(c) (gpointer?, Double, Double, gpointer?) -> GdkDragAction = { _, x, y, d in hook(d).at(x, y); return GDK_ACTION_MOVE }
    connect(t, "motion", unsafeBitCast(motion, to: GCallback.self)) { $0.at = over }
    on(t, "leave", left)
}

private func paths(_ s: UnsafeMutablePointer<CChar>?) -> [URL] {
    guard let s else { return [] }
    defer { g_free(s) }
    return urls(String(cString: s))
}
private func urls(_ s: String) -> [URL] { s.split(separator: "\u{1f}").map { URL(fileURLWithPath: String($0)) } }

/// Files dragged over `w` from another program, and dropped there.
func onDropFiles(_ w: W, _ f: @escaping ([URL], Double, Double) -> Bool, over: @escaping (_ count: Int, Double, Double) -> Bool, left: @escaping () -> Void) {
    let t = tg_drop_files(w)!
    let drop: @convention(c) (gpointer?, UnsafePointer<GValue>?, Double, Double, gpointer?) -> gboolean = { _, v, x, y, d in
        hook(d).files(paths(tg_value_paths(v)), x, y) ? 1 : 0
    }
    connect(t, "drop", unsafeBitCast(drop, to: GCallback.self)) { $0.files = f }
    let motion: @convention(c) (gpointer?, Double, Double, gpointer?) -> GdkDragAction = { t, x, y, d in
        hook(d).over(paths(tg_value_paths(tg_drop_value(t))).count, x, y) ? GDK_ACTION_COPY : GdkDragAction(rawValue: 0)
    }
    connect(t, "motion", unsafeBitCast(motion, to: GCallback.self)) { $0.over = over }
    on(t, "leave", left)
}

/// VTE's "commit": what was typed, as the bytes a program would get.
func onCommit(_ w: W, _ f: @escaping ([UInt8]) -> Void) {
    let cb: @convention(c) (gpointer?, UnsafePointer<CChar>?, guint, gpointer?) -> Void = { _, s, n, d in
        guard let s else { return }
        hook(d).bytes(s.withMemoryRebound(to: UInt8.self, capacity: Int(n)) { Array(UnsafeBufferPointer(start: $0, count: Int(n))) })
    }
    connect(w, "commit", unsafeBitCast(cb, to: GCallback.self)) { $0.bytes = f }
}

struct Mods {
    let raw: UInt32
    var shift: Bool { raw & GDK_SHIFT_MASK.rawValue != 0 }
    var ctrl: Bool { raw & GDK_CONTROL_MASK.rawValue != 0 }
    var alt: Bool { raw & GDK_ALT_MASK.rawValue != 0 }
    var none: Bool { !ctrl && !alt }
}

enum Key {
    static let escape: UInt32 = 0xff1b, enter: UInt32 = 0xff0d, keypadEnter: UInt32 = 0xff8d
    static let home: UInt32 = 0xff50, end: UInt32 = 0xff57, backspace: UInt32 = 0xff08, f2: UInt32 = 0xffbf, f5: UInt32 = 0xffc2
    static let up: UInt32 = 0xff52, down: UInt32 = 0xff54, delete: UInt32 = 0xffff, left: UInt32 = 0xff51, right: UInt32 = 0xff53
    static func isEnter(_ k: UInt32) -> Bool { k == enter || k == keypadEnter }
    /// The letter, whether or not Shift is held.
    static func letter(_ k: UInt32) -> Character? {
        (0x20...0x7e).contains(k) ? Character(UnicodeScalar(UInt8(k))).lowercased().first : nil
    }
}

// MARK: Layout

func css(_ w: W, _ classes: String...) { for c in classes.flatMap({ $0.split(separator: " ") }) { gtk_widget_add_css_class(w, String(c)) } }
func css(_ w: W, _ c: String, _ yes: Bool) { if yes { gtk_widget_add_css_class(w, c) } else { gtk_widget_remove_css_class(w, c) } }

private func box(_ o: GtkOrientation, _ gap: Int, _ kids: [W?]) -> W {
    let b = gtk_box_new(o, gint(gap))!
    for k in kids { if let k { tg_append(b, k) } }
    return b
}
func hbox(_ gap: Int = 8, _ kids: W?...) -> W { box(GTK_ORIENTATION_HORIZONTAL, gap, kids) }
func vbox(_ gap: Int = 8, _ kids: W?...) -> W { box(GTK_ORIENTATION_VERTICAL, gap, kids) }
func vbox(_ gap: Int, list: [W?]) -> W { box(GTK_ORIENTATION_VERTICAL, gap, list) }
func hbox(_ gap: Int, list: [W?]) -> W { box(GTK_ORIENTATION_HORIZONTAL, gap, list) }

func fill(_ box: W, _ kids: [W?]) {
    tg_clear(box)
    for k in kids { if let k { tg_append(box, k) } }
}

@discardableResult func css(_ classes: String, _ w: W) -> W { css(w, classes); return w }
@discardableResult func wide(_ w: W) -> W { gtk_widget_set_hexpand(w, 1); return w }
@discardableResult func tall(_ w: W) -> W { gtk_widget_set_vexpand(w, 1); return w }
@discardableResult func middle(_ w: W) -> W { gtk_widget_set_valign(w, GTK_ALIGN_CENTER); return w }
@discardableResult func top(_ w: W) -> W { gtk_widget_set_valign(w, GTK_ALIGN_START); return w }
@discardableResult func bottom(_ w: W) -> W { gtk_widget_set_valign(w, GTK_ALIGN_END); return w }
@discardableResult func start(_ w: W) -> W { gtk_widget_set_halign(w, GTK_ALIGN_START); return w }
@discardableResult func end(_ w: W) -> W { gtk_widget_set_halign(w, GTK_ALIGN_END); return w }
@discardableResult func center(_ w: W) -> W { gtk_widget_set_halign(w, GTK_ALIGN_CENTER); return w }
@discardableResult func size(_ w: W, _ width: Int = -1, _ height: Int = -1) -> W {
    // Something inside that takes all the room there is does not widen it.
    if width > 0 { gtk_widget_set_hexpand(w, 0) }
    gtk_widget_set_size_request(w, gint(width), gint(height))
    return w
}
@discardableResult func help(_ w: W, _ s: String) -> W { gtk_widget_set_tooltip_text(w, s); return w }
@discardableResult func named(_ w: W, _ s: String) -> W { tg_name(w, s); return w }
func enabled(_ w: W, _ yes: Bool) { gtk_widget_set_sensitive(w, yes ? 1 : 0) }
func gtkVisible(_ w: W) -> Bool { gtk_widget_get_visible(w) != 0 }
func visible(_ w: W, _ yes: Bool) { gtk_widget_set_visible(w, yes ? 1 : 0) }
@discardableResult func pad(_ w: W, _ t: Int, _ r: Int, _ b: Int, _ l: Int) -> W {
    gtk_widget_set_margin_top(w, gint(t)); gtk_widget_set_margin_end(w, gint(r))
    gtk_widget_set_margin_bottom(w, gint(b)); gtk_widget_set_margin_start(w, gint(l))
    return w
}
func spacer() -> W { let b = gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!; gtk_widget_set_hexpand(b, 1); return b }
func vspacer() -> W { let b = gtk_box_new(GTK_ORIENTATION_VERTICAL, 0)!; gtk_widget_set_vexpand(b, 1); return b }
func rule() -> W { css("rule", size(gtk_box_new(GTK_ORIENTATION_HORIZONTAL, 0)!, -1, 1)) }
func scroll(_ w: W, across: Bool = false) -> W { tall(tg_scroll(w, across ? 1 : 0)) }

// MARK: Words

/// One line, cut with "…" when there is no room. Text from a server or a
/// file is plain text here: never markup.
func text(_ s: String, _ classes: String = "", middle cutMiddle: Bool = false) -> W {
    let l = tg_label(s)!
    tg_label_ellipsis(l, cutMiddle ? 1 : 0)
    css(l, classes)
    return l
}
/// As many lines as it needs.
func para(_ s: String, _ classes: String = "", chars: Int = 0, selectable: Bool = false) -> W {
    let l = tg_label(s)!
    tg_label_wrap(l, gint(chars))
    css(l, classes)
    if selectable { tg_label_selectable(l) }
    return l
}
func setText(_ l: W, _ s: String) { tg_label_set(l, s) }
/// A heading over a card, with something at its end.
func heading(_ s: String, _ right: W? = nil) -> W { css("head", hbox(8, wide(text(s, "b")), right)) }

// MARK: Buttons

enum Look: String { case soft, primary, danger, flat, link }

func button(_ label: String = "", _ icon: Glyph? = nil, _ look: Look = .soft, small: Bool = false, _ action: @escaping () -> Void) -> W {
    let inner = hbox(7, icon.map { drawn($0, small ? 14 : 16) }, label.isEmpty ? nil : tg_label(label))
    gtk_widget_set_halign(inner, GTK_ALIGN_CENTER)
    let b = tg_button(inner)!
    css(b, "tb", look.rawValue)
    if label.isEmpty { css(b, "icon") } else { named(b, label) }
    if small { css(b, "small") }
    middle(b)
    on(b, "clicked", action)
    return b
}
func iconButton(_ icon: Glyph, _ name: String, _ look: Look = .flat, small: Bool = false, _ action: @escaping () -> Void) -> W {
    help(named(button("", icon, look, small: small, action), name), name)
}

/// On: Tunnels does it. The change is told once, not when it is set here.
func toggle(_ isOn: Bool, _ name: String, _ change: @escaping (Bool) -> Void) -> W {
    let s = tg_switch(isOn ? 1 : 0)!
    named(s, name)
    onNotify(s, "notify::active") { change(tg_switch_on(s) != 0) }
    return s
}

/// A few choices side by side.
func segments(_ names: [String], at: Int, _ pick: @escaping (Int) -> Void) -> W {
    let b = css("seg", hbox(2))
    start(b); middle(b)
    var all: [W] = []
    for (i, n) in names.enumerated() {
        let x = tg_button(tg_label(n))!
        named(x, n)
        css(x, "segb"); css(x, "on", i == at)
        all.append(x)
        tg_append(b, x)
        on(x, "clicked") {
            for (j, y) in all.enumerated() { css(y, "on", j == i) }
            pick(i)
        }
    }
    return b
}

func choice(_ names: [String], at: Int, search: Bool = false, _ pick: @escaping (Int) -> Void) -> W {
    var c: [UnsafePointer<CChar>?] = names.map { UnsafePointer(strdup($0)) } + [nil]
    let d = tg_dropdown(&c, guint(max(0, at)))!
    c.forEach { free(UnsafeMutableRawPointer(mutating: $0)) }
    if search { tg_dropdown_search(d) }
    middle(d)
    onNotify(d, "notify::selected") { pick(Int(tg_dropdown_at(d))) }
    return d
}

func checkbox(_ label: String?, _ on0: Bool, _ change: @escaping (Bool) -> Void) -> W {
    let c = tg_check(label, on0 ? 1 : 0)!
    on(c, "toggled") { change(tg_check_on(c) != 0) }
    return c
}

// MARK: Fields

func entry(_ s: String, hint: String = "", mono: Bool = false, _ change: @escaping (String) -> Void = { _ in }) -> W {
    let e = wide(tg_entry(s, hint)!)
    css(e, "field"); if mono { css(e, "mono") }
    on(e, "changed") { change(value(e)) }
    return e
}
func value(_ e: W) -> String { String(cString: tg_text(e)) }

/// "Name  [      ]", with something after it.
func field(_ label: String, _ control: W, _ more: W?...) -> W {
    let l = size(text(label, "dim"), 104)
    named(control, label)
    let r = hbox(12, l, control)
    for m in more { if let m { tg_append(r, m) } }
    return r
}

// MARK: Cards

/// Rows in one white card, with a line between them.
func card(_ rows: [W], gaps: Bool = true) -> W {
    let c = css("card", vbox(0))
    gtk_widget_set_overflow(c, GTK_OVERFLOW_HIDDEN)
    for (i, r) in rows.enumerated() {
        if i > 0 && gaps { tg_append(c, rule()) }
        tg_append(c, r)
    }
    return c
}

/// A row of a card: a title, a line under it, and a control at the end.
func line(_ title: String, _ sub: String = "", left: W? = nil, _ right: W?...) -> W {
    let r = css("row", hbox(12, left, middle(wide(vbox(2, text(title, "sb"), sub.isEmpty ? nil : para(sub, "dim"))))))
    for x in right { if let x { tg_append(r, x) } }
    return r
}

/// Something in a list that can be pressed as a whole.
func pressable(_ child: W, _ classes: String = "", name: String, _ f: @escaping () -> Void) -> W {
    let b = tg_button(child)!
    css(b, "plain"); css(b, classes)
    named(b, name)
    // After the click is over: the page may be built again by it.
    on(b, "clicked") { onMain(f) }
    return b
}

enum Tone: String { case info, warn, bad, ok
    var glyph: Glyph { self == .info ? .info : self == .ok ? .check : .alert }
}
func note(_ s: String, _ tone: Tone = .info, _ more: W?...) -> W {
    let r = css("note \(tone.rawValue)", hbox(10, middle(css("mark", drawn(tone.glyph, 17))), middle(wide(para(s, selectable: true)))))
    for m in more { if let m { tg_append(r, m) } }
    return r
}

func tag(_ s: String, on: Bool = false) -> W { let t = middle(css("tag", tg_label(s))); css(t, "on", on); return t }
func keycap(_ s: String) -> W { middle(css("cap", tg_label(s))) }

func badge(_ g: Glyph, _ tone: String, _ s: Int = 32) -> W {
    let b = css("badge \(tone)", size(hbox(0), s, s))
    let i = drawn(g, s / 2, weight: 2.4)
    gtk_widget_set_hexpand(i, 1)
    gtk_widget_set_halign(i, GTK_ALIGN_CENTER)
    tg_append(b, i)
    return middle(b)
}
func dot(_ tone: String) -> W { middle(css("dot \(tone)", size(hbox(0), 8, 8))) }

/// "Server   db.example.com", as rows.
func fact(_ k: String, _ v: String, _ more: W? = nil, tone: String = "") -> W {
    hbox(8, (more == nil ? top : middle)(size(text(k, "dim s"), 92)), wide(para(v, "s \(tone)", selectable: true)), more)
}

// MARK: Menus

enum MenuItem {
    case item(String, hint: String = "", danger: Bool = false, enabled: Bool = true, () -> Void)
    case check(String, Bool, () -> Void)
    case sub(String, [MenuItem])
    case line
}

/// A menu at a point of `w`, or under it.
func openMenu(_ w: W, _ items: [MenuItem], at p: (Double, Double)? = nil, right: Bool = false) {
    let list = css("menu", vbox(0))
    let pop = tg_popover(w, tg_scroll(list, 0))!
    tg_scroll_natural(gtk_widget_get_first_child(gtk_widget_get_first_child(pop)), 560)
    css(pop, "menupop")
    func close() { tg_popover_close(pop) }
    for i in items {
        switch i {
        case .line: tg_append(list, rule())
        case .item(let s, let hint, let danger, let ok, let f):
            let b = pressable(hbox(16, wide(tg_label(s)), hint.isEmpty ? nil : css("dim s", tg_label(hint))), "mi" + (danger ? " red" : ""), name: s) { close(); f() }
            enabled(b, ok)
            tg_append(list, b)
        case .check(let s, let yes, let f):
            tg_append(list, pressable(hbox(16, wide(tg_label(s)), yes ? drawn(.check, 15) : nil), "mi", name: s) { close(); f() })
        case .sub(let s, let more):
            let b = pressable(hbox(16, wide(tg_label(s)), drawn(.right, 14)), "mi", name: s) {}
            on(b, "clicked") { openMenu(b, more, right: true) }
            tg_append(list, b)
        }
    }
    if let p { tg_popover_at(pop, p.0, p.1) } else if right { tg_popover_right(pop) } else { tg_popover_below(pop) }
    on(pop, "closed") { onMain { gtk_widget_unparent(pop) } }
    tg_popover_open(pop)
}

func menuButton(_ icon: Glyph, _ name: String, _ look: Look = .flat, _ items: @escaping () -> [MenuItem]) -> W {
    var b: W!
    b = iconButton(icon, name, look) { openMenu(b, items()) }
    return b
}

// MARK: Clipboard, links, files

func copy(_ s: String, toast: String? = nil) {
    tg_copy(s)
    MainWindow.shared.toast(toast ?? "Copied")
}
func openLink(_ url: String) { tg_launch(MainWindow.shared.window, url) }

private final class TextCall {
    let f: (String?) -> Void
    init(_ f: @escaping (String?) -> Void) { self.f = f }
}
private let textCall: TGText = { s, p in Unmanaged<TextCall>.fromOpaque(p!).takeRetainedValue().f(s.map { String(cString: $0) }) }

func pasted(primary: Bool = false, _ f: @escaping (String?) -> Void) {
    tg_paste(primary ? 1 : 0, textCall, Unmanaged.passRetained(TextCall(f)).toOpaque())
}
func pickFile(_ win: W, _ title: String, name: String? = nil, folder: String? = nil, save: Bool = false, _ f: @escaping (String) -> Void) {
    tg_file(win, title, name, folder, save ? 1 : 0, textCall, Unmanaged.passRetained(TextCall { if let p = $0 { f(p) } }).toOpaque())
}

/// Several files, or folders.
func pickFiles(_ win: W, _ title: String, _ yes: String, folders: Bool = false, _ f: @escaping ([URL]) -> Void) {
    tg_files(win, title, yes, folders ? 1 : 0, textCall, Unmanaged.passRetained(TextCall { if let s = $0 { f(urls(s)) } }).toOpaque())
}

// MARK: Files and programs

private final class FDCall { let f: () -> Bool; init(_ f: @escaping () -> Bool) { self.f = f } }
/// Until `f` returns false.
func watch(fd: Int32, writing: Bool = false, _ f: @escaping () -> Bool) {
    let cb: GUnixFDSourceFunc = { _, _, d in Unmanaged<FDCall>.fromOpaque(d!).takeUnretainedValue().f() ? 1 : 0 }
    _ = tg_watch_fd(fd, writing ? 1 : 0, cb, Unmanaged.passRetained(FDCall(f)).toOpaque()) { Unmanaged<FDCall>.fromOpaque($0!).release() }
}
private final class ChildCall { let f: (Int32) -> Void; init(_ f: @escaping (Int32) -> Void) { self.f = f } }
func watchChild(_ pid: pid_t, _ f: @escaping (Int32) -> Void) {
    tg_watch_child(pid, { _, s, d in Unmanaged<ChildCall>.fromOpaque(d!).takeUnretainedValue().f(s) }, Unmanaged.passRetained(ChildCall(f)).toOpaque()) { Unmanaged<ChildCall>.fromOpaque($0!).release() }
}

// MARK: Drawing

private final class Drawing {
    let f: (OpaquePointer, Double, Double, W) -> Void
    init(_ f: @escaping (OpaquePointer, Double, Double, W) -> Void) { self.f = f }
}
func canvas(_ w: Int, _ h: Int, _ f: @escaping (_ cr: OpaquePointer, _ width: Double, _ height: Double, _ widget: W) -> Void) -> W {
    let a = gtk_drawing_area_new()!
    tg_draw_size(a, gint(w), gint(h))
    let cb: GtkDrawingAreaDrawFunc = { area, cr, w, h, d in
        guard let area, let cr, let d else { return }
        let widget = UnsafeMutableRawPointer(area).assumingMemoryBound(to: GtkWidget.self)
        Unmanaged<Drawing>.fromOpaque(d).takeUnretainedValue().f(cr, Double(w), Double(h), widget)
    }
    tg_draw(a, cb, Unmanaged.passRetained(Drawing(f)).toOpaque()) { Unmanaged<Drawing>.fromOpaque($0!).release() }
    return a
}
func ink(_ cr: OpaquePointer, _ hex: String, _ alpha: Double = 1) {
    let c = TerminalTheme.rgb(hex) ?? (0, 0, 0)
    cairo_set_source_rgba(cr, Double(c.r) / 255, Double(c.g) / 255, Double(c.b) / 255, alpha)
}
func rgba(_ hex: String) -> GdkRGBA {
    let c = TerminalTheme.rgb(hex) ?? (0, 0, 0)
    return GdkRGBA(red: Float(c.r) / 255, green: Float(c.g) / 255, blue: Float(c.b) / 255, alpha: 1)
}
