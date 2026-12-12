// Draws the Tunnels app icon and writes Resources/Icon/icon-1024.png.
//
//   swift scripts/make-icon.swift [output folder]
//
// "Through the hill", the same drawing as the menu bar icon (the SVG paths
// in Sources/TunnelsApp/MenuBarIcon.swift, viewBox 0 0 18 18), on a
// squircle with the design's indigo-to-teal glass gradient: a hill of
// frosted glass, a glowing tunnel mouth at its foot, and the ground line.
import AppKit

let size: CGFloat = 1024
let space = CGColorSpace(name: CGColorSpace.displayP3)!
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }

/// Draws the icon into a context of `size` × `size` (y up).
func drawIcon(_ ctx: CGContext) {
    // macOS icon grid: the shape is 824 pt inside the 1024 canvas.
    let inset: CGFloat = 100
    let rect = CGRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
    let shape = CGPath(roundedRect: rect, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // Shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor.black.withAlphaComponent(0.35).cgColor)
    ctx.addPath(shape)
    ctx.setFillColor(NSColor.black.cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()

    // Background: indigo to teal, with a violet glow at the top right.
    let bg = CGGradient(colorsSpace: space, colors: [c(0.25, 0.34, 0.88), c(0.11, 0.16, 0.40), c(0.04, 0.48, 0.52)] as CFArray,
                        locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
    let glow = CGGradient(colorsSpace: space, colors: [c(0.70, 0.45, 0.90, 0.70), c(0.70, 0.45, 0.90, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: rect.maxX - 150, y: rect.maxY - 130), startRadius: 0,
                           endCenter: CGPoint(x: rect.maxX - 150, y: rect.maxY - 130), endRadius: 430, options: [])

    // The drawing's 18-unit grid, y down, mapped onto the tile.
    let unit: CGFloat = 38
    let ox = size / 2 - 9 * unit
    let oy: CGFloat = 512 - 10.5 * unit + 6
    func P(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * unit, y: size - (oy + y * unit)) }

    let hill = CGMutablePath()
    hill.move(to: P(1.5, 15.5))
    hill.addLine(to: P(6.5, 5.5))
    hill.addLine(to: P(9, 9))
    hill.addLine(to: P(11, 6.5))
    hill.addLine(to: P(16.5, 15.5))

    let mouth = CGMutablePath()
    mouth.move(to: P(6.5, 15.5))
    mouth.addLine(to: P(6.5, 13.5))
    // Over the top: centre (9, 13.5), radius 2.5 (y up, so from π to 0, clockwise).
    mouth.addArc(center: P(9, 13.5), radius: 2.5 * unit, startAngle: .pi, endAngle: 0, clockwise: true)
    mouth.addLine(to: P(11.5, 15.5))

    // Frosted glass inside the hill.
    let hillArea = CGMutablePath()
    hillArea.addPath(hill)
    hillArea.closeSubpath()
    ctx.saveGState()
    ctx.addPath(hillArea)
    ctx.clip()
    let frost = CGGradient(colorsSpace: space, colors: [c(1, 1, 1, 0.30), c(1, 1, 1, 0.06)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(frost, start: P(9, 5.5), end: P(9, 15.5), options: [])
    ctx.restoreGState()

    // The tunnel mouth: dark inside, with the light at the end of the tunnel.
    let mouthArea = CGMutablePath()
    mouthArea.addPath(mouth)
    mouthArea.closeSubpath()
    ctx.saveGState()
    ctx.addPath(mouthArea)
    ctx.clip()
    ctx.setFillColor(c(0.03, 0.06, 0.18, 0.85))
    ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
    let lightCenter = P(9, 14.4)
    let light = CGGradient(colorsSpace: space, colors: [c(0.80, 1, 0.95, 1), c(0.35, 0.95, 0.85, 0.55), c(0.35, 0.95, 0.85, 0)] as CFArray,
                           locations: [0, 0.35, 1])!
    ctx.drawRadialGradient(light, startCenter: lightCenter, startRadius: 0, endCenter: lightCenter, endRadius: 2.2 * unit, options: [])
    ctx.restoreGState()

    // The lines: white, round caps and joins, with a soft teal glow.
    let lines = CGMutablePath()
    lines.addPath(hill)
    lines.addPath(mouth)
    lines.move(to: P(1.5, 15.5))
    lines.addLine(to: P(16.5, 15.5))
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 36, color: c(0.55, 0.95, 1, 0.55))
    ctx.addPath(lines)
    ctx.setLineWidth(1.25 * unit)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.setStrokeColor(c(1, 1, 1, 1))
    ctx.strokePath()
    ctx.restoreGState()

    // Glass: a soft top highlight and a bright rim.
    let sheen = CGGradient(colorsSpace: space, colors: [c(1, 1, 1, 0.26), c(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.midY + 80), options: [])
    ctx.restoreGState()
    ctx.addPath(shape)
    ctx.setStrokeColor(c(1, 1, 1, 0.42))
    ctx.setLineWidth(4)
    ctx.strokePath()
}

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
drawIcon(NSGraphicsContext.current!.cgContext)
NSGraphicsContext.restoreGraphicsState()

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/Icon")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("icon-1024.png"))
print("Wrote \(out.path)/icon-1024.png")
