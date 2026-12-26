import Foundation

/// Hours of direct sun per exterior window, shaded by the building itself.
public enum SunStudy {
    public struct Result: Sendable { public var id: String; public var hours: Double }

    public static func hours(_ c: Compiled, month: Int, day: Int = 21) -> [Result] {
        let b = c.building, access = AccessGraph(c), site = b.site
        let blockers = c.solids(SolidOptions(site: false)).filter { ![.window, .door, .room].contains($0.kind) }.map { e -> (box: (Vec3, Vec3), tris: [Vec3]) in
            let p = e.parts.filter { $0.material != "glass" }.flatMap(\.mesh.positions)
            var lo = Vec3(.infinity, .infinity, .infinity), hi = Vec3(-.infinity, -.infinity, -.infinity)
            for q in p { lo = Vec3(min(lo.x, q.x), min(lo.y, q.y), min(lo.z, q.z)); hi = Vec3(max(hi.x, q.x), max(hi.y, q.y), max(hi.z, q.z)) }
            return ((lo, hi), p)
        }
        let step = 0.5
        let suns = stride(from: 8.0, to: 16.0, by: step).map { h in
            Sun.direction(latitude: site?.latitude ?? 35.68, longitude: site?.longitude ?? 139.76, north: site?.north ?? 90, date: Sun.date(month: month, day: day, hour: h + step / 2, longitude: site?.longitude ?? 139.76))
        }.filter { $0.z > 0.02 }
        return b.openings.filter { !$0.isDoor && access.isExterior($0.id) }.map { o in
            let w = b.wall(o.wall)!, out: Double = access.sides[o.id]!.left == .outside ? 1 : -1
            let z = (b.level(w.level)?.elevation ?? 0) + w.base + o.sill + o.height / 2
            let p = Vec3(w.point(at: o.at, side: out * (w.thickness / 2 + 30)), z), n = Vec3(w.direction.left * out, 0)
            let lit = suns.filter { s in s.dot(n) > 0.02 && !blockers.contains { hits($0, p, s) } }
            return Result(id: o.id, hours: Double(lit.count) * step)
        }
    }
    private static func hits(_ m: (box: (Vec3, Vec3), tris: [Vec3]), _ o: Vec3, _ d: Vec3) -> Bool {
        var t0 = 0.0, t1 = Double.infinity
        for (a, v, lo, hi) in [(o.x, d.x, m.box.0.x, m.box.1.x), (o.y, d.y, m.box.0.y, m.box.1.y), (o.z, d.z, m.box.0.z, m.box.1.z)] {
            if abs(v) < 1e-9 { if a < lo || a > hi { return false }; continue }
            let x = (lo - a) / v, y = (hi - a) / v
            t0 = max(t0, min(x, y)); t1 = min(t1, max(x, y))
        }
        if t0 > t1 { return false }
        for i in stride(from: 0, to: m.tris.count, by: 3) {
            let a = m.tris[i], e1 = m.tris[i + 1] - a, e2 = m.tris[i + 2] - a, h = d.cross(e2), det = e1.dot(h)
            if abs(det) < 1e-6 { continue }
            let s = o - a, u = s.dot(h) / det
            if u < 0 || u > 1 { continue }
            let q = s.cross(e1), v = d.dot(q) / det
            if v < 0 || u + v > 1 { continue }
            if e2.dot(q) / det > 1 { return true }
        }
        return false
    }
}
