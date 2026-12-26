import Foundation

/// Which spaces each opening connects, and whether every room can be reached from outside.
public struct AccessGraph: Sendable {
    public enum Space: Hashable, Sendable {
        case outside
        /// Index into `LevelPlan.faces`.
        case face(level: String, index: Int)
    }
    public struct Link: Sendable { public var via: String; public var a: Space, b: Space }

    public var links: [Link] = []
    /// Spaces on the left and right of every opening.
    public var sides: [String: (left: Space, right: Space)] = [:]
    public var roomSpace: [String: Space] = [:]
    public var reachable: Set<Space> = []

    public init(_ c: Compiled) {
        let b = c.building
        func space(_ plan: LevelPlan, _ p: Vec2) -> Space {
            let hits = plan.faces.indices.filter { plan.faces[$0].contains(p) }
            guard let i = hits.min(by: { Geo.area(plan.faces[$0].center) < Geo.area(plan.faces[$1].center) }) else { return .outside }
            return .face(level: plan.level.id, index: i)
        }
        for plan in c.plans {
            for r in b.rooms where r.level == plan.level.id {
                let s = space(plan, r.at)
                if s != .outside { roomSpace[r.id] = s }
            }
            for o in b.openings where b.levelOf[o.id] == plan.level.id {
                guard let w = b.wall(o.wall) else { continue }
                let l = space(plan, w.point(at: o.at, side: w.thickness / 2 + 60)), r = space(plan, w.point(at: o.at, side: -w.thickness / 2 - 60))
                sides[o.id] = (l, r)
                if o.isDoor { links.append(Link(via: o.id, a: l, b: r)) }
            }
            for w in b.walls where w.level == plan.level.id && w.style == .virtual {
                links.append(Link(via: w.id, a: space(plan, w.point(at: w.length / 2, side: 60)), b: space(plan, w.point(at: w.length / 2, side: -60))))
            }
        }
        for s in c.stairs {
            guard let lo = c.plan(s.stair.level), let up = b.levelAbove(s.stair.level).flatMap({ c.plan($0.id) }) else { continue }
            let d = s.path.count > 1 ? (s.path[1] - s.path[0]).normalized : .zero
            let e = s.path.count > 1 ? (s.path[s.path.count - 1] - s.path[s.path.count - 2]).normalized : .zero
            // The stair joins whatever is just before the first and just after the last riser.
            let foot = [space(lo, s.stair.at - d * 300), space(lo, s.stair.at + d * 50)], head = [space(up, s.arrival + e * 300), space(up, s.arrival - e * 50)]
            for f in Set(foot) { for h in Set(head) { links.append(Link(via: s.stair.id, a: f, b: h)) } }
        }
        reachable = [.outside]
        var frontier: [Space] = [.outside]
        while let s = frontier.popLast() {
            for l in links {
                for (x, y) in [(l.a, l.b), (l.b, l.a)] where x == s && !reachable.contains(y) { reachable.insert(y); frontier.append(y) }
            }
        }
    }

    public func isExterior(_ opening: String) -> Bool {
        guard let s = sides[opening] else { return false }
        return (s.left == .outside) != (s.right == .outside)
    }
}
