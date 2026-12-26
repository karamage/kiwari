import Foundation

/// Where a person can stand and walk: floors to stand on, things in the way, and the openings between them.
/// Heights are absolute mm. Built once per `Compiled`.
public struct WalkMap: Sendable {
    /// Half the width of a person.
    public static let radius = 190.0
    public static let eyeHeight = 1550.0
    /// An engawa is about 450 above the garden, and people step up to it.
    static let step = 480.0, drop = 650.0, headroom = 1700.0

    /// Feet of a person.
    public struct Stand: Sendable, Equatable {
        public var at: Vec2, z: Double
        public init(at: Vec2, z: Double) { self.at = at; self.z = z }
    }
    public enum Zone: String, Sendable { case kitchen, living, dining }
    /// What to call the place someone is in.
    public struct Place: Sendable, Equatable {
        public var level: String
        /// Name of the room, or of the deck outside. Nil in the open.
        public var name: String?
        public var room: String?
        /// Part of a shared living space, told apart by its furniture.
        public var zone: Zone?
    }
    /// A good place to look around from.
    public struct Spot: Sendable, Identifiable {
        public var id: String, place: Place, stand: Stand
        public var look: Vec2
    }
    /// An opening people can walk through.
    public struct Passage: Sendable { public var id: String, isDoor: Bool, at: Vec2, z: Double }

    private struct Floor { var region: Region, z: Double, box: Bounds2 }
    private struct Obstacle {
        var polygon: [Vec2], z0: Double, z1: Double, box: Bounds2
        /// Low enough parts can be stepped on.
        var climbable = false
        /// Stairs: only what is under the feet counts, or the next riser would stop everyone.
        var exact = false
    }

    public private(set) var spots: [Spot] = []
    public private(set) var passages: [Passage] = []
    /// Extent people can roam.
    public let bounds: Bounds2
    private let compiled: Compiled
    private var floors: [Floor] = [], obstacles: [Obstacle] = []
    private struct Cell: Hashable { var x: Int, y: Int }
    private var floorCells: [Cell: [Int]] = [:], obstacleCells: [Cell: [Int]] = [:]
    private static let cell = 1000.0

    public init(_ c: Compiled) {
        compiled = c
        let b = c.building
        let built = c.bounds ?? Bounds2(min: .zero, max: Vec2(5000, 5000))
        bounds = b.site.flatMap { Bounds2($0.boundary) }.map { $0.union(built) } ?? built.inset(by: -6000)
        collectFloors()
        collectObstacles()
        for i in floors.indices { for k in Self.cells(floors[i].box) { floorCells[k, default: []].append(i) } }
        for i in obstacles.indices { for k in Self.cells(obstacles[i].box.inset(by: -400)) { obstacleCells[k, default: []].append(i) } }
        spots = c.plans.flatMap { p in p.rooms.filter { !["void", "stairs", "closet", "toilet", "corridor"].contains($0.room.use) }.flatMap { spots(in: $0) } }
    }

    // MARK: building the map

    private mutating func collectFloors() {
        let c = compiled, b = c.building
        func add(_ r: Region, _ z: Double) { if let box = Bounds2(r.trapezoids.flatMap(\.corners)) { floors.append(Floor(region: r, z: z, box: box)) } }
        if let s = b.site, s.boundary.count > 2 { add(Region([s.boundary]), -20) }
        for s in b.slabs where s.boundary.count > 2 { add(c.region(of: s), (b.level(s.level)?.elevation ?? 0) + s.offset) }
        for p in c.plans {
            // A model without slabs still has rooms to stand in.
            let below = b.levels.firstIndex { $0.id == p.level.id }.flatMap { $0 > 0 ? b.levels[$0 - 1].id : nil }
            let wells = c.stairs.filter { $0.stair.level == below }.flatMap { s in s.steps.filter { $0.top > s.stair.rise - 2400 }.map(\.polygon) }
            for r in p.rooms where r.room.use != "void" { add(Region([r.face.center], .difference, r.face.holes + wells), p.level.elevation) }
        }
        for s in c.stairs {
            let z = b.level(s.stair.level)?.elevation ?? 0
            for st in s.steps { add(Region([st.polygon]), z + st.top) }
        }
        for k in b.blocks where k.boundary.count > 2 { add(Region([k.boundary]), (b.level(k.level)?.elevation ?? 0) + k.base + k.height) }
    }

    private mutating func collectObstacles() {
        let c = compiled, b = c.building
        func add(_ p: [Vec2], _ z0: Double, _ z1: Double, climbable: Bool = false, exact: Bool = false) {
            if p.count > 2, let box = Bounds2(p) { obstacles.append(Obstacle(polygon: p, z0: z0, z1: z1, box: box, climbable: climbable, exact: exact)) }
        }
        for plan in c.plans {
            let z = plan.level.elevation
            for f in plan.footprints {
                let w = f.wall, t = w.thickness / 2, z0 = z + w.base, z1 = z0 + w.height + (w.followsRoof ? 4000 : 0)
                let gaps = b.openings(in: w.id).compactMap { o in w.base + o.sill <= 150 ? o.passage.map { (o, $0) } : nil }.sorted { $0.1.lowerBound < $1.1.lowerBound }
                guard !gaps.isEmpty else { add(f.polygon, z0, z1); continue }
                var u = min(f.rightStart, f.leftStart)
                func piece(to v: Double) { if v - u > 1 { add([w.point(at: u, side: -t), w.point(at: v, side: -t), w.point(at: v, side: t), w.point(at: u, side: t)], z0, z1) } }
                for (o, g) in gaps {
                    piece(to: g.lowerBound); u = max(u, g.upperBound)
                    passages.append(Passage(id: o.id, isDoor: o.isDoor, at: w.point(at: (g.lowerBound + g.upperBound) / 2), z: z0))
                }
                piece(to: max(f.rightEnd, f.leftEnd))
            }
        }
        for r in b.rails {
            let z = (b.level(r.level)?.elevation ?? 0) + r.base
            for i in 0..<max(0, r.path.count - 1) {
                let n = (r.path[i + 1] - r.path[i]).normalized.left * 25
                add([r.path[i] - n, r.path[i + 1] - n, r.path[i + 1] + n, r.path[i] + n], z, z + r.height)
            }
        }
        for k in b.columns { let z = (b.level(k.level)?.elevation ?? 0) + k.base; add(k.footprint, z, z + k.height) }
        for k in b.blocks { let z = (b.level(k.level)?.elevation ?? 0) + k.base; add(k.boundary, z, z + k.height, climbable: true) }
        for i in b.items {
            let z = (b.level(i.level)?.elevation ?? 0) + i.base
            // Chairs move aside; a tree is as wide as its trunk.
            if i.type == "tree" { add(Geo.rect(center: i.at, width: 200, depth: 200), z, z + i.height) }
            else if !i.isLoose || i.type == "car" { add(i.footprint, z, z + i.height) }
        }
        for s in c.stairs {
            let z = b.level(s.stair.level)?.elevation ?? 0
            for st in s.steps { add(st.polygon, z + max(0, st.top - (st.isLanding ? 180 : s.stair.riser + 60)), z + st.top, climbable: true, exact: true) }
        }
    }

    private static func cells(_ b: Bounds2) -> [Cell] {
        func i(_ v: Double) -> Int { Int((max(-1e7, min(1e7, v)) / cell).rounded(.down)) }
        // Things the size of a field would fill the index; the site is one polygon, so a cap is enough.
        let xs = i(b.min.x)...min(i(b.max.x), i(b.min.x) + 400), ys = i(b.min.y)...min(i(b.max.y), i(b.min.y) + 400)
        return xs.flatMap { x in ys.map { Cell(x: x, y: $0) } }
    }
    private static func cell(_ p: Vec2) -> Cell { Cell(x: Int((p.x / cell).rounded(.down)), y: Int((p.y / cell).rounded(.down))) }

    // MARK: standing and moving

    /// Height of the floor under a point for someone whose feet are at `z`. Nil where they would fall.
    public func floor(at p: Vec2, from z: Double) -> Double? {
        var best = -30.0
        for i in floorCells[Self.cell(p)] ?? [] {
            let f = floors[i]
            if f.z > best, f.z <= z + Self.step, f.box.contains(p), f.region.contains(p) { best = f.z }
        }
        return z - best <= Self.drop && best <= z + Self.step ? best : nil
    }
    /// Where the feet end up at `p`, or nil when something is in the way.
    public func stand(at p: Vec2, from z: Double, radius: Double = WalkMap.radius) -> Stand? {
        guard p.x.isFinite, p.y.isFinite, bounds.contains(p), let f = floor(at: p, from: z) else { return nil }
        for i in obstacleCells[Self.cell(p)] ?? [] {
            let o = obstacles[i]
            guard o.z0 < f + Self.headroom, o.z1 > f + (o.climbable ? Self.step : 100) else { continue }
            if o.exact { if Geo.contains(o.polygon, p) { return nil } }
            else if o.box.inset(by: -radius).contains(p), Geo.contains(o.polygon, p) || Geo.distance(p, toPolygon: o.polygon) < radius { return nil }
        }
        return Stand(at: p, z: f)
    }
    /// Walks by `d`, sliding along whatever is in the way.
    public func move(_ s: Stand, by d: Vec2) -> Stand {
        guard d.length.isFinite, d.length > 0.01 else { return s }
        var s = s
        let n = min(200, max(1, Int((d.length / 50).rounded(.up)))), part = d * (1 / Double(n))
        steps: for _ in 0..<n {
            for a in [0.0, 25, -25, 50, -50, 75, -75] {
                let r = a * .pi / 180
                if let q = stand(at: s.at + part.rotated(r) * cos(r), from: s.z) { s = q; continue steps }
            }
            break
        }
        return s
    }
    /// The free place closest to a point, on the storey whose floor is near `z`.
    public func nearest(to p: Vec2, z: Double) -> Stand? {
        if let s = stand(at: p, from: z) { return s }
        for r in stride(from: 100.0, through: 3000, by: 100) {
            let n = max(8, Int(r / 60))
            for i in 0..<n { if let s = stand(at: p + .polar(Double(i) * 2 * .pi / Double(n), r), from: z) { return s } }
        }
        return nil
    }

    // MARK: routes

    private struct Node: Hashable { var x: Int, y: Int, z: Int }
    /// A way there on foot, stairs and doors included. When the goal cannot be reached it leads as close as possible.
    public func route(from a: Stand, to goal: Stand) -> [Stand] {
        let g = 130.0
        if clear(a, goal) { return [a, goal] }
        func node(_ s: Stand) -> Node { Node(x: Int(((s.at.x - a.at.x) / g).rounded()), y: Int(((s.at.y - a.at.y) / g).rounded()), z: Int((s.z / 600).rounded())) }
        func left(_ s: Stand) -> Double { s.at.distance(to: goal.at) + 2.5 * abs(s.z - goal.z) }
        var seen: [Node: (stand: Stand, cost: Double, from: Node?)] = [node(a): (a, 0, nil)], done: Set<Node> = []
        var heap = Heap(); heap.push(left(a), node(a))
        var best = node(a), rest = left(a)
        while let n = heap.pop(), done.count < 40_000 {
            guard done.insert(n).inserted, let here = seen[n] else { continue }
            let r = left(here.stand)
            if r < rest { rest = r; best = n }
            if r < g { break }
            for (dx, dy) in [(1, 0), (0, 1), (-1, 0), (0, -1), (1, 1), (-1, 1), (-1, -1), (1, -1)] {
                let p = a.at + Vec2(Double(n.x + dx), Double(n.y + dy)) * g
                guard let s = stand(at: p, from: here.stand.z) else { continue }
                let k = node(s)
                if done.contains(k) { continue }
                // Keep some distance from walls and furniture where there is room.
                let cost = here.cost + here.stand.at.distance(to: p) * (stand(at: p, from: here.stand.z, radius: 380) == nil ? 1.9 : 1)
                if cost < seen[k]?.cost ?? .infinity { seen[k] = (s, cost, n); heap.push(cost + left(s), k) }
            }
        }
        var path: [Stand] = [], n: Node? = best
        while let k = n, let s = seen[k] { path.append(s.stand); n = s.from }
        path.reverse()
        if let l = path.last, clear(l, goal) { path.append(goal) }
        // Pull the string tight.
        var out = [path[0]], i = 0
        while i < path.count - 1 {
            var j = min(path.count - 1, i + 40)
            while j > i + 1, !clear(path[i], path[j], radius: 260) { j -= 1 }
            out.append(path[j]); i = j
        }
        return out
    }
    private func clear(_ a: Stand, _ b: Stand, radius: Double = WalkMap.radius) -> Bool {
        let d = b.at - a.at, n = max(1, Int((d.length / 60).rounded(.up)))
        guard n < 2000 else { return false }
        var z = a.z
        for i in 1...n {
            guard let s = stand(at: a.at + d * (Double(i) / Double(n)), from: z, radius: i == n ? Self.radius : radius) else { return false }
            z = s.z
        }
        return abs(z - b.z) < 200
    }
    private struct Heap {
        var a: [(Double, Node)] = []
        mutating func push(_ k: Double, _ n: Node) {
            a.append((k, n)); var i = a.count - 1
            while i > 0, a[(i - 1) / 2].0 > a[i].0 { a.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 }
        }
        mutating func pop() -> Node? {
            guard let top = a.first else { return nil }
            let l = a.removeLast()
            if !a.isEmpty {
                a[0] = l; var i = 0
                while true {
                    var m = i
                    for c in [2 * i + 1, 2 * i + 2] where c < a.count && a[c].0 < a[m].0 { m = c }
                    if m == i { break }
                    a.swapAt(i, m); i = m
                }
            }
            return top.1
        }
    }

    // MARK: places

    public func level(at z: Double) -> Level? {
        let l = compiled.building.levels
        return l.last { $0.elevation <= z + 600 } ?? l.first
    }
    public func place(_ s: Stand) -> Place {
        let b = compiled.building
        guard let l = level(at: s.z) else { return Place(level: "") }
        if let r = compiled.plan(l.id)?.room(at: s.at) { return Place(level: l.id, name: r.room.name, room: r.id, zone: zone(in: r, at: s.at)) }
        let deck = b.slabs.first { k in k.level == l.id && k.type == "deck" && k.name != nil && Geo.contains(k.boundary, s.at) && abs(l.elevation + k.offset - s.z) < 200 }
        return Place(level: l.id, name: deck?.name)
    }
    private static let zones: [String: Zone] = ["kitchen": .kitchen, "island": .kitchen, "sofa": .living, "tv": .living, "table": .dining, "round_table": .dining]
    private func furniture(in r: RoomShape) -> [(item: Item, zone: Zone)] {
        guard ["ldk", "living", "dining", "kitchen"].contains(r.room.use) else { return [] }
        return compiled.building.items.compactMap { i in
            guard i.level == r.room.level, let z = Self.zones[i.type], r.face.contains(i.at) else { return nil }
            return (i, z)
        }
    }
    private func zone(in r: RoomShape, at p: Vec2) -> Zone? {
        let f = furniture(in: r)
        guard Set(f.map(\.zone)).count > 1 else { return nil }
        func d(_ i: Item) -> Double { Geo.contains(i.footprint, p) ? 0 : Geo.distance(p, toPolygon: i.footprint) }
        return f.min { d($0.item) < d($1.item) }?.zone
    }
    /// The best place to stand in a room, whether or not it is in `spots`.
    public func spot(in room: String) -> Spot? { spots.first { $0.place.room == room } ?? compiled.rooms.first { $0.id == room }.flatMap { spots(in: $0).first } }

    private func spots(in r: RoomShape) -> [Spot] {
        let b = compiled.building, net = r.face.net
        guard let level = b.level(r.room.level), let box = Bounds2(net) else { return [] }
        // What there is to look at: the glass, weighted by size.
        var aim = Vec2.zero, weight = 0.0
        for o in b.openings where !o.isDoor && r.face.walls.contains(o.wall) {
            guard let w = b.wall(o.wall) else { continue }
            let p = w.point(at: o.at)
            if Geo.distance(p, toPolygon: net) < w.thickness { let a = o.width * o.height; aim = aim + p * a; weight += a }
        }
        for w in b.walls where w.style == .glass && r.face.walls.contains(w.id) { let a = w.length * w.height; aim = aim + w.point(at: w.length / 2) * a; weight += a }
        let view = weight > 0 ? aim * (1 / weight) : nil
        let tall = b.items.filter { $0.level == r.room.level && $0.base + $0.height > 1300 && !["tree", "plant"].contains($0.type) }.map(\.footprint)
        let g = max(150, max(box.size.x, box.size.y) / 40)
        var free: [Stand] = []
        for x in stride(from: box.min.x + g / 2, to: box.max.x, by: g) { for y in stride(from: box.min.y + g / 2, to: box.max.y, by: g) {
            let p = Vec2(x, y)
            if r.face.contains(p), Geo.contains(net, p), let s = stand(at: p, from: level.elevation, radius: 260), abs(s.z - level.elevation) < 100 { free.append(s) }
        } }
        func sees(_ p: Vec2, _ q: Vec2) -> Bool { !tall.contains { f in f.indices.contains { Geo.segmentIntersection(p, q, f[$0], f[($0 + 1) % f.count]) != nil } } }
        func best(_ score: (Vec2) -> Double) -> Stand? {
            free.map { s in (s, score(s.at) + (view.map { sees(s.at, $0) } ?? false ? 2500 : 0)) }.max { $0.1 < $1.1 }?.0
        }
        func make(_ id: String, _ s: Stand, _ zone: Zone?) -> Spot {
            let label = Geo.labelPoint(net, holes: r.face.netHoles)
            var look = view ?? label
            if look.distance(to: s.at) < 700 { look = label.distance(to: s.at) < 300 ? s.at + Vec2(0, -1000) : label }
            return Spot(id: id, place: Place(level: level.id, name: r.room.name, room: r.id, zone: zone), stand: s, look: look)
        }
        let kinds = furniture(in: r)
        if Set(kinds.map(\.zone)).count > 1 {
            var taken: [Vec2] = []
            return [Zone.kitchen, .living, .dining].compactMap { z in
                guard let i = kinds.first(where: { $0.zone == z })?.item else { return nil }
                // At the worktop for the kitchen, just behind the others so they are in the picture.
                let front = i.at + Vec2(0, -(i.depth / 2 + 420)).rotated(i.rotation * .pi / 180)
                let s = best { p in
                    if z == .kitchen { return -2 * p.distance(to: front) }
                    let crowd = taken.map { max(0, 1800 - $0.distance(to: p)) }.max() ?? 0
                    return -3 * crowd - 2 * abs(Geo.distance(p, toPolygon: i.footprint) - 550) + 0.8 * min(4000, view?.distance(to: p) ?? 0) - (zone(in: r, at: p) == z ? 0 : 4000)
                }
                if let s { taken.append(s.at) }
                return s.map { make("\(r.id).\(z.rawValue)", $0, z) }
            }
        }
        return best { p in min(6000, view?.distance(to: p) ?? p.distance(to: Geo.labelPoint(net))) }.map { [make(r.id, $0, nil)] } ?? []
    }

    /// The rooms people live in, always going on to the closest one: first the rest of this room, then this storey.
    public func tour(from s: Stand) -> [Spot] {
        let rooms = Set(compiled.building.rooms.filter { $0.isHabitable || $0.use == "kitchen" || $0.use == "shop" }.map(\.id)), lived = spots.filter { rooms.contains($0.place.room ?? "") }
        var rest = lived.isEmpty ? spots : lived, at = s, out: [Spot] = [], room = place(s).room
        while let i = rest.indices.min(by: { a, b in
            func d(_ k: Int) -> Double { rest[k].stand.at.distance(to: at.at) + 20 * abs(rest[k].stand.z - at.z) + (rest[k].place.room == room ? 0 : 5000) }
            return d(a) < d(b)
        }) { let n = rest.remove(at: i); out.append(n); at = n.stand; room = n.place.room }
        return out
    }
}

extension Region {
    public func contains(_ p: Vec2) -> Bool {
        trapezoids.contains { t in
            guard p.y >= t.y0, p.y <= t.y1 else { return false }
            let k = t.y1 > t.y0 ? (p.y - t.y0) / (t.y1 - t.y0) : 0
            return p.x >= t.l0 + (t.l1 - t.l0) * k && p.x <= t.r0 + (t.r1 - t.r0) * k
        }
    }
}

extension Opening {
    /// Leaves that move to let someone through, with the direction they slide in, in leaf widths.
    var sliders: [(leaf: Int, by: Double)] {
        let n = leaves
        if n == 1 { return [(0, hingeAtStart ? -1 : 1)] }
        return n % 4 == 0 ? [(n / 2 - 1, -1), (n / 2, 1)] : [(n - 1, -1)]
    }
    /// The part people can walk through once it is open, along the wall. Nil for windows one cannot step out of.
    public var passage: ClosedRange<Double>? {
        guard width >= 500, height >= 1700, sill <= 150, isDoor || type == "sliding" else { return nil }
        let u0 = at - width / 2, inner = (u0 + 35)...(u0 + width - 35)
        guard type == "sliding", leaves > 1 else { return inner }
        let w = (width - 70) / Double(leaves), l = sliders.map(\.leaf)
        guard w * Double(l.count) >= 2 * WalkMap.radius + 20 else { return nil }
        return (u0 + 35 + Double(l.min()!) * w)...(u0 + 35 + Double(l.max()! + 1) * w)
    }
}
