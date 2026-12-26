import Foundation

/// Triangles of one material. Vertices are not shared: buildings are flat shaded.
public struct Mesh: Sendable {
    public var positions: [Vec3] = []
    /// One normal per triangle.
    public var normals: [Vec3] = []
    /// Feature edges, drawn as crisp lines.
    public var edges: [(Vec3, Vec3)] = []
    public var isEmpty: Bool { positions.isEmpty }

    public mutating func triangle(_ a: Vec3, _ b: Vec3, _ c: Vec3) {
        let n = (b - a).cross(c - a)
        guard n.length > 1e-3 else { return }
        positions += [a, b, c]
        normals.append(n.normalized)
    }
    /// Counter-clockwise seen from outside.
    public mutating func quad(_ a: Vec3, _ b: Vec3, _ c: Vec3, _ d: Vec3) { triangle(a, b, c); triangle(a, c, d) }
    public mutating func edge(_ a: Vec3, _ b: Vec3) { if (a - b).length > 1 { edges.append((a, b)) } }
    public mutating func append(_ o: Mesh) { positions += o.positions; normals += o.normals; edges += o.edges }

    /// Signed volume in mm³. Positive for a closed mesh with outward normals.
    public var volume: Double {
        stride(from: 0, to: positions.count, by: 3).reduce(0) { $0 + positions[$1].dot(positions[$1 + 1].cross(positions[$1 + 2])) } / 6
    }
    public func mapped(_ f: (Vec3) -> Vec3) -> Mesh {
        var m = Mesh()
        for i in stride(from: 0, to: positions.count, by: 3) { m.triangle(f(positions[i]), f(positions[i + 1]), f(positions[i + 2])) }
        m.edges = edges.map { (f($0.0), f($0.1)) }
        return m
    }

    /// Vertical prism over a region.
    public mutating func prism(_ region: Region, _ z0: Double, _ z1: Double) {
        for (a, b, c) in region.triangles {
            triangle(Vec3(a, z1), Vec3(b, z1), Vec3(c, z1))
            triangle(Vec3(a, z0), Vec3(c, z0), Vec3(b, z0))
        }
        for loop in region.outline {
            for i in loop.indices {
                let a = loop[i], b = loop[(i + 1) % loop.count]
                quad(Vec3(a, z0), Vec3(b, z0), Vec3(b, z1), Vec3(a, z1))
                edge(Vec3(a, z0), Vec3(b, z0)); edge(Vec3(a, z1), Vec3(b, z1)); edge(Vec3(a, z0), Vec3(a, z1))
            }
        }
    }
    public mutating func prism(_ polygon: [Vec2], _ z0: Double, _ z1: Double) {
        let p = Geo.ccw(Geo.simplify(polygon))
        guard p.count > 2, abs(z1 - z0) > 0.01 else { return }
        if Geo.isConvex(p) {
            for i in 1..<(p.count - 1) {
                triangle(Vec3(p[0], z1), Vec3(p[i], z1), Vec3(p[i + 1], z1))
                triangle(Vec3(p[0], z0), Vec3(p[i + 1], z0), Vec3(p[i], z0))
            }
            for i in p.indices {
                let a = p[i], b = p[(i + 1) % p.count]
                quad(Vec3(a, z0), Vec3(b, z0), Vec3(b, z1), Vec3(a, z1))
                edge(Vec3(a, z0), Vec3(b, z0)); edge(Vec3(a, z1), Vec3(b, z1))
                if p.count < 10 { edge(Vec3(a, z0), Vec3(a, z1)) }
            }
        } else { prism(Region([p]), z0, z1) }
    }
    /// Axis-aligned box from its minimum corner.
    public mutating func box(_ x: Double, _ y: Double, _ z: Double, _ w: Double, _ d: Double, _ h: Double) {
        prism([Vec2(x, y), Vec2(x + w, y), Vec2(x + w, y + d), Vec2(x, y + d)], z, z + h)
    }
    public mutating func cylinder(_ c: Vec2, radius r: Double, _ z0: Double, _ z1: Double, sides: Int = 20) {
        prism((0..<sides).map { c + .polar(Double($0) * 2 * .pi / Double(sides), r) }, z0, z1)
    }
    /// Lumpy sphere for foliage. Deterministic in `seed`.
    public mutating func blob(_ c: Vec3, radius r: Double, seed: Int) {
        let rows = 7, cols = 11
        func p(_ i: Int, _ j: Int) -> Vec3 {
            let j = j % cols
            let v = Double(i) / Double(rows) * .pi, u = (Double(j) + (i % 2 == 0 ? 0 : 0.5)) / Double(cols) * 2 * .pi
            let noise = i == 0 || i == rows ? 1.0 : 0.88 + 0.24 * abs(sin(Double(i * 37 + j * 91 + seed * 53) * 12.9898)).truncatingRemainder(dividingBy: 1)
            return c + Vec3(sin(v) * cos(u), sin(v) * sin(u), cos(v)) * (r * noise)
        }
        for i in 0..<rows { for j in 0..<cols { quad(p(i, j), p(i + 1, j), p(i + 1, j + 1), p(i, j + 1)) } }
    }
}

/// Appearance of a named material, linear-ish sRGB.
public struct Material: Sendable {
    public var name: String
    public var color: (r: Double, g: Double, b: Double)
    public var alpha: Double
    /// 0 = mirror, 1 = matte.
    public var roughness: Double
    public var hex: String { String(format: "#%02X%02X%02X", Int(color.r * 255), Int(color.g * 255), Int(color.b * 255)) }

    public static func named(_ n: String) -> Material {
        func m(_ hex: Int, _ rough: Double = 0.9, _ a: Double = 1) -> Material {
            Material(name: n, color: (Double(hex >> 16 & 255) / 255, Double(hex >> 8 & 255) / 255, Double(hex & 255) / 255), alpha: a, roughness: rough)
        }
        switch n {
        case "plaster": return m(0xEDE8DE); case "white": return m(0xF6F5F2, 0.6); case "wood": return m(0xC4A582, 0.7)
        case "cedar": return m(0x96735A, 0.8); case "darkwood": return m(0x5A4334, 0.7); case "concrete": return m(0xB4B3AE)
        case "brick": return m(0xA65E48); case "stone": return m(0x9A968C); case "tile": return m(0xD9DEDD, 0.35)
        case "metal": return m(0xB9BEC2, 0.35); case "darkmetal": return m(0x3E444A, 0.45); case "glass": return m(0xBFD9DE, 0.05, 0.28)
        case "tatami": return m(0xB5B377); case "fabric": return m(0x8C96A0); case "leather": return m(0x8A5A3C, 0.6)
        case "grass": return m(0x84986A); case "gravel": return m(0xBDB7AA); case "water": return m(0x7FB2C6, 0.05, 0.6)
        case "black": return m(0x2A2B2D, 0.5); case "accent": return m(0xD9643A); case "leaf": return m(0x6B8757)
        default: return m(0xCCCCCC)
        }
    }
}
