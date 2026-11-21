// Draws Quire's app icon into an .iconset. Usage: swift make-icon.swift <out.iconset>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    // Squircle tile
    let inset = s * 0.1
    let tile = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.225, yRadius: tile.width * 0.225)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = .black.withAlphaComponent(0.25)
    shadow.shadowBlurRadius = s * 0.025
    shadow.shadowOffset = NSSize(width: 0, height: -s * 0.01)
    shadow.set()
    NSColor(srgbRed: 0.98, green: 0.97, blue: 0.95, alpha: 1).setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSGradient(starting: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
               ending: NSColor(srgbRed: 0.93, green: 0.92, blue: 0.89, alpha: 1))!.draw(in: shape, angle: -90)

    // A serif ∂ set like a page of mathematics, with an AI sparkle
    let glyph = "∂" as NSString
    let font = NSFont(name: "Times New Roman Italic", size: tile.height * 0.62) ?? NSFont.systemFont(ofSize: tile.height * 0.6)
    let attrs: [NSAttributedString.Key: Any] = [.font: font,
        .foregroundColor: NSColor(srgbRed: 0.11, green: 0.11, blue: 0.14, alpha: 1)]
    let gs = glyph.size(withAttributes: attrs)
    glyph.draw(at: NSPoint(x: tile.midX - gs.width / 2 - tile.width * 0.04, y: tile.midY - gs.height / 2 - tile.height * 0.02),
               withAttributes: attrs)
    // baseline rules, like ruled paper
    NSColor(srgbRed: 0.75, green: 0.74, blue: 0.72, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: tile.minX + tile.width * 0.18, y: tile.minY + tile.height * 0.16,
                                     width: tile.width * 0.64, height: tile.height * 0.022),
                 xRadius: s * 0.006, yRadius: s * 0.006).fill()
    // four-pointed sparkle
    func sparkle(cx: CGFloat, cy: CGFloat, r: CGFloat) {
        let p = NSBezierPath()
        p.move(to: NSPoint(x: cx, y: cy + r))
        p.curve(to: NSPoint(x: cx + r, y: cy), controlPoint1: NSPoint(x: cx + r * 0.12, y: cy + r * 0.12), controlPoint2: NSPoint(x: cx + r * 0.12, y: cy + r * 0.12))
        p.curve(to: NSPoint(x: cx, y: cy - r), controlPoint1: NSPoint(x: cx + r * 0.12, y: cy - r * 0.12), controlPoint2: NSPoint(x: cx + r * 0.12, y: cy - r * 0.12))
        p.curve(to: NSPoint(x: cx - r, y: cy), controlPoint1: NSPoint(x: cx - r * 0.12, y: cy - r * 0.12), controlPoint2: NSPoint(x: cx - r * 0.12, y: cy - r * 0.12))
        p.curve(to: NSPoint(x: cx, y: cy + r), controlPoint1: NSPoint(x: cx - r * 0.12, y: cy + r * 0.12), controlPoint2: NSPoint(x: cx - r * 0.12, y: cy + r * 0.12))
        p.close()
        p.fill()
    }
    NSColor(srgbRed: 0.04, green: 0.4, blue: 0.85, alpha: 1).setFill()
    sparkle(cx: tile.maxX - tile.width * 0.22, cy: tile.maxY - tile.height * 0.22, r: tile.width * 0.11)
    NSColor(srgbRed: 0.45, green: 0.3, blue: 0.95, alpha: 1).setFill()
    sparkle(cx: tile.maxX - tile.width * 0.36, cy: tile.maxY - tile.height * 0.1, r: tile.width * 0.05)

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try! draw(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try! draw(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
