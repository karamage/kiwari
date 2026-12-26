import Foundation

/// Static analysis for buildings.
///
/// G = geometry, A = access and use, J = Japanese Building Standards Act (rules=jp).
/// The J rules are simplified pre-checks for early design, not a compliance review.
public struct Checker {
    let c: Compiled
    let b: Building
    let access: AccessGraph
    var out: [Diagnostic] = []

    public static func check(_ c: Compiled) -> [Diagnostic] {
        var k = Checker(c)
        k.walls(); k.openings(); k.rooms(); k.items(); k.polygons(); k.levelsAndStairs(); k.circulation(); k.habitability(); k.siteLimits()
        let all = c.errors + k.out
        return all.enumerated().sorted { ($0.element.severity, $0.offset) < ($1.element.severity, $1.offset) }.map(\.element)
    }

    private init(_ c: Compiled) { self.c = c; b = c.building; access = AccessGraph(c) }

    private mutating func report(_ code: String, _ s: Diagnostic.Severity, _ m: String, _ ja: String, _ ids: [String], at: Vec2? = nil, level: String? = nil, fix: Diagnostic.Fix? = nil) {
        let place = ids.first.flatMap { c.position(of: $0) }
        out.append(Diagnostic(code, s, m, ja: ja, elements: ids, level: level ?? place?.level, at: at ?? place?.at, fix: fix))
    }
    private func n(_ v: Double) -> String { Expr.format(v.rounded()) }
    private func name(_ r: Room) -> String { r.name == r.id ? r.id : "\(r.name) (\(r.id))" }

    // MARK: G1xx geometry

    private mutating func walls() {
        for w in b.walls {
            if w.length < 10 { report("G101", .error, "wall is only \(n(w.length)) mm long", "壁の長さが \(n(w.length)) mm しかありません", [w.id], fix: .init("Delete it", "delete \(w.id)")) }
            if w.style != .virtual, w.thickness < 10 || w.height < 10 { report("G101", .error, "wall needs a positive thickness and height", "壁厚と高さは正の値にしてください", [w.id]) }
        }
        for l in b.levels {
            let ws = b.walls.filter { $0.level == l.id && $0.length >= 10 }
            for i in ws.indices { for j in ws.indices where j > i {
                let p = ws[i], q = ws[j]
                guard abs(p.direction.cross(q.direction)) < 0.01, abs((q.from - p.from).cross(p.direction)) < 20 else { continue }
                let a = (q.from - p.from).dot(p.direction), z = (q.to - p.from).dot(p.direction)
                let overlap = min(p.length, max(a, z)) - max(0, min(a, z))
                guard overlap > 50, p.base < q.base + q.height, q.base < p.base + p.height else { continue }
                let inner = [q, p].first { w in overlap > w.length - 20 && b.openings(in: w.id).isEmpty }
                report("G102", .warning, "\(p.id) and \(q.id) overlap for \(n(overlap)) mm", "\(p.id) と \(q.id) が \(n(overlap)) mm 重なっています", [p.id, q.id],
                       fix: inner.map { .init("Delete \($0.id)", "delete \($0.id)") })
            } }
            // Ends that almost, but not quite, meet another wall.
            for w in ws { for (key, p) in [("from", w.from), ("to", w.to)] {
                let others = ws.filter { $0.id != w.id }
                if others.contains(where: { Geo.distance(p, toSegment: $0.from, $0.to) <= $0.thickness / 2 + 1.5 }) { continue }
                var best: (d: Double, p: Vec2, id: String)?
                for o in others {
                    let nearer = o.from.distance(to: p) < o.to.distance(to: p) ? o.from : o.to
                    var cand: Vec2? = nearer.distance(to: p) < 400 ? nearer : nil
                    if cand == nil, let x = Geo.lineIntersection(p, w.direction, o.from, o.direction), Geo.distance(x, toSegment: o.from, o.to) < 1 { cand = x }
                    if let q = cand, q.distance(to: p) < 400, q.distance(to: p) < best?.d ?? .infinity { best = (q.distance(to: p), q, o.id) }
                }
                if let x = best {
                    report("G103", .warning, "\(w.id).\(key) stops \(n(x.d)) mm short of \(x.id); rooms will not close", "\(w.id) の端点が \(x.id) から \(n(x.d)) mm 離れていて部屋が閉じません", [w.id, x.id],
                           at: p, fix: .init("Extend to \(x.id)", "set \(w.id) \(key)=\(Expr.point(x.p).source)"))
                }
            } }
        }
    }

    private mutating func openings() {
        for o in b.openings {
            guard let w = b.wall(o.wall) else { continue }
            let kind = o.isDoor ? "door" : "window"
            if o.width < 50 || o.height < 50 { report("G104", .error, "\(kind) needs a positive width and height", "幅と高さは正の値にしてください", [o.id]); continue }
            let margin = 0.0, lo = o.at - o.width / 2, hi = o.at + o.width / 2
            if lo < margin - 1 || hi > w.length + 1 {
                let fits = o.width <= w.length
                // Leave a jamb beside the corner when there is room for one.
                let jamb = min(200, max(0, (w.length - o.width) / 2))
                let at = min(max(o.at, o.width / 2 + jamb), w.length - o.width / 2 - jamb)
                report("G104", .error, "\(kind) spans \(n(lo))…\(n(hi)) but \(w.id) is \(n(w.length)) long", "\(o.id) が壁 \(w.id)（長さ \(n(w.length))）からはみ出しています", [o.id, w.id],
                       fix: fits ? .init("Move inside the wall", "set \(o.id) at=\(Expr.num(at).source)") : .init("Shrink to fit", "set \(o.id) at=\(Expr.num(w.length / 2).source) width=\(Expr.num(max(50, w.length - 200)).source)"))
            }
            if !w.followsRoof, o.sill + o.height > w.height + 1 {
                report("G106", .error, "top of \(kind) at \(n(o.sill + o.height)) is above the \(n(w.height)) mm wall", "\(o.id) の上端 \(n(o.sill + o.height)) が壁高 \(n(w.height)) を超えています", [o.id, w.id],
                       fix: w.height > o.sill + 200 ? .init("Lower the head", "set \(o.id) height=\(Expr.num(w.height - o.sill).source)") : nil)
            }
            for q in b.openings where q.wall == o.wall && q.id > o.id {
                let ov = min(hi, q.at + q.width / 2) - max(lo, q.at - q.width / 2)
                if ov > 1, o.sill < q.sill + q.height, q.sill < o.sill + o.height {
                    report("G105", .error, "\(o.id) and \(q.id) overlap by \(n(ov)) mm in \(w.id)", "\(w.id) の \(o.id) と \(q.id) が \(n(ov)) mm 重なっています", [o.id, q.id])
                }
            }
            for x in b.walls where x.id != w.id && x.level == w.level && x.style != .virtual && x.base < w.base + o.sill + o.height && x.base + x.height > w.base + o.sill {
                // A partition running into the opening.
                for p in [x.from, x.to] {
                    let u = (p - w.from).dot(w.direction), v = abs((p - w.from).cross(w.direction))
                    if v < w.thickness, abs(x.direction.cross(w.direction)) > 0.2, u > lo - x.thickness / 2 + 2, u < hi + x.thickness / 2 - 2 {
                        let left = u - x.thickness / 2, right = u + x.thickness / 2
                        let toLeft = left - o.width / 2, toRight = right + o.width / 2
                        let options = [toLeft, toRight].filter { t in
                            t - o.width / 2 >= 0 && t + o.width / 2 <= w.length && !b.openings(in: w.id).contains { $0.id != o.id && min($0.at + $0.width / 2, t + o.width / 2) - max($0.at - $0.width / 2, t - o.width / 2) > 0 }
                        }
                        let to = options.min { abs($0 - o.at) < abs($1 - o.at) }
                        report("G107", .warning, "wall \(x.id) runs into \(kind) \(o.id) at \(n(u)) mm along \(w.id)", "壁 \(x.id) が \(o.id) の開口にぶつかっています", [o.id, x.id],
                               fix: to.map { .init("Slide clear of \(x.id)", "set \(o.id) at=\(Expr.num($0).source)") })
                    }
                }
            }
        }
    }

    private mutating func rooms() {
        for p in c.plans {
            for r in p.openRooms {
                report("G108", .warning, "\(name(r)) is not enclosed by walls, so it has no area", "\(name(r)) は壁で囲まれていないため面積が出ません", [r.id], at: r.at)
            }
            for ids in p.sharedFaces {
                report("G109", .warning, "\(ids.joined(separator: ", ")) are in one enclosed space; separate them with a wall, or type=virtual for open plan", "\(ids.joined(separator: "、")) が同じ空間にあります。壁か type=virtual の壁で区切ってください", ids)
            }
            for f in p.unnamed where f.netArea > 0.3e6 {
                let at = Geo.labelPoint(f.net, holes: f.netHoles), q = Vec2(at.x.rounded(), at.y.rounded())
                report("G110", .info, String(format: "%.1f m² between ", f.centerArea / 1e6) + f.walls.prefix(6).joined(separator: " ") + " has no room", String(format: "%.1f m² の区画に部屋がありません", f.centerArea / 1e6), [],
                       at: at, level: p.level.id, fix: .init("Add a room", "room level=\(p.level.id) at=\(Expr.point(q).source)"))
            }
        }
    }

    private mutating func items() {
        for p in c.plans {
            let its = b.items.filter { $0.level == p.level.id && !$0.isLoose && $0.base < 1500 }
            let solids = p.footprints.filter { $0.wall.style != .low }
            for i in its {
                // Shrink slightly so that furniture may touch walls.
                let foot = Geo.rect(center: i.at, width: i.width - 20, depth: i.depth - 20, rotation: i.rotation)
                for f in solids where f.wall.base < i.base + i.height {
                    if Region([foot], .intersection, [f.polygon]).area > 2000 {
                        report("G111", .warning, "\(i.type) \(i.id) cuts into wall \(f.wall.id)", "\(i.id)（\(i.type)）が壁 \(f.wall.id) に食い込んでいます", [i.id, f.wall.id], fix: pushFix(i, f))
                    }
                }
                for q in its where q.id > i.id && i.base < q.base + q.height && q.base < i.base + i.height {
                    let other = Geo.rect(center: q.at, width: q.width - 20, depth: q.depth - 20, rotation: q.rotation)
                    if Region([foot], .intersection, [other]).area > 2000 {
                        report("G112", .warning, "\(i.type) \(i.id) and \(q.type) \(q.id) overlap", "\(i.id)（\(i.type)）と \(q.id)（\(q.type)）が重なっています", [i.id, q.id])
                    }
                }
            }
            for o in b.openings where o.isDoor && b.levelOf[o.id] == p.level.id {
                guard let w = b.wall(o.wall), o.width > 100 else { continue }
                let s: Double = o.opensLeft ? 1 : -1
                // Swing doors need the quarter circle, others just standing room on both sides.
                var zones: [(poly: [Vec2], swing: Bool)] = []
                if o.type == "swing" || o.type == "double" {
                    let hinges: [(Double, Double)] = o.type == "double" ? [(o.at - o.width / 2, 1), (o.at + o.width / 2, -1)] : [o.hingeAtStart ? (o.at - o.width / 2, 1) : (o.at + o.width / 2, -1)]
                    for (u, dir) in hinges {
                        let r = (o.type == "double" ? o.width / 2 : o.width) - 20
                        let h = w.point(at: u, side: s * w.thickness / 2)
                        zones.append(([h] + (0...8).map { k in let a = Double(k) / 8 * .pi / 2; return h + w.direction * (dir * cos(a) * r) + w.direction.left * (s * sin(a) * r) }, true))
                    }
                }
                for v in [1.0, -1.0] {
                    let t = w.thickness / 2
                    zones.append(([w.point(at: o.at - o.width / 2 + 80, side: v * t), w.point(at: o.at + o.width / 2 - 80, side: v * t), w.point(at: o.at + o.width / 2 - 80, side: v * (t + 450)), w.point(at: o.at - o.width / 2 + 80, side: v * (t + 450))], false))
                }
                for i in its where i.base < 1900 {
                    for z in zones where Region([z.poly], .intersection, [i.footprint]).area > 4000 {
                        report("G113", .warning, z.swing ? "\(i.type) \(i.id) is in the swing of door \(o.id)" : "\(i.type) \(i.id) blocks door \(o.id)",
                               z.swing ? "\(i.id)（\(i.type)）が扉 \(o.id) の開閉範囲にあります" : "\(i.id)（\(i.type)）が扉 \(o.id) をふさいでいます", [i.id, o.id])
                        break
                    }
                }
            }
        }
    }
    /// Pushes an item out of a wall on the side it is mostly on.
    private func pushFix(_ i: Item, _ f: WallFootprint) -> Diagnostic.Fix? {
        let w = f.wall, n = w.direction.left
        let side: Double = (i.at - w.from).dot(n) >= 0 ? 1 : -1
        let reach = i.footprint.map { side * ($0 - w.from).dot(n) }.min() ?? 0
        let d = w.thickness / 2 - reach + 5
        guard d > 0, d < 600 else { return nil }
        let q = i.at + n * (side * d)
        return .init("Push off the wall", "set \(i.id) at=\(Expr.point(Vec2(q.x.rounded(), q.y.rounded())).source)")
    }

    private mutating func polygons() {
        for (id, poly) in b.slabs.map({ ($0.id, $0.boundary) }) + b.roofs.map({ ($0.id, $0.boundary) }) + b.blocks.map({ ($0.id, $0.boundary) }) + (b.site.map { [("site", $0.boundary)] } ?? []) {
            if id == "site", poly.isEmpty { continue }
            if poly.count < 3 || Geo.area(poly) < 100 { report("G114", .error, "boundary needs at least three points and an area", "輪郭には3点以上と面積が必要です", [id]) }
            else if Geo.isSelfIntersecting(Geo.simplify(poly)) { report("G114", .error, "boundary crosses itself", "輪郭が自己交差しています", [id]) }
        }
        for r in b.roofs {
            if r.type == "hip", r.boundary.count > 2, !Geo.isConvex(r.boundary) {
                report("G115", .warning, "hip roof on a non-convex boundary is drawn flat; split it into convex roofs that overlap", "凹形の輪郭では寄棟を作れません。凸形の屋根に分けてください", [r.id])
            }
            if r.pitch < 0 || r.pitch > 30 { report("G115", .error, "pitch \(n(r.pitch)) is outside 0…30 (rise per 10)", "勾配は 0〜30 寸にしてください", [r.id]) }
        }
    }

    private mutating func levelsAndStairs() {
        for (i, l) in b.levels.enumerated() where i + 1 < b.levels.count {
            let u = b.levels[i + 1], gap = u.elevation - l.elevation
            if abs(gap - l.height) > 1 {
                report("G116", .warning, "\(l.id) is \(n(l.height)) high but \(u.id) starts \(n(gap)) above it", "\(l.id) の階高 \(n(l.height)) と \(u.id) までの高さ \(n(gap)) が合いません", [l.id, u.id],
                       fix: .init("Set height to \(n(gap))", "set \(l.id) height=\(u.id).elevation-\(l.id).elevation"))
            }
        }
        for s in c.stairs {
            let st = s.stair
            guard let l = b.level(st.level) else { continue }
            guard let u = b.levelAbove(st.level) else {
                report("G117", .warning, "stair starts on the top level and leads nowhere", "最上階から上がる階段です", [st.id]); continue
            }
            if abs(st.rise - (u.elevation - l.elevation)) > 1 {
                report("G117", .error, "stair climbs \(n(st.rise)) but \(u.id) is \(n(u.elevation - l.elevation)) above", "階段の上り高 \(n(st.rise)) が階高 \(n(u.elevation - l.elevation)) と合いません", [st.id],
                       fix: .init("Match the storey", "set \(st.id) rise=\(u.id).elevation-\(l.id).elevation"))
            }
            for (lv, inset) in [(st.level, 30.0)] {
                let foot = s.steps.map { st in Geo.offset(st.polygon, by: -inset) }
                for f in c.plan(lv)?.footprints ?? [] where f.wall.style != .low && Region([f.polygon], .intersection, foot).area > 5000 {
                    report("G118", .warning, "stair \(st.id) runs into wall \(f.wall.id)", "階段 \(st.id) が壁 \(f.wall.id) にぶつかっています", [st.id, f.wall.id])
                }
            }
            let jp = b.rules == "jp"
            if st.riser > (jp ? 230 : 220) + 0.01 || st.tread < (jp ? 150 : 210) || st.width < 750 {
                let need = Int((st.rise / 200).rounded(.up))
                report(jp ? "J304" : "A206", jp ? .error : .warning,
                       "stair has risers of \(n(st.riser)), treads of \(n(st.tread)), width \(n(st.width)); " + (jp ? "homes need ≤230, ≥150, ≥750 (Enforcement Order art. 23)" : "aim for ≤220, ≥210, ≥750"),
                       "階段の蹴上 \(n(st.riser))・踏面 \(n(st.tread))・幅 \(n(st.width)) が基準（" + (jp ? "住宅: 230以下・150以上・750以上、令23条" : "220以下・210以上・750以上") + "）を満たしません", [st.id],
                       fix: .init("Use safe dimensions", "set \(st.id) risers=\(need) tread=\(n(max(st.tread, 225))) width=\(n(max(st.width, 750)))"))
            }
        }
    }

    // MARK: A2xx access and use

    private mutating func circulation() {
        let rooms = c.rooms.filter { !["void", "closet", "terrace"].contains($0.room.use) }
        guard !rooms.isEmpty else { return }
        let entries = b.openings.filter { $0.isDoor && access.isExterior($0.id) }
        if entries.isEmpty {
            report("A201", .warning, "no door leads outside", "外部に通じる扉がありません", [])
        } else {
            for r in rooms {
                if let s = access.roomSpace[r.id], !access.reachable.contains(s) {
                    report("A202", .warning, "\(name(r.room)) cannot be reached from an entrance", "\(name(r.room)) へ玄関から到達できません", [r.id])
                }
            }
        }
        for r in rooms where r.room.use == "corridor" {
            let e = Bounds2(r.face.net)!.size, w = min(e.x, e.y)
            if w < 750, Geo.isConvex(r.face.net) { report("A203", .warning, "corridor \(r.id) is \(n(w)) mm clear; 780 or more is usual", "廊下 \(r.id) の有効幅が \(n(w)) mm です（780 mm 以上が目安）", [r.id]) }
        }
        for o in b.openings where o.isDoor && o.width >= 50 {
            guard o.width < 700, let s = access.sides[o.id] else { continue }
            let small = c.rooms.contains { r in ["closet", "toilet", "bath"].contains(r.room.use) && (access.roomSpace[r.id] == s.left || access.roomSpace[r.id] == s.right) }
            if !small { report("A204", .info, "door \(o.id) is \(n(o.width)) wide; 750 clear lets a wheelchair through", "扉 \(o.id) の幅は \(n(o.width)) mm です（車いすは有効 750 mm が目安）", [o.id], fix: .init("Widen to 800", "set \(o.id) width=800")) }
        }
    }

    // MARK: habitability

    private mutating func habitability() {
        let jp = b.rules == "jp"
        for r in c.rooms {
            if r.room.isHabitable, let s = access.roomSpace[r.id] {
                var light = 0.0, air = 0.0
                for o in b.openings where access.isExterior(o.id) {
                    guard let e = access.sides[o.id], e.left == s || e.right == s else { continue }
                    let a = o.width * o.height / 1e6
                    if !o.isDoor { light += a } else if o.material == "glass" { light += a }
                    if o.type == "fixed" { continue }
                    air += a * (o.type == "sliding" ? 0.5 : 1)
                }
                for w in b.walls where w.style == .glass && r.face.walls.contains(w.id) { light += w.length * min(w.height, r.room.ceiling) / 1e6 }
                let dwelling = !["office", "meeting"].contains(r.room.use)
                if jp, dwelling, light < r.area / 7 {
                    report("J301", .error, String(format: "%@ has %.2f m² of window for %.1f m² of floor; daylight needs 1/7 = %.2f m² (Building Standards Act art. 28, before the correction factor)", name(r.room), light, r.area, r.area / 7),
                           String(format: "%@ の採光面積 %.2f m² が床面積 %.1f m² の1/7（%.2f m²）に足りません（法28条、補正係数は未考慮）", name(r.room), light, r.area, r.area / 7), [r.id])
                } else if light == 0 {
                    report("A205", .warning, "\(name(r.room)) has no window", "\(name(r.room)) に窓がありません", [r.id])
                }
                if jp, air < r.area / 20 {
                    report("J302", .warning, String(format: "%@ has %.2f m² openable; ventilation needs 1/20 = %.2f m² or mechanical ventilation (art. 28-2)", name(r.room), air, r.area / 20),
                           String(format: "%@ の換気面積 %.2f m² が1/20（%.2f m²）に足りません（法28条2項、機械換気で代替可）", name(r.room), air, r.area / 20), [r.id])
                }
                if jp, r.room.ceiling < 2100 {
                    report("J303", .error, "\(name(r.room)) ceiling is \(n(r.room.ceiling)); habitable rooms need 2100 (Enforcement Order art. 21)", "\(name(r.room)) の天井高 \(n(r.room.ceiling)) が 2100 未満です（令21条）", [r.id], fix: .init("Raise to 2400", "set \(r.id) ceiling=2400"))
                }
            }
            if let l = b.level(r.room.level), r.room.ceiling > l.height + 1, !["void", "stairs"].contains(r.room.use), b.levelAbove(l.id) != nil {
                report("G119", .warning, "\(name(r.room)) ceiling \(n(r.room.ceiling)) is above the storey height \(n(l.height))", "\(name(r.room)) の天井高が階高を超えています", [r.id])
            }
        }
        if jp { for r in b.rails where r.height < 1100 {
            report("J309", .warning, "railing is \(n(r.height)) high; balconies and roofs need 1100 (Enforcement Order art. 126)", "手すり高 \(n(r.height)) が 1100 未満です（令126条）", [r.id], fix: .init("Raise to 1100", "set \(r.id) height=1100"))
        } }
    }

    private mutating func siteLimits() {
        guard let s = b.site, s.boundary.count > 2 else { return }
        let m = Metrics(c)
        if let max = s.coverage, m.coverage > max + 0.005 {
            report("J305", .error, String(format: "building coverage is %.1f%%, the limit is %.0f%%", m.coverage, max), String(format: "建蔽率 %.1f%% が上限 %.0f%% を超えています", m.coverage, max), ["site"])
        }
        if let max = s.far, m.floorAreaRatio > max + 0.005 {
            report("J306", .error, String(format: "floor area ratio is %.1f%%, the limit is %.0f%%", m.floorAreaRatio, max), String(format: "容積率 %.1f%% が上限 %.0f%% を超えています", m.floorAreaRatio, max), ["site"])
        }
        var worst: (d: Double, id: String)?
        for p in c.plans { for f in p.footprints {
            for q in f.polygon {
                let d = Geo.distance(q, toPolygon: s.boundary) * (Geo.contains(s.boundary, q) ? 1 : -1)
                if d < worst?.d ?? .infinity { worst = (d, f.wall.id) }
            }
        } }
        if let w = worst {
            if w.d < -1 { report("G120", .error, "wall \(w.id) is \(n(-w.d)) mm outside the site", "壁 \(w.id) が敷地から \(n(-w.d)) mm はみ出しています", [w.id]) }
            else if b.rules == "jp", w.d < 500 { report("J307", .info, "wall \(w.id) is \(n(w.d)) mm from the boundary; Civil Code art. 234 asks for 500", "壁 \(w.id) と敷地境界の距離が \(n(w.d)) mm です（民法234条は 500 mm 以上）", [w.id]) }
        }
    }
}
