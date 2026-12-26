import Foundation

public let kiwariVersion = "0.1.0"

/// Plan sheet as SVG at a real scale: open it, print it, and 1:100 is 1:100.
public enum SVGExporter {
    public static func export(_ d: PlanDrawing, scale: Double = 100, theme: Theme = .paper, title: String? = nil) -> String {
        let b = d.bounds.inset(by: -600)
        let w = b.size.x / scale, h = b.size.y / scale
        func f(_ v: Double) -> String { Expr.format(v.rounded(3)) }
        func pt(_ p: Vec2) -> String { "\(f((p.x - b.min.x) / scale)) \(f((b.max.y - p.y) / scale))" }
        func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;") }
        var s = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(f(w))mm\" height=\"\(f(h))mm\" viewBox=\"0 0 \(f(w)) \(f(h))\" font-family=\"Helvetica Neue, Hiragino Sans, Noto Sans CJK JP, sans-serif\">\n"
        s += "<title>\(esc(title ?? d.level.name))</title>\n<rect width=\"100%\" height=\"100%\" fill=\"\(theme.background.hex)\"/>\n"
        func paint(_ p: Primitive) -> String {
            var a = ""
            if let i = p.fill { let c = theme.color(i); a += " fill=\"\(c.hex)\"" + (c.a < 1 ? " fill-opacity=\"\(f(c.a))\"" : "") } else { a += " fill=\"none\"" }
            if let i = p.stroke {
                a += " stroke=\"\(theme.color(i).hex)\" stroke-width=\"\(f(p.weight))\""
                if !p.dash.isEmpty { a += " stroke-dasharray=\"\(p.dash.map(f).joined(separator: " "))\"" }
            }
            return a
        }
        var layer: String?
        for p in d.primitives {
            if p.layer != layer { if layer != nil { s += "</g>\n" }; s += "<g data-layer=\"\(p.layer)\">\n"; layer = p.layer }
            let id = p.element.map { " data-id=\"\(esc($0))\"" } ?? ""
            switch p.shape {
            case .polygon(let loops): s += "<path\(id) fill-rule=\"evenodd\" d=\"" + loops.map { "M" + $0.map(pt).joined(separator: "L") + "Z" }.joined() + "\"\(paint(p))/>\n"
            case .polyline(let l): s += "<path\(id) d=\"M" + l.map(pt).joined(separator: "L") + "\"\(paint(p))/>\n"
            case .arc(let c, let r, let a0, let a1):
                if a1 - a0 > 2 * .pi - 1e-6 {
                    let q = pt(c).split(separator: " "); s += "<circle\(id) cx=\"\(q[0])\" cy=\"\(q[1])\" r=\"\(f(r / scale))\"\(paint(p))/>\n"
                } else { s += "<path\(id) d=\"M\(pt(c + .polar(a0, r)))A\(f(r / scale)) \(f(r / scale)) 0 \(a1 - a0 > .pi ? 1 : 0) 0 \(pt(c + .polar(a1, r)))\"\(paint(p))/>\n" }
            case .text(let t, let at, let size, let align, let angle, let bold):
                let q = pt(at).split(separator: " ")
                let rot = angle == 0 ? "" : " transform=\"rotate(\(f(-angle * 180 / .pi)) \(q[0]) \(q[1]))\""
                s += "<text\(id) x=\"\(q[0])\" y=\"\(q[1])\" dy=\"0.35em\" font-size=\"\(f(size * 1.35 / scale))\" text-anchor=\"\(["start", "middle", "end"][align + 1])\" paint-order=\"stroke\" stroke=\"\(theme.background.hex)\" stroke-opacity=\"0.75\" stroke-width=\"\(f(size * 0.28 / scale))\" stroke-linejoin=\"round\"\(bold ? " font-weight=\"600\"" : "")\(paint(p))\(rot)>\(esc(t))</text>\n"
            }
        }
        if layer != nil { s += "</g>\n" }
        return s + "</svg>\n"
    }
}

/// R12 DXF: the dialect every CAD program reads. Units are millimetres, one layer per primitive layer.
public enum DXFExporter {
    public static func export(_ d: PlanDrawing) -> String {
        var s = ""
        func g(_ code: Int, _ v: String) { s += "\(code)\n\(v)\n" }
        func n(_ v: Double) -> String { String(format: "%.4f", v) }
        func text(_ t: String) -> String { t.unicodeScalars.map { $0.value < 128 ? String($0) : $0.value > 0xFFFF ? "?" : String(format: "\\U+%04X", $0.value) }.joined().replacingOccurrences(of: "\n", with: " ") }
        let colors: [String: Int] = ["WALL": 7, "GLASS": 4, "WINDOW": 4, "DOOR": 3, "ROOM": 8, "TEXT": 7, "DIM": 8, "GRID": 1, "STAIR": 8, "FURNITURE": 9, "SITE": 92, "ROOF": 8, "COLUMN": 7]
        g(0, "SECTION"); g(2, "HEADER"); g(9, "$ACADVER"); g(1, "AC1009"); g(9, "$INSUNITS"); g(70, "4")
        g(9, "$EXTMIN"); g(10, n(d.bounds.min.x)); g(20, n(d.bounds.min.y)); g(9, "$EXTMAX"); g(10, n(d.bounds.max.x)); g(20, n(d.bounds.max.y)); g(0, "ENDSEC")
        let layers = d.primitives.reduce(into: [String]()) { if !$0.contains($1.layer) { $0.append($1.layer) } }
        g(0, "SECTION"); g(2, "TABLES")
        g(0, "TABLE"); g(2, "LTYPE"); g(70, "2")
        g(0, "LTYPE"); g(2, "CONTINUOUS"); g(70, "0"); g(3, "Solid"); g(72, "65"); g(73, "0"); g(40, "0.0")
        g(0, "LTYPE"); g(2, "DASHED"); g(70, "0"); g(3, "Dashed"); g(72, "65"); g(73, "2"); g(40, "300.0"); g(49, "200.0"); g(49, "-100.0"); g(0, "ENDTAB")
        g(0, "TABLE"); g(2, "LAYER"); g(70, "\(layers.count)")
        for l in layers { g(0, "LAYER"); g(2, l); g(70, "0"); g(62, "\(colors[l] ?? 7)"); g(6, "CONTINUOUS") }
        g(0, "ENDTAB"); g(0, "ENDSEC")
        g(0, "SECTION"); g(2, "ENTITIES")
        func poly(_ l: [Vec2], closed: Bool, _ p: Primitive) {
            g(0, "POLYLINE"); g(8, p.layer); if !p.dash.isEmpty { g(6, "DASHED") }; g(66, "1"); g(10, "0.0"); g(20, "0.0"); g(30, "0.0"); g(70, closed ? "1" : "0")
            for q in l { g(0, "VERTEX"); g(8, p.layer); g(10, n(q.x)); g(20, n(q.y)); g(30, "0.0") }
            g(0, "SEQEND"); g(8, p.layer)
        }
        for p in d.primitives {
            switch p.shape {
            case .polygon(let loops): loops.forEach { poly($0, closed: true, p) }
            case .polyline(let l):
                if l.count == 2 { g(0, "LINE"); g(8, p.layer); if !p.dash.isEmpty { g(6, "DASHED") }; g(10, n(l[0].x)); g(20, n(l[0].y)); g(11, n(l[1].x)); g(21, n(l[1].y)) } else if l.count > 2 { poly(l, closed: false, p) }
            case .arc(let c, let r, let a0, let a1):
                let full = a1 - a0 > 2 * .pi - 1e-6
                g(0, full ? "CIRCLE" : "ARC"); g(8, p.layer); g(10, n(c.x)); g(20, n(c.y)); g(40, n(r))
                if !full { g(50, n(a0 * 180 / .pi)); g(51, n(a1 * 180 / .pi)) }
            case .text(let t, let at, let size, let align, let angle, _):
                g(0, "TEXT"); g(8, p.layer); g(10, n(at.x)); g(20, n(at.y)); g(40, n(size)); g(1, text(t)); g(50, n(angle * 180 / .pi))
                g(72, "\(align + 1)"); g(11, n(at.x)); g(21, n(at.y)); g(73, "2")
            }
        }
        g(0, "ENDSEC"); g(0, "EOF")
        return s
    }
}
