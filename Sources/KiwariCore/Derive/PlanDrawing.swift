import Foundation

/// Meaning of a line or fill. A `Theme` turns it into colour.
public enum Ink: Hashable, Sendable {
    case poche, wallLine, lowWall, glass, opening, stair, furniture, slab, roof, column
    case text, subtleText, dimension, grid, site, ground, note
    case room(String)
    case added, removed, changed, selection
}

public struct Primitive: Sendable {
    public enum Shape: Sendable {
        /// Even-odd filled loops.
        case polygon([[Vec2]])
        case polyline([Vec2])
        /// Counter-clockwise from `start` to `end`, radians.
        case arc(Vec2, radius: Double, start: Double, end: Double)
        /// `size` is cap-ish height in model mm. `align` −1 left, 0 centre, 1 right.
        case text(String, at: Vec2, size: Double, align: Int, angle: Double, bold: Bool)
    }
    public var layer: String
    public var element: String?
    public var shape: Shape
    public var fill: Ink?
    public var stroke: Ink?
    /// Line weight in paper millimetres.
    public var weight: Double
    /// Dash pattern in paper millimetres.
    public var dash: [Double]

    public init(layer: String, element: String?, shape: Shape, fill: Ink?, stroke: Ink?, weight: Double, dash: [Double]) {
        self.layer = layer; self.element = element; self.shape = shape; self.fill = fill; self.stroke = stroke; self.weight = weight; self.dash = dash
    }
}

public struct RGBA: Sendable, Equatable {
    public var r: Double, g: Double, b: Double, a: Double
    public init(_ hex: Int, _ a: Double = 1) {
        r = Double(hex >> 16 & 255) / 255; g = Double(hex >> 8 & 255) / 255; b = Double(hex & 255) / 255; self.a = a
    }
    public var hex: String { String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded())) }
}

public struct Theme: Sendable {
    public var dark: Bool
    public static let paper = Theme(dark: false)
    public static let ide = Theme(dark: true)
    public var background: RGBA { dark ? RGBA(0x15181C) : RGBA(0xFFFFFF) }

    static let roomHue: [String: Int] = [
        "living": 0xE9B872, "dining": 0xE9B872, "ldk": 0xE9B872, "kitchen": 0xE39A6B, "bedroom": 0x8FB3D9, "japanese": 0xB7C27A, "study": 0x9AA5DB,
        "bath": 0x74C2C9, "washroom": 0x74C2C9, "toilet": 0x74C2C9, "entrance": 0xC9B7A2, "corridor": 0xB9B6B0, "closet": 0xB9B6B0, "stairs": 0xB9B6B0,
        "garage": 0xA9A9A9, "terrace": 0xA8C69F, "office": 0x9AA5DB, "meeting": 0xC49AD6, "shop": 0xE9B872,
    ]
    public func color(_ i: Ink) -> RGBA {
        switch i {
        case .poche, .column: dark ? RGBA(0xD8DEE6) : RGBA(0x2B2E33)
        case .wallLine: dark ? RGBA(0xF4F7FA) : RGBA(0x111111)
        case .lowWall: dark ? RGBA(0x5B6673) : RGBA(0xC9CCD1)
        case .glass: dark ? RGBA(0x6FC3DF) : RGBA(0x2F8FB3)
        case .opening: dark ? RGBA(0xB8C2CE) : RGBA(0x33373C)
        case .stair: dark ? RGBA(0x8E99A6) : RGBA(0x55595F)
        case .furniture: dark ? RGBA(0x77828F) : RGBA(0x8B9096)
        case .slab, .roof: dark ? RGBA(0x5B6673) : RGBA(0x9BA0A6)
        case .text: dark ? RGBA(0xF1F4F7) : RGBA(0x1B1D20)
        case .subtleText: dark ? RGBA(0x9CA7B3) : RGBA(0x6A6F76)
        case .dimension: dark ? RGBA(0x7C8794) : RGBA(0x7A7F86)
        case .grid: dark ? RGBA(0xC9705B, 0.8) : RGBA(0xC2553D)
        case .site: dark ? RGBA(0x7FA35F) : RGBA(0x5F8A42)
        case .ground: dark ? RGBA(0x7FA35F, 0.10) : RGBA(0x9DBB7F, 0.22)
        case .note: RGBA(0xF2A33A)
        case .room(let use): RGBA(Self.roomHue[use] ?? 0xB9B6B0, dark ? 0.16 : 0.20)
        case .added: RGBA(0x35C26B); case .removed: RGBA(0xF0524F); case .changed: RGBA(0xF2A33A)
        case .selection: RGBA(0x2F8CFF)
        }
    }
}

/// Resolution-independent floor plan. Screen, PDF, PNG, SVG and DXF all draw this.
public struct PlanDrawing: Sendable {
    public struct Options: Sendable {
        public var furniture = true, dimensions = true, labels = true, grids = true, site = true, notes = true
        public var ids = false
        public init() {}
    }
    public var level: Level
    public var primitives: [Primitive] = []
    /// Extent of drawn content.
    public var bounds: Bounds2

    public init?(_ c: Compiled, level id: String, options o: Options = Options()) {
        guard let plan = c.plan(id) else { return nil }
        level = plan.level
        let b = c.building
        bounds = c.bounds ?? Bounds2(min: .zero, max: Vec2(5000, 5000))
        let core = bounds

        // Ground, site, slabs
        if o.site, let s = b.site, s.boundary.count > 2 {
            let lowest = b.levels.first?.id == id
            add("SITE", "site", .polygon([s.boundary]), fill: lowest ? .ground : nil, stroke: .site, 0.35, dash: [6, 1.5, 1, 1.5])
        }
        for s in b.slabs where s.level == id && s.boundary.count > 2 {
            add("SLAB", s.id, .polygon(c.region(of: s).outline), stroke: .slab, 0.13)
        }
        for r in plan.rooms {
            add("ROOM", r.id, .polygon([r.face.net] + r.face.netHoles), fill: .room(r.room.use))
        }

        // Stairs of this level, and the ones arriving from below
        for s in c.stairs {
            let here = s.stair.level == id, arriving = b.levelAbove(s.stair.level)?.id == id
            guard here || arriving else { continue }
            for st in s.steps {
                let cut = here ? st.top > 1500 : st.top < s.stair.rise - 2300
                add("STAIR", s.stair.id, .polygon([st.polygon]), stroke: .stair, 0.13, dash: cut ? [1.2, 0.9] : [])
            }
            if s.path.count > 1 {
                let start = s.path[0]
                add("STAIR", s.stair.id, .polyline(s.path), stroke: .stair, 0.18)
                add("STAIR", s.stair.id, .arc(start, radius: 45, start: 0, end: 2 * .pi), fill: .stair)
                let e = s.path[s.path.count - 1], d = (e - s.path[s.path.count - 2]).normalized
                add("STAIR", s.stair.id, .polyline([e - d * 160 + d.left * 90, e, e - d * 160 - d.left * 90]), stroke: .stair, 0.18)
                let first = (s.path[1] - start).normalized
                if o.labels { // beside the walking line, clear of the room names next to the stair
                    add("STAIR", s.stair.id, .text(here ? "UP" : "DN", at: here ? start + first * 130 + first.left * 230 : e - d * 330 + d.left * 230, size: 150, align: 0, angle: 0, bold: false), fill: .stair)
                }
            }
        }
        if o.furniture { for i in b.items where i.level == id { symbol(i) } }

        // Walls: cut solids as one clean union, minus openings
        let ops = b.openings.filter { b.levelOf[$0.id] == id }
        func hole(_ op: Opening) -> [Vec2]? {
            guard let w = b.wall(op.wall), op.width > 0 else { return nil }
            let t = w.thickness / 2 + 2
            return [w.point(at: op.at - op.width / 2, side: -t), w.point(at: op.at + op.width / 2, side: -t),
                    w.point(at: op.at + op.width / 2, side: t), w.point(at: op.at - op.width / 2, side: t)]
        }
        let holes = ops.compactMap(hole)
        let low = plan.footprints.filter { $0.wall.style == .low }, solid = plan.footprints.filter { $0.wall.style == .interior || $0.wall.style == .exterior }
        if !low.isEmpty { add("WALL", nil, .polygon(Region(low.map(\.polygon), .difference, solid.map(\.polygon) + holes).outline), fill: .lowWall, stroke: .wallLine, 0.13) }
        if !solid.isEmpty { add("WALL", nil, .polygon(Region(solid.map(\.polygon), .difference, holes).outline), fill: .poche, stroke: .wallLine, 0.25) }
        for f in plan.footprints where f.wall.style == .glass {
            add("GLASS", f.wall.id, .polygon(Region([f.polygon], .difference, holes).outline), stroke: .glass, 0.18)
            add("GLASS", f.wall.id, .polyline([f.wall.from, f.wall.to]), stroke: .glass, 0.25)
        }
        for w in b.walls where w.level == id && w.style == .virtual { add("WALL-VIRTUAL", w.id, .polyline([w.from, w.to]), stroke: .slab, 0.13, dash: [1, 1.5]) }
        for op in ops { if let w = b.wall(op.wall) { opening(op, w) } }
        for k in b.columns where k.level == id { add("COLUMN", k.id, .polygon([k.footprint]), fill: .column, stroke: .wallLine, 0.18) }
        for k in b.blocks where k.level == id && k.boundary.count > 2 { add("BLOCK", k.id, .polygon([k.boundary]), stroke: .furniture, 0.18) }
        for x in b.beams where x.level == id {
            let n = (x.to - x.from).normalized.left * (x.width / 2)
            add("BEAM", x.id, .polygon([[x.from - n, x.to - n, x.to + n, x.from + n]]), stroke: .stair, 0.13, dash: [3, 1.2])
        }
        for r in b.rails where r.level == id { add("RAIL", r.id, .polyline(r.path), stroke: .opening, 0.25) }
        for r in c.roofs where r.roof.level == id { add("ROOF", r.roof.id, .polygon([r.outline]), stroke: .roof, 0.13, dash: [4, 1.5]) }

        if o.labels {
            for r in plan.rooms {
                let ext = Bounds2(r.face.net)!.size, small = min(ext.x, ext.y) < 1300 || r.area < 3.5
                let size = small ? 135.0 : 230.0
                // Turn the label in slim vertical rooms.
                let est = Double(r.room.name.unicodeScalars.reduce(0) { $0 + ($1.value > 0x2E80 ? 10 : 6) }) / 10 * size
                let up = est > ext.x * 0.95 && ext.y > ext.x
                let off = up ? Vec2(-size * 0.75, 0) : Vec2(0, size * 0.75)
                add("TEXT", r.id, .text(r.room.name, at: r.label + off, size: size, align: 0, angle: up ? .pi / 2 : 0, bold: true), fill: .text)
                add("TEXT", r.id, .text(String(format: "%.1f m²", r.area) + (small ? "" : String(format: "  %.1f帖", r.jo)), at: r.label - off, size: size * 0.68, align: 0, angle: up ? .pi / 2 : 0, bold: false), fill: .subtleText)
            }
        }
        if o.ids {
            for w in b.walls where w.level == id { add("ID", w.id, .text(w.id, at: w.point(at: w.length / 2, side: w.thickness / 2 + 110), size: 130, align: 0, angle: 0, bold: true), fill: .selection) }
            for op in ops { if let w = b.wall(op.wall) { add("ID", op.id, .text(op.id, at: w.point(at: op.at, side: -w.thickness / 2 - 120), size: 115, align: 0, angle: 0, bold: false), fill: .added) } }
            for r in plan.rooms { add("ID", r.id, .text(r.id, at: r.label - Vec2(0, 430), size: 130, align: 0, angle: 0, bold: true), fill: .changed) }
            for i in b.items where i.level == id { add("ID", i.id, .text(i.id, at: i.at, size: 115, align: 0, angle: 0, bold: false), fill: .note) }
        }
        if o.dimensions { dimensions(plan, core) }
        if o.grids {
            for g in b.grids {
                let d = (g.from - g.to).normalized
                add("GRID", g.id, .polyline([g.from, g.to]), stroke: .grid, 0.13, dash: [8, 1.5, 1, 1.5])
                add("GRID", g.id, .arc(g.from + d * 260, radius: 260, start: 0, end: 2 * .pi), stroke: .grid, 0.18)
                add("GRID", g.id, .text(g.name, at: g.from + d * 260, size: 220, align: 0, angle: 0, bold: true), fill: .grid)
            }
        }
        if o.notes {
            for n in b.notes where !n.resolved {
                guard let p = c.anchor(of: n), p.level == id else { continue }
                add("NOTE", n.id, .arc(p.at, radius: 170, start: 0, end: 2 * .pi), fill: .note)
                add("NOTE", n.id, .text("!", at: p.at, size: 230, align: 0, angle: 0, bold: true), fill: .poche)
            }
        }
        for p in primitives {
            let pts: [Vec2]
            switch p.shape {
            case .polygon(let l): pts = l.flatMap { $0 }
            case .polyline(let l): pts = l
            case .arc(let c, let r, _, _): pts = [c - Vec2(r, r), c + Vec2(r, r)]
            case .text(_, let at, let s, _, _, _): pts = [at - Vec2(s, s), at + Vec2(s, s)]
            }
            if let x = Bounds2(pts) { bounds = bounds.union(x) }
        }
    }

    private mutating func add(_ layer: String, _ id: String?, _ s: Primitive.Shape, fill: Ink? = nil, stroke: Ink? = nil, _ weight: Double = 0.18, dash: [Double] = []) {
        primitives.append(Primitive(layer: layer, element: id, shape: s, fill: fill, stroke: stroke, weight: weight, dash: dash))
    }

    private mutating func opening(_ o: Opening, _ w: Wall) {
        let t = w.thickness / 2, u0 = o.at - o.width / 2, u1 = o.at + o.width / 2
        func p(_ u: Double, _ v: Double) -> Vec2 { w.point(at: u, side: v) }
        let L = o.isDoor ? "DOOR" : "WINDOW"
        func sashes(_ weight: Double) {
            let q = o.width / Double(o.leaves)
            for i in 0..<o.leaves {
                let v = o.track(i) == 0 ? 16.0 : -16, a = u0 + Double(i) * q
                add(L, o.id, .polyline([p(max(u0, a - 25), v), p(min(u1, a + q + 25), v)]), stroke: o.isDoor ? .opening : .glass, weight)
            }
        }
        if !o.isDoor {
            add(L, o.id, .polygon([[p(u0, -t), p(u1, -t), p(u1, t), p(u0, t)]]), stroke: .opening, 0.13)
            if o.type == "sliding" { sashes(0.25) } else { add(L, o.id, .polyline([p(u0, 0), p(u1, 0)]), stroke: .glass, 0.25) }
            if o.type == "casement" { add(L, o.id, .polyline([p(u0, t), p((u0 + u1) / 2, t + o.width * 0.25), p(u1, t)]), stroke: .opening, 0.1, dash: [1, 0.8]) }
            return
        }
        for u in [u0, u1] { add(L, o.id, .polyline([p(u, -t), p(u, t)]), stroke: .opening, 0.18) }
        let s: Double = o.opensLeft ? 1 : -1, d = w.direction, n = d.left * s
        func leaf(_ hinge: Vec2, _ along: Vec2, _ r: Double) {
            add(L, o.id, .polyline([hinge, hinge + n * r]), stroke: .opening, 0.3)
            let a = along.angle, b = n.angle
            // Quarter arc between closed and open position, always emitted CCW.
            let ccw = along.cross(n) > 0
            var from = ccw ? a : b, to = ccw ? b : a
            while to < from { to += 2 * .pi }
            if to - from > .pi { swap(&from, &to); to += 2 * .pi }
            add(L, o.id, .arc(hinge, radius: r, start: from, end: to), stroke: .opening, 0.1)
        }
        switch o.type {
        case "double": leaf(p(u0, s * t), d, o.width / 2); leaf(p(u1, s * t), -d, o.width / 2)
        case "sliding":
            if o.leaves == 1 {
                // One leaf hung on the face of the wall, dashed where it slides to.
                let v = s * (t + 25), open = o.hingeAtStart ? -o.width : o.width
                add(L, o.id, .polyline([p(u0, v), p(u1, v)]), stroke: .opening, 0.3)
                add(L, o.id, .polyline([p(u0 + open, v), p(u1 + open, v)]), stroke: .opening, 0.1, dash: [1, 0.8])
            } else { sashes(0.3) }
        case "folding":
            let q = o.width / 4
            add(L, o.id, .polyline([p(u0, 0), p(u0 + q, s * q), p(u0 + 2 * q, 0), p(u0 + 3 * q, s * q), p(u1, 0)]), stroke: .opening, 0.25)
        case "opening": for v in [-t, t] { add(L, o.id, .polyline([p(u0, v), p(u1, v)]), stroke: .slab, 0.1, dash: [1, 1]) }
        default: leaf(p(o.hingeAtStart ? u0 : u1, s * t), o.hingeAtStart ? d : -d, o.width)
        }
    }

    private mutating func symbol(_ i: Item) {
        let w = i.width, d = i.depth, r = i.rotation * .pi / 180
        func q(_ x: Double, _ y: Double) -> Vec2 { i.at + Vec2(x, y).rotated(r) }
        func rect(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) { add("FURNITURE", i.id, .polygon([[q(x0, y0), q(x1, y0), q(x1, y1), q(x0, y1)]]), stroke: .furniture, 0.13) }
        func line(_ p: [Vec2]) { add("FURNITURE", i.id, .polyline(p), stroke: .furniture, 0.13) }
        func circle(_ c: Vec2, _ r: Double) { add("FURNITURE", i.id, .arc(c, radius: r, start: 0, end: 2 * .pi), stroke: .furniture, 0.13) }
        let x = w / 2, y = d / 2
        switch i.type {
        case "round_table", "plant": circle(i.at, x)
        case "tree":
            let n = 22
            add("PLANTING", i.id, .polygon([(0..<n).map { k in i.at + .polar(Double(k) * 2 * .pi / Double(n), x * (k % 2 == 0 ? 1 : 0.86)) }]), fill: .ground, stroke: .site, 0.13)
            circle(i.at, 60)
            return
        case "person": circle(i.at, x)
        default: rect(-x, -y, x, y)
        }
        switch i.type {
        case "bed": rect(-x + 150, y - 480, x - 150, y - 120); line([q(-x, y - 600), q(x, y - 600)])
        case "double_bed": rect(-x + 90, y - 480, -60, y - 120); rect(60, y - 480, x - 90, y - 120); line([q(-x, y - 600), q(x, y - 600)])
        case "sofa": rect(-x + 160, -y, x - 160, y - 200); line([q(0, -y), q(0, y - 200)])
        case "kitchen", "island":
            rect(-x + w * 0.16, -y + d * 0.2, -x + w * 0.16 + min(700, w * 0.28), y - d * 0.25)
            for k in 0..<3 { circle(q(-x + w * 0.67 + (k == 2 ? 120 : Double(k) * 240), k == 2 ? y * 0.55 : -y * 0.2), k == 2 ? 60 : 95) }
        case "toilet": rect(-x, y - 180, x, y); circle(q(0, -90), w * 0.4)
        case "bath": rect(-x + 80, -y + 80, x - 80, y - 80)
        case "basin": circle(q(0, -20), min(w, d) * 0.32)
        case "washer": circle(i.at, w * 0.35)
        case "fridge", "closet", "shelf": line([q(-x, -y), q(x, y)]); if i.type != "shelf" { line([q(-x, y), q(x, -y)]) }
        case "chair": line([q(-x, y - 60), q(x, y - 60)])
        case "tv": rect(-x + w * 0.08, -25, x - w * 0.08, 25)
        case "car": rect(-x + 110, -y + d * 0.26, x - 110, y - d * 0.26); line([q(-x + 110, -y + d * 0.26), q(-x + 40, -y + d * 0.16), q(x - 40, -y + d * 0.16), q(x - 110, -y + d * 0.26)])
        default: break
        }
    }

    /// Chain and overall dimensions around the building.
    private mutating func dimensions(_ plan: LevelPlan, _ core: Bounds2) {
        let walls = plan.footprints.map(\.wall)
        guard let ext = Bounds2(walls.flatMap { [$0.from, $0.to] }) else { return }
        let vertical = walls.filter { abs($0.direction.x) < 0.02 }, horizontal = walls.filter { abs($0.direction.y) < 0.02 }
        func unique(_ v: [Double]) -> [Double] { v.sorted().reduce(into: []) { l, x in if x - (l.last ?? -.infinity) > 60 { l.append(x) } } }
        let mid = ext.center
        let near = 750.0, far = 1250.0
        let text = 170.0
        func chain(_ vals: [Double], horizontal h: Bool, at pos: Double, from edge: Double) {
            guard vals.count > 1 else { return }
            func pt(_ v: Double, _ q: Double) -> Vec2 { h ? Vec2(v, q) : Vec2(q, v) }
            add("DIM", nil, .polyline([pt(vals[0], pos), pt(vals[vals.count - 1], pos)]), stroke: .dimension, 0.13)
            for v in vals {
                add("DIM", nil, .polyline([pt(v, edge), pt(v, pos)]), stroke: .dimension, 0.05)
                add("DIM", nil, .arc(pt(v, pos), radius: 28, start: 0, end: 2 * .pi), fill: .dimension)
            }
            for i in 0..<(vals.count - 1) {
                let m = (vals[i] + vals[i + 1]) / 2
                let label = Self.grouped(vals[i + 1] - vals[i])
                let tight = vals[i + 1] - vals[i] < Double(label.count) * text * 0.62
                add("DIM", nil, .text(label, at: pt(m, pos + (h ? 1 : -1) * text * 0.75), size: tight ? text * 0.68 : text, align: 0, angle: h ? 0 : .pi / 2, bold: false), fill: .dimension)
            }
        }
        let o = core
        let bottom = unique(vertical.filter { min($0.from.y, $0.to.y) < mid.y }.map(\.from.x) + [ext.min.x, ext.max.x])
        let top = unique(vertical.filter { max($0.from.y, $0.to.y) > mid.y }.map(\.from.x) + [ext.min.x, ext.max.x])
        let left = unique(horizontal.filter { min($0.from.x, $0.to.x) < mid.x }.map(\.from.y) + [ext.min.y, ext.max.y])
        let right = unique(horizontal.filter { max($0.from.x, $0.to.x) > mid.x }.map(\.from.y) + [ext.min.y, ext.max.y])
        chain(bottom, horizontal: true, at: o.min.y - near, from: o.min.y - 200)
        if bottom.count > 2 { chain([ext.min.x, ext.max.x], horizontal: true, at: o.min.y - far, from: o.min.y - near) }
        if top != bottom { chain(top, horizontal: true, at: o.max.y + near, from: o.max.y + 200) }
        chain(left, horizontal: false, at: o.min.x - near, from: o.min.x - 200)
        if left.count > 2 { chain([ext.min.y, ext.max.y], horizontal: false, at: o.min.x - far, from: o.min.x - near) }
        if right != left { chain(right, horizontal: false, at: o.max.x + near, from: o.max.x + 200) }
    }

    static func grouped(_ v: Double) -> String {
        let s = String(Int(v.rounded()))
        guard s.count > 3 else { return s }
        return s.dropLast(3) + "," + s.suffix(3)
    }
}

extension Compiled {
    /// Representative plan position of any element.
    public func position(of id: String) -> (level: String, at: Vec2)? {
        let b = building
        guard let lv = b.levelOf[id] ?? (id == "site" ? b.levels.first?.id : nil) else { return nil }
        if let w = b.wall(id) { return (lv, w.from.lerp(w.to, 0.5)) }
        if let o = b.openings.first(where: { $0.id == id }), let w = b.wall(o.wall) { return (lv, w.point(at: o.at)) }
        if let r = b.rooms.first(where: { $0.id == id }) { return (lv, rooms.first { $0.id == id }?.label ?? r.at) }
        if let x = b.items.first(where: { $0.id == id }) { return (lv, x.at) }
        if let x = b.columns.first(where: { $0.id == id }) { return (lv, x.at) }
        if let x = b.beams.first(where: { $0.id == id }) { return (lv, x.from.lerp(x.to, 0.5)) }
        if let x = b.stairs.first(where: { $0.id == id }) { return (lv, x.at) }
        let poly = b.slabs.first { $0.id == id }?.boundary ?? b.roofs.first { $0.id == id }?.boundary
            ?? b.blocks.first { $0.id == id }?.boundary ?? b.rails.first { $0.id == id }?.path ?? (id == "site" ? b.site?.boundary : nil)
        return poly.flatMap { Bounds2($0) }.map { (lv, $0.center) }
    }
    public func anchor(of n: Note) -> (level: String, at: Vec2)? {
        if let a = n.about, let p = position(of: a) { return p }
        if let at = n.at, let l = n.level ?? building.levels.first?.id { return (l, at) }
        return nil
    }
}
