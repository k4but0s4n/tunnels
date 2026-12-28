import CTunnelsGTK
import Foundation

/// The window's icons: outlines on a 24 by 24 grid, drawn in the colour of
/// the text around them.
enum Glyph: String {
    case tunnel = "M3 20V12a9 9 0 0 1 18 0v8M8 20v-7a4 4 0 0 1 8 0v7M2 20h20"
    case terminal = "M6 4h12a3 3 0 0 1 3 3v10a3 3 0 0 1 -3 3h-12a3 3 0 0 1 -3 -3v-10a3 3 0 0 1 3 -3zM7 9l3 3-3 3M13 15h4"
    case globe = "M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0zM3 12h18M12 3c3 3 3 15 0 18M12 3c-3 3-3 15 0 18"
    case folder = "M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"
    case key = "M4 15a4 4 0 1 0 8 0a4 4 0 1 0 -8 0zM11 12l8-8M16 7l3 3"
    case enter = "M20 6v6a2 2 0 0 1-2 2H5M9 10l-4 4 4 4"
    case code = "M8 7l-5 5 5 5M16 7l5 5-5 5"
    case shield = "M12 3 4 6v6c0 5 4 8 8 9 4-1 8-4 8-9V6zM9 12l2 2 4-4"
    case gear = "M9 12a3 3 0 1 0 6 0a3 3 0 1 0 -6 0zM12 2v4M12 18v4M2 12h4M18 12h4M5 5l3 3M16 16l3 3M19 5l-3 3M8 16l-3 3"
    case plus = "M12 5v14M5 12h14"
    case search = "M5 11a6 6 0 1 0 12 0a6 6 0 1 0 -12 0zM16 16l4 4"
    case check = "M5 12l5 5 9-10"
    case retry = "M4 12a8 8 0 0 1 14-5l2 2M20 4v5h-5M20 12a8 8 0 0 1-14 5l-2-2M4 20v-5h5"
    case pause = "M9 6v12M15 6v12"
    case alert = "M12 6v8M12 18v.1"
    case close = "M6 6l12 12M18 6 6 18"
    case menu = "M4 7h16M4 12h16M4 17h16"
    case dots = "M5 12h.1M12 12h.1M19 12h.1"
    case copy = "M10 8h8a2 2 0 0 1 2 2v8a2 2 0 0 1 -2 2h-8a2 2 0 0 1 -2 -2v-8a2 2 0 0 1 2 -2zM16 8V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h2"
    case open = "M14 4h6v6M20 4l-9 9M18 14v4a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h4"
    case down = "M6 9l6 6 6-6"
    case right = "M9 6l6 6-6 6"
    case edit = "M4 20l1-4L16 5l3 3L8 19z"
    case split = "M5 4h14a2 2 0 0 1 2 2v12a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-12a2 2 0 0 1 2 -2zM12 4v16"
    case ports = "M3 12h11M10 8l4 4-4 4M20 5v14"
    case file = "M6 3h8l4 4v14H6zM14 3v4h4"
    case up = "M12 19V5M6 11l6-6 6 6"
    case fall = "M12 5v14M6 13l6 6 6-6"
    case download = "M12 4v11M7 11l5 5 5-5M5 20h14"
    case upload = "M12 16V5M7 9l5-5 5 5M5 20h14"
    case newFolder = "M21 11V9a2 2 0 0 0-2-2h-8L9 5H5a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h7M18 14v6M15 17h6"
    case here = "M4 5v9a2 2 0 0 0 2 2h13M15 12l4 4-4 4"
    case back = "M19 12H5M11 6l-6 6 6 6"
    case warning = "M12 4 2.5 20h19zM12 10v4M12 17v.1"
    case bell = "M6 16V11a6 6 0 0 1 12 0v5l2 2H4zM10 21h4"
    case laptop = "M6 5h12a1 1 0 0 1 1 1v8a1 1 0 0 1 -1 1h-12a1 1 0 0 1 -1 -1v-8a1 1 0 0 1 1 -1zM2 19h20"
    case server = "M6 4h12a2 2 0 0 1 2 2v3a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2v-3a2 2 0 0 1 2 -2zM6 13h12a2 2 0 0 1 2 2v3a2 2 0 0 1 -2 2h-12a2 2 0 0 1 -2 -2v-3a2 2 0 0 1 2 -2zM8 7.5h.1M8 16.5h.1"
    case clock = "M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0zM12 7v5l3 2"
    case filter = "M4 7h16M7 12h10M10 17h4"
    case keyboard = "M4 6h16a2 2 0 0 1 2 2v8a2 2 0 0 1 -2 2h-16a2 2 0 0 1 -2 -2v-8a2 2 0 0 1 2 -2zM6 10h.1M10 10h.1M14 10h.1M18 10h.1M8 14h8"
    case brush = "M20 4 10 14M9 13c-3 0-3 3-5 6 4 1 7 0 7-4z"
    case agent = "M7 8h10a3 3 0 0 1 3 3v5a3 3 0 0 1 -3 3h-10a3 3 0 0 1 -3 -3v-5a3 3 0 0 1 3 -3zM12 8V4M9 13h.1M15 13h.1"
    case eye = "M2.5 12C5 7.5 8.5 5.5 12 5.5C15.5 5.5 19 7.5 21.5 12C19 16.5 15.5 18.5 12 18.5C8.5 18.5 5 16.5 2.5 12zM12 9.5a2.5 2.5 0 1 0 0 5a2.5 2.5 0 1 0 0 -5"
    case lock = "M7 11h10a2 2 0 0 1 2 2v6a2 2 0 0 1 -2 2h-10a2 2 0 0 1 -2 -2v-6a2 2 0 0 1 2 -2zM8 11V8a4 4 0 0 1 8 0v3"
    case spark = "M12 3v5M12 16v5M3 12h5M16 12h5M5.6 5.6l3.5 3.5M14.9 14.9l3.5 3.5M18.4 5.6l-3.5 3.5M9.1 14.9l-3.5 3.5"
    case info = "M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0zM12 11v6M12 7.5v.1"
    case tools = "M14 7a4 4 0 0 1 5-3l-2 3 1 2 3 0a4 4 0 0 1-6 3l-7 7-3-3 7-7a4 4 0 0 1 2-2"
    case sidebar = "M5 5h14a2 2 0 0 1 2 2v10a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-10a2 2 0 0 1 2 -2zM9 5v14"
    case play = "M8 5v14l11-7z"
    case left = "M15 6l-6 6 6 6"
    case offline = "M4 9a12 12 0 0 1 16 0M7 13a7 7 0 0 1 10 0M12 18v.1M4 4l16 16"
}

func drawn(_ g: Glyph, _ s: Int = 16, weight: Double = 1.8) -> W {
    let strokes = Outline.parse(g.rawValue)
    let a = canvas(s, s) { cr, w, h, widget in
        var c = tg_color(widget)
        gdk_cairo_set_source_rgba(cr, &c)
        cairo_translate(cr, (w - Double(s)) / 2, (h - Double(s)) / 2)
        cairo_scale(cr, Double(s) / 24, Double(s) / 24)
        cairo_set_line_width(cr, g == .dots ? 3.2 : weight)
        cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND)
        cairo_set_line_join(cr, CAIRO_LINE_JOIN_ROUND)
        Outline.trace(strokes, cr)
        cairo_stroke(cr)
    }
    gtk_widget_set_valign(a, GTK_ALIGN_CENTER)
    gtk_widget_set_halign(a, GTK_ALIGN_CENTER)
    return a
}

/// The path language of SVG, as far as the icons use it.
enum Outline {
    enum Step { case move(Double, Double), line(Double, Double), curve(Double, Double, Double, Double, Double, Double), arc(Double, Double, Double, Double, Double, Bool), close }

    static func parse(_ d: String) -> [Step] {
        var out: [Step] = []
        let c = Array(d)
        var i = 0, x = 0.0, y = 0.0, sx = 0.0, sy = 0.0
        var cmd: Character = "M"
        func skip() { while i < c.count, c[i] == " " || c[i] == "," { i += 1 } }
        func number() -> Double {
            skip()
            var s = ""
            if i < c.count, c[i] == "-" { s.append("-"); i += 1 }
            var dot = false
            while i < c.count, c[i].isNumber || (c[i] == "." && !dot) { if c[i] == "." { dot = true }; s.append(c[i]); i += 1 }
            return Double(s) ?? 0
        }
        while true {
            skip()
            guard i < c.count else { break }
            if c[i].isLetter { cmd = c[i]; i += 1 }
            let r = cmd.isLowercase
            let ox = r ? x : 0, oy = r ? y : 0
            switch cmd.lowercased() {
            case "m":
                x = ox + number(); y = oy + number(); sx = x; sy = y
                out.append(.move(x, y))
                cmd = r ? "l" : "L"
            case "l": x = ox + number(); y = oy + number(); out.append(.line(x, y))
            case "h": x = ox + number(); out.append(.line(x, y))
            case "v": y = oy + number(); out.append(.line(x, y))
            case "c":
                let a = ox + number(), b = oy + number(), e = ox + number(), f = oy + number()
                x = ox + number(); y = oy + number()
                out.append(.curve(a, b, e, f, x, y))
            case "a":
                let radius = number(); _ = number(); _ = number()
                let large = number() != 0, sweep = number() != 0
                let nx = ox + number(), ny = oy + number()
                if let s = arc(x, y, nx, ny, radius, large, sweep) { out.append(s) } else { out.append(.line(nx, ny)) }
                x = nx; y = ny
            default:
                x = sx; y = sy
                out.append(.close)
            }
        }
        return out
    }

    private static func arc(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ r0: Double, _ large: Bool, _ sweep: Bool) -> Step? {
        let dx = (x1 - x2) / 2, dy = (y1 - y2) / 2, half = (dx * dx + dy * dy).squareRoot()
        guard half > 0, r0 > 0 else { return nil }
        let r = max(r0, half)
        let k = ((r * r - half * half) / (half * half)).squareRoot() * (large == sweep ? -1 : 1)
        let cx = k * dy + (x1 + x2) / 2, cy = -k * dx + (y1 + y2) / 2
        return .arc(cx, cy, r, atan2(y1 - cy, x1 - cx), atan2(y2 - cy, x2 - cx), sweep)
    }

    static func trace(_ steps: [Step], _ cr: OpaquePointer) {
        for s in steps {
            switch s {
            case .move(let x, let y): cairo_move_to(cr, x, y)
            case .line(let x, let y): cairo_line_to(cr, x, y)
            case .curve(let a, let b, let c, let d, let x, let y): cairo_curve_to(cr, a, b, c, d, x, y)
            case .arc(let x, let y, let r, let a, let b, let sweep): if sweep { cairo_arc(cr, x, y, r, a, b) } else { cairo_arc_negative(cr, x, y, r, a, b) }
            case .close: cairo_close_path(cr)
            }
        }
    }
}
