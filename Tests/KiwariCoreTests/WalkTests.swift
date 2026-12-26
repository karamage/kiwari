import Foundation
import Testing
@testable import KiwariCore

@Suite struct WalkTests {
    static func compiled(_ s: String) throws -> Compiled { Compiled(try Document(source: s)) }
    static let house = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/house.kiwari")
    static let rooms = """
    level L1 height=2600
    wall S level=L1 from=(0,0) to=(6000,0) thickness=100
    wall E level=L1 from=(6000,0) to=(6000,4000) thickness=100
    wall N level=L1 from=(6000,4000) to=(0,4000) thickness=100
    wall W level=L1 from=(0,4000) to=(0,0) thickness=100
    wall P level=L1 from=(3000,0) to=(3000,4000) thickness=100
    room A "West" level=L1 at=(1000,1000)
    room B "East" level=L1 at=(5000,1000)

    """

    @Test func wallsStopAndSlide() throws {
        let m = WalkMap(try Self.compiled(Self.rooms)), a = try #require(m.stand(at: Vec2(1500, 2000), from: 0))
        let east = m.move(a, by: Vec2(5000, 0))
        #expect(east.at.x <= 2950 - WalkMap.radius + 1 && east.at.x > 2600, "\(east)")
        let along = m.move(a, by: Vec2(3000, 1200))
        #expect(along.at.x < 2800 && along.at.y > 2800, "keeps going along the wall: \(along)")
        #expect(m.stand(at: Vec2(3000, 2000), from: 0) == nil)
        #expect(m.move(a, by: Vec2(.nan, 0)) == a)
    }
    @Test func doorsLetPeopleThrough() throws {
        let c = try Self.compiled(Self.rooms + "door D in=P at=1000 width=800\n"), m = WalkMap(c)
        #expect(m.passages.map(\.id) == ["D"])
        let a = try #require(m.stand(at: Vec2(1500, 1000), from: 0))
        #expect(m.move(a, by: Vec2(3000, 0)).at.x > 4400)
        let route = m.route(from: try #require(m.stand(at: Vec2(500, 3500), from: 0)), to: try #require(m.stand(at: Vec2(5500, 3500), from: 0)))
        #expect(route.last?.at == Vec2(5500, 3500) && route.count > 2)
        for (p, q) in zip(route, route.dropFirst()) { #expect(m.move(p, by: q.at - p.at).at.distance(to: q.at) < 60, "every leg can be walked") }
    }
    @Test func aClosedRoomCannotBeReached() throws {
        let m = WalkMap(try Self.compiled(Self.rooms))
        let r = m.route(from: Stand(at: Vec2(500, 3500), z: 0), to: Stand(at: Vec2(5500, 3500), z: 0))
        #expect(r.allSatisfy { $0.at.x < 3000 } && r.last!.at.x > 2400, "leads as close as possible")
    }
    typealias Stand = WalkMap.Stand

    @Test func openingsOneCanStepThrough() throws {
        func passage(_ s: String) throws -> ClosedRange<Double>? { try #require(try Self.compiled(Self.rooms + s).building.openings.first).passage }
        #expect(try passage("window X in=S at=1500 width=1200 height=900 sill=1000") == nil)
        #expect(try passage("window X in=S at=1500 width=2600 height=2100 sill=0") == 1500...2765, "one of two sashes")
        #expect(try passage("door X in=S at=1500 width=800") == 1135...1865)
        #expect(try passage("window X in=S at=1500 width=2600 height=2100 sill=0 type=fixed") == nil)
    }
    @Test func movableLeavesChangeNothingButTheirMeshes() throws {
        let c = try Self.compiled(Self.rooms + "door D in=P at=1000 width=800 side=left hinge=start\nwindow X in=S at=1500 width=2600 height=2100 sill=0\n")
        #expect(c.solids().allSatisfy { $0.motion == nil } && Set(c.solids().map(\.id)).count == c.solids().count)
        var o = SolidOptions(); o.movable = true
        let l = c.solids(o)
        #expect(l.filter { $0.id == "D" }.count == 2 && l.filter { $0.id == "X" && $0.motion != nil }.count == 1)
        // P runs north; hinged at its start and opening to its left (west), the leaf ends up pointing west.
        let leaf = try #require(l.first { $0.id == "D" && $0.motion != nil })
        guard case .swing(let pivot, let angle)? = leaf.motion else { Issue.record("a hinged door swings"); return }
        let tip = leaf.merged.positions.map(\.xy).max { $0.distance(to: pivot) < $1.distance(to: pivot) }!
        let open = pivot + (tip - pivot).rotated(angle)
        #expect(open.x < 2400 && abs(open.y - pivot.y) < 100, "\(open)")
    }
    @Test func theExampleHouse() throws {
        let c = Compiled(try Document(source: String(contentsOf: Self.house, encoding: .utf8))), m = WalkMap(c)
        let k = try #require(m.spots.first { $0.place.zone == .kitchen }), l = try #require(m.spots.first { $0.place.zone == .living })
        #expect(m.place(k.stand).zone == .kitchen && m.place(l.stand).zone == .living && m.place(l.stand).room == "LDK")
        #expect(k.look.y < k.stand.at.y, "the kitchen looks towards the garden in the south")
        // Out to the engawa through the sliding window, down to the garden and back in.
        let deck = try #require(m.stand(at: Vec2(1500, -900), from: 440))
        #expect(m.place(deck).name == "Engawa")
        let out = m.route(from: k.stand, to: deck); #expect(out.last == deck)
        let lawn = try #require(m.stand(at: Vec2(1500, -2500), from: deck.z)); #expect(lawn.z == -20)
        #expect(m.route(from: lawn, to: k.stand).last == k.stand)
        // Upstairs on foot.
        let bed = try #require(m.spots.first { $0.place.room == "BR1" })
        let up = m.route(from: k.stand, to: bed.stand)
        #expect(up.last == bed.stand && bed.stand.z == 3400, "\(up.last!)")
        #expect(m.route(from: bed.stand, to: k.stand).last == k.stand)
        // Nobody walks off the balcony.
        let balcony = try #require(m.stand(at: Vec2(1500, -900), from: 3400)); #expect(m.place(balcony).name == "Balcony")
        #expect(m.move(balcony, by: Vec2(0, -3000)).z > 3000)
        let tour = m.tour(from: k.stand).compactMap(\.place.room)
        #expect(tour.prefix(4) == ["LDK", "LDK", "LDK", "JP"] && Set(tour) == ["LDK", "JP", "BR1", "BR2", "BR3", "STUDY"], "\(tour)")
    }
    @Test func emptyAndBrokenModels() throws {
        for s in ["", "level L1\n", "level L1\nroom R level=L1 at=(0,0)\n"] {
            let m = WalkMap(try Self.compiled(s))
            #expect(m.spots.isEmpty)
            let p = try #require(m.nearest(to: Vec2(100, 100), z: 0))
            #expect(m.route(from: p, to: m.move(p, by: Vec2(900, 0))).count == 2)
        }
    }
}
