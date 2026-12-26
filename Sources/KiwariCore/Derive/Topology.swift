import Foundation

/// Plan outline of a wall after corners are mitred and T-junctions trimmed.
/// Coordinates are along the wall (`u`) at its right and left faces.
public struct WallFootprint: Sendable {
    public var wall: Wall
    public var rightStart: Double, rightEnd: Double
    public var leftStart: Double, leftEnd: Double
    public var joinedStart: Bool, joinedEnd: Bool
    /// True when the end continues straight into another wall, so no edge should be drawn there.
    public var smoothStart: Bool, smoothEnd: Bool

    public var polygon: [Vec2] {
        let t = wall.thickness / 2
        var p = [wall.point(at: rightStart, side: -t), wall.point(at: rightEnd, side: -t)]
        if joinedEnd { p.append(wall.to) }
        p += [wall.point(at: leftEnd, side: t), wall.point(at: leftStart, side: t)]
        if joinedStart { p.append(wall.from) }
        return p
    }
}

/// An area enclosed by walls.
public struct Face: Sendable {
    /// Along wall centrelines (壁芯).
    public var center: [Vec2]
    /// Along inner wall faces (内法).
    public var net: [Vec2]
    public var holes: [[Vec2]]
    public var netHoles: [[Vec2]]
    public var walls: [String]
    public var centerArea: Double { Geo.area(center) - holes.reduce(0) { $0 + Geo.area($1) } }
    public var netArea: Double { max(0, Geo.area(net) - netHoles.reduce(0) { $0 + Geo.area($1) }) }
    public func contains(_ p: Vec2) -> Bool { Geo.contains(center, p) && !holes.contains { Geo.contains($0, p) } }
}

public struct RoomShape: Sendable, Identifiable {
    public var room: Room
    public var face: Face
    public var label: Vec2
    public var id: String { room.id }
    /// m², wall centreline.
    public var area: Double { face.centerArea / 1e6 }
    /// m², inside faces.
    public var netArea: Double { face.netArea / 1e6 }
    /// Tatami mats (1.62 m²), the unit Japanese floor plans are read in.
    public var jo: Double { area / 1.62 }
}

public struct LevelPlan: Sendable {
    public var level: Level
    public var footprints: [WallFootprint]
    public var faces: [Face]
    public var rooms: [RoomShape]
    /// Rooms whose point lies in no enclosed area.
    public var openRooms: [Room]
    /// Several rooms inside one enclosed area.
    public var sharedFaces: [[String]]
    /// Enclosed areas nobody named.
    public var unnamed: [Face]

    public func room(at p: Vec2) -> RoomShape? { rooms.first { $0.face.contains(p) } }
}

public enum Topology {
    /// Endpoints closer than this are the same node.
    static let snap = 1.0

    public static func plan(_ b: Building, level: Level) -> LevelPlan {
        let walls = b.walls.filter { $0.level == level.id && $0.length > 1 }
        let faces = faces(walls)
        var shapes: [RoomShape] = [], open: [Room] = [], byFace: [Int: [String]] = [:]
        for r in b.rooms where r.level == level.id {
            let hits = faces.indices.filter { faces[$0].contains(r.at) }
            guard let i = hits.min(by: { Geo.area(faces[$0].center) < Geo.area(faces[$1].center) }) else { open.append(r); continue }
            byFace[i, default: []].append(r.id)
            if byFace[i]!.count == 1 {
                shapes.append(RoomShape(room: r, face: faces[i], label: Geo.labelPoint(faces[i].net, holes: faces[i].netHoles)))
            }
        }
        return LevelPlan(level: level, footprints: footprints(walls), faces: faces, rooms: shapes, openRooms: open,
                         sharedFaces: byFace.values.filter { $0.count > 1 }.sorted { $0[0] < $1[0] },
                         unnamed: faces.indices.filter { byFace[$0] == nil }.map { faces[$0] })
    }

    // MARK: wall joins

    static func footprints(_ all: [Wall]) -> [WallFootprint] {
        let walls = all.filter { $0.style != .virtual }
        struct End { var wall: Int, atStart: Bool, dir: Vec2, half: Double }
        var nodes: [(p: Vec2, ends: [End])] = []
        for (i, w) in walls.enumerated() {
            for s in [true, false] {
                let p = s ? w.from : w.to
                let e = End(wall: i, atStart: s, dir: s ? w.direction : -w.direction, half: w.thickness / 2)
                if let k = nodes.firstIndex(where: { $0.p.distance(to: p) <= snap }) { nodes[k].ends.append(e) } else { nodes.append((p, [e])) }
            }
        }
        var out = walls.map { w in
            WallFootprint(wall: w, rightStart: 0, rightEnd: w.length, leftStart: 0, leftEnd: w.length,
                          joinedStart: false, joinedEnd: false, smoothStart: false, smoothEnd: false)
        }
        /// Sets how far from the node (along the outgoing direction) a face of this end starts.
        func set(_ e: End, outgoingLeft: Bool, _ s: Double) {
            let l = walls[e.wall].length
            let s = min(s, l / 2)
            // The outgoing left face is the wall's left face at its start and its right face at its end.
            switch (e.atStart, outgoingLeft) {
            case (true, true): out[e.wall].leftStart = s
            case (true, false): out[e.wall].rightStart = s
            case (false, true): out[e.wall].rightEnd = l - s
            case (false, false): out[e.wall].leftEnd = l - s
            }
        }
        for node in nodes {
            if node.ends.count == 1 {
                // T-junction: stop at the near face of the wall we run into.
                let e = node.ends[0], w = walls[e.wall]
                for (j, o) in walls.enumerated() where j != e.wall {
                    let c = Geo.closestPoint(on: o.from, o.to, to: node.p)
                    guard c.point.distance(to: node.p) <= o.thickness / 2 + snap, c.t * o.length > snap, (1 - c.t) * o.length > snap,
                          abs(e.dir.cross(o.direction)) > 0.2, o.base <= w.base + 1, o.base + o.height >= w.base + w.height - 1 || o.followsRoof else { continue }
                    let side: Double = e.dir.dot(o.direction.left) > 0 ? 1 : -1
                    let facePoint = o.from + o.direction.left * (side * o.thickness / 2)
                    for left in [true, false] {
                        let q = node.p + e.dir.left * (left ? e.half : -e.half)
                        if let x = Geo.lineIntersection(q, e.dir, facePoint, o.direction) { set(e, outgoingLeft: left, (x - node.p).dot(e.dir)) }
                    }
                    break
                }
                continue
            }
            let ends = node.ends.sorted { $0.dir.angle < $1.dir.angle }
            for (k, e) in ends.enumerated() {
                let n = ends[(k + 1) % ends.count]
                let cross = e.dir.cross(n.dir)
                let mark: (End, Bool) -> Void = { e, smooth in
                    if e.atStart { out[e.wall].joinedStart = true; if smooth { out[e.wall].smoothStart = true } }
                    else { out[e.wall].joinedEnd = true; if smooth { out[e.wall].smoothEnd = true } }
                }
                let straight = abs(cross) < 0.05
                mark(e, ends.count == 2 && straight && abs(e.half - n.half) < 0.5)
                if straight { continue }
                // Left face of `e` meets right face of the next wall counter-clockwise.
                guard let x = Geo.lineIntersection(node.p + e.dir.left * e.half, e.dir, node.p - n.dir.left * n.half, n.dir) else { continue }
                if x.distance(to: node.p) > 4 * max(e.half, n.half) * 2 { continue }
                set(e, outgoingLeft: true, (x - node.p).dot(e.dir))
                set(n, outgoingLeft: false, (x - node.p).dot(n.dir))
            }
        }
        return out
    }

    // MARK: enclosed areas

    /// Traces the faces of the planar graph formed by wall centrelines.
    static func faces(_ walls: [Wall]) -> [Face] {
        // 1. Split centrelines where they cross or touch.
        var cuts: [[Double]] = walls.map { _ in [0, 1] }
        var ends: [(a: Vec2, b: Vec2)] = walls.map { ($0.from, $0.to) }
        for i in walls.indices {
            // Pull ends that stop at the face of another wall onto its centreline.
            for s in [true, false] {
                let p = s ? ends[i].a : ends[i].b
                if walls.indices.contains(where: { $0 != i && (walls[$0].from.distance(to: p) <= snap || walls[$0].to.distance(to: p) <= snap) }) { continue }
                for j in walls.indices where j != i {
                    let o = walls[j], c = Geo.closestPoint(on: o.from, o.to, to: p)
                    let d = c.point.distance(to: p)
                    if d > 0.01, d <= max(o.thickness, walls[i].thickness) / 2 + snap {
                        let dir = walls[i].direction
                        let q = Geo.lineIntersection(p, dir, o.from, o.direction).flatMap { $0.distance(to: p) < 2 * o.thickness ? $0 : nil } ?? c.point
                        if s { ends[i].a = q } else { ends[i].b = q }
                        break
                    }
                }
            }
        }
        for i in walls.indices {
            for j in walls.indices where j != i {
                let (a, b) = ends[i], (c, d) = ends[j]
                if let (t, _) = Geo.segmentIntersection(a, b, c, d) { cuts[i].append(min(1, max(0, t))) }
                for p in [c, d] where Geo.distance(p, toSegment: a, b) <= snap { cuts[i].append(Geo.closestPoint(on: a, b, to: p).t) }
            }
        }
        var nodes: [Vec2] = []
        func node(_ p: Vec2) -> Int {
            if let i = nodes.firstIndex(where: { $0.distance(to: p) <= snap }) { return i }
            nodes.append(p); return nodes.count - 1
        }
        struct Edge: Hashable { var a: Int, b: Int }
        var owner: [Edge: Int] = [:]
        for i in walls.indices {
            let ts = cuts[i].sorted()
            var last = node(ends[i].a.lerp(ends[i].b, ts[0]))
            for t in ts.dropFirst() {
                let n = node(ends[i].a.lerp(ends[i].b, t))
                if n != last, owner[Edge(a: last, b: n)] == nil { owner[Edge(a: last, b: n)] = i; owner[Edge(a: n, b: last)] = i }
                last = n
            }
        }
        // 2. Drop dead ends: they bound nothing.
        var out: [Int: Set<Int>] = [:]
        for e in owner.keys { out[e.a, default: []].insert(e.b) }
        var dead = out.filter { $0.value.count == 1 }.map(\.key)
        while let n = dead.popLast() {
            guard let m = out[n]?.first, out[n]?.count == 1 else { continue }
            out[n] = nil; out[m]?.remove(n)
            if out[m]?.count == 1 { dead.append(m) }
        }
        // 3. Walk each half edge, always taking the next edge clockwise: interiors come out CCW.
        var visited = Set<Edge>()
        var inner: [[Int]] = [], outer: [[Int]] = []
        for a in out.keys.sorted() {
            for b in out[a]!.sorted() where !visited.contains(Edge(a: a, b: b)) {
                var loop: [Int] = [], u = a, v = b
                while !visited.contains(Edge(a: u, b: v)) {
                    visited.insert(Edge(a: u, b: v)); loop.append(u)
                    let back = (nodes[u] - nodes[v]).angle
                    func turn(_ n: Int) -> Double {
                        let d = back - (nodes[n] - nodes[v]).angle
                        return d <= 1e-9 ? d + 2 * .pi : d
                    }
                    let next = out[v]!.min { turn($0) < turn($1) }!
                    u = v; v = next
                }
                let area = Geo.signedArea(loop.map { nodes[$0] })
                if area > 1e4 { inner.append(loop) } else if area < -1e4 { outer.append(loop) }
            }
        }
        func net(_ loop: [Int], grow: Bool) -> [Vec2] {
            // Offsets every edge by its own wall's half thickness.
            let n = loop.count
            func edge(_ i: Int) -> (p: Vec2, d: Vec2) {
                let a = nodes[loop[i % n]], b = nodes[loop[(i + 1) % n]]
                let w = walls[owner[Edge(a: loop[i % n], b: loop[(i + 1) % n])]!]
                let t = w.style == .virtual ? 0 : w.thickness / 2, d = (b - a).normalized
                return (a + d.left * t, d)
            }
            var pts: [Vec2] = []
            for i in 0..<n {
                let e = edge(i + n - 1), f = edge(i), corner = nodes[loop[i]]
                if abs(e.d.cross(f.d)) < 0.02 {
                    pts.append(e.p + e.d * (corner - e.p).dot(e.d)); pts.append(f.p + f.d * (corner - f.p).dot(f.d))
                } else if let x = Geo.lineIntersection(e.p, e.d, f.p, f.d) { pts.append(x) }
            }
            return Geo.simplify(pts)
        }
        return inner.map { loop in
            let poly = loop.map { nodes[$0] }
            // Free-standing cores inside this face are holes.
            let holes = outer.filter { o in !o.contains { loop.contains($0) } && o.allSatisfy { Geo.contains(poly, nodes[$0]) }
                && !inner.contains { m in m != loop && Geo.area(m.map { nodes[$0] }) < Geo.area(poly) && o.allSatisfy { !m.contains($0) } && Geo.contains(m.map { nodes[$0] }, nodes[o[0]]) } }
            let ids = loop.indices.map { walls[owner[Edge(a: loop[$0], b: loop[($0 + 1) % loop.count])]!].id }
            return Face(center: Geo.simplify(poly), net: net(loop, grow: false), holes: holes.map { Geo.simplify($0.map { nodes[$0] }) },
                        netHoles: holes.map { net($0, grow: true) }, walls: Array(Set(ids)).sorted())
        }
    }
}
