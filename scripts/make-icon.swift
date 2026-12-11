// Draws the Tunnels app icon and writes Resources/AppIcon.icns.
//
//   swift scripts/make-icon.swift
//
// A squircle with the glass gradient of the design, and three arches that
// recede into a tunnel, lit from the top like Liquid Glass.
import AppKit

let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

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

// Background: indigo to teal, with a violet glow.
let space = CGColorSpace(name: CGColorSpace.displayP3)!
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }
let bg = CGGradient(colorsSpace: space, colors: [c(0.23, 0.33, 0.85), c(0.10, 0.16, 0.38), c(0.05, 0.55, 0.55)] as CFArray, locations: [0, 0.55, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: rect.minX, y: rect.maxY), end: CGPoint(x: rect.maxX, y: rect.minY), options: [])
let glow = CGGradient(colorsSpace: space, colors: [c(0.68, 0.42, 0.85, 0.75), c(0.68, 0.42, 0.85, 0)] as CFArray, locations: [0, 1])!
ctx.drawRadialGradient(glow, startCenter: CGPoint(x: rect.maxX - 170, y: rect.maxY - 150), startRadius: 0,
                       endCenter: CGPoint(x: rect.maxX - 170, y: rect.maxY - 150), endRadius: 420, options: [])

// Three arches, receding.
func arch(width: CGFloat, height: CGFloat, baseY: CGFloat) -> CGPath {
    let p = CGMutablePath()
    let r = width / 2
    let x0 = size / 2 - r
    p.move(to: CGPoint(x: x0, y: baseY))
    p.addLine(to: CGPoint(x: x0, y: baseY + height - r))
    // From the left (angle pi) over the top (pi/2) to the right (0).
    p.addRelativeArc(center: CGPoint(x: size / 2, y: baseY + height - r), radius: r, startAngle: .pi, delta: -.pi)
    p.addLine(to: CGPoint(x: x0 + width, y: baseY))
    return p
}
let base: CGFloat = rect.minY + 170
let arches: [(CGFloat, CGFloat, CGFloat)] = [(560, 560, 0.95), (400, 420, 0.55), (250, 285, 0.3)]
for (i, a) in arches.enumerated() {
    let path = arch(width: a.0, height: a.1, baseY: base + CGFloat(i) * 22)
    ctx.saveGState()
    ctx.addPath(path)
    ctx.setLineWidth(i == 0 ? 54 : 40)
    ctx.setLineJoin(.round)
    ctx.setLineCap(.round)
    ctx.replacePathWithStrokedPath()
    ctx.clip()
    let g = CGGradient(colorsSpace: space, colors: [c(1, 1, 1, a.2), c(0.8, 0.95, 1, a.2 * 0.55)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: base + a.1), end: CGPoint(x: 0, y: base), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}
// The light at the end of the tunnel.
let light = CGGradient(colorsSpace: space, colors: [c(0.75, 1, 0.95, 1), c(0.4, 0.95, 0.85, 0)] as CFArray, locations: [0, 1])!
let lc = CGPoint(x: size / 2, y: base + 120)
ctx.drawRadialGradient(light, startCenter: lc, startRadius: 0, endCenter: lc, endRadius: 120, options: [])
// Glass: a soft top highlight and a bright rim.
let sheen = CGGradient(colorsSpace: space, colors: [c(1, 1, 1, 0.32), c(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.midY + 60), options: [])
ctx.restoreGState()
ctx.addPath(shape)
ctx.setStrokeColor(c(1, 1, 1, 0.45))
ctx.setLineWidth(4)
ctx.strokePath()
image.unlockFocus()

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/Icon")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent("icon-1024.png"))
print("Wrote \(out.path)/icon-1024.png")
