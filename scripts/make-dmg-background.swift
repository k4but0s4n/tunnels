// Draws the DMG window background and writes Resources/DMG/background.png
// (660 × 420) and background@2x.png. scripts/make-dmg-background.sh joins
// them into background.tiff, which release.sh puts in the DMG.
//
//   swift scripts/make-dmg-background.swift [output folder]
//
// The window: the brand gradient, the name and a line about the app at the top, an arrow from the app's
// place (x 170) to the Applications folder's place (x 490), both at y 205,
// and one line saying what to do. Finder draws the two icons on top.
import AppKit

let W: CGFloat = 660, H: CGFloat = 420
let appX: CGFloat = 170, appsX: CGFloat = 490, iconY: CGFloat = 205   // y from the top, as Finder counts
let space = CGColorSpace(name: CGColorSpace.displayP3)!
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: space, components: [r, g, b, a])! }

func draw(_ ctx: CGContext) {
    // y up in the context; flip "from the top" values with H - y.
    // Light: Finder draws the icon labels in black on a background picture,
    // in dark mode too.
    let bg = CGGradient(colorsSpace: space, colors: [c(0.91, 0.92, 1.0), c(0.97, 0.97, 1.0), c(0.88, 0.97, 0.96)] as CFArray,
                        locations: [0, 0.5, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 0, y: H), end: CGPoint(x: W, y: 0), options: [])
    let glow = CGGradient(colorsSpace: space, colors: [c(0.70, 0.55, 0.95, 0.30), c(0.70, 0.55, 0.95, 0)] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(glow, startCenter: CGPoint(x: W - 90, y: H - 40), startRadius: 0,
                           endCenter: CGPoint(x: W - 90, y: H - 40), endRadius: 340, options: [])

    // Soft light pools where Finder puts the two icons.
    for x in [appX, appsX] {
        let pool = CGGradient(colorsSpace: space, colors: [c(1, 1, 1, 0.85), c(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
        let p = CGPoint(x: x, y: H - iconY)
        ctx.drawRadialGradient(pool, startCenter: p, startRadius: 0, endCenter: p, endRadius: 105, options: [])
    }

    // The arrow between them: a dotted line and a chevron.
    let y = H - iconY
    let from = appX + 92, to = appsX - 92
    ctx.saveGState()
    ctx.setStrokeColor(c(0.20, 0.27, 0.70, 0.55))
    ctx.setLineWidth(3)
    ctx.setLineCap(.round)
    ctx.setLineDash(phase: 0, lengths: [0.1, 11])
    ctx.move(to: CGPoint(x: from, y: y)); ctx.addLine(to: CGPoint(x: to - 6, y: y))
    ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
    ctx.setLineJoin(.round)
    ctx.move(to: CGPoint(x: to - 14, y: y + 11)); ctx.addLine(to: CGPoint(x: to, y: y)); ctx.addLine(to: CGPoint(x: to - 14, y: y - 11))
    ctx.strokePath()
    ctx.restoreGState()

    // Words.
    func text(_ s: String, size: CGFloat, weight: NSFont.Weight, alpha: CGFloat, top: CGFloat) {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: NSColor(srgbRed: 0.09, green: 0.11, blue: 0.30, alpha: alpha),
            .paragraphStyle: para,
            .kern: size > 20 ? 0.3 : 0,
        ]
        let str = NSAttributedString(string: s, attributes: attrs)
        let h = str.size().height
        str.draw(in: NSRect(x: 0, y: H - top - h, width: W, height: h))
    }
    text("Tunnels", size: 28, weight: .semibold, alpha: 0.95, top: 30)
    text("SSH tunnels that stay up, right from your menu bar.", size: 13, weight: .regular, alpha: 0.60, top: 68)
    text("Drag Tunnels onto Applications to install it.", size: 13, weight: .medium, alpha: 0.85, top: 338)
    text("Then open it from Applications. It lives in the menu bar.", size: 11.5, weight: .regular, alpha: 0.55, top: 360)
}

func render(scale: CGFloat, to url: URL) {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(H * scale), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)   // 72 dpi at 1x, 144 dpi at 2x
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(NSGraphicsContext.current!.cgContext)
    NSGraphicsContext.restoreGraphicsState()
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
}

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/DMG")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
render(scale: 1, to: out.appendingPathComponent("background.png"))
render(scale: 2, to: out.appendingPathComponent("background@2x.png"))
print("Wrote \(out.path)/background.png and background@2x.png")
