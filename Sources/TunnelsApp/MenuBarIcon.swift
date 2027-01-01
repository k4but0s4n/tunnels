import AppKit
import TunnelsCore

/// The menu bar icon, "Through the hill": a line drawing of a hill with a
/// tunnel arch at its foot, standing on a ground line, with a small round
/// badge at the top right. The badge has a colour and a symbol, so it reads
/// without colour too: green with a check while a tunnel or network is up, yellow with
/// a pause sign when everything is paused, yellow with circling arrows while
/// reconnecting, and red with "!" when one needs you. None of them: no
/// badge. A plain blue dot at the top left says a newer Tunnels is ready;
/// its own corner keeps it apart from the badge.
///
/// Drawn in code (22 × 18 pt, stroke 1.75, round caps and joins). The badge
/// has colour, so the image can't be a template: the hill is drawn in the
/// menu bar's own text colour, light or dark, which `MenuBarLook` follows.
/// The coordinates are those of the design's SVG (viewBox 0 0 18 18, y down).
enum MenuBarIcon {
    typealias Mark = IconStatus

    /// Wider than tall, so the hill can fill the bar's height like the
    /// icons beside it (SF Symbols, Slack, ChatGPT…).
    static let size = NSSize(width: 22, height: 18)
    /// The design's 18-unit drawing, scaled up and placed on the canvas: the
    /// hill spans about 15 pt of the 18 pt height, the ground near the bottom.
    static let scale: CGFloat = 1.35
    static let origin = NSPoint(x: 0.875 - 1.5 * 1.35, y: 3.0 - 5.5 * 1.35)
    static let lineWidth: CGFloat = 1.75

    static let green = NSColor(srgbRed: 0.19, green: 0.70, blue: 0.31, alpha: 1)
    static let yellow = NSColor(srgbRed: 0.95, green: 0.66, blue: 0.0, alpha: 1)
    static let red = NSColor(srgbRed: 0.90, green: 0.20, blue: 0.16, alpha: 1)

    static let blue = NSColor(srgbRed: 0.04, green: 0.52, blue: 1.0, alpha: 1)

    static func image(_ mark: Mark, dark: Bool, update: Bool = false) -> NSImage {
        let ink = dark ? NSColor.white.withAlphaComponent(0.92) : NSColor.black.withAlphaComponent(0.85)
        let img = NSImage(size: size, flipped: true) { rect in
            draw(mark, in: rect, ink: ink, update: update)
            return true
        }
        img.isTemplate = false
        return img
    }

    /// The hill, the tunnel arch and the ground line, as in the SVG paths
    /// `M1.5 15.5L6.5 5.5l2.5 3.5 2-2.5 5.5 9`, `M6.5 15.5v-2a2.5 2.5 0 0 1 5 0v2`
    /// and `M1.5 15.5h15`.
    static func hillPath() -> NSBezierPath {
        let p = NSBezierPath()
        // Hill outline.
        p.move(to: NSPoint(x: 1.5, y: 15.5))
        p.line(to: NSPoint(x: 6.5, y: 5.5))
        p.line(to: NSPoint(x: 9, y: 9))
        p.line(to: NSPoint(x: 11, y: 6.5))
        p.line(to: NSPoint(x: 16.5, y: 15.5))
        // Tunnel arch: up, over the top (y down, so through 270°), down.
        p.move(to: NSPoint(x: 6.5, y: 15.5))
        p.line(to: NSPoint(x: 6.5, y: 13.5))
        p.appendArc(withCenter: NSPoint(x: 9, y: 13.5), radius: 2.5, startAngle: 180, endAngle: 360, clockwise: false)
        p.line(to: NSPoint(x: 11.5, y: 15.5))
        // Ground line.
        p.move(to: NSPoint(x: 1.5, y: 15.5))
        p.line(to: NSPoint(x: 16.5, y: 15.5))
        var t = AffineTransform(translationByX: origin.x, byY: origin.y)
        t.scale(scale)
        p.transform(using: t)
        p.lineWidth = lineWidth
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        return p
    }

    /// Where the badge sits: the top right corner, clear of the hill.
    static let markCenter = NSPoint(x: 18.2, y: 3.8)
    static let markRadius: CGFloat = 3.6
    /// The gap cut around the badge, so it never touches the hill's stroke.
    static let markGap: CGFloat = 1

    /// Where the update's dot sits: the top left, as far from the hill's
    /// slope as the gap around the badge.
    static let updateCenter = NSPoint(x: 2.6, y: 3.4)
    static let updateRadius: CGFloat = 2.4

    /// Draws on a y-down rect: the hill in `ink`, the badge in its colour.
    static func draw(_ mark: Mark, in r: NSRect, ink: NSColor = .black, update: Bool = false) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        ink.setStroke()
        hillPath().stroke()

        if update {
            blue.setFill()
            NSBezierPath(ovalIn: NSRect(x: updateCenter.x - updateRadius, y: updateCenter.y - updateRadius,
                                        width: updateRadius * 2, height: updateRadius * 2)).fill()
        }

        if mark != .none {
            let c = markCenter, rad = markRadius
            let box = NSRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2)

            // Cut a clean ring around the badge.
            ctx.setBlendMode(.clear)
            NSBezierPath(ovalIn: box.insetBy(dx: -markGap, dy: -markGap)).fill()
            ctx.setBlendMode(.normal)

            let fill: NSColor
            switch mark {
            case .up: fill = green
            case .needsYou: fill = red
            default: fill = yellow
            }
            fill.setFill()
            NSBezierPath(ovalIn: box).fill()

            // The symbol: white on green and red, near-black on yellow.
            let glyph: NSColor = (mark == .paused || mark == .reconnecting) ? NSColor(white: 0.1, alpha: 1) : .white
            glyph.setStroke()
            glyph.setFill()
            switch mark {
            case .up:
                let check = NSBezierPath()
                check.move(to: NSPoint(x: c.x - 1.7, y: c.y + 0.1))
                check.line(to: NSPoint(x: c.x - 0.5, y: c.y + 1.3))
                check.line(to: NSPoint(x: c.x + 1.8, y: c.y - 1.3))
                check.lineWidth = 1.3
                check.lineCapStyle = .round
                check.lineJoinStyle = .round
                check.stroke()
            case .needsYou:
                NSBezierPath(roundedRect: NSRect(x: c.x - 0.65, y: c.y - 2.3, width: 1.3, height: 2.7),
                             xRadius: 0.65, yRadius: 0.65).fill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 0.7, y: c.y + 1.0, width: 1.4, height: 1.4)).fill()
            case .paused:
                for dx in [-0.95, 0.95] as [CGFloat] {
                    let bar = NSBezierPath()
                    bar.move(to: NSPoint(x: c.x + dx, y: c.y - 1.6))
                    bar.line(to: NSPoint(x: c.x + dx, y: c.y + 1.6))
                    bar.lineWidth = 1.2
                    bar.lineCapStyle = .round
                    bar.stroke()
                }
            case .reconnecting:
                // A circle with a gap and an arrow head.
                let ring = NSBezierPath()
                let rr: CGFloat = 1.75
                ring.appendArc(withCenter: c, radius: rr, startAngle: -20, endAngle: 250, clockwise: false)
                ring.lineWidth = 1.1
                ring.lineCapStyle = .round
                ring.stroke()
                let a = CGFloat.pi * 250 / 180
                let tip = NSPoint(x: c.x + rr * cos(a), y: c.y + rr * sin(a))
                let head = NSBezierPath()
                head.move(to: NSPoint(x: tip.x + 1.5, y: tip.y + 0.2))
                head.line(to: NSPoint(x: tip.x - 0.4, y: tip.y - 1.2))
                head.line(to: NSPoint(x: tip.x - 0.4, y: tip.y + 1.3))
                head.close()
                head.fill()
            case .none:
                break
            }
        }

        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }
}

/// Whether the menu bar is dark right now. The menu bar follows the
/// wallpaper, not the app's appearance, so this watches the status item's
/// own button.
@MainActor
final class MenuBarLook: ObservableObject {
    static let shared = MenuBarLook()
    @Published private(set) var dark: Bool
    private var observation: NSKeyValueObservation?

    private init() {
        dark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// Starts watching once the status item exists; tries again shortly if
    /// it is not there yet.
    func start(attempt: Int = 0) {
        guard observation == nil else { return }
        guard let button = PanelOpener.statusButton() else {
            if attempt < 20 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    MainActor.assumeIsolated { self?.start(attempt: attempt + 1) }
                }
            }
            return
        }
        update(button.effectiveAppearance)
        observation = button.observe(\.effectiveAppearance, options: [.new]) { [weak self] b, _ in
            let appearance = b.effectiveAppearance
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.update(appearance) } }
        }
    }

    private func update(_ a: NSAppearance) {
        let d = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if d != dark { dark = d }
    }
}
