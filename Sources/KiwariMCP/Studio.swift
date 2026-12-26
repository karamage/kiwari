import Foundation
import CoreGraphics
import simd
import KiwariCore
import KiwariRender

/// Everything that turns a document into pictures or files. Shared by the CLI, the
/// MCP server and the app's export menu. An actor, because the GPU renderer holds state.
public actor Studio {
    public static let shared = Studio()
    private var renderer: Renderer?
    private func gpu() throws -> Renderer { if let r = renderer { return r }; let r = try Renderer(); renderer = r; return r }

    public struct Shot: Sendable {
        /// `plan`, `section`, `room`, `eye`, or a `Camera.View` name.
        public var view = "southwest"
        public var level: String?
        public var room: String?
        public var highlight: [String] = []
        /// Diff colours: added, changed, removed.
        public var changes: [Change] = []
        /// Cut height above the level in mm, for a dollhouse view.
        public var cut: Double?
        /// Section position 0…1 through the building, and whether it looks east instead of north.
        public var section = 0.44
        public var crosswise = false
        public var eye: Vec3?, target: Vec3?
        public var mode = RenderStyle.Mode.shaded
        public var width = 1200, height = 800
        public var photo = false
        public var samples = 72
        public var ids = false
        public var month = 5, hour = 10.0
        public init() {}
    }
    public static let views = ["plan", "section", "room", "eye"] + Camera.View.allCases.map(\.rawValue)

    public func image(_ doc: Document, _ s: Shot, before: Document? = nil) throws -> Data {
        let c = Compiled(doc), b = c.building
        let status = Dictionary(s.changes.map { ($0.id, $0.status) }, uniquingKeysWith: { a, _ in a })
        if s.view == "plan" {
            guard let level = s.level ?? b.levels.first?.id else { throw HostError("the model has no level yet") }
            var o = PlanDrawing.Options(); o.ids = s.ids
            guard let d = PlanDrawing(c, level: level, options: o) else { throw HostError("no level '\(level)'; levels: \(b.levels.map(\.id).joined(separator: " "))") }
            let marked = d.marking(c, Set(s.highlight), status)
            return Renderer.png(try PlanPainter.image(marked, width: s.width))
        }
        var o = SolidOptions()
        if let l = s.level {
            guard let i = b.levels.firstIndex(where: { $0.id == l }) else { throw HostError("no level '\(l)'; levels: \(b.levels.map(\.id).joined(separator: " "))") }
            // Show the storey and what carries it; hide what covers it.
            o.levels = Set(b.levels[...i].map(\.id)); o.roofs = false
        }
        o.ceilings = s.view == "room"
        var style = RenderStyle(); style.mode = s.mode
        if let l = s.level ?? (s.cut != nil ? b.levels.first?.id : nil), let lv = b.level(l), !["room", "eye"].contains(s.view) { style.clip = SIMD4(0, 0, 1, Float((lv.elevation + (s.cut ?? 1500)) / 1000)) }
        let r = try gpu()
        r.load(c.solids(o))
        for id in s.highlight { style.tints[id] = SIMD4(0.03, 0.26, 1, 0.75) }
        for (id, st) in status { style.tints[id] = st == .added ? SIMD4(0.03, 0.55, 0.15, 0.8) : SIMD4(0.9, 0.35, 0.03, 0.8) }
        let site = b.site
        let sun = Sun.direction(latitude: site?.latitude ?? 35.68, longitude: site?.longitude ?? 139.76, north: site?.north ?? 90, date: Sun.date(month: s.month, day: 21, hour: s.hour, longitude: site?.longitude ?? 139.76))
        style.sun = sun.z > 0.03 ? SIMD3(Float(sun.x), Float(sun.y), Float(sun.z)) : SIMD3(-0.4, -0.5, 0.05)

        let aspect = Float(s.width) / Float(s.height), north = site?.north ?? 90
        var camera: Camera
        func m(_ v: Vec3) -> SIMD3<Float> { SIMD3(Float(v.x), Float(v.y), Float(v.z)) / 1000 }
        switch s.view {
        case "section":
            camera = r.camera(s.crosswise ? .east : .south, north: north, aspect: aspect)
            let n = camera.back, p = r.focusLow + (r.focusHigh - r.focusLow) * Float(s.section)
            style.clip = SIMD4(n, dot(n, p))
        case "room":
            guard let id = s.room, let room = c.rooms.first(where: { $0.id == id }) else { throw HostError("view=room needs room=ID of an enclosed room; rooms: \(c.rooms.map(\.id).joined(separator: " "))") }
            camera = Self.interior(room, c)
        case "eye":
            guard let e = s.eye, let t = s.target else { throw HostError("view=eye needs eye=[x,y,z] and target=[x,y,z] in mm") }
            camera = .standing(m(e), lookingAt: m(t))
        default:
            guard let v = Camera.View(rawValue: s.view) else { throw HostError("unknown view '\(s.view)'; use \(Self.views.joined(separator: ", "))") }
            camera = r.camera(v, north: north, aspect: aspect)
        }
        if s.photo {
            let inside = s.view == "room"
            return Renderer.png(try PathTracer(r).image(width: s.width, height: s.height, samples: inside ? s.samples * 3 / 2 : s.samples, camera: camera, style: style, exposure: inside ? 1.25 : 1))
        }
        return Renderer.png(try r.image(width: s.width, height: s.height, camera: camera, style: style))
    }

    /// Eye-level view from the corner that sees most of a room.
    public static func interior(_ room: RoomShape, _ c: Compiled) -> Camera {
        let net = room.face.net, z = ((c.building.level(room.room.level)?.elevation ?? 0) + 1450) / 1000
        let openings = c.building.openings.filter { !$0.isDoor }.compactMap { o in c.building.wall(o.wall).map { $0.point(at: o.at) } }.filter { Geo.distance($0, toPolygon: net) < 300 }
        let inner = Geo.offset(net, by: -260)
        let spots = inner.indices.flatMap { [inner[$0], inner[$0].lerp(inner[($0 + 1) % inner.count], 0.5)] }.filter { Geo.contains(net, $0) }
        let items = c.building.items.filter { $0.level == room.room.level && $0.height > 1000 }
        let tall = items.filter { $0.height > 1300 }.map(\.footprint), box = Bounds2(net)!
        let targets = (0..<49).map { i in Vec2(box.min.x + box.size.x * (Double(i % 7) + 0.5) / 7, box.min.y + box.size.y * (Double(i / 7) + 0.5) / 7) }.filter { Geo.contains(net, $0) }
        // Far from the windows, so the light comes towards the viewer.
        let far = Geo.labelPoint(net)
        let eye = spots.max { a, b in
            func score(_ p: Vec2) -> Double {
                // Share of the room that tall furniture leaves in view.
                let seen = Double(targets.filter { q in !tall.contains { f in f.indices.contains { Geo.segmentIntersection(p, q, f[$0], f[($0 + 1) % f.count]) != nil } } }.count) / Double(max(1, targets.count)) 
                // Do not stand in or right behind furniture.
                let near = items.map { Geo.contains($0.footprint, p) ? 0 : Geo.distance(p, toPolygon: $0.footprint) }.min() ?? 1e4
                return seen * 9000 + p.distance(to: far) + 0.6 * (openings.map { $0.distance(to: p) }.min() ?? 0) - max(0, 700 - near) * 4
            }
            return score(a) < score(b)
        } ?? far
        let aim = openings.isEmpty ? far : far.lerp(openings.reduce(Vec2.zero, +) * (1 / Double(openings.count)), 0.45)
        return .standing(SIMD3(Float(eye.x / 1000), Float(eye.y / 1000), Float(z)), lookingAt: SIMD3(Float(aim.x / 1000), Float(aim.y / 1000), Float(z - 0.25)), fov: 74)
    }

    public static let formats = ["ifc", "glb", "usdz", "dxf", "svg", "pdf", "csv", "png", "kiwari"]
    /// Files for a format. Plans and schedules produce one per level or table.
    public func files(_ doc: Document, format: String, name: String) throws -> [(name: String, data: Data)] {
        let c = Compiled(doc)
        func plans(_ ext: String, _ f: (PlanDrawing) -> String) -> [(String, Data)] {
            c.building.levels.compactMap { l in PlanDrawing(c, level: l.id).map { ("\(name)-\(l.id).\(ext)", Data(f($0).utf8)) } }
        }
        switch format {
        case "ifc": return [("\(name).ifc", Data(IFCExporter.export(c).utf8))]
        case "glb": return [("\(name).glb", GLBExporter.export(c))]
        case "usdz": return [("\(name).usdz", USDZExporter.export(c))]
        case "svg": return plans("svg") { SVGExporter.export($0) }
        case "dxf": return plans("dxf") { DXFExporter.export($0) }
        case "pdf": return [("\(name).pdf", try SheetSet.pdf(c, renderer: gpu()))]
        case "csv": return Schedule.all(c).map { ("\(name)-\($0.id).csv", Data([0xEF, 0xBB, 0xBF]) + Data($0.csv.utf8)) }
        case "png": var s = Shot(); s.width = 1920; s.height = 1200; s.photo = true; return [("\(name).png", try image(doc, s))]
        case "kiwari": return [("\(name).kiwari", Data(doc.source.utf8))]
        default: throw HostError("unknown format '\(format)'; use \(Self.formats.joined(separator: ", "))")
        }
    }
}

extension PlanDrawing {
    /// Adds highlight outlines for elements on this level.
    public func marking(_ c: Compiled, _ ids: Set<String>, _ status: [String: Change.Status]) -> PlanDrawing {
        var d = self
        for (id, ink) in ids.map({ ($0, Ink.selection) }) + status.map({ ($0.key, $0.value == .added ? Ink.added : $0.value == .removed ? .removed : .changed) }) {
            for loop in c.outline(of: id, level: level.id) {
                d.primitives.append(Primitive(layer: "MARK", element: id, shape: .polygon([loop]), fill: nil, stroke: ink, weight: 0.7, dash: []))
            }
        }
        return d
    }
}

extension Compiled {
    /// Plan outline of an element, for highlighting and hit testing.
    public func outline(of id: String, level: String) -> [[Vec2]] {
        let b = building
        guard b.levelOf[id] == level, let e = document[id] else { return [] }
        switch e.kind {
        case .wall:
            if let f = plan(level)?.footprints.first(where: { $0.wall.id == id }) { return [f.polygon] }
            guard let w = b.wall(id) else { return [] }
            return [[w.point(at: 0, side: -40), w.point(at: w.length, side: -40), w.point(at: w.length, side: 40), w.point(at: 0, side: 40)]]
        case .door, .window:
            guard let o = b.openings.first(where: { $0.id == id }), let w = b.wall(o.wall) else { return [] }
            let t = w.thickness / 2 + 40, u0 = o.at - o.width / 2, u1 = o.at + o.width / 2
            return [[w.point(at: u0, side: -t), w.point(at: u1, side: -t), w.point(at: u1, side: t), w.point(at: u0, side: t)]]
        case .room: return rooms.first { $0.id == id }.map { [$0.face.net] } ?? []
        case .item: return b.items.first { $0.id == id }.map { [$0.footprint] } ?? []
        case .column: return b.columns.first { $0.id == id }.map { [$0.footprint] } ?? []
        case .stair: return stairs.first { $0.stair.id == id }?.footprint ?? []
        case .slab: return b.slabs.first { $0.id == id }.map { [$0.boundary] } ?? []
        case .roof: return roofs.first { $0.roof.id == id }.map { [$0.outline] } ?? []
        case .block: return b.blocks.first { $0.id == id }.map { [$0.boundary] } ?? []
        case .beam:
            guard let x = b.beams.first(where: { $0.id == id }) else { return [] }
            let n = (x.to - x.from).normalized.left * (x.width / 2)
            return [[x.from - n, x.to - n, x.to + n, x.from + n]]
        case .rail:
            guard let r = b.rails.first(where: { $0.id == id }) else { return [] }
            return (0..<max(0, r.path.count - 1)).map { i in
                let n = (r.path[i + 1] - r.path[i]).normalized.left * 50
                return [r.path[i] - n, r.path[i + 1] - n, r.path[i + 1] + n, r.path[i] + n]
            }
        default: return []
        }
    }
}
