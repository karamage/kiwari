import Foundation

/// Source → typed building → derived geometry. Immutable; make a new one per edit.
public struct Compiled: Sendable {
    public let document: Document
    public let building: Building
    /// Evaluation errors only. `Checker` adds the rest.
    public let errors: [Diagnostic]
    /// Bottom to top.
    public let plans: [LevelPlan]
    public let roofs: [RoofShape]
    public let stairs: [StairShape]

    public init(_ document: Document) {
        self.document = document
        (building, errors) = Building.evaluate(document)
        let b = building
        plans = b.levels.map { Topology.plan(b, level: $0) }
        roofs = b.roofs.filter { $0.boundary.count > 2 }.map { r in RoofShape(r, elevation: b.level(r.level)?.elevation ?? 0) }
        stairs = b.stairs.map(StairShape.init)
    }

    public func plan(_ level: String) -> LevelPlan? { plans.first { $0.level.id == level } }
    public var rooms: [RoomShape] { plans.flatMap(\.rooms) }

    /// Part of a floor slab left after its own holes and the stairwells below are cut.
    public func region(of s: Slab) -> Region {
        var cuts = s.holes
        if s.type == "floor", let i = building.levels.firstIndex(where: { $0.id == s.level }), i > 0 {
            let below = building.levels[i - 1].id
            for st in stairs where st.stair.level == below {
                // Only the part of the flight without headroom under the slab.
                cuts += st.steps.filter { $0.top > st.stair.rise - s.thickness - 2100 }.map(\.polygon)
            }
        }
        return Region([s.boundary], .difference, cuts)
    }

    /// Top of a wall at a point, absolute.
    func wallTop(_ w: Wall, _ p: Vec2, elevation: Double) -> Double {
        let plain = elevation + w.base + w.height
        guard w.followsRoof else { return plain }
        let z = roofs.filter { $0.roof.level == w.level && $0.covers(p) }.map { $0.z(p) }.max()
        return max(elevation + w.base + 10, z ?? plain)
    }

    /// Plan extent of everything built, falling back to the site.
    public var bounds: Bounds2? {
        let b = building
        var pts = plans.flatMap { $0.footprints.flatMap(\.polygon) }
        pts += b.slabs.filter { $0.type != "ground" }.flatMap(\.boundary)
        pts += roofs.flatMap(\.outline) + b.columns.flatMap(\.footprint) + b.blocks.flatMap(\.boundary)
        pts += stairs.flatMap { $0.steps.flatMap(\.polygon) }
        if pts.isEmpty { pts = b.site?.boundary ?? b.items.flatMap(\.footprint) }
        return Bounds2(pts)
    }
    public var top: Double {
        let b = building
        let levels = b.levels.filter { l in b.walls.contains { $0.level == l.id } || b.columns.contains { $0.level == l.id } }.map { $0.elevation + $0.height }
        return max(1000, (levels + roofs.map(\.top)).max() ?? 3000)
    }
}
