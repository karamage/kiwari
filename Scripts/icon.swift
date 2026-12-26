// Draws the app icon: a plan corner in ink, with the agent's vermilion wall joining it.
// swift Scripts/icon.swift out.iconset
import AppKit
let out = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
func draw(_ px: Int) -> Data {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let c = NSGraphicsContext.current!.cgContext
    c.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    c.addPath(CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)); c.clip()
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [CGColor(srgbRed: 0.98, green: 0.965, blue: 0.93, alpha: 1), CGColor(srgbRed: 0.90, green: 0.87, blue: 0.81, alpha: 1)] as CFArray, locations: nil)!
    c.drawLinearGradient(g, start: CGPoint(x: 0, y: 924), end: CGPoint(x: 0, y: 100), options: [])
    // Module grid.
    c.setStrokeColor(CGColor(srgbRed: 0.3, green: 0.25, blue: 0.2, alpha: 0.10)); c.setLineWidth(4)
    for i in 1..<6 { let v = 100 + CGFloat(i) * 824 / 6; c.move(to: CGPoint(x: v, y: 100)); c.addLine(to: CGPoint(x: v, y: 924)); c.move(to: CGPoint(x: 100, y: v)); c.addLine(to: CGPoint(x: 924, y: v)) }
    c.strokePath()
    let ink = CGColor(srgbRed: 0.13, green: 0.14, blue: 0.17, alpha: 1), red = CGColor(srgbRed: 0.90, green: 0.33, blue: 0.17, alpha: 1)
    c.setLineWidth(74); c.setLineJoin(.miter); c.setStrokeColor(ink)
    c.addLines(between: [CGPoint(x: 560, y: 275), CGPoint(x: 275, y: 275), CGPoint(x: 275, y: 749), CGPoint(x: 749, y: 749), CGPoint(x: 749, y: 512)]); c.strokePath()
    // Door leaf and swing.
    c.setLineWidth(20); c.move(to: CGPoint(x: 749, y: 512)); c.addLine(to: CGPoint(x: 540, y: 512)); c.strokePath()
    c.setLineWidth(10); c.addArc(center: CGPoint(x: 749, y: 512), radius: 209, startAngle: .pi, endAngle: .pi * 1.5, clockwise: false); c.strokePath()
    c.setStrokeColor(red); c.setLineWidth(74); c.move(to: CGPoint(x: 540, y: 275)); c.addLine(to: CGPoint(x: 786, y: 275)); c.strokePath()
    return r.representation(using: .png, properties: [:])!
}
for (n, s) in [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)] {
    try draw(n * s).write(to: URL(fileURLWithPath: "\(out)/icon_\(n)x\(n)\(s == 2 ? "@2x" : "").png"))
}
