import AppKit

/// The menu bar icon, "Through the hill": a line drawing of a hill with a
/// tunnel arch at its foot, standing on a ground line. It keeps the same
/// shape in every state and adds a small mark at the top right, so it reads
/// without colour: nothing when all is up, circling arrows while
/// reconnecting, a pause sign (and a dimmed hill) when all is paused, and
/// "!" when a tunnel needs you.
///
/// Drawn in code as a template image (22 × 18 pt, stroke 1.75, round caps and
/// joins, no fill), so macOS tints it for light and dark menu bars. The
/// coordinates are those of the design's SVG (viewBox 0 0 18 18, y down).
enum MenuBarIcon {
    enum Mark { case none, reconnecting, paused, needsYou }

    /// Wider than tall, so the hill can fill the bar's height like the
    /// icons beside it (SF Symbols, Slack, ChatGPT…).
    static let size = NSSize(width: 22, height: 18)
    /// The design's 18-unit drawing, scaled up and placed on the canvas: the
    /// hill spans about 15 pt of the 18 pt height, the ground near the bottom.
    static let scale: CGFloat = 1.35
    static let origin = NSPoint(x: 0.875 - 1.5 * 1.35, y: 3.0 - 5.5 * 1.35)
    static let lineWidth: CGFloat = 1.75

    static func image(_ mark: Mark) -> NSImage {
        let img = NSImage(size: size, flipped: true) { rect in
            draw(mark, in: rect)
            return true
        }
        img.isTemplate = true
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

    /// Where the state mark sits: the top right corner, clear of the hill.
    static let markCenter = NSPoint(x: 19.0, y: 3.2)
    static let markRadius: CGFloat = 2.95
    /// The gap cut around the mark, so it never touches the hill's stroke.
    static let markGap: CGFloat = 1

    /// Draws in black on a y-down rect; the template flag lets macOS pick
    /// the colour.
    static func draw(_ mark: Mark, in r: NSRect, color: NSColor = .black) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)

        color.withAlphaComponent(mark == .paused ? 0.45 : 1).setStroke()
        hillPath().stroke()

        if mark != .none {
            let c = markCenter, rad = markRadius
            let box = NSRect(x: c.x - rad, y: c.y - rad, width: rad * 2, height: rad * 2)

            // Cut a clean ring around the mark.
            ctx.setBlendMode(.clear)
            NSBezierPath(ovalIn: box.insetBy(dx: -markGap, dy: -markGap)).fill()
            ctx.setBlendMode(.normal)

            color.setFill()
            color.setStroke()
            switch mark {
            case .needsYou:
                // A filled dot with "!" cut out of it.
                NSBezierPath(ovalIn: box).fill()
                ctx.setBlendMode(.clear)
                NSBezierPath(roundedRect: NSRect(x: c.x - 0.6, y: c.y - 2.0, width: 1.2, height: 2.35),
                             xRadius: 0.6, yRadius: 0.6).fill()
                NSBezierPath(ovalIn: NSRect(x: c.x - 0.65, y: c.y + 0.85, width: 1.3, height: 1.3)).fill()
                ctx.setBlendMode(.normal)
            case .paused:
                for dx in [-1.25, 1.25] as [CGFloat] {
                    let bar = NSBezierPath()
                    bar.move(to: NSPoint(x: c.x + dx, y: c.y - 1.9))
                    bar.line(to: NSPoint(x: c.x + dx, y: c.y + 1.9))
                    bar.lineWidth = 1.6
                    bar.lineCapStyle = .round
                    bar.stroke()
                }
            case .reconnecting:
                // A circle with a gap at the top right and an arrow head.
                let ring = NSBezierPath()
                let rr = rad - 0.75
                ring.appendArc(withCenter: c, radius: rr, startAngle: -20, endAngle: 280, clockwise: false)
                ring.lineWidth = 1.3
                ring.lineCapStyle = .round
                ring.stroke()
                // Arrow head at the ring's end (angle 280°, y down = just
                // right of the top), pointing along the turn.
                let a = CGFloat.pi * 280 / 180
                let tip = NSPoint(x: c.x + rr * cos(a), y: c.y + rr * sin(a))
                let head = NSBezierPath()
                head.move(to: NSPoint(x: tip.x + 1.9, y: tip.y))
                head.line(to: NSPoint(x: tip.x - 0.6, y: tip.y - 1.6))
                head.line(to: NSPoint(x: tip.x - 0.6, y: tip.y + 1.6))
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
