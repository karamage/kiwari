import Testing
@testable import KiwariCore

@Suite struct GeometryTests {
    let square = [Vec2(0, 0), Vec2(100, 0), Vec2(100, 100), Vec2(0, 100)]

    @Test func booleanAreas() {
        let b = square.map { $0 + Vec2(50, 50) }
        #expect(close(Region([square], .union, [b]).area, 17500))
        #expect(close(Region([square], .intersection, [b]).area, 2500))
        #expect(close(Region([square], .difference, [b]).area, 7500))
        // A hole sharing an edge with the outline is the case naive clippers get wrong.
        #expect(close(Region([square], .difference, [[Vec2(0, 0), Vec2(100, 0), Vec2(100, 20), Vec2(0, 20)]]).area, 8000))
    }
    @Test func outlinesHaveHolesClockwise() {
        let r = Region([square], .difference, [Geo.rect(center: Vec2(50, 50), width: 20, depth: 20)])
        let loops = r.outline
        #expect(loops.count == 2)
        #expect(close(loops.reduce(0) { $0 + Geo.signedArea($1) }, 9600, 1))
    }
    @Test func roomAreasAreCentrelineAndNet() throws {
        let c = Compiled(try doc(box + "\nroom R level=L1 at=(1000,1000)"))
        #expect(close(c.rooms[0].area, 3.64 * 2.73, 1e-6))
        #expect(close(c.rooms[0].netArea, 3.49 * 2.58, 1e-6))
    }
    @Test func partitionSplitsRoomAndVirtualWallHasNoThickness() throws {
        let c = Compiled(try doc(box + "\nwall P level=L1 from=(1820,0) to=(1820,2730) type=virtual\nroom A level=L1 at=(100,100)\nroom B level=L1 at=(3000,100)"))
        #expect(c.rooms.count == 2)
        #expect(close(c.rooms[0].netArea, 1.745 * 2.58, 1e-6))
    }
    @Test func freeStandingCoreIsAHole() throws {
        let c = Compiled(try doc(box + "\nwalls".dropFirst(0).replacingOccurrences(of: "\nwalls", with: "")
            + "\nwall a level=L1 from=(1000,1000) to=(1500,1000)\nwall b level=L1 from=(1500,1000) to=(1500,1500)\nwall c level=L1 from=(1500,1500) to=(1000,1500)\nwall d level=L1 from=(1000,1500) to=(1000,1000)\nroom R level=L1 at=(300,300)"))
        #expect(close(c.rooms[0].area, 3.64 * 2.73 - 0.25, 1e-6))
    }
    @Test func deadEndsAndTJunctionsStopAtFaces() throws {
        let c = Compiled(try doc(box + "\nwall P level=L1 from=(1820,0) to=(1820,1500) thickness=100\nroom R level=L1 at=(100,100)"))
        #expect(c.rooms.count == 1)
        let p = c.plans[0].footprints.first { $0.wall.id == "P" }!
        #expect(close(p.leftStart, 75) && close(p.rightStart, 75))
    }
    @Test func mitredCornersTileThePlan() throws {
        let f = Compiled(try doc(box)).plans[0].footprints
        let ring = 3.79e3 * 2.88e3 - 3.49e3 * 2.58e3
        #expect(close(f.reduce(0) { $0 + Geo.area($1.polygon) }, ring, 1), "footprints neither overlap nor leave gaps")
    }
    @Test func wallVolumeExcludesOpenings() throws {
        let c = Compiled(try doc(box + "\nwindow A in=S at=1820 width=1000 height=1000\ndoor D in=S at=3000 width=700 height=2000"))
        let v = c.solids().first { $0.id == "S" }!.merged.volume
        #expect(close(v, (3640 * 2800 - 1e6 - 1.4e6) * 150, 10))
    }
    @Test func everySolidIsClosedAndOutward() throws {
        let c = Compiled(try doc(Templates.starter + "stair ST level=L1 at=(1000,1000) shape=U\nblock B level=L1 boundary=[(0,0) (900,0) (900,900) (400,900) (400,400) (0,400)]"))
        for e in c.solids(SolidOptions(furniture: true)) where ![.room, .door, .window].contains(e.kind) {
            for p in e.parts {
                // Each directed edge of a closed surface cancels against its neighbours: the vector area is zero.
                var s = Vec3(0, 0, 0)
                for i in stride(from: 0, to: p.mesh.positions.count, by: 3) {
                    let q = p.mesh.positions; s = s + (q[i + 1] - q[i]).cross(q[i + 2] - q[i])
                }
                #expect(s.length < 50, "\(e.id) \(p.material) leaks \(s)")
                #expect(p.mesh.volume > 0, "\(e.id) is inside out")
            }
        }
    }
    @Test func furnitureFacesOutward() {
        for t in Schema.itemTypes {
            let s = Item.sizes[t]!
            for (m, mesh) in Furniture.parts(Item(id: "i", name: nil, level: "L", type: t, at: .zero, rotation: 0, width: s.0, depth: s.1, height: s.2, base: 0)) {
                #expect(mesh.volume > 0, "\(t) \(m)")
            }
        }
    }
    @Test func gableRidgeHeight() throws {
        let c = Compiled(try doc("level L1 height=3000\nroof R level=L1 boundary=[(0,0) (8000,0) (8000,6000) (0,6000)] pitch=5 overhang=500"))
        let r = c.roofs[0]
        #expect(close(r.z(Vec2(4000, 3000)), 3000 + 1500))
        #expect(close(r.z(Vec2(4000, 0)), 3000))
        #expect(close(r.facets.reduce(0) { $0 + Geo.area($1.polygon) }, 9000 * 7000, 1))
    }
    @Test func stairReachesNextFloorAndCutsIt() throws {
        for shape in ["straight", "L", "U"] {
            let c = Compiled(try doc("level L1 height=2800\nlevel L2 elevation=2800\nslab S level=L2 boundary=[(-3000,-3000) (9000,-3000) (9000,9000) (-3000,9000)]\nstair T level=L1 at=(0,0) direction=0 shape=\(shape)"))
            let s = c.stairs[0]
            #expect(s.steps.count == s.stair.risers - 1)
            #expect(close(s.steps.last!.top + s.stair.riser, 2800))
            #expect(c.region(of: c.building.slabs[0]).area < 144e6 - 1e6)
        }
    }
    @Test func sunIsWhereItShouldBe() {
        // Tokyo, summer solstice noon: altitude ≈ 78°, due south. Winter ≈ 31°.
        let s = Sun.direction(latitude: 35.68, longitude: 139.76, north: 90, date: Sun.date(month: 6, day: 21, hour: 11.7, longitude: 139.76))
        #expect(close(s.z, 0.977, 0.01) && s.y < 0)
        let w = Sun.direction(latitude: 35.68, longitude: 139.76, north: 90, date: Sun.date(month: 12, day: 21, hour: 11.7, longitude: 139.76))
        #expect(close(w.z, 0.515, 0.02))
        let m = Sun.direction(latitude: 35.68, longitude: 139.76, north: 90, date: Sun.date(month: 3, day: 21, hour: 7, longitude: 139.76))
        #expect(m.x > 0.8, "morning sun is in the east")
    }
}
