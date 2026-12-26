import Foundation
import CoreGraphics
import CoreText
import simd
import KiwariCore

/// Draws a `PlanDrawing` with CoreGraphics: the same code paints the canvas, PNGs and PDF sheets.
public enum PlanPainter {
    public static func cg(_ c: RGBA, _ alpha: Double = 1) -> CGColor { CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a * alpha) }

    /// `toView` maps model mm to the context. `paper` is the size of one paper millimetre in context units.
    public static func draw(_ d: PlanDrawing, in ctx: CGContext, toView t: CGAffineTransform, paper: CGFloat, theme: Theme, alpha: Double = 1,
                            override: ((Primitive) -> Ink?)? = nil) {
        let scale = hypot(t.a, t.b)
        func pt(_ p: Vec2) -> CGPoint { CGPoint(x: p.x, y: p.y).applying(t) }
        ctx.setLineJoin(.miter); ctx.setLineCap(.butt)
        for p in d.primitives {
            let ink = override?(p)
            if case .text(let s, let at, let size, let align, let angle, let bold) = p.shape {
                let px = size * scale * 1.35
                guard px > 4 else { continue }
                text(s, at: pt(at), size: px, align: align, angle: angle, bold: bold, color: cg(theme.color(ink ?? p.fill ?? .text), alpha),
                     halo: ["GRID", "DIM", "NOTE"].contains(p.layer) ? nil : cg(theme.background, 0.7 * alpha), in: ctx)
                continue
            }
            let path = CGMutablePath()
            switch p.shape {
            case .polygon(let loops): for l in loops where l.count > 1 { path.addLines(between: l.map(pt)); path.closeSubpath() }
            case .polyline(let l): if l.count > 1 { path.addLines(between: l.map(pt)) }
            case .arc(let c, let r, let a0, let a1): path.addArc(center: CGPoint(x: c.x, y: c.y), radius: r, startAngle: a0, endAngle: a1, clockwise: false, transform: t)
            case .text: break
            }
            if let f = p.fill { ctx.addPath(path); ctx.setFillColor(cg(theme.color(ink ?? f), alpha)); ctx.fillPath(using: .evenOdd) }
            if let s = p.stroke {
                ctx.addPath(path); ctx.setStrokeColor(cg(theme.color(ink ?? s), alpha)); ctx.setLineWidth(max(0.35, p.weight * paper))
                ctx.setLineDash(phase: 0, lengths: p.dash.map { $0 * paper }); ctx.strokePath()
                if !p.dash.isEmpty { ctx.setLineDash(phase: 0, lengths: []) }
            }
        }
    }

    public static func text(_ s: String, at p: CGPoint, size: CGFloat, align: Int = 0, angle: Double = 0, bold: Bool = false, color: CGColor, halo: CGColor? = nil, in ctx: CGContext) {
        let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, "ja" as CFString) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        func line(_ attrs: [CFString: Any]) -> CTLine {
            CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, s as CFString, attrs.merging([kCTFontAttributeName: font]) { a, _ in a } as CFDictionary)!)
        }
        let l = line([kCTForegroundColorAttributeName: color])
        let w = CTLineGetTypographicBounds(l, nil, nil, nil)
        ctx.saveGState()
        // Text stays upright whether or not the context is flipped.
        let flipped = ctx.ctm.d * ctx.ctm.a < 0
        ctx.translateBy(x: p.x, y: p.y)
        if flipped { ctx.scaleBy(x: 1, y: -1) }
        ctx.rotate(by: angle)
        ctx.textMatrix = .identity
        let origin = CGPoint(x: align < 0 ? 0 : align > 0 ? -w : -w / 2, y: -CTFontGetCapHeight(font) / 2)
        if let halo {
            ctx.setTextDrawingMode(.stroke); ctx.setLineWidth(size * 0.22); ctx.setLineJoin(.round); ctx.setStrokeColor(halo)
            ctx.textPosition = origin; CTLineDraw(line([kCTForegroundColorFromContextAttributeName: true, kCTStrokeColorAttributeName: halo]), ctx)
        }
        ctx.setTextDrawingMode(.fill); ctx.textPosition = origin
        CTLineDraw(l, ctx)
        ctx.restoreGState()
    }

    /// Bitmap of a plan, sized to its bounds.
    public static func image(_ d: PlanDrawing, width: Int, theme: Theme = .paper, override: ((Primitive) -> Ink?)? = nil) throws -> CGImage {
        let b = d.bounds.inset(by: -400), w = max(64, min(width, 6000)), k = Double(w) / b.size.x, h = max(64, min(8000, Int(b.size.y * k)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw RenderError.failed("bitmap") }
        ctx.setFillColor(cg(theme.background)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        draw(d, in: ctx, toView: CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: -b.min.x * k, ty: -b.min.y * k), paper: CGFloat(w) / 1600 * 5, theme: theme, override: override)
        guard let i = ctx.makeImage() else { throw RenderError.failed("bitmap") }
        return i
    }
}

/// Drawing set as a multi-page A3 PDF: plans to scale, elevations, sections, area table.
public enum SheetSet {
    static let mm: CGFloat = 72 / 25.4
    static let page = CGRect(x: 0, y: 0, width: 420 * mm, height: 297 * mm)

    public static func pdf(_ c: Compiled, renderer: Renderer) throws -> Data {
        let data = NSMutableData()
        var box = page
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle: c.building.title] as CFDictionary) else { throw RenderError.failed("pdf") }
        let area = CGRect(x: 15 * mm, y: 32 * mm, width: 390 * mm, height: 250 * mm)
        let total = c.plans.count + 2
        var number = 0
        func sheet(_ title: String, _ scale: String, _ body: () throws -> Void) rethrows {
            number += 1
            ctx.beginPDFPage(nil)
            try body()
            frame(ctx, c, title: title, scale: scale, number: number, total: total)
            ctx.endPDFPage()
        }

        var options = PlanDrawing.Options(); options.notes = false
        for p in c.plans {
            guard let d = PlanDrawing(c, level: p.level.id, options: options) else { continue }
            let s = fit(d.bounds.size, area)
            sheet("\(p.level.name) Plan", "1:\(Int(s))") {
                let k = mm / s, mid = d.bounds.center
                PlanPainter.draw(d, in: ctx, toView: CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: area.midX - mid.x * k, ty: area.midY - mid.y * k), paper: mm, theme: .paper)
                north(ctx, c, at: CGPoint(x: area.maxX - 14 * mm, y: area.maxY - 14 * mm))
                scaleBar(ctx, s, at: CGPoint(x: area.minX + 4 * mm, y: area.minY + 3 * mm))
            }
        }

        let meshes = c.solids(SolidOptions(site: true)).filter { m in !(m.kind == .item && m.parts.contains { $0.material == "leaf" || $0.material == "black" }) || c.building.items.first { $0.id == m.id }?.base == 0 }
        renderer.load(meshes)
        var style = RenderStyle(); style.sun = SIMD3(-0.5, -0.55, 0.65); style.paper = true
        /// Orthographic view at a drawing scale into a rectangle.
        func ortho(_ view: Camera.View, _ rect: CGRect, _ s: Double, _ style: RenderStyle, _ title: String) throws {
            var cam = renderer.camera(view, north: c.building.site?.north ?? 90, aspect: Float(rect.width / rect.height))
            cam.distance = Float(rect.height / mm * s / 1000 / 2) / tan(cam.fov * .pi / 360)
            var st = style
            let b = cam.back
            // Light every facade from its upper left.
            let l = -cam.right * 0.55 + b * 0.75 + SIMD3<Float>(0, 0, 0.75)
            st.sun = l
            let img = try renderer.image(width: Int(rect.width / mm * 9), height: Int(rect.height / mm * 9), camera: cam, style: st)
            ctx.draw(img, in: rect)
            PlanPainter.text(title, at: CGPoint(x: rect.minX + 3 * mm, y: rect.minY + 4 * mm), size: 10, align: -1, bold: true, color: PlanPainter.cg(RGBA(0x222222)), in: ctx)
        }
        let w = area.width / 2 - 2 * mm, h = area.height / 2 - 2 * mm
        let cells = [CGRect(x: area.minX, y: area.midY + 2 * mm, width: w, height: h), CGRect(x: area.midX + 2 * mm, y: area.midY + 2 * mm, width: w, height: h),
                     CGRect(x: area.minX, y: area.minY, width: w, height: h), CGRect(x: area.midX + 2 * mm, y: area.minY, width: w, height: h)]
        let extent = renderer.focusHigh - renderer.focusLow
        let s = fit(Vec2(Double(max(extent.x, extent.y)) * 1000 + 1500, Double(extent.z) * 1000 + 1500), cells[0])
        try sheet("Elevations", "1:\(Int(s))") {
            for (i, v) in [Camera.View.south, .east, .north, .west].enumerated() { try ortho(v, cells[i], s, style, v.rawValue.capitalized + " elevation") }
        }
        try sheet("Sections & Areas", "1:\(Int(s))") {
            // Slightly off centre, so the cut never runs along a ridge or a middle wall.
            let mid = renderer.focusLow + (renderer.focusHigh - renderer.focusLow) * 0.44, look = renderer.camera(.south, north: c.building.site?.north ?? 90).back, side = renderer.camera(.east, north: c.building.site?.north ?? 90).back
            var a = style; a.clip = SIMD4(look, dot(look, mid)); a.ground = true
            try ortho(.south, cells[0], s, a, "Section A–A")
            a.clip = SIMD4(side, dot(side, mid))
            try ortho(.east, cells[1], s, a, "Section B–B")
            table(ctx, Schedule.all(c)[0], in: cells[2]); table(ctx, Schedule.all(c)[1], in: cells[3], columns: ["name", "level", "area_m2", "jo", "ceiling"])
        }
        ctx.closePDF()
        return data as Data
    }

    /// Largest usual scale at which `size` mm fits.
    static func fit(_ size: Vec2, _ r: CGRect) -> Double {
        let need = max(size.x / (r.width / mm), size.y / (r.height / mm))
        return [20, 30, 50, 60, 75, 100, 125, 150, 200, 250, 300, 400, 500, 600, 1000, 2000, 5000].first { $0 >= need } ?? need.rounded(.up)
    }
    private static let black = PlanPainter.cg(RGBA(0x222222)), gray = PlanPainter.cg(RGBA(0x777777))

    private static func frame(_ ctx: CGContext, _ c: Compiled, title: String, scale: String, number: Int, total: Int) {
        ctx.setStrokeColor(black); ctx.setLineWidth(0.7 * mm)
        ctx.stroke(page.insetBy(dx: 10 * mm, dy: 10 * mm))
        ctx.setLineWidth(0.25 * mm)
        ctx.strokeLineSegments(between: [CGPoint(x: 10 * mm, y: 26 * mm), CGPoint(x: 410 * mm, y: 26 * mm)])
        let y = 18 * mm
        for x in [150.0, 270, 320, 370] { ctx.strokeLineSegments(between: [CGPoint(x: x * mm, y: 10 * mm), CGPoint(x: x * mm, y: 26 * mm)]) }
        func cell(_ x: CGFloat, _ label: String, _ v: String, _ size: CGFloat = 12) {
            PlanPainter.text(label, at: CGPoint(x: x * mm, y: y + 4.6 * mm), size: 6, align: -1, color: gray, in: ctx)
            PlanPainter.text(v, at: CGPoint(x: x * mm, y: y - 1.5 * mm), size: size, align: -1, bold: true, color: black, in: ctx)
        }
        cell(14, "PROJECT", c.building.title, 14); cell(154, "DRAWING", title); cell(274, "SCALE (A3)", scale); cell(324, "RULES", c.building.rules); cell(374, "SHEET", "\(number) / \(total)")
    }
    private static func north(_ ctx: CGContext, _ c: Compiled, at p: CGPoint) {
        let a = (c.building.site?.north ?? 90) * .pi / 180, r = 7 * mm
        func q(_ d: Double, _ k: CGFloat) -> CGPoint { CGPoint(x: p.x + cos(a + d) * r * k, y: p.y + sin(a + d) * r * k) }
        ctx.setStrokeColor(black); ctx.setLineWidth(0.2 * mm); ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
        ctx.setFillColor(black); ctx.addLines(between: [q(0, 1), q(2.6, 0.75), q(.pi, 0.35)]); ctx.fillPath()
        PlanPainter.text("N", at: q(0, 1.35), size: 9, bold: true, color: black, in: ctx)
    }
    private static func scaleBar(_ ctx: CGContext, _ s: Double, at p: CGPoint) {
        let unit = s > 150 ? 5000.0 : 1000.0, w = unit / s * mm
        for i in 0..<5 {
            let r = CGRect(x: p.x + CGFloat(i) * w, y: p.y, width: w, height: 1.4 * mm)
            ctx.setFillColor(i % 2 == 0 ? black : CGColor(gray: 1, alpha: 1)); ctx.fill(r)
            ctx.setStrokeColor(black); ctx.setLineWidth(0.15 * mm); ctx.stroke(r)
        }
        for i in [0, 5] { PlanPainter.text("\(Int(Double(i) * unit / 1000))" + (i == 5 ? " m" : ""), at: CGPoint(x: p.x + CGFloat(i) * w, y: p.y + 3.4 * mm), size: 7, color: black, in: ctx) }
    }
    private static func table(_ ctx: CGContext, _ s: Schedule, in r: CGRect, columns: [String]? = nil) {
        let idx = (columns ?? s.columns).compactMap { s.columns.firstIndex(of: $0) }
        let rows = s.rows, row = min(5.6 * mm, (r.height - 12 * mm) / CGFloat(rows.count + 1)), w = min(r.width - 10 * mm, 34 * mm * CGFloat(idx.count)), x = r.minX + 5 * mm
        var y = r.maxY - 6 * mm
        PlanPainter.text(s.title, at: CGPoint(x: x, y: y), size: 10, align: -1, bold: true, color: black, in: ctx)
        y -= 6 * mm
        for (i, line) in ([s.columns] + rows).enumerated() {
            for (k, j) in idx.enumerated() { PlanPainter.text(line[j], at: CGPoint(x: x + CGFloat(k) * w / CGFloat(idx.count), y: y), size: min(8, row / mm * 1.6), align: -1, bold: i == 0, color: i == 0 ? gray : black, in: ctx) }
            ctx.setStrokeColor(PlanPainter.cg(RGBA(0xCCCCCC))); ctx.setLineWidth(0.1 * mm)
            ctx.strokeLineSegments(between: [CGPoint(x: x, y: y - row / 2), CGPoint(x: x + w, y: y - row / 2)])
            y -= row
        }
    }
}
