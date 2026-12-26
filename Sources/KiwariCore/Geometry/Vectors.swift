import Foundation

/// 2D point / vector in millimetres. +X is east-ish, +Y is up on the plan.
public struct Vec2: Hashable, Sendable, Codable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }

    public static let zero = Vec2(0, 0)
    public static func + (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x + b.x, a.y + b.y) }
    public static func - (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x - b.x, a.y - b.y) }
    public static func * (a: Vec2, s: Double) -> Vec2 { Vec2(a.x * s, a.y * s) }
    public static prefix func - (a: Vec2) -> Vec2 { Vec2(-a.x, -a.y) }

    public func dot(_ b: Vec2) -> Double { x * b.x + y * b.y }
    /// Z component of the cross product; positive when `b` is counter-clockwise from `self`.
    public func cross(_ b: Vec2) -> Double { x * b.y - y * b.x }
    public var length: Double { (x * x + y * y).squareRoot() }
    public var normalized: Vec2 { let l = length; return l > 1e-12 ? self * (1 / l) : .zero }
    /// Left-hand normal (90° counter-clockwise).
    public var left: Vec2 { Vec2(-y, x) }
    public var angle: Double { atan2(y, x) }
    public func distance(to b: Vec2) -> Double { (self - b).length }
    public func lerp(_ b: Vec2, _ t: Double) -> Vec2 { self + (b - self) * t }
    public func rotated(_ radians: Double) -> Vec2 {
        let c = cos(radians), s = sin(radians)
        return Vec2(x * c - y * s, x * s + y * c)
    }
    public static func polar(_ radians: Double, _ r: Double = 1) -> Vec2 { Vec2(cos(radians) * r, sin(radians) * r) }
}

/// 3D point / vector in millimetres, Z up.
public struct Vec3: Hashable, Sendable {
    public var x: Double, y: Double, z: Double
    public init(_ x: Double, _ y: Double, _ z: Double) { self.x = x; self.y = y; self.z = z }
    public init(_ p: Vec2, _ z: Double) { self.init(p.x, p.y, z) }
    public var xy: Vec2 { Vec2(x, y) }
    public static func + (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x + b.x, a.y + b.y, a.z + b.z) }
    public static func - (a: Vec3, b: Vec3) -> Vec3 { Vec3(a.x - b.x, a.y - b.y, a.z - b.z) }
    public static func * (a: Vec3, s: Double) -> Vec3 { Vec3(a.x * s, a.y * s, a.z * s) }
    public func dot(_ b: Vec3) -> Double { x * b.x + y * b.y + z * b.z }
    public func cross(_ b: Vec3) -> Vec3 { Vec3(y * b.z - z * b.y, z * b.x - x * b.z, x * b.y - y * b.x) }
    public var length: Double { dot(self).squareRoot() }
    public var normalized: Vec3 { let l = length; return l > 1e-12 ? self * (1 / l) : Vec3(0, 0, 0) }
}

public struct Bounds2: Sendable, Equatable {
    public var min: Vec2, max: Vec2
    public init(min: Vec2, max: Vec2) { self.min = min; self.max = max }
    public init?<S: Sequence>(_ points: S) where S.Element == Vec2 {
        var it = points.makeIterator()
        guard let f = it.next() else { return nil }
        var lo = f, hi = f
        while let p = it.next() {
            lo.x = Swift.min(lo.x, p.x); lo.y = Swift.min(lo.y, p.y)
            hi.x = Swift.max(hi.x, p.x); hi.y = Swift.max(hi.y, p.y)
        }
        min = lo; max = hi
    }
    public var size: Vec2 { max - min }
    public var center: Vec2 { (min + max) * 0.5 }
    public func inset(by d: Double) -> Bounds2 { Bounds2(min: min + Vec2(d, d), max: max - Vec2(d, d)) }
    public func union(_ o: Bounds2) -> Bounds2 {
        Bounds2(min: Vec2(Swift.min(min.x, o.min.x), Swift.min(min.y, o.min.y)),
                max: Vec2(Swift.max(max.x, o.max.x), Swift.max(max.y, o.max.y)))
    }
    public func contains(_ p: Vec2) -> Bool { p.x >= min.x && p.x <= max.x && p.y >= min.y && p.y <= max.y }
    public var corners: [Vec2] { [min, Vec2(max.x, min.y), max, Vec2(min.x, max.y)] }
}

/// Stateless plane geometry helpers.
public enum Geo {
    public static func signedArea(_ p: [Vec2]) -> Double {
        guard p.count > 2 else { return 0 }
        var a = 0.0
        for i in p.indices { a += p[i].cross(p[(i + 1) % p.count]) }
        return a / 2
    }
    public static func area(_ p: [Vec2]) -> Double { abs(signedArea(p)) }
    public static func ccw(_ p: [Vec2]) -> [Vec2] { signedArea(p) < 0 ? p.reversed() : p }

    public static func perimeter(_ p: [Vec2]) -> Double {
        p.indices.reduce(0) { $0 + p[$1].distance(to: p[($1 + 1) % p.count]) }
    }

    public static func centroid(_ p: [Vec2]) -> Vec2 {
        let a = signedArea(p)
        guard abs(a) > 1e-9 else {
            return p.isEmpty ? .zero : p.reduce(Vec2.zero, +) * (1 / Double(p.count))
        }
        var c = Vec2.zero
        for i in p.indices {
            let q = p[(i + 1) % p.count]
            c = c + (p[i] + q) * p[i].cross(q)
        }
        return c * (1 / (6 * a))
    }

    /// Even-odd point in polygon.
    public static func contains(_ poly: [Vec2], _ p: Vec2) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in poly.indices {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    public static func closestPoint(on a: Vec2, _ b: Vec2, to p: Vec2) -> (point: Vec2, t: Double) {
        let d = b - a, l2 = d.dot(d)
        guard l2 > 1e-12 else { return (a, 0) }
        let t = Swift.min(1, Swift.max(0, (p - a).dot(d) / l2))
        return (a + d * t, t)
    }
    public static func distance(_ p: Vec2, toSegment a: Vec2, _ b: Vec2) -> Double {
        closestPoint(on: a, b, to: p).point.distance(to: p)
    }
    public static func distance(_ p: Vec2, toPolygon poly: [Vec2]) -> Double {
        poly.indices.map { distance(p, toSegment: poly[$0], poly[($0 + 1) % poly.count]) }.min() ?? .infinity
    }

    /// Intersection of two infinite lines given as point + direction.
    public static func lineIntersection(_ p: Vec2, _ d: Vec2, _ q: Vec2, _ e: Vec2) -> Vec2? {
        let c = d.cross(e)
        guard abs(c) > 1e-9 * Swift.max(1, d.length * e.length) else { return nil }
        return p + d * ((q - p).cross(e) / c)
    }

    /// Proper or touching intersection of two segments, as parameters along each.
    public static func segmentIntersection(_ a: Vec2, _ b: Vec2, _ c: Vec2, _ d: Vec2) -> (t: Double, u: Double)? {
        let r = b - a, s = d - c, den = r.cross(s)
        guard abs(den) > 1e-9 * Swift.max(1, r.length * s.length) else { return nil }
        let t = (c - a).cross(s) / den, u = (c - a).cross(r) / den
        let et = 1e-9, eu = 1e-9
        guard t >= -et, t <= 1 + et, u >= -eu, u <= 1 + eu else { return nil }
        return (t, u)
    }

    /// Drops repeated and collinear vertices.
    public static func simplify(_ p: [Vec2], tolerance: Double = 0.01) -> [Vec2] {
        var pts: [Vec2] = []
        for q in p where pts.last.map({ $0.distance(to: q) > tolerance }) ?? true { pts.append(q) }
        while pts.count > 1, pts[0].distance(to: pts[pts.count - 1]) <= tolerance { pts.removeLast() }
        var changed = true
        while changed, pts.count > 3 {
            changed = false
            for i in pts.indices {
                let a = pts[(i + pts.count - 1) % pts.count], b = pts[i], c = pts[(i + 1) % pts.count]
                let ac = c - a
                if ac.length < tolerance || abs((b - a).cross(ac)) / ac.length < tolerance {
                    pts.remove(at: i); changed = true; break
                }
            }
        }
        return pts
    }

    /// Mitred offset of a simple polygon. Positive `d` grows it regardless of winding.
    public static func offset(_ poly: [Vec2], by d: Double) -> [Vec2] {
        let p = ccw(simplify(poly))
        guard p.count > 2 else { return poly }
        return p.indices.map { i in
            let a = p[(i + p.count - 1) % p.count], b = p[i], c = p[(i + 1) % p.count]
            let u = (b - a).normalized, v = (c - b).normalized
            let na = -u.left, nb = -v.left
            return lineIntersection(b + na * d, u, b + nb * d, v) ?? (b + na * d)
        }
    }

    public static func isConvex(_ poly: [Vec2]) -> Bool {
        let p = ccw(simplify(poly))
        return p.indices.allSatisfy { i in
            let a = p[i], b = p[(i + 1) % p.count], c = p[(i + 2) % p.count]
            return (b - a).cross(c - b) > -1e-6
        }
    }

    public static func isSelfIntersecting(_ p: [Vec2]) -> Bool {
        let n = p.count
        guard n > 3 else { return false }
        for i in 0..<n {
            for j in (i + 1)..<n where j != i + 1 && !(i == 0 && j == n - 1) {
                if segmentIntersection(p[i], p[i + 1], p[j], p[(j + 1) % n]) != nil { return true }
            }
        }
        return false
    }

    /// Keeps the part of `poly` where `n·p <= d` (Sutherland–Hodgman against one half plane).
    public static func clip(_ poly: [Vec2], normal n: Vec2, offset d: Double) -> [Vec2] {
        var out: [Vec2] = []
        for i in poly.indices {
            let a = poly[i], b = poly[(i + 1) % poly.count]
            let da = n.dot(a) - d, db = n.dot(b) - d
            if da <= 0 { out.append(a) }
            if (da < 0 && db > 0) || (da > 0 && db < 0) { out.append(a.lerp(b, da / (da - db))) }
        }
        return out
    }

    /// Oriented rectangle centred on `c`.
    public static func rect(center c: Vec2, width w: Double, depth d: Double, rotation deg: Double = 0) -> [Vec2] {
        let r = deg * .pi / 180
        return [Vec2(-w / 2, -d / 2), Vec2(w / 2, -d / 2), Vec2(w / 2, d / 2), Vec2(-w / 2, d / 2)].map { c + $0.rotated(r) }
    }

    /// A point well inside the polygon: best of a coarse grid, refined. Used for labels.
    public static func labelPoint(_ poly: [Vec2], holes: [[Vec2]] = []) -> Vec2 {
        guard let b = Bounds2(poly) else { return .zero }
        func score(_ p: Vec2) -> Double {
            guard contains(poly, p), !holes.contains(where: { contains($0, p) }) else { return -1 }
            return Swift.min(distance(p, toPolygon: poly), holes.map { distance(p, toPolygon: $0) }.min() ?? .infinity)
        }
        var best = centroid(poly), bestScore = score(best) * 1.05
        var step = Swift.max(b.size.x, b.size.y) / 12
        var y = b.min.y + step / 2
        while y < b.max.y {
            var x = b.min.x + step / 2
            while x < b.max.x {
                let p = Vec2(x, y), s = score(p)
                if s > bestScore { best = p; bestScore = s }
                x += step
            }
            y += step
        }
        for _ in 0..<5 {
            step /= 2
            for dx in [-step, 0, step] { for dy in [-step, 0, step] {
                let p = best + Vec2(dx, dy), s = score(p)
                if s > bestScore + 1e-6 { best = p; bestScore = s }
            } }
        }
        return best
    }
}
