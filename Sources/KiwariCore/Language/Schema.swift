import Foundation

/// Every statement kind in the Kiwari language.
public enum Kind: String, CaseIterable, Sendable, Codable {
    case project, param, site, level, grid
    case wall, door, window, column, beam, slab, roof, stair, rail, block
    case room, item, note

    /// Prefix used when an id is generated for you.
    public var idPrefix: String {
        switch self {
        case .project, .site, .param: rawValue
        case .level: "L"; case .grid: "X"; case .wall: "W"; case .door: "D"; case .window: "WN"
        case .column: "C"; case .beam: "B"; case .slab: "S"; case .roof: "RF"; case .stair: "ST"
        case .rail: "RL"; case .block: "BK"; case .room: "R"; case .item: "I"; case .note: "N"
        }
    }
    public var isSingleton: Bool { self == .project || self == .site }
}

public enum AttrType: Sendable, Equatable {
    case number, point, points, polygons, string, bool
    case choice([String])
    case ref([Kind])

    public var name: String {
        switch self {
        case .number: "number"; case .point: "(x,y)"; case .points: "[(x,y) …]"; case .polygons: "[[(x,y) …] …]"
        case .string: "\"text\""; case .bool: "true|false"
        case .choice(let c): c.joined(separator: "|")
        case .ref(let k): k.isEmpty ? "id" : k.map(\.rawValue).joined(separator: "/") + " id"
        }
    }
}

public struct AttrSpec: Sendable {
    public var name: String
    public var type: AttrType
    public var fallback: String?
    public var required: Bool
    public var doc: String
    public var ja: String

    init(_ name: String, _ type: AttrType, _ fallback: String, _ doc: String, ja: String) {
        self.name = name; self.type = type; self.fallback = fallback; self.required = false; self.doc = doc; self.ja = ja
    }
    init(_ name: String, _ type: AttrType, required: Bool = false, _ doc: String, ja: String) {
        self.name = name; self.type = type; self.fallback = nil; self.required = required; self.doc = doc; self.ja = ja
    }
}

public struct KindSpec: Sendable {
    public var kind: Kind
    public var doc: String
    public var ja: String
    public var example: String
    public var attrs: [AttrSpec]
    public func attr(_ name: String) -> AttrSpec? { attrs.first { $0.name == name } }
}

/// Single source of truth for the language. The parser, printer, inspector UI,
/// reference docs and the guide handed to agents are all generated from this table.
public enum Schema {
    public static let materials = ["plaster", "white", "wood", "cedar", "darkwood", "concrete", "brick", "stone", "tile", "metal",
                                   "darkmetal", "glass", "tatami", "fabric", "leather", "grass", "gravel", "water", "black", "accent"]
    public static let roomUses = ["living", "dining", "kitchen", "ldk", "bedroom", "japanese", "study", "bath", "washroom", "toilet",
                                  "entrance", "corridor", "closet", "stairs", "garage", "terrace", "office", "meeting", "shop", "void", "other"]
    public static let itemTypes = ["bed", "double_bed", "sofa", "table", "round_table", "chair", "desk", "kitchen", "island", "fridge",
                                   "toilet", "bath", "basin", "washer", "tv", "shelf", "closet", "plant", "tree", "car", "person"]

    private static let level = AttrSpec("level", .ref([.level]), required: true, "Level the element belongs to.", ja: "所属階")
    private static func material(_ d: String) -> AttrSpec { AttrSpec("material", .choice(materials), d, "Surface material.", ja: "仕上げ") }

    public static let kinds: [KindSpec] = [
        KindSpec(kind: .project, doc: "Project header. One per file, no id.", ja: "プロジェクト情報", example: "project \"Engawa House\" rules=jp", attrs: [
            AttrSpec("rules", .choice(["general", "jp"]), "general", "Rule pack: general good practice, or that plus Japanese Building Standards Act checks.", ja: "検査ルール"),
            AttrSpec("author", .string, "Author.", ja: "設計者"),
            AttrSpec("address", .string, "Address.", ja: "所在地"),
        ]),
        KindSpec(kind: .param, doc: "Named number usable in any expression. Change it and the building follows.", ja: "寸法パラメータ", example: "param ken = 1820 min=1600 max=2000 \"one bay\"", attrs: [
            AttrSpec("value", .number, required: true, "Value or expression.", ja: "値"),
            AttrSpec("min", .number, "Slider minimum.", ja: "最小"),
            AttrSpec("max", .number, "Slider maximum.", ja: "最大"),
            AttrSpec("step", .number, "Slider step.", ja: "刻み"),
        ]),
        KindSpec(kind: .site, doc: "Lot boundary and zoning. One per file, no id.", ja: "敷地", example: "site boundary=[(0,0) (15000,0) (15000,12000) (0,12000)] coverage=60 far=200", attrs: [
            AttrSpec("boundary", .points, "Lot boundary.", ja: "敷地境界"),
            AttrSpec("north", .number, "90", "Direction of true north in degrees, counter-clockwise from +X. 90 = north is up.", ja: "真北方向"),
            AttrSpec("coverage", .number, "Maximum building coverage ratio, percent.", ja: "建蔽率(%)"),
            AttrSpec("far", .number, "Maximum floor area ratio, percent.", ja: "容積率(%)"),
            AttrSpec("latitude", .number, "35.68", "Latitude, for the sun.", ja: "緯度"),
            AttrSpec("longitude", .number, "139.76", "Longitude, for the sun.", ja: "経度"),
        ]),
        KindSpec(kind: .level, doc: "A storey. `elevation` is its finished floor.", ja: "階", example: "level L1 \"1F\" elevation=450 height=2800 ceiling=2400", attrs: [
            AttrSpec("elevation", .number, "0", "Finished floor height above ground.", ja: "床高"),
            AttrSpec("height", .number, "2800", "Floor-to-floor height. Default height of walls and columns.", ja: "階高"),
            AttrSpec("ceiling", .number, "2400", "Default ceiling height of rooms.", ja: "天井高"),
        ]),
        KindSpec(kind: .grid, doc: "Structural grid line.", ja: "通り芯", example: "grid X1 from=(0,-1000) to=(0,9000)", attrs: [
            AttrSpec("from", .point, required: true, "Start (bubble end).", ja: "始点"),
            AttrSpec("to", .point, required: true, "End.", ja: "終点"),
        ]),
        KindSpec(kind: .wall, doc: "Straight wall. `from`/`to` lie on the centreline; share endpoints exactly so corners join.", ja: "壁", example: "wall W1 level=L1 from=(0,0) to=(ken*5,0) type=exterior thickness=150", attrs: [
            level,
            AttrSpec("from", .point, required: true, "Centreline start.", ja: "始点"),
            AttrSpec("to", .point, required: true, "Centreline end.", ja: "終点"),
            AttrSpec("type", .choice(["exterior", "interior", "glass", "low", "virtual"]), "interior", "virtual = invisible room separator; low = parapet or half wall.", ja: "種別"),
            AttrSpec("thickness", .number, "120", "Total thickness.", ja: "壁厚"),
            AttrSpec("height", .number, "level.height", "Height from `base`.", ja: "高さ"),
            AttrSpec("base", .number, "0", "Offset of the bottom from the level.", ja: "下端"),
            AttrSpec("top", .choice(["level", "roof"]), "level", "roof = extend up to the underside of the roof above (gable ends).", ja: "上端"),
            material("plaster"),
        ]),
        KindSpec(kind: .door, doc: "Door hosted in a wall. `at` is the distance from the wall's `from` to the door centre.", ja: "ドア", example: "door D1 in=W1 at=1200 width=800 height=2000 type=swing side=left hinge=start", attrs: [
            AttrSpec("in", .ref([.wall]), required: true, "Host wall.", ja: "取付壁"),
            AttrSpec("at", .number, required: true, "Distance from wall start to the opening centre.", ja: "位置"),
            AttrSpec("width", .number, "800", "Width.", ja: "幅"),
            AttrSpec("height", .number, "2000", "Height.", ja: "高さ"),
            AttrSpec("type", .choice(["swing", "double", "sliding", "folding", "opening"]), "swing", "opening = no leaf.", ja: "形式"),
            AttrSpec("panels", .number, "0", "Sliding leaves: 1 runs along the wall, 2 or 4 pass each other. 0 = by width.", ja: "枚数"),
            AttrSpec("side", .choice(["left", "right"]), "left", "Side the leaf swings to, looking from wall start to end.", ja: "開く側"),
            AttrSpec("hinge", .choice(["start", "end"]), "start", "Jamb that carries the hinge, or that a single sliding leaf opens towards.", ja: "吊元"),
            material("wood"),
        ]),
        KindSpec(kind: .window, doc: "Window hosted in a wall.", ja: "窓", example: "window WN1 in=W1 at=2700 width=1650 height=1100 sill=900", attrs: [
            AttrSpec("in", .ref([.wall]), required: true, "Host wall.", ja: "取付壁"),
            AttrSpec("at", .number, required: true, "Distance from wall start to the opening centre.", ja: "位置"),
            AttrSpec("width", .number, "1650", "Width.", ja: "幅"),
            AttrSpec("height", .number, "1100", "Height.", ja: "高さ"),
            AttrSpec("sill", .number, "900", "Sill height above the wall base.", ja: "腰高"),
            AttrSpec("type", .choice(["sliding", "fixed", "casement"]), "sliding", "Operation. Fixed windows do not ventilate.", ja: "形式"),
            AttrSpec("panels", .number, "0", "Number of sashes. 0 = by width.", ja: "枚数"),
        ]),
        KindSpec(kind: .column, doc: "Column.", ja: "柱", example: "column C1 level=L1 at=(0,0) width=120 depth=120", attrs: [
            level,
            AttrSpec("at", .point, required: true, "Centre.", ja: "位置"),
            AttrSpec("shape", .choice(["rect", "round"]), "rect", "Section.", ja: "断面"),
            AttrSpec("width", .number, "120", "Width (or diameter).", ja: "幅"),
            AttrSpec("depth", .number, "120", "Depth.", ja: "せい"),
            AttrSpec("height", .number, "level.height", "Height.", ja: "高さ"),
            AttrSpec("base", .number, "0", "Offset of the bottom from the level.", ja: "下端"),
            AttrSpec("rotation", .number, "0", "Degrees CCW.", ja: "回転"),
            material("wood"),
        ]),
        KindSpec(kind: .beam, doc: "Horizontal beam. `top` is measured from its level.", ja: "梁", example: "beam B1 level=L1 from=(0,0) to=(3640,0) width=120 depth=240", attrs: [
            level,
            AttrSpec("from", .point, required: true, "Start.", ja: "始点"),
            AttrSpec("to", .point, required: true, "End.", ja: "終点"),
            AttrSpec("width", .number, "120", "Width.", ja: "幅"),
            AttrSpec("depth", .number, "240", "Depth.", ja: "せい"),
            AttrSpec("top", .number, "level.height", "Top above the level.", ja: "天端"),
            material("wood"),
        ]),
        KindSpec(kind: .slab, doc: "Floor, deck or foundation. Stairs from the level below cut it automatically.", ja: "床", example: "slab S1 level=L1 boundary=[(0,0) (9100,0) (9100,5460) (0,5460)]", attrs: [
            level,
            AttrSpec("boundary", .points, required: true, "Outline.", ja: "輪郭"),
            AttrSpec("holes", .polygons, "Openings.", ja: "開口"),
            AttrSpec("thickness", .number, "200", "Thickness, downwards.", ja: "厚さ"),
            AttrSpec("offset", .number, "0", "Top surface relative to the level.", ja: "天端差"),
            AttrSpec("type", .choice(["floor", "deck", "foundation", "ground"]), "floor", "Only `floor` counts as floor area; ground = paving or planting.", ja: "種別"),
            material("wood"),
        ]),
        KindSpec(kind: .roof, doc: "Roof over a boundary (outer wall centrelines). Sits on the walls of its level.", ja: "屋根", example: "roof RF1 level=L1 boundary=[(0,0) (9100,0) (9100,5460) (0,5460)] type=gable pitch=4 overhang=600", attrs: [
            level,
            AttrSpec("boundary", .points, required: true, "Outline without overhang.", ja: "輪郭"),
            AttrSpec("type", .choice(["flat", "shed", "gable", "hip"]), "gable", "Shape. hip needs a convex boundary.", ja: "形状"),
            AttrSpec("pitch", .number, "4", "Rise per 10 of run (4 = 4/10, 4寸勾配).", ja: "勾配(寸)"),
            AttrSpec("direction", .number, "0", "Degrees CCW from +X. gable: ridge direction. shed: uphill direction.", ja: "棟・勾配方向"),
            AttrSpec("overhang", .number, "600", "Eaves overhang.", ja: "軒の出"),
            AttrSpec("thickness", .number, "180", "Thickness.", ja: "厚さ"),
            AttrSpec("base", .number, "level.height", "Height of the eaves line above the level.", ja: "軒高"),
            material("darkmetal"),
        ]),
        KindSpec(kind: .stair, doc: "Stair up to the next level. `at` is the middle of the first riser; it climbs towards `direction`.", ja: "階段", example: "stair ST1 level=L1 at=(5000,1000) direction=90 width=900 shape=U turn=left", attrs: [
            level,
            AttrSpec("at", .point, required: true, "Middle of the first riser.", ja: "始点"),
            AttrSpec("direction", .number, "0", "Climbing direction, degrees CCW from +X.", ja: "上る方向"),
            AttrSpec("shape", .choice(["straight", "L", "U"]), "straight", "L and U turn on a square landing half way.", ja: "形状"),
            AttrSpec("turn", .choice(["left", "right"]), "left", "Turn direction for L and U.", ja: "折れ方向"),
            AttrSpec("width", .number, "900", "Clear width.", ja: "幅"),
            AttrSpec("tread", .number, "240", "Tread depth.", ja: "踏面"),
            AttrSpec("risers", .number, "0", "Number of risers. 0 = computed for risers of 200 or less.", ja: "段数"),
            AttrSpec("rise", .number, "level.height", "Total height climbed.", ja: "上り高"),
            material("wood"),
        ]),
        KindSpec(kind: .rail, doc: "Railing along a path.", ja: "手すり", example: "rail RL1 level=L2 path=[(0,0) (3000,0)] height=1100", attrs: [
            level,
            AttrSpec("path", .points, required: true, "Polyline.", ja: "経路"),
            AttrSpec("height", .number, "1100", "Height above the level.", ja: "高さ"),
            AttrSpec("base", .number, "0", "Offset from the level.", ja: "下端"),
            material("darkmetal"),
        ]),
        KindSpec(kind: .block, doc: "Free prism for anything without its own kind: chimneys, benches, planters, context massing.", ja: "ブロック", example: "block BK1 level=L1 boundary=[(0,0) (900,0) (900,450) (0,450)] height=420 material=stone", attrs: [
            level,
            AttrSpec("boundary", .points, required: true, "Outline.", ja: "輪郭"),
            AttrSpec("height", .number, "1000", "Height.", ja: "高さ"),
            AttrSpec("base", .number, "0", "Offset of the bottom from the level.", ja: "下端"),
            material("white"),
        ]),
        KindSpec(kind: .room, doc: "Names the enclosed space that contains `at`. Boundary and area are derived from the walls.", ja: "部屋", example: "room LDK \"Living\" level=L1 at=(3000,2500) use=ldk", attrs: [
            level,
            AttrSpec("at", .point, required: true, "Any point inside.", ja: "位置"),
            AttrSpec("use", .choice(roomUses), "other", "Use. Drives habitability checks.", ja: "用途"),
            AttrSpec("ceiling", .number, "level.ceiling", "Ceiling height.", ja: "天井高"),
            AttrSpec("floor", .choice(materials), "wood", "Floor finish.", ja: "床仕上げ"),
        ]),
        KindSpec(kind: .item, doc: "Furniture, fixture, plant or car. At rotation 0 its back faces +Y and its front faces -Y.", ja: "家具・設備", example: "item I1 level=L1 type=sofa at=(2000,1200) rotation=180", attrs: [
            level,
            AttrSpec("type", .choice(itemTypes), required: true, "What it is.", ja: "種類"),
            AttrSpec("at", .point, required: true, "Centre.", ja: "位置"),
            AttrSpec("rotation", .number, "0", "Degrees CCW.", ja: "回転"),
            AttrSpec("width", .number, "0", "0 = typical size.", ja: "幅"),
            AttrSpec("depth", .number, "0", "0 = typical size.", ja: "奥行"),
            AttrSpec("height", .number, "0", "0 = typical size.", ja: "高さ"),
            AttrSpec("base", .number, "0", "Offset from the level.", ja: "下端"),
        ]),
        KindSpec(kind: .note, doc: "Review comment pinned to an element or point. How people and agents talk about the model.", ja: "コメント", example: "note N1 about=W1 author=\"Aki\" text=\"Can this wall go?\"", attrs: [
            AttrSpec("about", .ref([]), "Element the note is about.", ja: "対象"),
            AttrSpec("level", .ref([.level]), "Level, when pinned to a point.", ja: "階"),
            AttrSpec("at", .point, "Point, when not about an element.", ja: "位置"),
            AttrSpec("author", .string, "Who wrote it.", ja: "記入者"),
            AttrSpec("text", .string, required: true, "Message.", ja: "内容"),
            AttrSpec("status", .choice(["open", "resolved"]), "open", "State.", ja: "状態"),
        ]),
    ]

    private static let table: [Kind: KindSpec] = Dictionary(uniqueKeysWithValues: kinds.map { ($0.kind, $0) })
    public static func spec(_ k: Kind) -> KindSpec { table[k]! }

    /// Closest candidate by edit distance, for "did you mean" hints.
    static func suggest(_ word: String, _ options: [String]) -> String? {
        let w = word.lowercased()
        let best = options.map { ($0, distance(w, $0.lowercased())) }.min { $0.1 < $1.1 }
        guard let (o, d) = best, d <= max(1, w.count / 3) else { return nil }
        return o
    }
    private static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in 0..<a.count {
            var prev = row[0]; row[0] = i + 1
            for j in 0..<b.count {
                let cur = row[j + 1]
                row[j + 1] = min(prev + (a[i] == b[j] ? 0 : 1), cur + 1, row[j] + 1)
                prev = cur
            }
        }
        return row[b.count]
    }

    /// Markdown reference generated from the table.
    public static func reference(_ only: [Kind]? = nil) -> String {
        var s = ""
        for k in kinds where only?.contains(k.kind) ?? true {
            s += "### \(k.kind.rawValue)\n\(k.doc)\n`\(k.example)`\n"
            for a in k.attrs {
                s += "- `\(a.name)` \(a.type.name)"
                if a.required { s += " **required**" } else if let f = a.fallback { s += " = \(f)" }
                s += " — \(a.doc)\n"
            }
            s += "\n"
        }
        return s
    }
}
