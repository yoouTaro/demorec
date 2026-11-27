// Draws Resources/AppIcon.icns: swift scripts/make-icon.swift
import AppKit

let S: CGFloat = 1024
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
func rgb(_ h: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((h >> 16) & 255) / 255, green: CGFloat((h >> 8) & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}

// Tile: macOS icon grid, 824pt body with soft shadow.
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.35))
ctx.addPath(tilePath); ctx.setFillColor(rgb(0x2E8FF5)); ctx.fillPath()
ctx.restoreGState()
ctx.saveGState()
ctx.addPath(tilePath); ctx.clip()
ctx.drawLinearGradient(CGGradient(colorsSpace: cs, colors: [rgb(0x7AD3FF), rgb(0x2E8FF5), rgb(0x1F63D6)] as CFArray, locations: [0, 0.55, 1])!,
                       start: CGPoint(x: 100, y: 924), end: CGPoint(x: 924, y: 100), options: [])
ctx.restoreGState()

// Window card.
let card = CGRect(x: 205, y: 250, width: 614, height: 470)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: rgb(0x0A1F4D, 0.45))
ctx.addPath(CGPath(roundedRect: card, cornerWidth: 54, cornerHeight: 54, transform: nil)); ctx.setFillColor(rgb(0x14161C)); ctx.fillPath()
ctx.restoreGState()
// Title bar dots.
for (i, c) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
    ctx.setFillColor(rgb(UInt32(c))); ctx.fillEllipse(in: CGRect(x: 250 + CGFloat(i) * 46, y: 655, width: 28, height: 28))
}
// Content lines.
ctx.setFillColor(rgb(0xFFFFFF, 0.14))
for (y, w) in [(560.0, 380.0), (505.0, 300.0), (450.0, 340.0), (395.0, 220.0), (340.0, 280.0)] {
    ctx.addPath(CGPath(roundedRect: CGRect(x: 255, y: y, width: w, height: 22), cornerWidth: 11, cornerHeight: 11, transform: nil)); ctx.fillPath()
}
// Record dot.
ctx.setFillColor(rgb(0xFF3B30)); ctx.fillEllipse(in: CGRect(x: 735, y: 650, width: 40, height: 40))

// Click ring at the cursor tip.
let tip = CGPoint(x: 560, y: 470)
ctx.setStrokeColor(rgb(0xFFD61A, 0.95)); ctx.setLineWidth(18)
ctx.strokeEllipse(in: CGRect(x: tip.x - 78, y: tip.y - 78, width: 156, height: 156))
ctx.setFillColor(rgb(0xFFD61A, 0.35)); ctx.fillEllipse(in: CGRect(x: tip.x - 40, y: tip.y - 40, width: 80, height: 80))

// Big white cursor (same shape as the renderer), tip at `tip`, y down in arrow units.
let pts: [CGPoint] = [.init(x: 0, y: 0), .init(x: 0, y: 16), .init(x: 3.7, y: 12.6), .init(x: 6.3, y: 18.6),
                      .init(x: 8.7, y: 17.6), .init(x: 6.2, y: 11.8), .init(x: 11.2, y: 11.8)]
let k: CGFloat = 17
let arrow = CGMutablePath()
arrow.addLines(between: pts.map { CGPoint(x: tip.x + $0.x * k, y: tip.y - $0.y * k) })
arrow.closeSubpath()
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: rgb(0x000000, 0.45))
ctx.addPath(arrow); ctx.setFillColor(rgb(0xFFFFFF)); ctx.fillPath()
ctx.restoreGState()
ctx.addPath(arrow); ctx.setStrokeColor(rgb(0x111111)); ctx.setLineWidth(14); ctx.setLineJoin(.round); ctx.strokePath()

// Write iconset + icns.
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon.iconset")
try? FileManager.default.removeItem(at: tmp)
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
let big = ctx.makeImage()!
for s in [16, 32, 128, 256, 512] {
    for m in [1, 2] {
        let px = s * m
        let c = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.interpolationQuality = .high
        c.draw(big, in: CGRect(x: 0, y: 0, width: px, height: px))
        let rep = NSBitmapImageRep(cgImage: c.makeImage()!)
        let name = m == 1 ? "icon_\(s)x\(s).png" : "icon_\(s)x\(s)@2x.png"
        try! rep.representation(using: .png, properties: [:])!.write(to: tmp.appendingPathComponent(name))
    }
}
try! NSBitmapImageRep(cgImage: big).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "Resources/AppIcon.png"))
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", tmp.path, "-o", "Resources/AppIcon.icns"]
try! p.run(); p.waitUntilExit()
print("Resources/AppIcon.icns")
