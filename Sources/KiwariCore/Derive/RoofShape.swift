import Foundation

/// A roof as the lower envelope of sloped planes: one for shed, two for gable, one per side for hip.
/// The same function shapes the roof mesh and trims gable walls, so they always meet.
public struct RoofShape: Sendable {
    public struct Plane: Sendable {
        /// Horizontal unit vector pointing uphill, height at the origin, slope.
        public var uphill: Vec2, z0: Double, slope: Double
        public func z(_ p: Vec2) -> Double { z0 + slope * uphill.dot(p) }
    }
    public var roof: Roof
    public var planes: [Plane]
    /// Boundary including overhang.
    public var outline: [Vec2]

    /// `elevation` is the absolute height of the roof's level.
    public init(_ roof: Roof, elevation: Double) {
        self.roof = roof
        let eaves = elevation + roof.base, s = roof.pitch / 10
        let b = Geo.ccw(Geo.simplify(roof.boundary))
        outline = b.count > 2 && roof.overhang > 0 ? Geo.offset(b, by: roof.overhang) : b
        let dir = Vec2.polar(roof.direction * .pi / 180)
        func plane(_ up: Vec2) -> Plane {
            // Zero height above the eaves along the lowest boundary point.
            Plane(uphill: up, z0: eaves - s * (b.map { up.dot($0) }.min() ?? 0), slope: s)
        }
        switch roof.type {
        case "shed": planes = [plane(dir)]
        case "gable": planes = [plane(dir.left), plane(-dir.left)]
        case "hip" where Geo.isConvex(b):
            planes = b.indices.map { i in
                let up = (b[(i + 1) % b.count] - b[i]).normalized.left
                return Plane(uphill: up, z0: eaves - s * up.dot(b[i]), slope: s)
            }
        default: planes = [Plane(uphill: Vec2(1, 0), z0: eaves, slope: 0)]
        }
    }

    /// Underside height at `p`.
    public func z(_ p: Vec2) -> Double { planes.map { $0.z(p) }.min() ?? 0 }
    public func covers(_ p: Vec2) -> Bool { Geo.contains(outline, p) || Geo.distance(p, toPolygon: outline) < 1 }
    public var top: Double { (facets.flatMap { f in f.polygon.map { f.plane.z($0) } }.max() ?? 0) + roof.thickness }

    /// Part of the outline that belongs to each plane.
    public var facets: [(plane: Plane, polygon: [Vec2])] {
        planes.enumerated().compactMap { i, p in
            var poly = outline
            for (j, q) in planes.enumerated() where j != i {
                // p.z <= q.z  ⇔  (p.up·s − q.up·s)·x <= q.z0 − p.z0
                let n = p.uphill * p.slope - q.uphill * q.slope
                if n.length < 1e-9 { continue }
                poly = Geo.clip(poly, normal: n, offset: q.z0 - p.z0)
                if poly.count < 3 { return nil }
            }
            return Geo.area(poly) > 100 ? (p, poly) : nil
        }
    }

    /// Parameters along `a→b` where the envelope changes plane.
    func breaks(_ a: Vec2, _ b: Vec2) -> [Double] {
        var ts: [Double] = []
        for i in planes.indices { for j in planes.indices where j > i {
            let p = planes[i], q = planes[j]
            let da = p.z(a) - q.z(a), db = p.z(b) - q.z(b)
            if da * db < 0 {
                let t = da / (da - db)
                if abs(z(a.lerp(b, t)) - p.z(a.lerp(b, t))) < 0.5 { ts.append(t) }
            }
        } }
        return ts
    }
}

/// Steps and landings of a stair in plan with their heights.
public struct StairShape: Sendable {
    public struct Step: Sendable { public var polygon: [Vec2]; public var top: Double; public var isLanding: Bool }
    public var stair: Stair
    public var steps: [Step]
    /// Everything the stair passes over.
    public var footprint: [[Vec2]]
    /// Centreline from first riser to arrival.
    public var path: [Vec2]
    public var arrival: Vec2 { path.last ?? stair.at }

    public init(_ s: Stair) {
        stair = s
        let n = s.risers, h = s.riser, w = s.width
        var steps: [Step] = [], path = [s.at]
        var d = Vec2.polar(s.direction * .pi / 180), p = s.at, k = 0
        func quad(_ p: Vec2, _ d: Vec2, _ len: Double) -> [Vec2] {
            let r = -d.left * (w / 2)
            return [p + r, p + r + d * len, p - r + d * len, p - r]
        }
        func run(_ count: Int) {
            for _ in 0..<max(0, count) {
                k += 1
                steps.append(Step(polygon: quad(p, d, s.tread), top: Double(k) * h, isLanding: false))
                p = p + d * s.tread
            }
            path.append(p)
        }
        // The last riser lands on the floor above, so there is one tread fewer than risers.
        let treads = max(1, n - 1)
        let side: Double = s.turnsLeft ? 1 : -1
        switch s.shape {
        case "L", "U":
            let first = (treads - 1) / 2
            run(first)
            k += 1
            if s.shape == "L" {
                steps.append(Step(polygon: quad(p, d, w), top: Double(k) * h, isLanding: true))
                let c = p + d * (w / 2)
                path.append(c)
                d = d.left * side
                p = c + d * (w / 2)
            } else {
                let q = quad(p, d, w), shift = d.left * (side * w)
                let both = side > 0 ? [q[0], q[1], q[2] + shift, q[3] + shift] : [q[0] + shift, q[1] + shift, q[2], q[3]]
                steps.append(Step(polygon: both, top: Double(k) * h, isLanding: true))
                let c = p + d * (w / 2)
                path += [c, c + shift]
                p = p + shift
                d = -d
            }
            run(treads - first - 1)
        default: run(treads)
        }
        self.steps = steps
        self.path = path
        footprint = Region(steps.map(\.polygon)).outline
    }
}
