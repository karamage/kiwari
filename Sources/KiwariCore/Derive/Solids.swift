import Foundation

/// 3D geometry of one element, split by material.
public struct ElementMesh: Sendable, Identifiable {
    public var id: String
    public var kind: Kind
    public var level: String
    public var parts: [(material: String, mesh: Mesh)]
    /// How this piece opens. Only set with `SolidOptions.movable`.
    public var motion: Motion?
    public var merged: Mesh { parts.reduce(into: Mesh()) { $0.append($1.mesh) } }
}

/// A door leaf or sash going from closed to open.
public enum Motion: Sendable, Equatable { case swing(pivot: Vec2, angle: Double), slide(Vec2) }

extension ElementMesh {
    /// The piece opened by `k`, 0…1.
    public func opened(_ k: Double) -> ElementMesh {
        guard let motion, k > 0 else { return self }
        var e = self
        e.parts = parts.map { part in
            (part.material, part.mesh.mapped { p in
                switch motion {
                case .swing(let c, let a): Vec3(c + (p.xy - c).rotated(a * k), p.z)
                case .slide(let d): Vec3(p.xy + d * k, p.z)
                }
            })
        }
        return e
    }
}

public struct SolidOptions: Sendable {
    public var levels: Set<String>?
    public var roofs = true
    public var furniture = true
    public var site = true
    /// Flat ceilings over rooms. Off outside of interior views, where they would hide the rooms.
    public var ceilings = false
    /// Gives every leaf that opens a mesh of its own, with the id of its door or window.
    public var movable = false
    public init(levels: Set<String>? = nil, roofs: Bool = true, furniture: Bool = true, site: Bool = true) {
        self.levels = levels; self.roofs = roofs; self.furniture = furniture; self.site = site
    }
}

extension Compiled {
    /// Builds all element meshes.
    public func solids(_ o: SolidOptions = SolidOptions()) -> [ElementMesh] {
        let b = building
        var out: [ElementMesh] = []
        let elevation = Dictionary(b.levels.map { ($0.id, $0.elevation) }, uniquingKeysWith: { a, _ in a })
        func visible(_ level: String) -> Bool { o.levels?.contains(level) ?? true }
        func add(_ id: String, _ kind: Kind, _ level: String, _ parts: [(String, Mesh)], _ motion: Motion? = nil) {
            let p = parts.filter { !$0.1.isEmpty }
            if !p.isEmpty { out.append(ElementMesh(id: id, kind: kind, level: level, parts: p.map { (material: $0.0, mesh: $0.1) }, motion: motion)) }
        }

        if o.site, let s = b.site, s.boundary.count > 2 {
            var m = Mesh()
            let covered = b.slabs.filter { $0.type == "ground" }.map(\.boundary)
            m.prism(Region([s.boundary], .difference, covered), -200, -20)
            add("site", .site, "", [("grass", m)])
        }
        for plan in plans where visible(plan.level.id) {
            let z = plan.level.elevation
            for f in plan.footprints {
                add(f.wall.id, .wall, plan.level.id, [(f.wall.style == .glass ? "glass" : f.wall.material, wallMesh(f, z))]
                    + (f.wall.style == .glass ? [("darkmetal", glassFrame(f, z))] : []))
                for op in b.openings(in: f.wall.id) {
                    let kind = op.isDoor ? Kind.door : .window
                    guard o.movable, op.passage != nil else { add(op.id, kind, plan.level.id, openingParts(op, f.wall, z)); continue }
                    let (fixed, leaves) = movingParts(op, f.wall, z)
                    add(op.id, kind, plan.level.id, fixed)
                    for l in leaves { add(op.id, kind, plan.level.id, l.parts, l.motion) }
                }
            }
            let wells = stairs.filter { s in b.levelAbove(s.stair.level)?.id == plan.level.id }.flatMap { $0.steps.map(\.polygon) }
            for r in plan.rooms where r.room.use != "void" {
                var m = Mesh()
                for (p, q, s) in Region([r.face.net], .difference, r.face.netHoles + wells).triangles {
                    m.triangle(Vec3(p, z + 4), Vec3(q, z + 4), Vec3(s, z + 4))
                }
                var ceiling = Mesh()
                if o.ceilings, !["stairs", "terrace"].contains(r.room.use) {
                    let h = z + min(r.room.ceiling, plan.level.height)
                    for (p, q, s) in Region([r.face.net], .difference, r.face.netHoles).triangles { ceiling.triangle(Vec3(p, h), Vec3(s, h), Vec3(q, h)) }
                }
                add(r.id, .room, plan.level.id, [(r.room.floor, m), ("white", ceiling)])
            }
        }
        for s in b.slabs where visible(s.level) && s.boundary.count > 2 && (s.type != "ground" || o.site) {
            let top = (elevation[s.level] ?? 0) + s.offset
            var m = Mesh()
            m.prism(region(of: s), top - s.thickness, top)
            add(s.id, .slab, s.level, [(s.material, m)])
        }
        for c in b.columns where visible(c.level) {
            let z = (elevation[c.level] ?? 0) + c.base
            var m = Mesh(); m.prism(c.footprint, z, z + c.height)
            add(c.id, .column, c.level, [(c.material, m)])
        }
        for x in b.beams where visible(x.level) {
            let z = (elevation[x.level] ?? 0) + x.top, n = (x.to - x.from).normalized.left * (x.width / 2)
            var m = Mesh(); m.prism([x.from - n, x.to - n, x.to + n, x.from + n], z - x.depth, z)
            add(x.id, .beam, x.level, [(x.material, m)])
        }
        if o.roofs { for r in roofs where visible(r.roof.level) { add(r.roof.id, .roof, r.roof.level, [(r.roof.material, roofMesh(r))]) } }
        for s in stairs where visible(s.stair.level) {
            let z = elevation[s.stair.level] ?? 0
            var m = Mesh()
            for st in s.steps { m.prism(st.polygon, z + max(0, st.top - (st.isLanding ? 180 : s.stair.riser + 60)), z + st.top) }
            add(s.stair.id, .stair, s.stair.level, [(s.stair.material, m)])
        }
        for r in b.rails where visible(r.level) { add(r.id, .rail, r.level, [(r.material, railMesh(r, (elevation[r.level] ?? 0) + r.base))]) }
        for k in b.blocks where visible(k.level) && k.boundary.count > 2 {
            let z = (elevation[k.level] ?? 0) + k.base
            var m = Mesh(); m.prism(k.boundary, z, z + k.height)
            add(k.id, .block, k.level, [(k.material, m)])
        }
        if o.furniture {
            for i in b.items where visible(i.level) {
                let z = (elevation[i.level] ?? 0) + i.base, r = i.rotation * .pi / 180
                add(i.id, .item, i.level, Furniture.parts(i).map { ($0.0, $0.1.mapped { p in
                    let q = p.xy.rotated(r) + i.at
                    return Vec3(q, p.z + z)
                }) })
            }
        }
        return out
    }

    // MARK: walls

    private func wallMesh(_ f: WallFootprint, _ z: Double) -> Mesh {
        let w = f.wall, t = w.thickness / 2, L = w.length
        var m = Mesh()
        let lo = max(f.rightStart, f.leftStart, 0), hi = min(f.rightEnd, f.leftEnd, L)
        let holes = building.openings(in: w.id).compactMap { o -> (u0: Double, u1: Double, z0: Double, z1: Double)? in
            let u0 = max(lo, o.at - o.width / 2), u1 = min(hi, o.at + o.width / 2)
            guard u1 - u0 > 1, o.height > 1 else { return nil }
            return (u0, u1, z + w.base + o.sill, z + w.base + o.sill + o.height)
        }
        var cuts = holes.flatMap { [$0.u0, $0.u1] }
        if w.followsRoof {
            for r in roofs where r.roof.level == w.level { cuts += r.breaks(w.from, w.to).map { $0 * L } }
        }
        cuts = cuts.filter { $0 > lo + 0.5 && $0 < hi - 0.5 }.sorted()
            .reduce(into: [Double]()) { list, u in if u - (list.last ?? -.infinity) > 0.5 { list.append(u) } }
        let z0 = z + w.base
        func top(_ u: Double, _ v: Double) -> Double { wallTop(w, w.point(at: u, side: v), elevation: z) }

        for side in [-1.0, 1.0] {
            let v = side * t
            let us = [side < 0 ? f.rightStart : f.leftStart] + cuts + [side < 0 ? f.rightEnd : f.leftEnd]
            for k in 0..<(us.count - 1) {
                let a = us[k], b = us[k + 1], mid = (a + b) / 2
                let pa = w.point(at: a, side: v), pb = w.point(at: b, side: v)
                let ta = top(a, v), tb = top(b, v)
                // Solid intervals of this strip: full height minus the openings that span it.
                var floor = z0
                func strip(_ la: Double, _ lb: Double, _ ha: Double, _ hb: Double) {
                    guard ha - la > 0.5 || hb - lb > 0.5 else { return }
                    let (A, B, C, D) = (Vec3(pa, la), Vec3(pb, lb), Vec3(pb, hb), Vec3(pa, ha))
                    if side < 0 { m.quad(A, B, C, D) } else { m.quad(B, A, D, C) }
                }
                for h in holes.filter({ $0.u0 < mid && mid < $0.u1 }).sorted(by: { $0.z0 < $1.z0 }) {
                    strip(floor, floor, min(h.z0, ta), min(h.z0, tb)); floor = max(floor, h.z1)
                }
                strip(floor, floor, ta, tb)
                m.edge(Vec3(pa, ta), Vec3(pb, tb)); m.edge(Vec3(pa, z0), Vec3(pb, z0))
            }
        }
        for h in holes {
            func p(_ u: Double, _ s: Double, _ z: Double) -> Vec3 { Vec3(w.point(at: u, side: s * t), min(z, top(u, s * t))) }
            m.quad(p(h.u0, -1, h.z0), p(h.u0, 1, h.z0), p(h.u0, 1, h.z1), p(h.u0, -1, h.z1))
            m.quad(p(h.u1, 1, h.z0), p(h.u1, -1, h.z0), p(h.u1, -1, h.z1), p(h.u1, 1, h.z1))
            if h.z0 > z0 + 1 { m.quad(p(h.u0, -1, h.z0), p(h.u1, -1, h.z0), p(h.u1, 1, h.z0), p(h.u0, 1, h.z0)) }
            if h.z1 < top((h.u0 + h.u1) / 2, 0) - 1 { m.quad(p(h.u0, 1, h.z1), p(h.u1, 1, h.z1), p(h.u1, -1, h.z1), p(h.u0, -1, h.z1)) }
            for s in [-1.0, 1.0] {
                let c = [p(h.u0, s, h.z0), p(h.u1, s, h.z0), p(h.u1, s, h.z1), p(h.u0, s, h.z1)]
                for i in 0..<4 { m.edge(c[i], c[(i + 1) % 4]) }
            }
        }
        // Top and bottom, strip by strip so that sloped tops follow the roof.
        let rs = [f.rightStart] + cuts + [f.rightEnd], ls = [f.leftStart] + cuts + [f.leftEnd]
        for k in 0..<(rs.count - 1) {
            var ring = [(rs[k], -t), (rs[k + 1], -t)]
            if k == rs.count - 2, f.joinedEnd { ring.append((L, 0)) }
            ring += [(ls[k + 1], t), (ls[k], t)]
            if k == 0, f.joinedStart { ring.append((0, 0)) }
            let mid = (rs[k] + rs[k + 1]) / 2
            let open = holes.filter { $0.u0 < mid && mid < $0.u1 }
            let pt = ring.map { w.point(at: $0.0, side: $0.1) }, tz = ring.map { top($0.0, $0.1) }
            let capTop = !open.contains { $0.z1 >= (tz.min() ?? 0) - 1 }, capBottom = !open.contains { $0.z0 <= z0 + 1 }
            for i in 1..<(ring.count - 1) {
                if capTop { m.triangle(Vec3(pt[0], tz[0]), Vec3(pt[i], tz[i]), Vec3(pt[i + 1], tz[i + 1])) }
                if capBottom { m.triangle(Vec3(pt[0], z0), Vec3(pt[i + 1], z0), Vec3(pt[i], z0)) }
            }
        }
        // Ends.
        for (atStart, joined, smooth, r, l) in [(true, f.joinedStart, f.smoothStart, f.rightStart, f.leftStart), (false, f.joinedEnd, f.smoothEnd, f.rightEnd, f.leftEnd)] {
            var line = [(r, -t)]
            if joined { line.append((atStart ? 0 : L, 0)) }
            line.append((l, t))
            for i in 0..<(line.count - 1) {
                let p = line[i], q = line[i + 1]
                let a = w.point(at: p.0, side: p.1), b = w.point(at: q.0, side: q.1)
                let (A, B, C, D) = (Vec3(a, z0), Vec3(b, z0), Vec3(b, top(q.0, q.1)), Vec3(a, top(p.0, p.1)))
                if atStart { m.quad(B, A, D, C) } else { m.quad(A, B, C, D) }
            }
            if !smooth { for (u, v) in [(r, -t), (l, t)] {
                let p = w.point(at: u, side: v)
                m.edge(Vec3(p, z0), Vec3(p, top(u, v)))
            } }
        }
        return m
    }

    private func glassFrame(_ f: WallFootprint, _ z: Double) -> Mesh {
        let w = f.wall, z0 = z + w.base, z1 = z0 + w.height
        var m = Mesh()
        func bar(_ u0: Double, _ u1: Double, _ a: Double, _ b: Double) {
            let t = w.thickness / 2 + 5
            m.prism([w.point(at: u0, side: -t), w.point(at: u1, side: -t), w.point(at: u1, side: t), w.point(at: u0, side: t)], a, b)
        }
        bar(0, w.length, z0, z0 + 50); bar(0, w.length, z1 - 50, z1)
        let n = max(1, Int((w.length / 1200).rounded()))
        for i in 0...n {
            let u = min(max(25, w.length * Double(i) / Double(n)), w.length - 25)
            bar(u - 25, u + 25, z0 + 50, z1 - 50)
        }
        return m
    }

    // MARK: openings

    private func openingParts(_ o: Opening, _ w: Wall, _ z: Double) -> [(String, Mesh)] {
        let u0 = o.at - o.width / 2, z0 = z + w.base + o.sill, W = o.width, H = o.height
        guard W > 100, H > 100, o.type != "opening" else { return [] }
        /// Box in opening space: along, across, up.
        func bar(_ m: inout Mesh, _ u: Double, _ v: Double, _ zz: Double, _ du: Double, _ dv: Double, _ dz: Double) {
            m.prism([w.point(at: u0 + u, side: v), w.point(at: u0 + u + du, side: v), w.point(at: u0 + u + du, side: v + dv), w.point(at: u0 + u, side: v + dv)], z0 + zz, z0 + zz + dz)
        }
        var frame = Mesh(), leaf = Mesh(), glass = Mesh()
        let t = w.thickness / 2 + 8, fw = 35.0
        bar(&frame, 0, -t, 0, fw, 2 * t, H); bar(&frame, W - fw, -t, 0, fw, 2 * t, H); bar(&frame, fw, -t, H - fw, W - 2 * fw, 2 * t, fw)
        if o.isDoor {
            let leaves = o.leaves, slides = o.type == "sliding"
            let lw = (W - 2 * fw) / Double(leaves)
            for i in 0..<leaves {
                bar(&leaf, fw + Double(i) * lw + 2, slides && o.track(i) == 1 ? 5 : -20, 5, lw - 4, 34, H - fw - 8)
                let handle = leaves == 1 ? (o.hingeAtStart ? lw - 90 : 60) : (i < leaves / 2 ? lw - 70 : 40)
                for s: Double in [-34, 14 + (slides && o.track(i) == 1 ? 25 : 0)] { bar(&frame, fw + Double(i) * lw + handle, s, H * 0.47, 28, 20, 150) }
            }
            return [("darkmetal", frame), (o.material, leaf)]
        }
        bar(&frame, fw, -t, 0, W - 2 * fw, 2 * t, fw)
        let panes = o.leaves
        let pw = (W - 2 * fw) / Double(panes)
        for i in 1..<max(panes, 1) + 0 where panes > 1 { bar(&frame, fw + Double(i) * pw - 20, -22, fw, 40, 44, H - 2 * fw) }
        bar(&glass, fw, -4, fw, W - 2 * fw, 8, H - 2 * fw)
        return [("darkmetal", frame), ("glass", glass)]
    }

    /// The same opening, taken apart into what stays and what moves.
    private func movingParts(_ o: Opening, _ w: Wall, _ z: Double) -> (fixed: [(String, Mesh)], leaves: [(parts: [(String, Mesh)], motion: Motion)]) {
        guard o.type != "opening" else { return ([], []) }
        let u0 = o.at - o.width / 2, z0 = z + w.base + o.sill, W = o.width, H = o.height, t = w.thickness / 2 + 8, fw = 35.0
        func bar(_ m: inout Mesh, _ u: Double, _ v: Double, _ zz: Double, _ du: Double, _ dv: Double, _ dz: Double) {
            m.prism([w.point(at: u0 + u, side: v), w.point(at: u0 + u + du, side: v), w.point(at: u0 + u + du, side: v + dv), w.point(at: u0 + u, side: v + dv)], z0 + zz, z0 + zz + dz)
        }
        var frame = Mesh()
        bar(&frame, 0, -t, 0, fw, 2 * t, H); bar(&frame, W - fw, -t, 0, fw, 2 * t, H); bar(&frame, fw, -t, H - fw, W - 2 * fw, 2 * t, fw)
        if !o.isDoor { bar(&frame, fw, -t, 0, W - 2 * fw, 2 * t, 12) }
        var fixed = [("darkmetal", frame)], out: [(parts: [(String, Mesh)], motion: Motion)] = []
        let n = o.leaves, lw = (W - 2 * fw) / Double(n), slides = o.type == "sliding"
        for i in 0..<n {
            let u = fw + Double(i) * lw, v = slides && o.track(i) == 1 ? 5.0 : -20
            var parts: [(String, Mesh)]
            if o.isDoor {
                var leaf = Mesh(), handle = Mesh()
                bar(&leaf, u + 2, v, 5, lw - 4, slides ? 22 : 34, H - fw - 8)
                let h = n == 1 ? (o.hingeAtStart ? lw - 90 : 60) : (i < n / 2 ? lw - 70 : 40)
                for s in slides ? [v - 5, v + 22] : [v - 14, v + 34] { bar(&handle, u + h, s, H * 0.47, 28, slides ? 5 : 20, 150) }
                parts = [(o.material, leaf), ("darkmetal", handle)]
            } else {
                var sash = Mesh(), pane = Mesh()
                bar(&sash, u, v, 14, 38, 22, H - fw - 16); bar(&sash, u + lw - 38, v, 14, 38, 22, H - fw - 16)
                bar(&sash, u + 38, v, 14, lw - 76, 22, 45); bar(&sash, u + 38, v, H - fw - 47, lw - 76, 22, 45)
                bar(&pane, u + 38, v + 8, 59, lw - 76, 6, H - fw - 106)
                parts = [("darkmetal", sash), ("glass", pane)]
            }
            if slides {
                if let s = o.sliders.first(where: { $0.leaf == i }) { out.append((parts, .slide(w.direction * (s.by * (lw - 20))))) } else { fixed += parts }
            } else {
                let atStart = n == 1 ? o.hingeAtStart : i < n / 2
                let pivot = w.point(at: u0 + (atStart ? u : u + lw), side: o.opensLeft ? v + 34 : v)
                out.append((parts, .swing(pivot: pivot, angle: (atStart == o.opensLeft ? 1 : -1) * 88 * .pi / 180)))
            }
        }
        return (fixed, out)
    }

    // MARK: roofs and rails

    private func roofMesh(_ r: RoofShape) -> Mesh {
        var m = Mesh()
        let t = r.roof.thickness
        for (plane, polygon) in r.facets {
            let p = Geo.simplify(polygon)
            for (a, b, c) in Region([p]).triangles {
                m.triangle(Vec3(a, plane.z(a) + t), Vec3(b, plane.z(b) + t), Vec3(c, plane.z(c) + t))
                m.triangle(Vec3(a, plane.z(a)), Vec3(c, plane.z(c)), Vec3(b, plane.z(b)))
            }
            let q = Geo.ccw(p)
            for i in q.indices {
                let a = q[i], b = q[(i + 1) % q.count]
                m.edge(Vec3(a, plane.z(a) + t), Vec3(b, plane.z(b) + t))
                guard Geo.distance(a.lerp(b, 0.5), toPolygon: r.outline) < 1 else { continue }
                m.quad(Vec3(a, plane.z(a)), Vec3(b, plane.z(b)), Vec3(b, plane.z(b) + t), Vec3(a, plane.z(a) + t))
                m.edge(Vec3(a, plane.z(a)), Vec3(b, plane.z(b)))
                m.edge(Vec3(a, plane.z(a)), Vec3(a, plane.z(a) + t))
            }
        }
        return m
    }

    private func railMesh(_ r: Rail, _ z: Double) -> Mesh {
        var m = Mesh()
        for i in 0..<max(0, r.path.count - 1) {
            let a = r.path[i], b = r.path[i + 1], d = (b - a).normalized, n = d.left, L = a.distance(to: b)
            func bar(_ u0: Double, _ u1: Double, _ half: Double, _ z0: Double, _ z1: Double) {
                m.prism([a + d * u0 - n * half, a + d * u1 - n * half, a + d * u1 + n * half, a + d * u0 + n * half], z + z0, z + z1)
            }
            bar(0, L, 20, r.height - 40, r.height)
            bar(0, L, 10, 80, 100)
            let count = max(1, Int((L / 110).rounded(.up)))
            for k in 0...count { let u = min(L - 6, max(6, L * Double(k) / Double(count))); bar(u - 6, u + 6, 6, 0, r.height - 40) }
        }
        return m
    }
}

/// Simple recognisable furniture. Local space: centred, back at +Y, floor at z = 0.
enum Furniture {
    static func parts(_ i: Item) -> [(String, Mesh)] {
        let w = i.width, d = i.depth, h = i.height, x = -w / 2, y = -d / 2
        var a = Mesh(), b = Mesh(), c = Mesh()
        switch i.type {
        case "bed", "double_bed":
            a.box(x, y, 0, w, d, h * 0.45); a.box(x, d / 2 - 40, h * 0.45, w, 40, h * 0.9)
            b.box(x + 20, y + 20, h * 0.45, w - 40, d - 70, h * 0.5)
            let n = i.type == "bed" ? 1 : 2, pw = (w - 100) / Double(n)
            for k in 0..<n { b.box(x + 50 + Double(k) * pw + 25, d / 2 - 460, h * 0.95, pw - 50, 340, 90) }
            c.box(x + 10, y + 10, h * 0.95, w - 20, d * 0.62, 35)
            return [("wood", a), ("white", b), ("fabric", c)]
        case "sofa":
            a.box(x, y, 90, w, d, h * 0.32); a.box(x, d / 2 - 200, 90 + h * 0.32, w, 200, h - 90 - h * 0.32)
            a.box(x, y, 90 + h * 0.32, 160, d - 200, h * 0.22); a.box(w / 2 - 160, y, 90 + h * 0.32, 160, d - 200, h * 0.22)
            let n = max(1, Int((w / 800).rounded())), pw = (w - 320) / Double(n)
            for k in 0..<n { b.box(x + 165 + Double(k) * pw, y + 10, 90 + h * 0.32, pw - 10, d - 215, 110) }
            for (px, py) in [(x + 40, y + 40), (w / 2 - 80, y + 40), (x + 40, d / 2 - 80), (w / 2 - 80, d / 2 - 80)] { c.box(px, py, 0, 40, 40, 90) }
            return [("fabric", a), ("fabric", b), ("darkwood", c)]
        case "table", "desk":
            a.box(x, y, h - 35, w, d, 35)
            for (px, py) in [(x + 30, y + 30), (w / 2 - 85, y + 30), (x + 30, d / 2 - 85), (w / 2 - 85, d / 2 - 85)] { b.box(px, py, 0, 55, 55, h - 35) }
            return [("wood", a), ("darkwood", b)]
        case "round_table":
            a.cylinder(.zero, radius: w / 2, h - 35, h, sides: 32); b.cylinder(.zero, radius: 45, 30, h - 35, sides: 12); b.cylinder(.zero, radius: w * 0.28, 0, 30, sides: 24)
            return [("wood", a), ("darkwood", b)]
        case "chair":
            let s = h * 0.55
            a.box(x, y, s - 40, w, d, 40); a.box(x, d / 2 - 30, s, w, 30, h - s)
            for (px, py) in [(x, y), (w / 2 - 35, y), (x, d / 2 - 35), (w / 2 - 35, d / 2 - 35)] { b.box(px, py, 0, 35, 35, s - 40) }
            return [("wood", a), ("darkwood", b)]
        case "kitchen", "island":
            a.box(x, y + 20, 0, w, d - 20, h - 40); b.box(x - 5, y - 5, h - 40, w + 10, d + 5, 40)
            c.box(x + w * 0.16, y + d * 0.2, h, min(700, w * 0.28), d * 0.55, 6)
            c.box(x + w * 0.62, y + d * 0.2, h, min(600, w * 0.25), d * 0.6, 8)
            c.box(x + w * 0.16 + min(700, w * 0.28) / 2 - 15, y + d * 0.8, h, 30, 30, 260)
            return [("white", a), ("stone", b), ("black", c)]
        case "fridge": a.box(x, y, 20, w, d, h - 20); b.box(x + 4, y - 6, h * 0.42, w - 8, 6, 12); b.box(x + w - 60, y - 28, h * 0.5, 18, 28, h * 0.25); return [("metal", a), ("black", b)]
        case "toilet":
            a.box(-w * 0.45, d / 2 - 180, 0, w * 0.9, 180, h * 0.95); a.box(-w * 0.32, y + 60, 0, w * 0.64, d - 240, 330)
            a.prism((0..<20).map { let t = Double($0) * .pi / 10; return Vec2(cos(t) * w * 0.47, y + (d - 180) * 0.5 + sin(t) * (d - 180) * 0.5) }, 330, 400)
            return [("white", a)]
        case "bath":
            let t = 70.0
            a.box(x, y, 0, w, t, h); a.box(x, d / 2 - t, 0, w, t, h); a.box(x, y + t, 0, t, d - 2 * t, h); a.box(w / 2 - t, y + t, 0, t, d - 2 * t, h)
            a.box(x + t, y + t, 0, w - 2 * t, d - 2 * t, 80); b.box(x + t, y + t, h * 0.75, w - 2 * t, d - 2 * t, 5)
            return [("white", a), ("water", b)]
        case "basin":
            a.box(x, y, 0, w, d, 780); b.box(x + w * 0.2, y + d * 0.15, 780, w * 0.6, d * 0.55, 60)
            c.box(x + 20, d / 2 - 25, 1000, w - 40, 25, max(200, h - 1000))
            return [("wood", a), ("white", b), ("tile", c)]
        case "washer":
            a.box(x, y, 0, w, d, h); b.box(-w * 0.3, y - 12, h * 0.3, w * 0.6, 12, w * 0.6)
            return [("white", a), ("black", b)]
        case "tv": a.box(x, y, 0, w, d, h * 0.38); b.box(x + w * 0.08, -20, h * 0.42, w * 0.84, 40, h * 0.58); return [("wood", a), ("black", b)]
        case "shelf":
            a.box(x, y, 0, 25, d, h); a.box(w / 2 - 25, y, 0, 25, d, h); a.box(x + 25, d / 2 - 12, 0, w - 50, 12, h)
            let n = max(2, Int(h / 360))
            for k in 0...n { a.box(x + 25, y, (h - 25) * Double(k) / Double(n), w - 50, d - 12, 25) }
            for k in 0..<n { b.box(x + 45, y + 40, (h - 25) * Double(k) / Double(n) + 25, (w - 90) * (0.45 + 0.4 * abs(sin(Double(k) * 2.3))), d - 80, h / Double(n) * 0.62) }
            return [("wood", a), ("accent", b)]
        case "plant":
            a.cylinder(.zero, radius: w * 0.32, 0, h * 0.28, sides: 14); b.blob(Vec3(0, 0, h * 0.66), radius: min(w * 0.62, h * 0.34), seed: 3)
            return [("concrete", a), ("leaf", b)]
        case "tree":
            a.cylinder(.zero, radius: 70, 0, h * 0.5, sides: 9)
            b.blob(Vec3(0, 0, h * 0.68), radius: w * 0.4, seed: 1); b.blob(Vec3(w * 0.2, w * 0.1, h * 0.55), radius: w * 0.27, seed: 2)
            b.blob(Vec3(-w * 0.18, -w * 0.12, h * 0.52), radius: w * 0.25, seed: 5); b.blob(Vec3(0, w * 0.05, h * 0.87), radius: w * 0.22, seed: 8)
            return [("darkwood", a), ("leaf", b)]
        case "car":
            a.box(x, y, 250, w, d, h * 0.36); b.box(x + 90, y + d * 0.24, 250 + h * 0.36, w - 180, d * 0.52, h * 0.44)
            for (sx, sy) in [(x + 5, y + d * 0.18), (w / 2 - 225, y + d * 0.18), (x + 5, y + d * 0.78), (w / 2 - 225, y + d * 0.78)] { c.box(sx, sy - 300, 0, 220, 600, 600) }
            return [("white", a), ("black", b), ("black", c)]
        case "person":
            a.cylinder(.zero, radius: w * 0.3, 0, h * 0.84, sides: 12); a.blob(Vec3(0, 0, h * 0.92), radius: h * 0.075, seed: 0)
            return [("accent", a)]
        case "closet":
            a.box(x, y, 0, w, d, h); b.box(-4, y - 4, 40, 8, 4, h - 80)
            return [("wood", a), ("darkwood", b)]
        default: a.box(x, y, 0, w, d, h); return [("white", a)]
        }
    }
}
