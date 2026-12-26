import Foundation

// Typed, fully evaluated elements. Everything downstream (geometry, checks,
// exporters) works on these and never looks at source.

public struct Level: Sendable, Identifiable, Equatable {
    public var id: String, name: String
    public var elevation: Double, height: Double, ceiling: Double
}
public struct GridLine: Sendable, Identifiable { public var id: String, name: String; public var from: Vec2, to: Vec2 }

public struct Wall: Sendable, Identifiable {
    public enum Style: String, Sendable { case exterior, interior, glass, low, virtual }
    public var id: String, name: String?, level: String
    public var from: Vec2, to: Vec2
    public var style: Style
    public var thickness: Double, height: Double, base: Double
    public var followsRoof: Bool
    public var material: String
    public var length: Double { from.distance(to: to) }
    public var direction: Vec2 { (to - from).normalized }
    public func point(at u: Double, side v: Double = 0) -> Vec2 { from + direction * u + direction.left * v }
}
public struct Opening: Sendable, Identifiable {
    public var id: String, name: String?, wall: String
    public var isDoor: Bool
    public var at: Double, width: Double, height: Double, sill: Double
    public var type: String
    public var opensLeft: Bool, hingeAtStart: Bool
    public var material: String
    /// As written; 0 = by width.
    public var panels: Int
    /// Number of leaves or sashes side by side.
    public var leaves: Int {
        if panels > 0 { return min(panels, 12) }
        switch (isDoor, type) {
        case (true, "sliding"): return width < 1200 ? 1 : width < 2200 ? 2 : 4
        case (true, "double"), (true, "folding"): return 2
        case (true, _): return 1
        case (false, "sliding"): return max(2, Int((width / 1300).rounded(.up)))
        case (false, "casement") where width > 900: return max(2, Int((width / 1300).rounded(.up)))
        default: return max(1, Int((width / 2000).rounded(.up)))
        }
    }
    /// Which of the two tracks a sliding leaf runs on. Four leaves are symmetric and open in the middle.
    public func track(_ i: Int) -> Int { (leaves % 4 == 0 && i >= leaves / 2 ? leaves - 1 - i : i) % 2 }
    public var range: ClosedRange<Double> { (at - width / 2)...(at + max(0, width) / 2) }
}
public struct Column: Sendable, Identifiable {
    public var id: String, name: String?, level: String, at: Vec2, round: Bool
    public var width: Double, depth: Double, height: Double, base: Double, rotation: Double, material: String
    public var footprint: [Vec2] {
        round ? (0..<24).map { at + .polar(Double($0) * .pi / 12, width / 2) } : Geo.rect(center: at, width: width, depth: depth, rotation: rotation)
    }
}
public struct Beam: Sendable, Identifiable {
    public var id: String, name: String?, level: String, from: Vec2, to: Vec2
    public var width: Double, depth: Double, top: Double, material: String
}
public struct Slab: Sendable, Identifiable {
    public var id: String, name: String?, level: String, boundary: [Vec2], holes: [[Vec2]]
    public var thickness: Double, offset: Double, type: String, material: String
}
public struct Roof: Sendable, Identifiable {
    public var id: String, name: String?, level: String, boundary: [Vec2]
    public var type: String, pitch: Double, direction: Double, overhang: Double, thickness: Double, base: Double, material: String
}
public struct Stair: Sendable, Identifiable {
    public var id: String, name: String?, level: String, at: Vec2
    public var direction: Double, shape: String, turnsLeft: Bool
    public var width: Double, tread: Double, risers: Int, rise: Double, material: String
    public var riser: Double { rise / Double(max(1, risers)) }
}
public struct Rail: Sendable, Identifiable {
    public var id: String, name: String?, level: String, path: [Vec2], height: Double, base: Double, material: String
}
public struct Block: Sendable, Identifiable {
    public var id: String, name: String?, level: String, boundary: [Vec2], height: Double, base: Double, material: String
}
public struct Room: Sendable, Identifiable {
    public var id: String, name: String, level: String, at: Vec2, use: String, ceiling: Double, floor: String
    /// 居室: rooms people stay in, which need daylight and ventilation.
    public var isHabitable: Bool {
        ["living", "dining", "ldk", "bedroom", "japanese", "study", "office", "meeting"].contains(use)
    }
}
public struct Item: Sendable, Identifiable {
    public var id: String, name: String?, level: String, type: String, at: Vec2, rotation: Double
    public var width: Double, depth: Double, height: Double, base: Double
    public var footprint: [Vec2] { Geo.rect(center: at, width: width, depth: depth, rotation: rotation) }
    /// Outdoor or movable things do not collide with rooms.
    public var isLoose: Bool { ["tree", "plant", "car", "person", "chair"].contains(type) }

    public init(id: String, name: String?, level: String, type: String, at: Vec2, rotation: Double, width: Double, depth: Double, height: Double, base: Double) {
        self.id = id; self.name = name; self.level = level; self.type = type; self.at = at; self.rotation = rotation
        self.width = width; self.depth = depth; self.height = height; self.base = base
    }
    /// Typical size used when an item gives none.
    public static func size(_ type: String) -> (width: Double, depth: Double, height: Double) { let s = sizes[type] ?? (600, 600, 600); return (s.0, s.1, s.2) }

    static let sizes: [String: (Double, Double, Double)] = [
        "bed": (1000, 2000, 450), "double_bed": (1500, 2000, 450), "sofa": (1900, 850, 780), "table": (1600, 850, 720),
        "round_table": (1100, 1100, 720), "chair": (450, 480, 800), "desk": (1200, 600, 720), "kitchen": (2550, 650, 850),
        "island": (2200, 900, 850), "fridge": (650, 680, 1800), "toilet": (400, 700, 800), "bath": (1500, 750, 560),
        "basin": (750, 550, 1850), "washer": (640, 640, 1000), "tv": (1500, 400, 1100), "shelf": (900, 300, 1800),
        "closet": (1200, 600, 2100), "plant": (450, 450, 1200), "tree": (3000, 3000, 4500), "car": (1800, 4400, 1500), "person": (450, 300, 1680),
    ]
}
public struct Note: Sendable, Identifiable {
    public var id: String, about: String?, level: String?, at: Vec2?, author: String, text: String, resolved: Bool
}
public struct Site: Sendable {
    public var boundary: [Vec2], north: Double, coverage: Double?, far: Double?, latitude: Double, longitude: Double
}
public struct Parameter: Sendable, Identifiable {
    public var id: String, label: String?, value: Double, min: Double?, max: Double?, step: Double?, isLiteral: Bool
}

/// The evaluated building.
public struct Building: Sendable {
    public var title = "Untitled"
    public var rules = "general"
    public var site: Site?
    public var parameters: [Parameter] = []
    /// Bottom to top.
    public var levels: [Level] = []
    public var grids: [GridLine] = []
    public var walls: [Wall] = []
    public var openings: [Opening] = []
    public var columns: [Column] = []
    public var beams: [Beam] = []
    public var slabs: [Slab] = []
    public var roofs: [Roof] = []
    public var stairs: [Stair] = []
    public var rails: [Rail] = []
    public var blocks: [Block] = []
    public var rooms: [Room] = []
    public var items: [Item] = []
    public var notes: [Note] = []
    /// Level of every element, hosted ones included.
    public var levelOf: [String: String] = [:]

    public func level(_ id: String) -> Level? { levels.first { $0.id == id } }
    public func wall(_ id: String) -> Wall? { walls.first { $0.id == id } }
    public func levelAbove(_ id: String) -> Level? {
        levels.firstIndex { $0.id == id }.flatMap { $0 + 1 < levels.count ? levels[$0 + 1] : nil }
    }
    public func openings(in wall: String) -> [Opening] { openings.filter { $0.wall == wall } }
}

extension Building {
    /// Evaluates a document. Elements that fail are reported and left out; the rest still builds.
    public static func evaluate(_ doc: Document) -> (Building, [Diagnostic]) {
        let ev = Evaluator(doc), lines = doc.lines
        var b = Building(), diags: [Diagnostic] = []
        b.title = doc.title

        for e in doc.elements {
            do {
                var v: [String: Value] = [:]
                for a in Schema.spec(e.kind).attrs {
                    do throws(EvaluationError) {
                        // References first: an unknown host explains every later failure.
                        if case .ref(let kinds) = a.type, case .path(let p)? = e[a.name] {
                            guard let t = doc[p[0]] else {
                                let pool = doc.elements.filter { kinds.isEmpty || kinds.contains($0.kind) }.map(\.id)
                                let hint = Schema.suggest(p[0], pool).map { "; did you mean '\($0)'?" } ?? (pool.isEmpty || pool.count > 12 ? "" : "; known: " + pool.joined(separator: " "))
                                throw EvaluationError(message: "\(a.name)=\(p[0]) does not exist\(hint)", ja: "\(a.name)=\(p[0]) は存在しません")
                            }
                            guard kinds.isEmpty || kinds.contains(t.kind) else {
                                throw EvaluationError(message: "\(a.name)=\(p[0]) is a \(t.kind.rawValue), expected \(kinds.map(\.rawValue).joined(separator: " or "))", ja: "\(a.name)=\(p[0]) の種別が違います")
                            }
                        }
                        v[a.name] = try ev.value(e.id, a.name)
                    } catch {
                        throw EvaluationError(message: error.message.hasPrefix(a.name) ? error.message : "\(a.name): \(error.message)", ja: "\(a.name): \(error.ja)")
                    }
                    if a.required, v[a.name] == nil {
                        throw EvaluationError(message: "needs \(a.name)=\(a.type.name)", ja: "\(a.name) を指定してください")
                    }
                }
                b.add(e, v)
            } catch let error as EvaluationError {
                diags.append(Diagnostic("E002", .error, "\(e.kind.rawValue) \(e.id): \(error.message)", ja: "\(e.id): \(error.ja)", elements: [e.id], line: lines[e.id]))
            } catch {}
        }
        b.levels.sort { $0.elevation < $1.elevation }
        for o in b.openings { b.levelOf[o.id] = b.levelOf[o.wall] }
        // Openings whose host failed are already explained by the host's error.
        let walls = Set(b.walls.map(\.id))
        b.openings.removeAll { !walls.contains($0.wall) }
        return (b, diags)
    }

    private mutating func add(_ e: Element, _ v: [String: Value]) {
        func n(_ k: String) -> Double { v[k]?.number ?? 0 }
        func p(_ k: String) -> Vec2 { v[k]?.point ?? .zero }
        func pts(_ k: String) -> [Vec2] { if case .points(let l)? = v[k] { l } else { [] } }
        func w(_ k: String) -> String { switch v[k] { case .word(let s)?, .text(let s)?: s; default: "" } }
        let level = w("level"), mat = w("material")
        if !level.isEmpty { levelOf[e.id] = level }
        switch e.kind {
        case .project: rules = w("rules")
        case .param:
            parameters.append(Parameter(id: e.id, label: e.label, value: n("value"), min: v["min"]?.number, max: v["max"]?.number,
                                        step: v["step"]?.number, isLiteral: e["value"]?.isLiteral ?? true))
        case .site:
            site = Site(boundary: pts("boundary"), north: n("north"), coverage: v["coverage"]?.number, far: v["far"]?.number,
                        latitude: n("latitude"), longitude: n("longitude"))
        case .level: levels.append(Level(id: e.id, name: e.label ?? e.id, elevation: n("elevation"), height: n("height"), ceiling: n("ceiling")))
        case .grid: grids.append(GridLine(id: e.id, name: e.label ?? e.id, from: p("from"), to: p("to")))
        case .wall:
            walls.append(Wall(id: e.id, name: e.label, level: level, from: p("from"), to: p("to"), style: .init(rawValue: w("type")) ?? .interior,
                              thickness: n("thickness"), height: n("height"), base: n("base"), followsRoof: w("top") == "roof", material: mat))
        case .door, .window:
            openings.append(Opening(id: e.id, name: e.label, wall: w("in"), isDoor: e.kind == .door, at: n("at"), width: n("width"), height: n("height"),
                                    sill: n("sill"), type: w("type"), opensLeft: w("side") != "right", hingeAtStart: w("hinge") != "end",
                                    material: e.kind == .door ? mat : "darkmetal", panels: Int(max(0, min(99, n("panels"))))))
        case .column:
            columns.append(Column(id: e.id, name: e.label, level: level, at: p("at"), round: w("shape") == "round", width: n("width"), depth: n("depth"),
                                  height: n("height"), base: n("base"), rotation: n("rotation"), material: mat))
        case .beam: beams.append(Beam(id: e.id, name: e.label, level: level, from: p("from"), to: p("to"), width: n("width"), depth: n("depth"), top: n("top"), material: mat))
        case .slab:
            var holes: [[Vec2]] = []
            if case .polygons(let h)? = v["holes"] { holes = h }
            slabs.append(Slab(id: e.id, name: e.label, level: level, boundary: pts("boundary"), holes: holes, thickness: n("thickness"),
                              offset: n("offset"), type: w("type"), material: mat))
        case .roof:
            roofs.append(Roof(id: e.id, name: e.label, level: level, boundary: pts("boundary"), type: w("type"), pitch: n("pitch"), direction: n("direction"),
                              overhang: n("overhang"), thickness: n("thickness"), base: n("base"), material: mat))
        case .stair:
            let rise = n("rise")
            let auto = max(2, Int((rise / 200).rounded(.up)))
            stairs.append(Stair(id: e.id, name: e.label, level: level, at: p("at"), direction: n("direction"), shape: w("shape"), turnsLeft: w("turn") == "left",
                                width: n("width"), tread: n("tread"), risers: n("risers") >= 1 ? min(200, Int(n("risers"))) : min(200, auto), rise: rise, material: mat))
        case .rail: rails.append(Rail(id: e.id, name: e.label, level: level, path: pts("path"), height: n("height"), base: n("base"), material: mat))
        case .block: blocks.append(Block(id: e.id, name: e.label, level: level, boundary: pts("boundary"), height: n("height"), base: n("base"), material: mat))
        case .room: rooms.append(Room(id: e.id, name: e.label ?? e.id, level: level, at: p("at"), use: w("use"), ceiling: n("ceiling"), floor: w("floor")))
        case .item:
            let t = w("type"), s = Item.sizes[t] ?? (600, 600, 600)
            func d(_ k: String, _ typical: Double) -> Double { n(k) > 0 ? n(k) : typical }
            items.append(Item(id: e.id, name: e.label, level: level, type: t, at: p("at"), rotation: n("rotation"),
                              width: d("width", s.0), depth: d("depth", s.1), height: d("height", s.2), base: n("base")))
        case .note:
            notes.append(Note(id: e.id, about: v["about"].map { _ in w("about") }, level: level.isEmpty ? nil : level, at: v["at"]?.point,
                              author: w("author"), text: w("text"), resolved: w("status") == "resolved"))
        }
    }
}
