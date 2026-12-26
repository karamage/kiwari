import Foundation

/// The result of a boolean operation on polygons.
///
/// Implemented as a sweep that slices the plane into horizontal bands and decides
/// inside/outside per band. That is slower than a DCEL clipper for huge inputs but
/// has no degenerate cases: shared edges, holes touching the border and
/// self-intersections all just work, and the trapezoids double as a triangulation.
public struct Region: Sendable {
    public struct Trapezoid: Sendable {
        public var y0: Double, y1: Double
        /// x of the left/right side at `y0` and `y1`.
        public var l0: Double, l1: Double, r0: Double, r1: Double
        public var area: Double { ((r0 - l0) + (r1 - l1)) * (y1 - y0) / 2 }
        /// Counter-clockwise corners.
        public var corners: [Vec2] { [Vec2(l0, y0), Vec2(r0, y0), Vec2(r1, y1), Vec2(l1, y1)] }
    }

    public enum Operation: Sendable { case union, intersection, difference }

    public var trapezoids: [Trapezoid]

    /// `union` = inside any of `a` or `b`; `intersection` = inside any `a` and any `b`; `difference` = `a` minus `b`.
    public init(_ a: [[Vec2]], _ op: Operation = .union, _ b: [[Vec2]] = []) {
        struct Edge { var lo: Vec2, hi: Vec2, poly: Int
            func x(_ y: Double) -> Double {
                if y <= lo.y { return lo.x }
                if y >= hi.y { return hi.x }
                return lo.x + (hi.x - lo.x) * (y - lo.y) / (hi.y - lo.y)
            }
        }
        var edges: [Edge] = []
        var ys: [Double] = []
        for (k, poly) in (a + b).enumerated() where poly.count > 2 {
            for i in poly.indices {
                let p = poly[i], q = poly[(i + 1) % poly.count]
                ys.append(p.y)
                if abs(p.y - q.y) > 1e-6 { edges.append(p.y < q.y ? Edge(lo: p, hi: q, poly: k) : Edge(lo: q, hi: p, poly: k)) }
            }
        }
        for i in edges.indices {
            for j in edges.indices where j > i {
                let e = edges[i], f = edges[j]
                if e.hi.y < f.lo.y || f.hi.y < e.lo.y { continue }
                if max(e.lo.x, e.hi.x) < min(f.lo.x, f.hi.x) || max(f.lo.x, f.hi.x) < min(e.lo.x, e.hi.x) { continue }
                if let (t, _) = Geo.segmentIntersection(e.lo, e.hi, f.lo, f.hi) { ys.append(e.lo.lerp(e.hi, t).y) }
            }
        }
        ys.sort()
        var bands: [Double] = []
        for y in ys where bands.last.map({ y - $0 > 1e-3 }) ?? true { bands.append(y) }

        var out: [Trapezoid] = []
        let total = a.count + b.count
        for k in 0..<Swift.max(0, bands.count - 1) {
            let y0 = bands[k], y1 = bands[k + 1], ym = (y0 + y1) / 2
            let active = edges.filter { $0.lo.y < ym && $0.hi.y > ym }.map { ($0, $0.x(ym)) }.sorted { $0.1 < $1.1 }
            var parity = [Bool](repeating: false, count: total)
            var inA = 0, inB = 0
            var open: Edge?
            for (e, _) in active {
                parity[e.poly].toggle()
                let d = parity[e.poly] ? 1 : -1
                if e.poly < a.count { inA += d } else { inB += d }
                let inside: Bool
                switch op {
                case .union: inside = inA > 0 || inB > 0
                case .intersection: inside = inA > 0 && inB > 0
                case .difference: inside = inA > 0 && inB == 0
                }
                if inside, open == nil { open = e }
                else if !inside, let l = open {
                    let t = Trapezoid(y0: y0, y1: y1, l0: l.x(y0), l1: l.x(y1), r0: e.x(y0), r1: e.x(y1))
                    if t.area > 1e-3 { out.append(t) }
                    open = nil
                }
            }
        }
        trapezoids = out
    }

    public var area: Double { trapezoids.reduce(0) { $0 + $1.area } }
    public var isEmpty: Bool { trapezoids.isEmpty }

    /// Counter-clockwise triangles covering the region.
    public var triangles: [(Vec2, Vec2, Vec2)] {
        trapezoids.flatMap { t -> [(Vec2, Vec2, Vec2)] in
            let c = t.corners
            var r: [(Vec2, Vec2, Vec2)] = []
            if t.r0 - t.l0 > 1e-6 { r.append((c[0], c[1], c[2])) }
            if t.r1 - t.l1 > 1e-6 { r.append((c[0], c[2], c[3])) }
            return r
        }
    }

    /// Closed boundary loops, interior on the left (outer loops CCW, holes CW).
    public var outline: [[Vec2]] {
        struct Key: Hashable { var x: Int, y: Int
            init(_ p: Vec2) { x = Int((p.x * 20).rounded()); y = Int((p.y * 20).rounded()) } }
        var segs: [(Vec2, Vec2)] = []
        for t in trapezoids {
            segs.append((Vec2(t.l1, t.y1), Vec2(t.l0, t.y0)))
            segs.append((Vec2(t.r0, t.y0), Vec2(t.r1, t.y1)))
        }
        // Horizontal boundary: where the covered intervals below and above a band line differ.
        var above: [Double: [(Double, Double)]] = [:], below: [Double: [(Double, Double)]] = [:]
        for t in trapezoids {
            if t.r0 - t.l0 > 1e-6 { above[t.y0, default: []].append((t.l0, t.r0)) }
            if t.r1 - t.l1 > 1e-6 { below[t.y1, default: []].append((t.l1, t.r1)) }
        }
        for y in Set(above.keys).union(below.keys) {
            let up = above[y] ?? [], dn = below[y] ?? []
            let xs = (up + dn).flatMap { [$0.0, $0.1] }.sorted()
            for i in 0..<Swift.max(0, xs.count - 1) where xs[i + 1] - xs[i] > 0.05 {
                let m = (xs[i] + xs[i + 1]) / 2
                let u = up.contains { $0.0 < m && m < $0.1 }, d = dn.contains { $0.0 < m && m < $0.1 }
                if u && !d { segs.append((Vec2(xs[i], y), Vec2(xs[i + 1], y))) }
                if d && !u { segs.append((Vec2(xs[i + 1], y), Vec2(xs[i], y))) }
            }
        }
        var from: [Key: [Int]] = [:]
        for (i, s) in segs.enumerated() { from[Key(s.0), default: []].append(i) }
        var used = [Bool](repeating: false, count: segs.count)
        var loops: [[Vec2]] = []
        for start in segs.indices where !used[start] {
            var loop: [Vec2] = [], cur = start
            while true {
                used[cur] = true
                loop.append(segs[cur].0)
                let dir = segs[cur].1 - segs[cur].0
                let next = (from[Key(segs[cur].1)] ?? []).filter { !used[$0] }
                // Sharpest left turn keeps touching regions as separate loops.
                guard let n = next.max(by: { a, b in
                    turn(dir, segs[a].1 - segs[a].0) < turn(dir, segs[b].1 - segs[b].0)
                }) else { break }
                cur = n
            }
            let s = Geo.simplify(loop, tolerance: 0.05)
            if s.count > 2, Geo.area(s) > 1 { loops.append(s) }
        }
        return loops
    }
    private func turn(_ a: Vec2, _ b: Vec2) -> Double { atan2(a.cross(b), a.dot(b)) }
}
