import Foundation

/// Headline numbers.
public struct Metrics: Sendable {
    public struct Storey: Sendable { public var level: Level; public var floorArea: Double }
    public var storeys: [Storey]
    /// 延床面積, m².
    public var floorArea: Double
    /// 建築面積, m².
    public var buildingArea: Double
    public var siteArea: Double
    public var coverage: Double { siteArea > 0 ? buildingArea / siteArea * 100 : 0 }
    public var floorAreaRatio: Double { siteArea > 0 ? floorArea / siteArea * 100 : 0 }

    public init(_ c: Compiled) {
        func enclosed(_ p: LevelPlan, counting: Bool) -> [[Vec2]] {
            p.faces.filter { f in
                let use = p.rooms.first { $0.face.center == f.center }?.room.use
                return use != "terrace" && !(counting && use == "void")
            }.map(\.center)
        }
        storeys = c.plans.map { Storey(level: $0.level, floorArea: Region(enclosed($0, counting: true)).area / 1e6) }
        floorArea = storeys.reduce(0) { $0 + $1.floorArea }
        buildingArea = Region(c.plans.flatMap { enclosed($0, counting: false) }).area / 1e6
        siteArea = Geo.area(c.building.site?.boundary ?? []) / 1e6
    }
}

/// A table that renders as Markdown for agents, CSV for spreadsheets, and a grid in the app.
public struct Schedule: Sendable, Identifiable {
    public var id: String
    public var title: String
    public var ja: String
    public var columns: [String]
    public var rows: [[String]]

    public var csv: String {
        func q(_ s: String) -> String {
            // A leading = + - @ would run as a formula when opened in a spreadsheet.
            let s = s.first.map { "=+-@".contains($0) && Double(s) == nil } == true ? "'" + s : s
            return s.contains(where: { ",\"\n".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
        }
        return ([columns] + rows).map { $0.map(q).joined(separator: ",") }.joined(separator: "\n") + "\n"
    }
    public var markdown: String {
        "| " + columns.joined(separator: " | ") + " |\n|" + columns.map { _ in "---|" }.joined() + "\n"
            + rows.map { "| " + $0.map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |\n" }.joined()
    }

    public static func all(_ c: Compiled) -> [Schedule] {
        let b = c.building, access = AccessGraph(c)
        func n(_ v: Double) -> String { Expr.format(v.rounded()) }
        func m2(_ v: Double) -> String { String(format: "%.2f", v) }
        func spaceName(_ s: AccessGraph.Space?) -> String {
            guard let s, s != .outside else { return "outside" }
            return access.roomSpace.filter { $0.value == s }.keys.sorted().joined(separator: "+").nonEmpty ?? "unnamed"
        }
        let rooms = Schedule(id: "rooms", title: "Rooms", ja: "室面積表", columns: ["id", "name", "level", "use", "area_m2", "net_m2", "jo", "perimeter_mm", "ceiling", "windows", "doors"], rows: c.rooms.map { r in
            let s = access.roomSpace[r.id]
            func touching(_ door: Bool) -> String { b.openings.filter { $0.isDoor == door && (access.sides[$0.id]?.left == s || access.sides[$0.id]?.right == s) }.map(\.id).joined(separator: " ") }
            return [r.id, r.room.name, r.room.level, r.room.use, m2(r.area), m2(r.netArea), String(format: "%.1f", r.jo), n(Geo.perimeter(r.face.net)), n(r.room.ceiling), touching(false), touching(true)]
        })
        func opening(_ door: Bool) -> [[String]] {
            b.openings.filter { $0.isDoor == door }.map { o in
                let s = access.sides[o.id]
                return [o.id, b.levelOf[o.id] ?? "", o.wall, o.type, n(o.width), n(o.height)] + (door ? [] : [n(o.sill)]) + [spaceName(s?.left), spaceName(s?.right)]
            }
        }
        let doors = Schedule(id: "doors", title: "Doors", ja: "建具表（扉）", columns: ["id", "level", "wall", "type", "width", "height", "left", "right"], rows: opening(true))
        let windows = Schedule(id: "windows", title: "Windows", ja: "建具表（窓）", columns: ["id", "level", "wall", "type", "width", "height", "sill", "left", "right"], rows: opening(false))

        // Quantities, measured from the solids so openings and gables are accounted for.
        var takeoff: [(key: [String], count: Int, length: Double, area: Double, volume: Double)] = []
        func tally(_ key: [String], length: Double = 0, area: Double = 0, volume: Double = 0) {
            if let i = takeoff.firstIndex(where: { $0.key == key }) {
                takeoff[i].count += 1; takeoff[i].length += length; takeoff[i].area += area; takeoff[i].volume += volume
            } else { takeoff.append((key, 1, length, area, volume)) }
        }
        let solids = Dictionary(c.solids(SolidOptions(furniture: false, site: false)).map { ($0.id, $0.merged.volume / 1e9) }, uniquingKeysWith: { a, _ in a })
        for w in b.walls where w.style != .virtual {
            let v = solids[w.id] ?? 0
            tally(["wall", w.style.rawValue, w.material, n(w.thickness)], length: w.length / 1000, area: w.thickness > 0 ? v / (w.thickness / 1000) : 0, volume: v)
        }
        for s in b.slabs { let a = c.region(of: s).area / 1e6; tally(["slab", s.type, s.material, n(s.thickness)], area: a, volume: a * s.thickness / 1000) }
        for r in c.roofs {
            let a = r.facets.reduce(0) { $0 + Geo.area($1.polygon) * (1 + $1.plane.slope * $1.plane.slope).squareRoot() } / 1e6
            tally(["roof", r.roof.type, r.roof.material, n(r.roof.thickness)], area: a, volume: a * r.roof.thickness / 1000)
        }
        for k in b.columns { tally(["column", k.round ? "round" : "rect", k.material, "\(n(k.width))x\(n(k.depth))"], length: k.height / 1000, volume: solids[k.id] ?? 0) }
        for k in b.beams { tally(["beam", "", k.material, "\(n(k.width))x\(n(k.depth))"], length: k.from.distance(to: k.to) / 1000, volume: solids[k.id] ?? 0) }
        let quantities = Schedule(id: "quantities", title: "Quantities", ja: "数量表", columns: ["kind", "type", "material", "size", "count", "length_m", "area_m2", "volume_m3"], rows: takeoff.map {
            $0.key + [String($0.count), $0.length > 0 ? m2($0.length) : "", $0.area > 0 ? m2($0.area) : "", $0.volume > 0 ? String(format: "%.3f", $0.volume) : ""]
        })
        let m = Metrics(c)
        var summary = m.storeys.map { ["floor area \($0.level.id)", m2($0.floorArea), "m2"] }
        summary += [["total floor area", m2(m.floorArea), "m2"], ["building area", m2(m.buildingArea), "m2"]]
        if m.siteArea > 0 {
            summary += [["site area", m2(m.siteArea), "m2"], ["building coverage", String(format: "%.1f", m.coverage), "%"], ["floor area ratio", String(format: "%.1f", m.floorAreaRatio), "%"]]
        }
        let areas = Schedule(id: "areas", title: "Areas", ja: "面積表", columns: ["item", "value", "unit"], rows: summary)
        return [areas, rooms, doors, windows, quantities]
    }
}

extension String { var nonEmpty: String? { isEmpty ? nil : self } }
