import Foundation

/// IFC4 writer. Walls, slabs and spaces are swept solids with real openings, not
/// triangle soup, so other BIM tools can measure and edit them. Every element also
/// carries its Kiwari source line in a property set.
public final class IFCExporter {
    private var lines: [String] = []
    private let c: Compiled
    private let seed: String
    private var materials: [String: (material: Int, style: Int)] = [:]
    private var body = 0, axis = 0, owner = 0
    private var points: [String: Int] = [:]

    public static func export(_ c: Compiled, date: Date = Date()) -> String {
        let x = IFCExporter(c)
        x.build(date)
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]
        let stamp = String(f.string(from: date).dropLast())
        return """
        ISO-10303-21;
        HEADER;
        FILE_DESCRIPTION(('ViewDefinition [DesignTransferView_V1.0]'),'2;1');
        FILE_NAME(\(str(c.building.title + ".ifc")),'\(stamp)',(''),(''),'Kiwari \(kiwariVersion)','Kiwari','');
        FILE_SCHEMA(('IFC4'));
        ENDSEC;
        DATA;
        \(x.lines.joined(separator: "\n"))
        ENDSEC;
        END-ISO-10303-21;

        """
    }

    private init(_ c: Compiled) { self.c = c; seed = c.building.title }

    // MARK: STEP primitives

    @discardableResult private func add(_ s: String) -> Int { lines.append("#\(lines.count + 1)=\(s);"); return lines.count }
    static func str(_ s: String) -> String {
        var o = "'", wide: [UInt16] = []
        func hex(_ u: [UInt16]) -> String { "\\X2\\" + u.map { String(format: "%04X", $0) }.joined() + "\\X0\\" }
        for ch in s.unicodeScalars {
            if ch.value >= 32, ch.value < 127 {
                if !wide.isEmpty { o += hex(wide); wide = [] }
                o += ch == "'" ? "''" : ch == "\\" ? "\\\\" : String(ch)
            } else { wide += Array(String(ch).utf16) }
        }
        if !wide.isEmpty { o += hex(wide) }
        return o + "'"
    }
    private func str(_ s: String) -> String { Self.str(s) }
    private func r(_ v: Double) -> String {
        let s = Expr.format(v)
        return s.contains(".") ? s : s + "."
    }
    private func ref(_ i: Int) -> String { "#\(i)" }
    private func refs(_ l: [Int]) -> String { "(" + l.map { "#\($0)" }.joined(separator: ",") + ")" }

    /// Deterministic GlobalId, so re-exporting an unchanged element keeps its identity.
    private func guid(_ key: String) -> String {
        func fnv(_ s: String, _ basis: UInt64) -> UInt64 { s.utf8.reduce(basis) { ($0 ^ UInt64($1)) &* 0x100000001b3 } }
        let k = seed + "/" + key
        var hi = fnv(k, 0xcbf29ce484222325), lo = fnv(String(k.reversed()), 0x84222325cbf29ce4)
        hi ^= hi >> 29; lo ^= lo >> 31
        let table = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_$")
        var out = ""
        for i in 0..<22 {
            // 128 bits as one 2-bit digit followed by 21 6-bit digits.
            let shift = (21 - i) * 6
            var d: UInt64 = shift >= 64 ? hi >> UInt64(shift - 64) : (lo >> UInt64(shift)) | (shift > 58 ? hi << UInt64(64 - shift) : 0)
            d &= i == 0 ? 3 : 63
            out.append(table[Int(d)])
        }
        return "'\(out)'"
    }
    private func p2(_ p: Vec2) -> Int { cached("IFCCARTESIANPOINT((\(r(p.x)),\(r(p.y))))") }
    private func p3(_ p: Vec3) -> Int { cached("IFCCARTESIANPOINT((\(r(p.x)),\(r(p.y)),\(r(p.z))))") }
    private func dir(_ x: Double, _ y: Double, _ z: Double) -> Int { cached("IFCDIRECTION((\(ratio(x)),\(ratio(y)),\(ratio(z))))") }
    private func ratio(_ v: Double) -> String { let s = String(format: "%.9f", v); return s }
    private func cached(_ s: String) -> Int { if let i = points[s] { return i }; let i = add(s); points[s] = i; return i }

    private func frame(_ o: Vec3, x: Vec2 = Vec2(1, 0)) -> Int {
        let a = p3(o), z = dir(0, 0, 1), d = dir(x.x, x.y, 0)
        return add("IFCAXIS2PLACEMENT3D(#\(a),#\(z),#\(d))")
    }
    private func placement(_ parent: Int?, _ o: Vec3, x: Vec2 = Vec2(1, 0)) -> Int {
        let f = frame(o, x: x)
        return add("IFCLOCALPLACEMENT(\(parent.map(ref) ?? "$"),#\(f))")
    }
    private func profile(_ outer: [Vec2], _ holes: [[Vec2]] = []) -> Int {
        func loop(_ p: [Vec2]) -> Int {
            var ids = p.map { p2($0) }
            ids.append(ids[0])
            return add("IFCPOLYLINE(\(refs(ids)))")
        }
        let o = loop(Geo.ccw(outer))
        if holes.isEmpty { return add("IFCARBITRARYCLOSEDPROFILEDEF(.AREA.,$,#\(o))") }
        let h = holes.map { loop($0) }
        return add("IFCARBITRARYPROFILEDEFWITHVOIDS(.AREA.,$,#\(o),\(refs(h)))")
    }
    private func extrude(_ profile: Int, height: Double, at o: Vec3 = Vec3(0, 0, 0)) -> Int {
        let f = frame(o), z = dir(0, 0, 1)
        return add("IFCEXTRUDEDAREASOLID(#\(profile),#\(f),#\(z),\(r(height)))")
    }
    private func tessellate(_ m: Mesh, origin: Vec3) -> Int {
        var index: [Vec3: Int] = [:], pts: [Vec3] = [], tris: [String] = []
        func id(_ p: Vec3) -> Int {
            let q = Vec3((p.x - origin.x).rounded(4), (p.y - origin.y).rounded(4), (p.z - origin.z).rounded(4))
            if let i = index[q] { return i }
            pts.append(q); index[q] = pts.count; return pts.count
        }
        for i in stride(from: 0, to: m.positions.count, by: 3) {
            let t = [id(m.positions[i]), id(m.positions[i + 1]), id(m.positions[i + 2])]
            if Set(t).count == 3 { tris.append("(\(t[0]),\(t[1]),\(t[2]))") }
        }
        let list = add("IFCCARTESIANPOINTLIST3D((" + pts.map { "(\(r($0.x)),\(r($0.y)),\(r($0.z)))" }.joined(separator: ",") + "))")
        return add("IFCTRIANGULATEDFACESET(#\(list),$,$,(" + tris.joined(separator: ",") + "),$)")
    }
    private func style(_ solid: Int, _ material: String) {
        let s = self.material(material).style
        add("IFCSTYLEDITEM(#\(solid),(#\(s)),$)")
    }
    private func material(_ name: String) -> (material: Int, style: Int) {
        if let m = materials[name] { return m }
        let m = Material.named(name)
        let rgb = add("IFCCOLOURRGB($,\(ratio(m.color.r)),\(ratio(m.color.g)),\(ratio(m.color.b)))")
        let shade = add("IFCSURFACESTYLERENDERING(#\(rgb),\(ratio(1 - m.alpha)),$,$,$,$,$,$,.NOTDEFINED.)")
        let st = add("IFCSURFACESTYLE(\(str(name)),.BOTH.,(#\(shade)))")
        let mat = add("IFCMATERIAL(\(str(name)),$,$)")
        materials[name] = (mat, st)
        return (mat, st)
    }
    private func shape(_ solids: [Int], type: String, axisLine: Int? = nil) -> Int {
        var reps: [Int] = []
        if let a = axisLine { reps.append(add("IFCSHAPEREPRESENTATION(#\(axis),'Axis','Curve2D',(#\(a)))")) }
        reps.append(add("IFCSHAPEREPRESENTATION(#\(body),'Body','\(type)',\(refs(solids)))"))
        return add("IFCPRODUCTDEFINITIONSHAPE($,$,\(refs(reps)))")
    }

    // MARK: building

    private func build(_ date: Date) {
        let b = c.building
        let person = add("IFCPERSON($,$,'',$,$,$,$,$)"), org = add("IFCORGANIZATION($,'Kiwari',$,$,$)")
        let po = add("IFCPERSONANDORGANIZATION(#\(person),#\(org),$)")
        let app = add("IFCAPPLICATION(#\(org),'\(kiwariVersion)','Kiwari','kiwari')")
        owner = add("IFCOWNERHISTORY(#\(po),#\(app),$,.NOCHANGE.,$,$,$,\(Int(date.timeIntervalSince1970)))")
        let units = [add("IFCSIUNIT(*,.LENGTHUNIT.,.MILLI.,.METRE.)"), add("IFCSIUNIT(*,.AREAUNIT.,$,.SQUARE_METRE.)"),
                     add("IFCSIUNIT(*,.VOLUMEUNIT.,$,.CUBIC_METRE.)"), add("IFCSIUNIT(*,.PLANEANGLEUNIT.,$,.RADIAN.)")]
        let ua = add("IFCUNITASSIGNMENT(\(refs(units)))")
        let world = frame(Vec3(0, 0, 0))
        let n = Vec2.polar((b.site?.north ?? 90) * .pi / 180)
        let north = add("IFCDIRECTION((\(ratio(n.x)),\(ratio(n.y))))")
        let ctx = add("IFCGEOMETRICREPRESENTATIONCONTEXT($,'Model',3,1.E-05,#\(world),#\(north))")
        body = add("IFCGEOMETRICREPRESENTATIONSUBCONTEXT('Body','Model',*,*,*,*,#\(ctx),$,.MODEL_VIEW.,$)")
        axis = add("IFCGEOMETRICREPRESENTATIONSUBCONTEXT('Axis','Model',*,*,*,*,#\(ctx),$,.GRAPH_VIEW.,$)")
        let project = add("IFCPROJECT(\(guid("project")),#\(owner),\(str(b.title)),$,$,$,$,(#\(ctx)),#\(ua))")

        let sitePlace = placement(nil, Vec3(0, 0, 0))
        var siteShape = "$"
        if let s = b.site, s.boundary.count > 2 {
            let solid = extrude(profile(s.boundary), height: 180, at: Vec3(0, 0, -200))
            style(solid, "grass")
            siteShape = ref(shape([solid], type: "SweptSolid"))
        }
        func dms(_ v: Double) -> String { let t = abs(v), d = Int(t), m = Int((t - Double(d)) * 60), s = Int((t - Double(d)) * 3600) % 60, k = v < 0 ? -1 : 1; return "(\(d * k),\(m * k),\(s * k))" }
        let site = add("IFCSITE(\(guid("site")),#\(owner),'Site',$,$,#\(sitePlace),\(siteShape),$,.ELEMENT.,\(dms(b.site?.latitude ?? 35.68)),\(dms(b.site?.longitude ?? 139.76)),0.,$,$)")
        let bPlace = placement(sitePlace, Vec3(0, 0, 0))
        let building = add("IFCBUILDING(\(guid("building")),#\(owner),\(str(b.title)),$,$,#\(bPlace),$,$,.ELEMENT.,$,$,$)")
        var storeys: [Int] = []
        for l in b.levels { storeys.append(storey(l, bPlace)) }
        add("IFCRELAGGREGATES(\(guid("agg-project")),#\(owner),$,$,#\(project),(#\(site)))")
        add("IFCRELAGGREGATES(\(guid("agg-site")),#\(owner),$,$,#\(site),(#\(building)))")
        if !storeys.isEmpty { add("IFCRELAGGREGATES(\(guid("agg-building")),#\(owner),$,$,#\(building),\(refs(storeys)))") }
        for (name, m) in materials.sorted(by: { $0.key < $1.key }) {
            if let ids = byMaterial[name] { add("IFCRELASSOCIATESMATERIAL(\(guid("mat-" + name)),#\(owner),$,$,\(refs(ids)),#\(m.material))") }
        }
    }
    private var byMaterial: [String: [Int]] = [:]

    private func pset(_ product: Int, _ id: String, _ common: (name: String, props: [(String, String)])?, quantities: (name: String, items: [String])? = nil) {
        var sets: [Int] = []
        if let e = c.document[id] {
            let p = [add("IFCPROPERTYSINGLEVALUE('Id',$,IFCIDENTIFIER(\(str(id))),$)"), add("IFCPROPERTYSINGLEVALUE('Source',$,IFCTEXT(\(str(e.source))),$)")]
            sets.append(add("IFCPROPERTYSET(\(guid("kw-" + id)),#\(owner),'Kiwari',$,\(refs(p)))"))
        }
        if let common, !common.props.isEmpty {
            let p = common.props.map { add("IFCPROPERTYSINGLEVALUE('\($0.0)',$,\($0.1),$)") }
            sets.append(add("IFCPROPERTYSET(\(guid("pset-" + id)),#\(owner),'\(common.name)',$,\(refs(p)))"))
        }
        if let q = quantities {
            let p = q.items.map { add($0) }
            sets.append(add("IFCELEMENTQUANTITY(\(guid("qto-" + id)),#\(owner),'\(q.name)',$,$,\(refs(p)))"))
        }
        for (i, s) in sets.enumerated() { add("IFCRELDEFINESBYPROPERTIES(\(guid("rel\(i)-" + id)),#\(owner),$,$,(#\(product)),#\(s))") }
    }

    private func storey(_ l: Level, _ parent: Int) -> Int {
        let b = c.building, plan = c.plan(l.id)!
        let place = placement(parent, Vec3(0, 0, l.elevation))
        let storey = add("IFCBUILDINGSTOREY(\(guid(l.id)),#\(owner),\(str(l.name)),$,$,#\(place),$,$,.ELEMENT.,\(r(l.elevation)))")
        var contained: [Int] = [], spaces: [Int] = []
        let access = AccessGraph(c)
        func label(_ n: String?, _ id: String) -> String { str(n ?? id) }
        func bool(_ v: Bool) -> String { "IFCBOOLEAN(\(v ? ".T." : ".F."))" }

        /// Placed at the storey origin with solids in storey coordinates.
        func simple(_ entity: String, _ id: String, _ name: String?, _ solids: [(Int, String)], _ type: String, _ tail: String) -> Int {
            for s in solids { style(s.0, s.1) }
            let sh = shape(solids.map(\.0), type: type), pl = placement(place, Vec3(0, 0, 0))
            let e = add("\(entity)(\(guid(id)),#\(owner),\(label(name, id)),$,$,#\(pl),#\(sh),\(str(id))\(tail))")
            if let m = solids.first?.1 { byMaterial[m, default: []].append(e) }
            return e
        }

        for f in plan.footprints {
            let w = f.wall, d = w.direction, L = w.length
            let pl = placement(place, Vec3(w.from, w.base), x: d)
            func local(_ p: Vec2) -> Vec2 { let q = p - w.from; return Vec2(q.dot(d), q.cross(d) * -1) }
            let solid: Int
            if w.followsRoof {
                // Elevation outline swept across the thickness.
                let cuts = c.roofs.filter { $0.roof.level == w.level }.flatMap { $0.breaks(w.from, w.to) }.map { $0 * L }.sorted()
                let us = ([L] + cuts.reversed() + [0]).map { u in Vec2(u, c.wallTop(w, w.point(at: u), elevation: l.elevation) - l.elevation - w.base) }
                let prof = profile([Vec2(0, 0), Vec2(L, 0)] + us)
                let o = p3(Vec3(0, w.thickness / 2, 0)), z = dir(0, -1, 0), x = dir(1, 0, 0)
                let fr = add("IFCAXIS2PLACEMENT3D(#\(o),#\(z),#\(x))"), up = dir(0, 0, 1)
                solid = add("IFCEXTRUDEDAREASOLID(#\(prof),#\(fr),#\(up),\(r(w.thickness)))")
            } else { solid = extrude(profile(Geo.simplify(f.polygon.map(local))), height: w.height) }
            style(solid, w.style == .glass ? "glass" : w.material)
            let a = p2(Vec2(0, 0)), z = p2(Vec2(L, 0))
            let line = add("IFCPOLYLINE((#\(a),#\(z)))")
            let sh = shape([solid], type: "SweptSolid", axisLine: line)
            let wall = add("IFCWALL(\(guid(w.id)),#\(owner),\(label(w.name, w.id)),$,$,#\(pl),#\(sh),\(str(w.id)),.\(w.style == .low ? "PARAPET" : w.style == .interior ? "PARTITIONING" : "STANDARD").)")
            byMaterial[w.style == .glass ? "glass" : w.material, default: []].append(wall)
            contained.append(wall)
            pset(wall, w.id, ("Pset_WallCommon", [("Reference", "IFCIDENTIFIER(\(str(w.id)))"), ("IsExternal", bool(w.style == .exterior || w.style == .glass))]),
                 quantities: ("Qto_WallBaseQuantities", ["IFCQUANTITYLENGTH('Length',$,$,\(r(L)),$)", "IFCQUANTITYLENGTH('Width',$,$,\(r(w.thickness)),$)", "IFCQUANTITYLENGTH('Height',$,$,\(r(w.height)),$)"]))

            for o in b.openings(in: w.id) where o.width > 1 && o.height > 1 {
                let op = placement(pl, Vec3(o.at, 0, o.sill))
                let rect = [Vec2(-o.width / 2, -w.thickness / 2 - 20), Vec2(o.width / 2, -w.thickness / 2 - 20), Vec2(o.width / 2, w.thickness / 2 + 20), Vec2(-o.width / 2, w.thickness / 2 + 20)]
                let hole = extrude(profile(rect), height: o.height)
                let hs = shape([hole], type: "SweptSolid")
                let opening = add("IFCOPENINGELEMENT(\(guid("void-" + o.id)),#\(owner),\(str("Opening " + o.id)),$,$,#\(op),#\(hs),$,.OPENING.)")
                add("IFCRELVOIDSELEMENT(\(guid("rv-" + o.id)),#\(owner),$,$,#\(wall),#\(opening))")
                guard let mesh = meshes[o.id] else { continue }
                var solids: [Int] = []
                for part in mesh.parts {
                    let t = tessellate(part.mesh, origin: Vec3(0, 0, l.elevation)); style(t, part.material); solids.append(t)
                }
                let fs = shape(solids, type: "Tessellation"), fp = placement(place, Vec3(0, 0, 0))
                let leaves: String = switch o.type { case "double": "DOUBLE_DOOR_SINGLE_SWING"; case "sliding": o.leaves > 1 ? "DOUBLE_DOOR_SLIDING" : o.hingeAtStart ? "SLIDING_TO_LEFT" : "SLIDING_TO_RIGHT"; case "folding": "FOLDING_TO_LEFT"
                    default: o.opensLeft == o.hingeAtStart ? "SINGLE_SWING_RIGHT" : "SINGLE_SWING_LEFT" }
                let panes = [1: "SINGLE_PANEL", 2: "DOUBLE_PANEL_VERTICAL", 3: "TRIPLE_PANEL_VERTICAL"][o.leaves] ?? "NOTDEFINED"
                let head = "(\(guid(o.id)),#\(owner),\(label(o.name, o.id)),$,$,#\(fp),#\(fs),\(str(o.id)),\(r(o.height)),\(r(o.width))"
                let fill = o.isDoor ? add("IFCDOOR\(head),.DOOR.,.\(leaves).,$)") : add("IFCWINDOW\(head),.WINDOW.,.\(panes).,$)")
                add("IFCRELFILLSELEMENT(\(guid("rf-" + o.id)),#\(owner),$,$,#\(opening),#\(fill))")
                contained.append(fill)
                pset(fill, o.id, (o.isDoor ? "Pset_DoorCommon" : "Pset_WindowCommon", [("Reference", "IFCIDENTIFIER(\(str(o.id)))"), ("IsExternal", bool(access.isExterior(o.id)))]))
            }
        }
        for s in b.slabs where s.level == l.id && s.boundary.count > 2 {
            // One solid per outer loop; holes go to the loop that contains them.
            let loops = c.region(of: s).outline
            let solids = loops.filter { Geo.signedArea($0) > 0 }.map { o in
                extrude(profile(o, loops.filter { h in Geo.signedArea(h) < 0 && Geo.contains(o, Geo.labelPoint(h)) }), height: s.thickness, at: Vec3(0, 0, s.offset - s.thickness))
            }
            guard !solids.isEmpty else { continue }
            let e = simple("IFCSLAB", s.id, s.name, solids.map { ($0, s.material) }, "SweptSolid", ",.\(s.type == "foundation" ? "BASESLAB" : s.type == "ground" ? "PAVING" : "FLOOR").".replacingOccurrences(of: "PAVING", with: "NOTDEFINED"))
            contained.append(e)
            pset(e, s.id, ("Pset_SlabCommon", [("Reference", "IFCIDENTIFIER(\(str(s.id)))")]), quantities: ("Qto_SlabBaseQuantities", ["IFCQUANTITYAREA('NetArea',$,$,\(r(c.region(of: s).area / 1e6)),$)"]))
        }
        for k in b.columns where k.level == l.id {
            let e = simple("IFCCOLUMN", k.id, k.name, [(extrude(profile(k.footprint), height: k.height, at: Vec3(0, 0, k.base)), k.material)], "SweptSolid", ",.COLUMN.")
            contained.append(e); pset(e, k.id, nil)
        }
        func tessellated(_ entity: String, _ id: String, _ name: String?, _ tail: String) {
            guard let m = meshes[id] else { return }
            let solids = m.parts.map { (tessellate($0.mesh, origin: Vec3(0, 0, l.elevation)), $0.material) }
            let e = simple(entity, id, name, solids, "Tessellation", tail)
            contained.append(e); pset(e, id, nil)
        }
        for k in b.beams where k.level == l.id { tessellated("IFCBEAM", k.id, k.name, ",.BEAM.") }
        for k in b.roofs where k.level == l.id {
            tessellated("IFCROOF", k.id, k.name, ",.\(["flat": "FLAT_ROOF", "shed": "SHED_ROOF", "gable": "GABLE_ROOF", "hip": "HIP_ROOF"][k.type] ?? "NOTDEFINED").")
        }
        for k in b.stairs where k.level == l.id {
            tessellated("IFCSTAIR", k.id, k.name, ",.\(k.shape == "L" ? "QUARTER_TURN_STAIR" : k.shape == "U" ? "HALF_TURN_STAIR" : "STRAIGHT_RUN_STAIR").")
        }
        for k in b.rails where k.level == l.id { tessellated("IFCRAILING", k.id, k.name, ",.GUARDRAIL.") }
        for k in b.blocks where k.level == l.id { tessellated("IFCBUILDINGELEMENTPROXY", k.id, k.name, ",.ELEMENT.") }
        for k in b.items where k.level == l.id {
            let sanitary = ["toilet": "TOILETPAN", "bath": "BATH", "basin": "WASHHANDBASIN"][k.type]
            if let s = sanitary { tessellated("IFCSANITARYTERMINAL", k.id, k.name ?? k.type, ",.\(s).") }
            else if ["tree", "plant", "car", "person"].contains(k.type) { tessellated("IFCBUILDINGELEMENTPROXY", k.id, k.name ?? k.type, ",.ELEMENT.") }
            else { tessellated("IFCFURNITURE", k.id, k.name ?? k.type, ",.\(["table": "TABLE", "round_table": "TABLE", "chair": "CHAIR", "desk": "DESK", "bed": "BED", "double_bed": "BED", "sofa": "SOFA", "shelf": "SHELF"][k.type] ?? "NOTDEFINED").") }
        }
        for s in plan.rooms {
            let solid = extrude(profile(s.face.net, s.face.netHoles), height: s.room.ceiling)
            let sh = shape([solid], type: "SweptSolid"), pl = placement(place, Vec3(0, 0, 0))
            let e = add("IFCSPACE(\(guid(s.id)),#\(owner),\(str(s.id)),$,$,#\(pl),#\(sh),\(str(s.room.name)),.ELEMENT.,.\(s.room.use == "terrace" ? "EXTERNAL" : "INTERNAL").,$)")
            spaces.append(e)
            pset(e, s.id, ("Pset_SpaceCommon", [("Reference", "IFCIDENTIFIER(\(str(s.room.use)))")]),
                 quantities: ("Qto_SpaceBaseQuantities", ["IFCQUANTITYAREA('NetFloorArea',$,$,\(r(s.netArea)),$)", "IFCQUANTITYAREA('GrossFloorArea',$,$,\(r(s.area)),$)", "IFCQUANTITYLENGTH('Height',$,$,\(r(s.room.ceiling)),$)"]))
        }
        if !contained.isEmpty { add("IFCRELCONTAINEDINSPATIALSTRUCTURE(\(guid("in-" + l.id)),#\(owner),$,$,\(refs(contained)),#\(storey))") }
        if !spaces.isEmpty { add("IFCRELAGGREGATES(\(guid("agg-" + l.id)),#\(owner),$,$,#\(storey),\(refs(spaces)))") }
        return storey
    }
    private lazy var meshes: [String: ElementMesh] = Dictionary(c.solids(SolidOptions(site: false)).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
}

extension Double {
    func rounded(_ digits: Int) -> Double { let k = pow(10, Double(digits)); let v = (self * k).rounded() / k; return v == 0 ? 0 : v }
}
