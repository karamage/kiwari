import AppKit
import SwiftUI
import KiwariCore
import KiwariMCP
import KiwariRender

/// The drafting canvas. Every gesture ends in an edit script; dragging shows the same script live.
final class PlanView: NSView {
    struct Snap {
        var point: Vec2
        /// Source of the point it caught, so a wall drawn to `(m*10,0)` keeps following `m`.
        var source: String?
        var label: String?
        var guides: [(Vec2, Vec2)] = []
        var text: String { source ?? "(\(Expr.format(point.x)),\(Expr.format(point.y)))" }
    }
    private enum Drag {
        case none, pan(CGPoint), marquee(Vec2, additive: Bool), pending(CGPoint, String)
        case move(ids: [String], anchor: Vec2, start: Vec2, base: Document, copy: Bool)
        case vertex(id: String, attribute: String, index: Int, start: Vec2, base: Document)
        case jamb(id: String, end: Bool, base: Document)
    }

    let store: Store
    private var scale: CGFloat = 0.05, center = Vec2(4000, 3000)
    /// Keeps the whole plan in view until someone zooms or pans.
    private var follows = true, seenFocus = 0, seenTool = 0
    private var drag = Drag.none, script: String?
    private var cursor: Snap?, raw = Vec2.zero, chain: [Snap] = [], typed = "", itemRotation = 0.0, hingeAtEnd = false
    private var measured: (Vec2, Vec2)?
    private var cache: (version: Int, level: String, dims: Bool, items: Bool, ids: Bool, drawing: PlanDrawing)?
    private var before: (key: String, compiled: Compiled)?
    private var spaceDown = false

    init(_ s: Store) {
        store = s
        super.init(frame: .zero)
        track(self) { v in
            let s = v.store
            _ = (s.version, s.selection, s.level, s.showDimensions, s.showFurniture, s.showIDs, s.hover, s.diagnostics, s.reviewing, s.comparing, s.itemType, s.wallType)
            if s.toolVersion != v.seenTool { v.seenTool = s.toolVersion; v.reset() }
            if s.focus.count != v.seenFocus { v.seenFocus = s.focus.count; v.frame(s.focus.ids) }
            v.needsDisplay = true
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }
    override func setFrameSize(_ n: NSSize) { super.setFrameSize(n); if follows { fit() } }
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        super.updateTrackingAreas()
    }

    // MARK: view transform

    private var transform: CGAffineTransform {
        CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: bounds.midX - center.x * scale, ty: bounds.midY - center.y * scale)
    }
    func view(_ p: Vec2) -> CGPoint { CGPoint(x: p.x, y: p.y).applying(transform) }
    private func model(_ p: CGPoint) -> Vec2 { Vec2(center.x + (p.x - bounds.midX) / scale, center.y + (p.y - bounds.midY) / scale) }
    private func at(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

    func fit() {
        let b = store.compiled.bounds ?? Bounds2(min: Vec2(-1000, -1000), max: Vec2(9000, 7000))
        frame(b.inset(by: -max(1400, b.size.length * 0.08)))
        follows = true
    }
    private func frame(_ b: Bounds2) {
        guard bounds.width > 120 else { return }
        // The toolbox covers the left edge.
        let bar: CGFloat = 52
        scale = min(1, max(0.004, min((bounds.width - bar) / max(1, b.size.x), bounds.height / max(1, b.size.y))))
        center = b.center - Vec2(bar / 2 / scale, 0)
        follows = false
        needsDisplay = true
    }
    private func frame(_ ids: [String]) {
        guard !ids.isEmpty else { fit(); return }
        let c = store.compiled
        guard let l = store.level, let b = Bounds2(ids.flatMap { c.outline(of: $0, level: l).flatMap { $0 } }) else { return }
        let seen = Bounds2(min: model(.zero), max: model(CGPoint(x: bounds.maxX, y: bounds.maxY)))
        // Leave the view alone when the element is comfortably visible already.
        if seen.contains(b.min), seen.contains(b.max), b.size.length * scale > 40 { return }
        frame(b.inset(by: -max(1500, b.size.length * 0.5)))
    }

    // MARK: snapping

    private var level: String? { store.level }
    private var plan: LevelPlan? { level.flatMap(store.compiled.plan) }

    private func snap(_ p: Vec2, from: Vec2? = nil, excluding: Set<String> = [], ortho: Bool = false) -> Snap {
        guard !NSEvent.modifierFlags.contains(.command) else { return Snap(point: Vec2(p.x.rounded(), p.y.rounded())) }
        let c = store.compiled, b = c.building, tol = 9 / Double(scale)
        var points: [(Vec2, String?, String)] = []
        for w in b.walls where w.level == level && !excluding.contains(w.id) {
            let e = c.document[w.id]
            points.append((w.from, e?["from"]?.source, L("end", "端点"))); points.append((w.to, e?["to"]?.source, L("end", "端点")))
            points.append((w.from.lerp(w.to, 0.5), nil, L("middle", "中点")))
        }
        for x in b.columns where x.level == level && !excluding.contains(x.id) { points.append((x.at, c.document[x.id]?["at"]?.source, L("column", "柱"))) }
        for (i, g) in b.grids.enumerated() { for h in b.grids[(i + 1)...] {
            if let q = Geo.lineIntersection(g.from, g.to - g.from, h.from, h.to - h.from) { points.append((q, nil, "\(g.name)–\(h.name)")) }
        } }
        // Storeys usually stack: corners of the floor below help when drawing the next.
        if let l = level, let i = b.levels.firstIndex(where: { $0.id == l }), i > 0 {
            for w in b.walls where w.level == b.levels[i - 1].id { for k in ["from", "to"] { points.append((k == "from" ? w.from : w.to, c.document[w.id]?[k]?.source, L("below", "下階"))) } }
        }
        if !ortho, let hit = points.filter({ $0.0.distance(to: p) < tol }).min(by: { $0.0.distance(to: p) < $1.0.distance(to: p) }) {
            return Snap(point: hit.0, source: hit.1, label: hit.2)
        }
        var q = p, xs = false, ys = false, guides: [(Vec2, Vec2)] = []
        if let f = from {
            if ortho { if abs(p.x - f.x) < abs(p.y - f.y) { q.x = f.x; xs = true } else { q.y = f.y; ys = true } }
            else if abs(p.x - f.x) < tol { q.x = f.x; xs = true } else if abs(p.y - f.y) < tol { q.y = f.y; ys = true }
        }
        func align(vertical: Bool) -> (Vec2, String?, String)? {
            points.filter { abs(vertical ? $0.0.x - p.x : $0.0.y - p.y) < tol * 0.7 }.min { $0.0.distance(to: p) < $1.0.distance(to: p) }
        }
        if !xs, let a = align(vertical: true) { q.x = a.0.x; xs = true; guides.append((a.0, q)) }
        if !ys, let a = align(vertical: false) { q.y = a.0.y; ys = true; guides.append((a.0, q)) }
        var label: String?
        if !xs || !ys {
            for w in b.walls where w.level == level && !excluding.contains(w.id) {
                let d = w.direction, near = Geo.closestPoint(on: w.from, w.to, to: q)
                guard near.point.distance(to: q) < tol else { continue }
                if xs, abs(d.x) > 1e-6 { q = Vec2(q.x, w.from.y + (q.x - w.from.x) / d.x * d.y); ys = true }
                else if ys, abs(d.y) > 1e-6 { q = Vec2(w.from.x + (q.y - w.from.y) / d.y * d.x, q.y); xs = true }
                else if !xs, !ys {
                    let u = (near.t * w.length / 10).rounded() * 10
                    q = w.point(at: min(w.length, u)); xs = true; ys = true
                }
                label = L("on ", "線上 ") + w.id
                break
            }
        }
        let step: Double = scale > 0.12 ? 10 : scale > 0.03 ? 50 : 100, o = from ?? .zero
        if !xs { q.x = o.x + ((q.x - o.x) / step).rounded() * step }
        if !ys { q.y = o.y + ((q.y - o.y) / step).rounded() * step }
        return Snap(point: q, label: label, guides: guides.map { ($0.0, q) })
    }

    private func nearestWall(_ p: Vec2, within: Double) -> Wall? {
        store.compiled.building.walls.filter { $0.level == level && $0.style != .virtual }
            .map { ($0, Geo.distance(p, toSegment: $0.from, $0.to)) }.filter { $0.1 < within }.min { $0.1 < $1.1 }?.0
    }
    /// Host wall, position and side for a door or window under the cursor.
    private func openingSpot(_ p: Vec2) -> (wall: Wall, at: Double, left: Bool, width: Double)? {
        guard let w = nearestWall(p, within: 28 / Double(scale) + 100) else { return nil }
        let width = store.tool == .door ? 800.0 : 1650, d = p - w.from
        var u = d.dot(w.direction)
        if abs(u - w.length / 2) < 9 / Double(scale) { u = w.length / 2 } else { u = (u / 10).rounded() * 10 }
        let low = width / 2 + 60
        guard w.length > low * 2 else { return (w, w.length / 2, true, width) }
        return (w, min(max(u, low), w.length - low), w.direction.cross(d) > 0, width)
    }
    private func itemSpot(_ p: Vec2) -> Item {
        let s = Item.size(store.itemType)
        var i = Item(id: "", name: nil, level: level ?? "", type: store.itemType, at: snap(p).point, rotation: itemRotation, width: s.width, depth: s.depth, height: s.height, base: 0)
        if !i.isLoose, !["table", "round_table", "island"].contains(i.type), let w = nearestWall(p, within: 450 + w0(i)) {
            let side: Double = w.direction.cross(p - w.from) > 0 ? 1 : -1, n = w.direction.left * side
            let u = ((p - w.from).dot(w.direction) / 10).rounded() * 10
            i.at = w.point(at: u) + n * (w.thickness / 2 + i.depth / 2)
            i.at = Vec2((i.at.x * 10).rounded() / 10, (i.at.y * 10).rounded() / 10)
            i.rotation = ((-n).angle * 180 / .pi - 90 + itemRotation + 720).truncatingRemainder(dividingBy: 360).rounded()
        }
        return i
    }
    private func w0(_ i: Item) -> Double { i.depth / 2 }

    // MARK: hit testing

    private func hit(_ p: Vec2) -> String? {
        let c = store.compiled, b = c.building, tol = 5 / Double(scale)
        guard let l = level else { return nil }
        if let n = b.notes.first(where: { n in !n.resolved && c.anchor(of: n).map { $0.level == l && $0.at.distance(to: p) < 11 / Double(scale) } ?? false }) { return n.id }
        func inside(_ id: String, _ grow: Double = 0) -> Bool {
            c.outline(of: id, level: l).contains { Geo.contains($0, p) || (grow > 0 && Geo.distance(p, toPolygon: $0) < grow) }
        }
        if let o = b.openings.first(where: { inside($0.id, tol / 2) }) { return o.id }
        if let x = b.columns.first(where: { $0.level == l && inside($0.id, tol) }) { return x.id }
        if store.showFurniture, let i = b.items.filter({ $0.level == l && inside($0.id) }).min(by: { $0.width * $0.depth < $1.width * $1.depth }) { return i.id }
        if let w = b.walls.first(where: { $0.level == l && inside($0.id, tol / 2) }) { return w.id }
        for id in b.beams.map(\.id) + b.rails.map(\.id) + b.stairs.map(\.id) where b.levelOf[id] == l && inside(id, tol / 2) { return id }
        // Big flat things are grabbed by their edge, so rooms stay easy to pick.
        for id in b.roofs.map(\.id) + b.slabs.map(\.id) + b.blocks.map(\.id) where b.levelOf[id] == l {
            if c.outline(of: id, level: l).contains(where: { Geo.distance(p, toPolygon: $0) < tol }) { return id }
        }
        if let r = c.plan(l)?.room(at: p) { return r.id }
        return b.blocks.first { $0.level == l && inside($0.id) }?.id ?? b.slabs.first { $0.level == l && $0.type != "ground" && inside($0.id) }?.id
    }

    private struct Handle { var at: Vec2; var drag: Drag }
    /// Grips of the single selected element.
    private var handles: [Handle] {
        guard store.tool == .select, store.selection.count == 1, let id = store.selection.first, let e = store.shown[id], let l = level else { return [] }
        let b = store.compiled.building, d = store.shown
        if let w = b.wall(id), w.level == l { return [Handle(at: w.from, drag: .vertex(id: id, attribute: "from", index: 0, start: w.from, base: d)), Handle(at: w.to, drag: .vertex(id: id, attribute: "to", index: 0, start: w.to, base: d))] }
        if let o = b.openings.first(where: { $0.id == id }), let w = b.wall(o.wall), w.level == l {
            return [Handle(at: w.point(at: o.at - o.width / 2), drag: .jamb(id: id, end: false, base: d)), Handle(at: w.point(at: o.at + o.width / 2), drag: .jamb(id: id, end: true, base: d))]
        }
        for name in ["boundary", "path"] {
            guard case .list? = e[name], b.levelOf[id] == l || e.kind == .site, let pts = Self.points(e[name]!, d) else { continue }
            return pts.enumerated().map { Handle(at: $1, drag: .vertex(id: id, attribute: name, index: $0, start: $1, base: d)) }
        }
        return []
    }
    private static func points(_ x: Expr, _ d: Document) -> [Vec2]? {
        guard case .list(let l) = x else { return nil }
        let ev = Evaluator(d)
        return l.map { (try? ev.evaluate($0))?.point ?? .zero }
    }

    // MARK: mouse

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let v = at(e), p = model(v)
        raw = p
        if spaceDown { drag = .pan(v); return }
        guard store.level != nil else { return }
        switch store.tool {
        case .select: selectDown(e, v, p)
        case .wall, .slab:
            let s = nextPoint(e)
            if store.tool == .slab, chain.count > 2, s.point.distance(to: chain[0].point) < 9 / Double(scale) { finishSlab(); return }
            addPoint(s)
        case .door, .window:
            guard let s = openingSpot(p) else { store.say(L("Point at a wall", "壁の上を指してください")); return }
            let k = store.tool.rawValue
            place("\(k) in=\(s.wall.id) at=\(Expr.format(s.at))" + (store.tool == .door ? " side=\(s.left ? "left" : "right")" + (hingeAtEnd ? " hinge=end" : "") : ""), L("Add \(k) in \(s.wall.id)", "\(s.wall.id) に\(store.tool.title)を追加"))
        case .room:
            guard let f = plan?.faces.first(where: { $0.contains(p) }) else { store.say(L("No enclosed space here", "ここは壁で囲まれていません")); return }
            if let r = plan?.room(at: p) { store.selection = [r.id]; return }
            let q = Geo.labelPoint(f.center, holes: f.holes)
            place("room \"\(L("Room", "部屋"))\" level=\(level!) at=(\(Expr.format((q.x / 10).rounded() * 10)),\(Expr.format((q.y / 10).rounded() * 10)))", L("Add room", "部屋を追加"))
        case .column: place("column level=\(level!) at=\(snap(p).text)", L("Add column", "柱を追加"))
        case .item:
            let i = itemSpot(p)
            place("item level=\(level!) type=\(i.type) at=(\(Expr.format(i.at.x)),\(Expr.format(i.at.y)))" + (i.rotation == 0 ? "" : " rotation=\(Expr.format(i.rotation))"), L("Add \(i.type)", "\(i.type) を配置"))
        case .note: store.noteTarget = (hit(p), snap(p).point)
        case .measure:
            let s = snap(p, from: chain.last?.point, ortho: e.modifierFlags.contains(.shift))
            if let a = chain.last { measured = (a.point, s.point); chain = [] } else { chain = [s]; measured = nil }
        }
        needsDisplay = true
    }
    private func selectDown(_ e: NSEvent, _ v: CGPoint, _ p: Vec2) {
        if let h = handles.first(where: { hypot(view($0.at).x - v.x, view($0.at).y - v.y) < 8 }) { drag = h.drag; return }
        let id = hit(p), more = e.modifierFlags.contains(.shift)
        if let id {
            if e.clickCount == 2 { store.side = .inspector; store.showSide = true }
            if more { store.selection.formSymmetricDifference([id]) } else if !store.selection.contains(id) { store.selection = [id] }
            // Rooms are derived from walls: dragging one selects instead of moving it.
            drag = store.shown[id]?.kind == .room ? .marquee(p, additive: more) : .pending(v, id)
        } else {
            if !more { store.selection = [] }
            drag = .marquee(p, additive: more)
        }
    }
    override func mouseDragged(with e: NSEvent) {
        let v = at(e), p = model(v)
        raw = p
        switch drag {
        case .pan(let q): follows = false; center = center - Vec2((v.x - q.x) / scale, (v.y - q.y) / scale); drag = .pan(v)
        case .pending(let q, let id) where hypot(v.x - q.x, v.y - q.y) > 4:
            let ids = store.selection.contains(id) ? store.selection.sorted() : [id], b = store.compiled.building
            let anchor = b.wall(id)?.from ?? store.compiled.position(of: id)?.at ?? model(q)
            drag = .move(ids: ids, anchor: anchor, start: model(q), base: store.shown, copy: e.modifierFlags.contains(.option))
        case .move(let ids, let anchor, let start, let base, let copy):
            var target = anchor + (p - start)
            let single = ids.count == 1 ? Building.evaluate(base).0.wall(ids[0]) : nil
            if let w = single, !copy { target = anchor + w.direction.left * (p - start).dot(w.direction.left) }
            let s = snap(target, from: anchor, excluding: Set(ids).union(joined(ids, base)), ortho: e.modifierFlags.contains(.shift))
            cursor = s
            var d = s.point - anchor
            if let w = single, !copy { d = w.direction.left * ((d.dot(w.direction.left) / 5).rounded() * 5) }
            let by = "by=(\(Expr.num(d.x).source),\(Expr.num(d.y).source))"
            script = d.length < 0.5 ? nil : (copy ? "copy " : "move ") + ids.joined(separator: " ") + " " + by
            if let script { store.preview(script, on: base) } else { store.cancelPreview() }
        case .vertex(let id, let name, let index, let start, let base):
            let s = snap(p, from: start, excluding: [id], ortho: e.modifierFlags.contains(.shift))
            cursor = s
            script = vertexScript(id, name, index, start, s, base)
            if let script { store.preview(script, on: base) }
        case .jamb(let id, let end, let base):
            let b = Building.evaluate(base).0
            guard let o = b.openings.first(where: { $0.id == id }), let w = b.wall(o.wall) else { return }
            let fixed = end ? o.at - o.width / 2 : o.at + o.width / 2
            let u = min(w.length, max(0, ((p - w.from).dot(w.direction) / 10).rounded() * 10)), width = max(100, end ? u - fixed : fixed - u)
            script = "set \(id) width=\(Expr.format(width)) at=\(Expr.format(end ? fixed + width / 2 : fixed - width / 2))"
            store.preview(script!, on: base)
        default: break
        }
        needsDisplay = true
    }
    private func joined(_ ids: [String], _ base: Document) -> Set<String> {
        let w = Building.evaluate(base).0.walls, mine = w.filter { ids.contains($0.id) }.flatMap { [$0.from, $0.to] }
        return Set(w.filter { x in mine.contains { $0.distance(to: x.from) < 1 || $0.distance(to: x.to) < 1 } }.map(\.id))
    }
    /// Moves one corner. Walls that share it follow, and expressions keep their form.
    private func vertexScript(_ id: String, _ name: String, _ index: Int, _ start: Vec2, _ s: Snap, _ base: Document) -> String? {
        let d = s.point - start
        func moved(_ x: Expr) -> String {
            if s.source != nil, base.dependents(of: [id]).isDisjoint(with: refs(s.source!)) { return s.text }
            guard case .point(let a, let b) = x else { return s.text }
            return Expr.point(a.adding(d.x), b.adding(d.y)).source
        }
        guard d.length > 0.5, let e = base[id], let value = e[name] else { return nil }
        if case .list(var l) = value {
            guard index < l.count, let x = try? Document(source: "slab X boundary=[\(moved(l[index]))]"), case .list(let n)? = x["X"]?["boundary"], let p = n.first else { return nil }
            l[index] = p
            return "set \(id) \(name)=\(Expr.list(l).source)"
        }
        let b = Building.evaluate(base).0
        guard let me = b.wall(id) else { return "set \(id) \(name)=\(moved(value))" }
        return b.walls.filter { $0.level == me.level }.flatMap { w in
            [("from", w.from), ("to", w.to)].compactMap { k, p in p.distance(to: start) < 1 ? base[w.id]?[k].map { "set \(w.id) \(k)=\(moved($0))" } : nil }
        }.joined(separator: "\n")
    }
    private func refs(_ source: String) -> Set<String> { (try? Document(source: "slab X boundary=[\(source)]"))?["X"]?.references ?? [] }

    override func mouseUp(with e: NSEvent) {
        defer { drag = .none; script = nil; cursor = nil; needsDisplay = true }
        switch drag {
        case .marquee(let a, let additive):
            guard let r = Bounds2([a, raw]), r.size.length * scale > 6, let l = level else { return }
            let c = store.compiled
            let ids = c.document.elements.filter { ![.room, .site, .slab, .roof].contains($0.kind) }.map(\.id)
                .filter { id in let o = c.outline(of: id, level: l); return !o.isEmpty && o.allSatisfy { $0.allSatisfy(r.contains) } }
            store.selection = additive ? store.selection.union(ids) : Set(ids)
        case .move(let ids, _, _, _, let copy):
            guard let script else { store.cancelPreview(); return }
            if let made = store.edit(script, (copy ? L("Copy ", "複製 ") : L("Move ", "移動 ")) + ids.prefix(4).joined(separator: " ")), copy { store.selection = Set(made) }
        case .vertex(let id, _, _, _, _), .jamb(let id, _, _):
            guard let script else { store.cancelPreview(); return }
            store.edit(script, L("Reshape ", "変形 ") + id)
        case .pending(_, let id) where !e.modifierFlags.contains(.shift): store.selection = [id]
        default: break
        }
    }
    override func mouseMoved(with e: NSEvent) {
        raw = model(at(e))
        if [.wall, .slab, .column, .measure, .note].contains(store.tool) { cursor = nextPoint(e) }
        if [.select, .note].contains(store.tool) { let h = hit(raw); if h != store.hover { store.hover = h } }
        needsDisplay = true
    }
    override func mouseExited(with e: NSEvent) { cursor = nil; store.hover = nil; needsDisplay = true }
    override func rightMouseDragged(with e: NSEvent) { panBy(e) }
    override func otherMouseDragged(with e: NSEvent) { panBy(e) }
    private func panBy(_ e: NSEvent) { follows = false; center = center - Vec2(e.deltaX / scale, -e.deltaY / scale); needsDisplay = true }
    override func scrollWheel(with e: NSEvent) {
        if e.hasPreciseScrollingDeltas, !e.modifierFlags.contains(.command) { follows = false; center = center - Vec2(e.scrollingDeltaX / scale, -e.scrollingDeltaY / scale); needsDisplay = true }
        else { zoom(exp(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.01 : 0.08)), at(e)) }
    }
    override func magnify(with e: NSEvent) { zoom(1 + e.magnification, at(e)) }
    override func smartMagnify(with e: NSEvent) { fit() }
    private func zoom(_ f: CGFloat, _ v: CGPoint) {
        follows = false
        let p = model(v)
        scale = min(2, max(0.002, scale * f))
        center = center + (p - model(v)); needsDisplay = true
    }

    // MARK: drawing tools

    private func nextPoint(_ e: NSEvent) -> Snap {
        var s = snap(raw, from: chain.last?.point, ortho: e.modifierFlags.contains(.shift))
        if let a = chain.last?.point, let len = Double(typed), len > 0 {
            var d = (raw - a).normalized
            // A typed length nearly always wants a square direction.
            if abs(d.x) > 0.96 { d = Vec2(d.x.rounded(), 0) } else if abs(d.y) > 0.96 { d = Vec2(0, d.y.rounded()) }
            let q = a + d * len
            s = Snap(point: Vec2((q.x * 100).rounded() / 100, (q.y * 100).rounded() / 100), label: typed)
        }
        return s
    }
    private func addPoint(_ s: Snap) {
        typed = ""
        guard store.tool == .wall, let a = chain.last else { chain.append(s); return }
        guard a.point.distance(to: s.point) > 1 else { reset(); return }
        let type = store.wallType, extra = type == "exterior" ? " thickness=150" : ""
        guard let id = store.edit("wall level=\(level!) from=\(a.text) to=\(s.text) type=\(type)\(extra)", L("Draw wall", "壁を作図"))?.first else { return }
        // Continue from the wall just drawn, unless the loop is closed.
        if chain.count > 1, s.point.distance(to: chain[0].point) < 1 { reset(); store.selection = [id] } else { chain.append(s) }
    }
    private func finishSlab() {
        guard chain.count > 2 else { reset(); return }
        place("slab level=\(level!) boundary=[\(chain.map(\.text).joined(separator: " "))]", L("Draw slab", "床を作図"))
        reset()
    }
    private func place(_ s: String, _ message: String) { if let id = store.edit(s, message)?.first { store.selection = [id] } }
    private func reset() { chain = []; typed = ""; cursor = nil; measured = nil; hingeAtEnd = false; needsDisplay = true }

    // MARK: keyboard

    override func keyDown(with e: NSEvent) {
        let k = e.charactersIgnoringModifiers?.lowercased() ?? ""
        switch e.keyCode {
        case 53: // esc
            if case .none = drag {} else { drag = .none; script = nil; store.cancelPreview() }
            if !chain.isEmpty || measured != nil { reset() } else if store.tool != .select { store.tool = .select } else { store.selection = [] }
            return
        case 36, 76:
            if store.tool == .slab { finishSlab() } else if store.tool == .wall, !typed.isEmpty { addPoint(nextPoint(e)) } else { reset() }
            return
        case 51, 117:
            if !typed.isEmpty { typed.removeLast(); cursor = nextPoint(e); needsDisplay = true } else if chain.isEmpty { store.deleteSelection() }
            return
        case 49: if !e.isARepeat { spaceDown = true; NSCursor.openHand.push() }; return
        case 123, 124, 125, 126:
            guard !store.selection.isEmpty else { return }
            let s = e.modifierFlags.contains(.shift) ? 100.0 : 10, d = [123: Vec2(-s, 0), 124: Vec2(s, 0), 125: Vec2(0, -s), 126: Vec2(0, s)][e.keyCode]!
            store.edit("move \(store.selection.sorted().joined(separator: " ")) by=(\(Expr.format(d.x)),\(Expr.format(d.y)))", L("Nudge", "微調整"))
            return
        default: break
        }
        if e.modifierFlags.intersection([.command, .control]).isEmpty {
            if !chain.isEmpty, k.count == 1, "0123456789.".contains(k) { typed += k; cursor = nextPoint(e); needsDisplay = true; return }
            if k == "r", store.tool == .item { itemRotation = (itemRotation + 90).truncatingRemainder(dividingBy: 360); needsDisplay = true; return }
            if k == "r", store.tool == .door { hingeAtEnd.toggle(); needsDisplay = true; return }
            if k == "0" { fit(); return }
            if let t = Tool.allCases.first(where: { $0.key == k }) { store.tool = t; return }
        }
        super.keyDown(with: e)
    }
    override func keyUp(with e: NSEvent) { if e.keyCode == 49 { spaceDown = false; NSCursor.pop() } }

    override func menu(for e: NSEvent) -> NSMenu? {
        let p = model(at(e))
        if let id = hit(p), !store.selection.contains(id) { store.selection = [id] }
        return ElementMenu.make(store, at: p)
    }

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua, theme: Theme = dark ? .ide : .paper
        ctx.setFillColor(PlanPainter.cg(theme.background)); ctx.fill(bounds)
        drawGrid(ctx, dark)
        let c = store.compiled
        guard let l = level else {
            PlanPainter.text(L("Add a level to start drawing", "階を追加すると作図できます"), at: CGPoint(x: bounds.midX, y: bounds.midY), size: 14, color: NSColor.secondaryLabelColor.cgColor, in: ctx)
            return
        }
        if cache?.version != store.version || cache?.level != l || cache?.dims != store.showDimensions || cache?.items != store.showFurniture || cache?.ids != store.showIDs {
            var o = PlanDrawing.Options(); o.dimensions = store.showDimensions; o.furniture = store.showFurniture; o.ids = store.showIDs
            cache = PlanDrawing(c, level: l, options: o).map { (store.version, l, o.dimensions, o.furniture, o.ids, $0) }
        }
        let paper = min(4.2, max(1.6, scale * 100)), t = transform
        if let d = cache?.drawing { PlanPainter.draw(d, in: ctx, toView: t, paper: paper, theme: theme) }
        if let p = store.proposal, !store.comparing { drawReview(ctx, p, theme, paper) }
        drawProblems(ctx, l)
        if let h = store.hover, !store.selection.contains(h) { outline(ctx, h, NSColor(Palette.human).withAlphaComponent(0.5), 1.5) }
        for id in store.selection { outline(ctx, id, NSColor(Palette.human), 2, fill: 0.12) }
        for h in handles { grip(ctx, view(h.at)) }
        drawTool(ctx)
    }
    private func drawGrid(_ ctx: CGContext, _ dark: Bool) {
        let step = [100.0, 500, 1000, 5000, 10000, 50000].first { $0 * scale > 16 } ?? 50000
        let lo = model(.zero), hi = model(CGPoint(x: bounds.maxX, y: bounds.maxY))
        ctx.setStrokeColor((dark ? NSColor.white : .black).withAlphaComponent(dark ? 0.035 : 0.045).cgColor); ctx.setLineWidth(1)
        var x = (lo.x / step).rounded(.down) * step
        while x < hi.x { let v = view(Vec2(x, 0)).x.rounded() + 0.5; ctx.move(to: CGPoint(x: v, y: 0)); ctx.addLine(to: CGPoint(x: v, y: bounds.maxY)); x += step }
        var y = (lo.y / step).rounded(.down) * step
        while y < hi.y { let v = view(Vec2(0, y)).y.rounded() + 0.5; ctx.move(to: CGPoint(x: 0, y: v)); ctx.addLine(to: CGPoint(x: bounds.maxX, y: v)); y += step }
        ctx.strokePath()
    }
    private func path(_ loops: [[Vec2]]) -> CGPath {
        let p = CGMutablePath()
        for l in loops where l.count > 1 { p.addLines(between: l.map(view)); p.closeSubpath() }
        return p
    }
    private func outline(_ ctx: CGContext, _ id: String, _ color: NSColor, _ width: CGFloat, fill: CGFloat = 0) {
        let p = path(store.compiled.outline(of: id, level: level ?? ""))
        if fill > 0 { ctx.addPath(p); ctx.setFillColor(color.withAlphaComponent(fill).cgColor); ctx.fillPath() }
        ctx.addPath(p); ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(width); ctx.strokePath()
    }
    private func grip(_ ctx: CGContext, _ p: CGPoint) {
        let r = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
        ctx.setFillColor(.white); ctx.fillEllipse(in: r); ctx.setStrokeColor(NSColor(Palette.human).cgColor); ctx.setLineWidth(2); ctx.strokeEllipse(in: r)
    }
    /// What a proposal removes in red, what it adds or changes outlined.
    private func drawReview(_ ctx: CGContext, _ p: Proposal, _ theme: Theme, _ paper: CGFloat) {
        let changes = Dictionary(p.changes.map { ($0.id, $0.status) }, uniquingKeysWith: { a, _ in a }), key = "\(p.id)\(p.base.elements.hashValue)"
        if before?.key != key { before = (key, Compiled(p.base)) }
        if let b = before?.compiled, let l = level {
            for (id, s) in changes where s != .added {
                let old = b.outline(of: id, level: l)
                guard !old.isEmpty, s == .removed || old != store.compiled.outline(of: id, level: l) else { continue }
                ctx.addPath(path(old)); ctx.setStrokeColor(NSColor(Palette.removed).withAlphaComponent(0.85).cgColor); ctx.setLineWidth(1.5); ctx.setLineDash(phase: 0, lengths: [5, 3]); ctx.strokePath(); ctx.setLineDash(phase: 0, lengths: [])
            }
        }
        for (id, s) in changes where s != .removed && store.shown[id]?.kind != .room { outline(ctx, id, NSColor(s.color), 1.8, fill: 0.14) }
    }
    private func drawProblems(_ ctx: CGContext, _ l: String) {
        for d in store.diagnostics where d.level == l && d.severity != .info {
            guard let a = d.at else { continue }
            let p = view(a), r = CGRect(x: p.x - 7, y: p.y - 7, width: 14, height: 14)
            ctx.setFillColor(NSColor(d.severity.color).cgColor); ctx.fillEllipse(in: r)
            PlanPainter.text("!", at: p, size: 10, bold: true, color: .white, in: ctx)
        }
    }
    private func tag(_ ctx: CGContext, _ s: String, _ p: CGPoint, _ color: NSColor = NSColor(Palette.human)) {
        let a = NSAttributedString(string: s, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.white])
        let z = a.size(), r = CGRect(x: p.x - z.width / 2 - 6, y: p.y - z.height / 2 - 2, width: z.width + 12, height: z.height + 4)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil)); ctx.setFillColor(color.cgColor); ctx.fillPath()
        a.draw(at: CGPoint(x: r.minX + 6, y: r.minY + 2))
    }
    private func dimension(_ ctx: CGContext, _ a: Vec2, _ b: Vec2) {
        let l = a.distance(to: b)
        guard l > 1 else { return }
        let mid = view(a.lerp(b, 0.5)), n = (b - a).normalized.left
        tag(ctx, typed.isEmpty ? Self.mm(l) : typed + "▏", CGPoint(x: mid.x + n.x * 18, y: mid.y + n.y * 18))
    }
    private static func mm(_ v: Double) -> String { Int(v.rounded()).formatted() }

    private func drawTool(_ ctx: CGContext) {
        let blue = NSColor(Palette.human)
        ctx.setStrokeColor(blue.cgColor); ctx.setLineWidth(2)
        func line(_ a: Vec2, _ b: Vec2) { ctx.move(to: view(a)); ctx.addLine(to: view(b)); ctx.strokePath() }
        for g in cursor?.guides ?? [] {
            ctx.setLineDash(phase: 0, lengths: [4, 4]); ctx.setLineWidth(1); ctx.setStrokeColor(blue.withAlphaComponent(0.7).cgColor); line(g.0, g.1); ctx.setLineDash(phase: 0, lengths: [])
        }
        ctx.setStrokeColor(blue.cgColor); ctx.setLineWidth(2)
        switch drag {
        case .marquee(let a, _):
            let p = view(a), q = view(raw), r = CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
            guard r.width + r.height > 4 else { break }
            ctx.setFillColor(blue.withAlphaComponent(0.1).cgColor); ctx.fill(r); ctx.setLineWidth(1); ctx.stroke(r)
        case .move(_, let a, _, _, _): if let q = cursor?.point, q.distance(to: a) > 1 { dimension(ctx, a, q) }
        case .vertex(let id, _, _, let s, _):
            if let w = store.compiled.building.wall(id) { dimension(ctx, w.from, w.to) } else if let q = cursor?.point { dimension(ctx, s, q) }
        case .jamb(let id, _, _): if let o = store.compiled.building.openings.first(where: { $0.id == id }), let w = store.compiled.building.wall(o.wall) { dimension(ctx, w.point(at: o.range.lowerBound), w.point(at: o.range.upperBound)) }
        default: break
        }
        switch store.tool {
        case .wall:
            guard let q = cursor else { break }
            if let a = chain.last {
                ctx.setStrokeColor(blue.withAlphaComponent(0.45).cgColor); ctx.setLineWidth(max(2, (store.wallType == "exterior" ? 150 : 120) * scale)); line(a.point, q.point)
                dimension(ctx, a.point, q.point)
            }
        case .slab, .measure:
            let pts = chain.map(\.point) + (cursor.map { [$0.point] } ?? [])
            if store.tool == .slab, pts.count > 2 { ctx.addPath(path([pts])); ctx.setFillColor(blue.withAlphaComponent(0.12).cgColor); ctx.fillPath() }
            for (a, b) in zip(pts, pts.dropFirst()) { line(a, b) }
            if pts.count > 1 { dimension(ctx, pts[pts.count - 2], pts[pts.count - 1]) }
            if let m = measured { line(m.0, m.1); grip(ctx, view(m.0)); grip(ctx, view(m.1)); dimension(ctx, m.0, m.1) }
        case .door, .window:
            guard let s = openingSpot(raw) else { break }
            let a = s.at - s.width / 2, b = s.at + s.width / 2, t = s.wall.thickness / 2
            ctx.addPath(path([[s.wall.point(at: a, side: -t), s.wall.point(at: b, side: -t), s.wall.point(at: b, side: t), s.wall.point(at: a, side: t)]]))
            ctx.setFillColor(blue.withAlphaComponent(0.4).cgColor); ctx.drawPath(using: .fillStroke)
            if store.tool == .door {
                let side = s.left ? 1.0 : -1, h = s.wall.point(at: hingeAtEnd ? b : a), tip = h + s.wall.direction.left * (side * s.width)
                line(h, tip)
            }
            tag(ctx, "\(Self.mm(a)) | \(Self.mm(s.wall.length - b))", { let m = view(s.wall.point(at: s.at, side: (s.left ? -1 : 1) * (t + 14 / scale))); return m }())
        case .room: if let f = plan?.faces.first(where: { $0.contains(raw) }) { ctx.addPath(path([f.net] + f.netHoles)); ctx.setFillColor(blue.withAlphaComponent(0.18).cgColor); ctx.fillPath(using: .evenOdd) }
        case .item:
            let i = itemSpot(raw), f = i.footprint
            ctx.addPath(path([f])); ctx.setFillColor(blue.withAlphaComponent(0.22).cgColor); ctx.drawPath(using: .fillStroke)
            ctx.setLineWidth(4); line(f[2], f[3])
        default: break
        }
        if let q = cursor, store.tool != .select {
            grip(ctx, view(q.point))
            if let s = q.label, typed.isEmpty { PlanPainter.text(s, at: CGPoint(x: view(q.point).x + 10, y: view(q.point).y - 12), size: 11, align: -1, color: blue.cgColor, in: ctx) }
        }
    }
}

/// Context menu shared by both canvases.
@MainActor enum ElementMenu {
    final class Action: NSMenuItem {
        private let run: () -> Void
        init(_ t: String, _ f: @escaping () -> Void) { run = f; super.init(title: t, action: #selector(fire), keyEquivalent: ""); target = self }
        required init(coder: NSCoder) { fatalError() }
        @objc func fire() { run() }
    }
    static func make(_ s: Store, at p: Vec2?) -> NSMenu {
        let m = NSMenu(), ids = s.selection.sorted(), list = ids.joined(separator: " "), b = s.compiled.building
        guard !ids.isEmpty else {
            for t in [Tool.wall, .door, .window, .room, .item] { m.addItem(Action(t.title) { s.tool = t }) }
            return m
        }
        let head = NSMenuItem(title: ids.count == 1 ? "\(s.shown[ids[0]]?.kind.title ?? "") \(ids[0])" : L("\(ids.count) elements", "\(ids.count) 要素"), action: nil, keyEquivalent: ""); head.isEnabled = false
        m.addItem(head); m.addItem(.separator())
        m.addItem(Action(L("Ask Agent…", "エージェントに頼む…")) { s.side = .agent; s.showSide = true })
        m.addItem(Action(L("Add Note…", "コメントを追加…")) { s.noteTarget = (ids[0], p ?? .zero) })
        m.addItem(Action(L("Zoom to Selection", "選択範囲を表示")) { s.focus(ids) })
        m.addItem(.separator())
        if ids.count == 1, let w = b.wall(ids[0]), let p {
            let u = ((p - w.from).dot(w.direction) / 10).rounded() * 10
            m.addItem(Action(L("Split Wall Here", "ここで壁を分割")) { s.edit("split \(w.id) at=\(Expr.format(u))", L("Split \(w.id)", "\(w.id) を分割")) })
        }
        let points = ids.compactMap { s.compiled.position(of: $0)?.at }
        if let c = Bounds2(points)?.center {
            m.addItem(Action(L("Rotate 90°", "90° 回転")) { s.edit("rotate \(list) by=90", L("Rotate ", "回転 ") + list) })
            m.addItem(Action(L("Mirror Left–Right", "左右反転")) { s.edit("mirror \(list) axis=x at=\(Expr.num(c.x).source)", L("Mirror ", "反転 ") + list) })
        }
        for l in b.levels where l.id != s.level { m.addItem(Action(L("Copy to \(l.name)", "\(l.name) へ複製")) { if let n = s.edit("copy \(list) to=\(l.id)", L("Copy to \(l.name)", "\(l.name) へ複製")) { s.level = l.id; s.selection = Set(n) } }) }
        m.addItem(.separator())
        m.addItem(Action(L("Delete", "削除")) { s.deleteSelection() })
        return m
    }
}
