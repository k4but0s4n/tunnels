import CTunnelsGTK
import Foundation
import TunnelsCore

/// The window's colours, from the approved mockup: light, dark, or an
/// Omarchy theme's own.
struct Palette: Equatable {
    var bg, side, card, ink, dim, line, acc, onacc, sel, ok, okbg, warn, warnbg, bad, badbg, btn, off: String

    static let light = Palette(bg: "#fafafa", side: "#ebebed", card: "#ffffff", ink: "#1e1e22", dim: "#5c5c64", line: "#dcdce0", acc: "#1a65c9",
                               onacc: "#ffffff", sel: "#d9e6f8", ok: "#1b7540", okbg: "#dcf1e3", warn: "#8a5300", warnbg: "#fbeccb",
                               bad: "#b3182a", badbg: "#fbdfe1", btn: "#e4e4e8", off: "#b9b9c0")
    static let dark = Palette(bg: "#222226", side: "#2e2e32", card: "#36363a", ink: "#f6f6f7", dim: "#b4b4bc", line: "#47474d", acc: "#78aeed",
                              onacc: "#10233b", sel: "#34465e", ok: "#8ddba4", okbg: "#24452f", warn: "#f5c86a", warnbg: "#4b3c18",
                              bad: "#ff9a9f", badbg: "#55272b", btn: "#48484e", off: "#6b6b73")

    /// From an Omarchy theme's background, text, accent and terminal colours.
    init(theme t: OmarchyTheme) {
        let up = t.isDark ? "#ffffff" : "#000000"
        func over(_ c: String, _ a: Double) -> String { Palette.mix(t.background, c, a) }
        /// Words stay readable on the theme's background, whatever its accent.
        func readable(_ c: String) -> String {
            var x = c, i = 0
            while TerminalTheme.contrast(x, t.background) < 4.5, i < 12 { x = Palette.mix(x, up, 0.12); i += 1 }
            return x
        }
        let acc = readable(t.accent)
        self.init(bg: t.background, side: over(up, 0.035), card: over(up, 0.06), ink: readable(t.foreground), dim: readable(Palette.mix(t.foreground, t.background, 0.28)),
                  line: over(up, 0.16), acc: acc, onacc: TerminalTheme.contrast("#101014", acc) > TerminalTheme.contrast("#ffffff", acc) ? "#101014" : "#ffffff",
                  sel: over(acc, 0.24), ok: readable(t.green), okbg: over(t.green, 0.18), warn: readable(t.yellow), warnbg: over(t.yellow, 0.18),
                  bad: readable(t.red), badbg: over(t.red, 0.2), btn: over(up, 0.13), off: over(up, 0.36))
    }

    init(bg: String, side: String, card: String, ink: String, dim: String, line: String, acc: String, onacc: String, sel: String, ok: String,
         okbg: String, warn: String, warnbg: String, bad: String, badbg: String, btn: String, off: String) {
        self.bg = bg; self.side = side; self.card = card; self.ink = ink; self.dim = dim; self.line = line; self.acc = acc; self.onacc = onacc
        self.sel = sel; self.ok = ok; self.okbg = okbg; self.warn = warn; self.warnbg = warnbg; self.bad = bad; self.badbg = badbg
        self.btn = btn; self.off = off
    }

    static func mix(_ a: String, _ b: String, _ t: Double) -> String {
        let x = TerminalTheme.rgb(a) ?? (0, 0, 0), y = TerminalTheme.rgb(b) ?? (0, 0, 0)
        func m(_ p: UInt8, _ q: UInt8) -> Int { Int((Double(p) * (1 - t) + Double(q) * t).rounded()) }
        return String(format: "#%02x%02x%02x", m(x.r, y.r), m(x.g, y.g), m(x.b, y.b))
    }
}

/// The colours of the theme Omarchy uses now.
struct OmarchyTheme: Equatable {
    var background, foreground, accent, red, green, yellow: String
    var isDark: Bool { TerminalTheme.contrast(background, "#ffffff") > TerminalTheme.contrast(background, "#000000") }

    /// Nil when this isn't Omarchy, or the theme has no colours file.
    static func current() -> OmarchyTheme? {
        LinuxWindow.omarchyColors().flatMap(parse)
    }

    /// `name = "#rrggbb"` lines. Anything else is passed over.
    static func parse(_ s: String) -> OmarchyTheme? {
        var c: [String: String] = [:]
        for l in s.split(whereSeparator: \.isNewline) {
            let p = l.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard p.count == 2 else { continue }
            let v = p[1].prefix { $0 != " " }.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            if TerminalTheme.rgb(v) != nil { c[p[0].lowercased()] = v.hasPrefix("#") ? v : "#" + v }
        }
        guard let bg = c["background"], let fg = c["foreground"] else { return nil }
        return OmarchyTheme(background: bg, foreground: fg, accent: c["accent"] ?? c["blue"] ?? c["color4"] ?? fg, red: c["red"] ?? c["color1"] ?? "#e5534b",
                            green: c["green"] ?? c["color2"] ?? "#57ab5a", yellow: c["yellow"] ?? c["color3"] ?? "#c69026")
    }
}

final class Style {
    static let shared = Style()
    private(set) var palette = Palette.light
    private(set) var isDark = false
    private var provider: gpointer?
    private var theme: OmarchyTheme?
    /// Told after the colours changed, for what is drawn by hand.
    var onChange: [() -> Void] = []

    func start() {
        apply()
        onNotify(tg_style_manager(), "notify::dark") { [self] in apply() }
        if LinuxWindow.isOmarchy() {
            Style.themeIcon()
            every(2) { [self] in
                Style.themeIcon()
                if WindowSettings.shared.omarchyColors, OmarchyTheme.current() != theme { apply() }
                return true
            }
        }
    }

    /// The window's icon as the bar draws it, in the theme's colour, whatever
    /// the window's own look is set to.
    static func themeIcon() {
        guard let color = OmarchyTheme.current()?.foreground else { return }
        let set = ProcessInfo.processInfo.environment["XDG_DATA_HOME"] ?? ""
        LinuxWindow.themeIcon(color: color, dataHome: set.isEmpty ? NSHomeDirectory() + "/.local/share" : set)
    }

    func apply() {
        let s = WindowSettings.shared
        theme = s.omarchyColors && s.look == .desktop ? OmarchyTheme.current() : nil
        if let theme {
            tg_scheme(theme.isDark ? 2 : 1)
            isDark = theme.isDark
            palette = Palette(theme: theme)
        } else {
            tg_scheme(s.look == .light ? 1 : s.look == .dark ? 2 : 0)
            isDark = tg_dark() != 0
            palette = isDark ? .dark : .light
        }
        tg_css(&provider, sheet(palette))
        onChange.forEach { $0() }
    }

    private func sheet(_ p: Palette) -> String {
        """
        window, floating-sheet > sheet, bottom-sheet > sheet, .bg { background-color: \(p.bg); color: \(p.ink); }
        window { font-size: 10.5pt; }
        label { color: inherit; }
        .dim { color: \(p.dim); } .acc { color: \(p.acc); } .ok { color: \(p.ok); } .warn { color: \(p.warn); } .bad { color: \(p.bad); }
        .s { font-size: 9.75pt; } .xs { font-size: 9pt; } .m { font-size: 12pt; } .l { font-size: 12.75pt; } .xl { font-size: 15.75pt; }
        .sb { font-weight: 600; } .b { font-weight: 700; }
        .mono { font-family: 'JetBrains Mono', 'Adwaita Mono', 'Ubuntu Mono', monospace; }
        .cable { background-color: \(p.acc); border-radius: 2px; min-height: 3px; }
        .rule { background-color: \(p.line); min-height: 1px; }
        .side { background-color: \(p.side); border-right: 1px solid \(p.line); padding: 0 10px 10px 10px; }
        .bar { min-height: 56px; padding: 0 12px 0 20px; }
        .page { padding: 4px 18px 18px 20px; }
        .head { min-height: 24px; }
        .panel { background-color: \(p.side); border-radius: 14px; padding: 16px; }
        .card { background-color: \(p.card); color: \(p.ink); border: 1px solid \(p.line); border-radius: 12px; }
        .card.ask { border-color: \(p.acc); padding: 12px 12px 12px 14px; }
        .row { padding: 10px 14px; }
        .row.tight { padding: 7px 12px; }
        .sel { background-color: \(p.sel); }
        button.tb { background: \(p.btn); background-image: none; color: \(p.ink); border: none; box-shadow: none; border-radius: 9px; min-height: 34px;
            padding: 0 13px; font-size: 10.125pt; font-weight: 600; outline-offset: 1px; }
        button.tb.small { min-height: 28px; padding: 0 10px; font-size: 9.75pt; }
        button.tb.icon { padding: 0; min-width: 34px; } button.tb.icon.small { min-width: 26px; min-height: 26px; }
        button.tb:hover { background: \(Palette.mix(p.btn, p.ink, 0.08)); } button.tb:active { background: \(Palette.mix(p.btn, p.ink, 0.16)); }
        button.tb.primary { background: \(p.acc); color: \(p.onacc); }
        button.tb.primary:hover { background: \(Palette.mix(p.acc, p.ink, 0.12)); }
        button.tb.danger { background: \(p.badbg); color: \(p.bad); } button.tb.danger:hover { background: \(Palette.mix(p.badbg, p.bad, 0.12)); }
        button.tb.flat { background: transparent; } button.tb.flat:hover { background: \(Palette.mix(p.bg, p.ink, 0.1)); }
        button.tb.link { background: transparent; color: \(p.acc); padding: 0 2px; min-height: 24px; } button.tb.link:hover { text-decoration: underline; }
        button:focus-visible, entry:focus-within, .plain:focus-visible, dropdown > button:focus-visible { outline: 2px solid \(p.acc); outline-offset: 1px; }
        button:disabled { opacity: 0.5; }
        button.plain { background: transparent; background-image: none; border: none; box-shadow: none; padding: 0; font-weight: 400; color: \(p.ink); border-radius: 0; min-height: 0; min-width: 0; }
        button.plain.row { padding: 10px 14px; } button.plain.row:hover { background: \(Palette.mix(p.card, p.ink, 0.04)); }
        button.plain.sel, button.plain.sel:hover { background: \(p.sel); }
        button.nav { min-height: 36px; padding: 0 11px; border-radius: 9px; font-weight: 500; } button.nav:hover { background: \(Palette.mix(p.side, p.ink, 0.06)); }
        button.nav.sel { background: \(p.sel); font-weight: 600; }
        button.ses { padding: 6px 10px; } button.ses:hover { background: \(Palette.mix(p.card, p.ink, 0.05)); }
        .group { padding: 12px 11px 4px 11px; font-size: 9.375pt; font-weight: 600; color: \(p.dim); }
        .find { background: \(p.btn); color: \(p.dim); border-radius: 9px; min-height: 34px; padding: 0 10px; font-size: 10.125pt; }
        switch { background: \(p.off); border: none; border-radius: 13px; min-width: 44px; min-height: 26px; padding: 0; } switch:checked { background: \(p.acc); }
        switch > slider { background: #ffffff; border-radius: 10px; min-width: 20px; min-height: 20px; margin: 3px; box-shadow: none; }
        switch image { color: transparent; min-width: 0; min-height: 0; }
        .sesrow { min-height: 50px; } button.tb.shut { color: \(p.bad); } button.tb.shut:hover { background: \(p.badbg); }
        entry.field, textview.field { background: \(p.card); color: \(p.ink); border: 1px solid \(p.line); border-radius: 9px; min-height: 34px; padding: 0 11px; box-shadow: none; outline: none; }
        entry.field.big { min-height: 38px; border: 2px solid \(p.acc); border-radius: 11px; }
        entry.wrong { border-color: \(p.bad); }
        entry placeholder { color: \(p.dim); }
        textview.field { padding: 9px 11px; } textview.field text, textview.log text { background: transparent; color: inherit; }
        textview.log { background: #1d1d20; color: #f1f1f3; border-radius: 10px; padding: 11px; font-size: 9.375pt; }
        dropdown > button { background: \(p.btn); background-image: none; color: \(p.ink); border: none; border-radius: 9px; min-height: 34px; padding: 0 12px; font-size: 10.125pt; font-weight: 600; box-shadow: none; }
        check { background: \(p.card); border: 1px solid \(p.off); color: \(p.onacc); min-width: 16px; min-height: 16px; border-radius: 5px; } check:checked { background: \(p.acc); border-color: \(p.acc); }
        .seg { background: \(p.btn); border-radius: 9px; padding: 3px; }
        button.segb { background: transparent; background-image: none; border: none; box-shadow: none; color: \(p.ink); border-radius: 7px; min-height: 28px; padding: 0 14px; font-size: 9.75pt; font-weight: 600; }
        button.segb.on { background: \(isDark ? Palette.mix(p.btn, p.ink, 0.24) : p.card); }
        .tag { background: \(p.card); color: \(p.ink); border: 1px solid \(p.line); border-radius: 10px; padding: 1px 8px; font-size: 9pt; } .tag.on { background: \(p.sel); border-color: \(p.acc); }
        .tag.done { background: \(p.okbg); color: \(p.ok); border-color: transparent; font-weight: 600; } .tag.needs { background: \(p.warnbg); color: \(p.warn); border-color: transparent; font-weight: 600; }
        .cap { background: \(p.btn); color: \(p.ink); border-radius: 6px; padding: 2px 7px; font-size: 9pt; }
        .badge { border-radius: 99px; } .badge.ok { background: \(p.okbg); color: \(p.ok); } .badge.warn { background: \(p.warnbg); color: \(p.warn); }
        .badge.bad { background: \(p.badbg); color: \(p.bad); } .badge.off { background: \(p.btn); color: \(p.dim); } .badge.acc { background: \(p.sel); color: \(p.acc); }
        .dot { border-radius: 4px; border: 1.5px solid transparent; min-width: 5px; min-height: 5px; } .dot.ok { background: \(p.ok); } .dot.warn { background: \(p.warn); } .dot.off { border-color: \(p.dim); }
        .note { border-radius: 10px; padding: 9px 13px; } .note label { font-size: 9.75pt; color: \(p.ink); }
        .note.info { background: \(p.sel); } .note.info .mark { color: \(p.acc); } .note.warn { background: \(p.warnbg); } .note.warn .mark { color: \(p.warn); }
        .note.bad { background: \(p.badbg); } .note.bad .mark { color: \(p.bad); } .note.ok { background: \(p.okbg); } .note.ok .mark { color: \(p.ok); }
        .note button.tb.primary label { color: \(p.onacc); } .note button.tb.danger label { color: \(p.bad); }
        popover.menupop > contents { background: \(p.card); color: \(p.ink); border: 1px solid \(p.line); border-radius: 12px; padding: 5px 0; box-shadow: 0 10px 34px rgba(0,0,0,0.26); }
        popover.menupop > arrow { background: transparent; border: none; }
        dropdown popover > contents, popover.sheet > contents { background: \(p.card); color: \(p.ink); border: 1px solid \(p.line); border-radius: 12px; }
        button.mi { padding: 7px 14px; font-size: 10.125pt; font-weight: 500; min-width: 200px; } button.mi:hover, button.mi:focus { background: \(p.sel); } button.mi.red { color: \(p.bad); }
        .menu .rule { margin: 4px 0; }
        .tile { background: \(p.sel); color: \(p.acc); border-radius: 10px; } .tile.ink { background: \(p.ink); color: \(p.bg); }
        .aibox { background: \(p.bg); border: 1px solid \(p.line); border-radius: 14px; padding: 14px 16px; margin: 0 14px 14px 14px; box-shadow: 0 4px 14px rgba(0,0,0,.14); }
        .aibox.beside { margin: 10px 10px 10px 0; border-radius: 12px; box-shadow: none; }
        button.ask { background: \(p.card); border: 1px solid \(p.line); border-radius: 12px; padding: 9px 12px; font-weight: 500; } button.ask:hover { background: \(p.sel); }
        .codebox { background: \(p.card); border: 1px solid \(p.line); border-radius: 8px; padding: 8px 10px; }
        .num { background: \(p.sel); color: \(p.acc); border-radius: 99px; }
        .me { background: \(p.sel); border-radius: 12px 12px 4px 12px; padding: 9px 12px; margin-left: 46px; }
        .askbox { background: \(p.card); border: 1px solid \(p.line); border-radius: 12px; padding: 6px; } .askbox entry.field { background: transparent; border: none; outline: none; min-height: 28px; padding: 0 6px; }
        .toast { background: \(p.ink); color: \(p.bg); border-radius: 99px; padding: 9px 16px; font-size: 9.75pt; font-weight: 500; }
        .shade { background: rgba(0,0,0,0.35); }
        .finder { background: \(p.card); border: 1px solid \(p.line); border-radius: 14px; padding: 10px; box-shadow: 0 18px 60px rgba(0,0,0,0.35); }
        entry.finding { background: transparent; border: none; box-shadow: none; outline: none; font-size: 12.75pt; min-height: 38px; color: \(p.ink); }
        button.hit { padding: 7px 12px; border-radius: 9px; }
        .pane { border: 2px solid \(p.line); border-radius: 12px; } .pane.alone { border-width: 1px; } .pane.focus { border-color: \(p.acc); } .pane.also { border-color: \(p.warn); }
        .panehead { background: \(p.side); padding: 0 6px 0 12px; min-height: 34px; } .pane.focus .panehead { background: \(p.sel); }
        .drophere { background: \(p.acc); opacity: 0.28; border-radius: 10px; }
        .cmd { border: 1.5px solid \(p.acc); border-radius: 8px; }
        .findbar { background: \(p.card); color: \(p.ink); border: 1px solid \(p.line); border-radius: 11px; padding: 4px 6px 4px 10px; }
        .findbar entry { background: transparent; border: none; box-shadow: none; outline: none; min-height: 28px; color: \(p.ink); }
        .foot { border-top: 1px solid \(p.line); padding: 12px 20px; }
        .files { background: \(p.card); color: \(p.ink); border: 1px solid \(p.line); border-radius: 12px; }
        .files.over { outline: 2px dashed \(p.acc); outline-offset: -6px; }
        entry.path { background: \(p.btn); color: \(p.ink); border: none; box-shadow: none; outline-offset: 0; border-radius: 8px; min-height: 28px; padding: 0 10px; font-size: 9.375pt; }
        .frow { min-height: 32px; border-bottom: 1px solid \(p.line); } .frow:hover { background: \(Palette.mix(p.card, p.ink, 0.04)); }
        .frow.sel, .frow.sel:hover { background: \(p.sel); } .flist:focus-visible:not(.picked) { outline: 2px solid \(p.acc); outline-offset: -2px; }
        .medium { font-weight: 500; } .xxs { font-size: 8.625pt; }
        .band { background: \(p.warnbg); padding: 10px 14px; }
        .ffoot { border-top: 1px solid \(p.line); padding: 0 12px 0 14px; min-height: 50px; } .moves { border-top: 1px solid \(p.line); background: \(p.bg); padding: 11px 14px 13px 14px; }
        button.tb.on { background: \(p.sel); box-shadow: inset 0 0 0 1px \(p.acc); }
        .seg.pick button.segb { padding: 0 11px; font-size: 9.375pt; } .seg.pick button.segb.on { background: \(p.acc); color: \(p.onacc); }
        .compare { background: \(p.card); border: 1px solid \(p.line); border-radius: 10px; padding: 11px 14px; }
        .well { background: \(p.btn); border-radius: 10px; padding: 10px 13px; }
        .theme { border: 2px solid \(p.line); border-radius: 9px; padding: 10px; } .theme.on { border-color: \(p.acc); }
        button.tb.small.plain { padding: 0 10px; border-radius: 9px; background: \(p.btn); }
        .headcell { font-size: 9.375pt; font-weight: 600; color: \(p.dim); }
        scrollbar { background: transparent; border: none; } scrollbar trough { background: transparent; border: none; outline: none; box-shadow: none; } scrollbar slider { background: \(p.off); background-clip: padding-box; border: 3px solid transparent; outline: none; box-shadow: none; border-radius: 99px; min-width: 5px; min-height: 24px; margin: 0; }
        """
    }
}
