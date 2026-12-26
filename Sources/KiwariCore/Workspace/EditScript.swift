import Foundation

/// The one way to change a building. People dragging walls, quick fixes and agents
/// all produce the same small script, so every change can be read, logged and replayed.
///
/// ```
/// wall W9 level=L1 from=(0,0) to=(3640,0)   # create, or update only the given attributes
/// set W1 W2 thickness=150                   # change attributes of several elements
/// unset W1 height                           # back to the default
/// move W3 by=(910,0)                        # joined walls stretch along
/// copy all on=L1 to=L2                      # duplicate a storey
/// delete D4
/// ```
public struct EditScript: Sendable {
    public struct Result: Sendable {
        public var document: Document
        public var created: [String] = []
        /// Things worth telling the caller, e.g. cascaded deletes.
        public var remarks: [String] = []
    }

    static let verbs = ["set", "unset", "delete", "move", "copy", "rotate", "mirror", "rename", "walls", "split"]

    public static let reference = """
    One statement per line. All or nothing: any error leaves the model untouched.
    - `<kind> ID "label" attr=value …` creates an element, or updates only the given attributes if ID exists. Omit ID to get one generated.
    - `set ID… attr=value …` / `unset ID… attr…` change or reset attributes of existing elements.
    - `delete ID…` also deletes what depends on it (doors in a wall, elements of a level).
    - `move ID… by=(dx,dy) [stretch=false]` moves; walls joined at the ends stretch along so rooms stay closed. Openings slide along their wall.
    - `copy ID… [by=(dx,dy)] [to=LEVEL]` duplicates, openings included. New ids are reported.
    - `rotate ID… by=DEGREES [about=(x,y)]`, `mirror ID… axis=x|y at=COORD` (axis=x flips left-right about x=COORD).
    - `walls PREFIX level=L1 points=[(0,0) (9100,0) …] [closed=false] [any wall attribute]` draws a chain of joined walls PREFIX1, PREFIX2 …
    - `split W1 at=1800` cuts a wall in two, keeping its openings.
    - `rename OLD to=NEW` updates every reference.
    - move/copy/delete/rotate/mirror accept `all on=LEVEL [kind=KIND]` instead of ids.
    """

    public static func apply(_ script: String, to document: Document) throws(SyntaxError) -> Result {
        do {
            var run = Runner(result: Result(document: document))
            var p = try Parser(script)
            while !p.atEnd {
                switch p.current.token {
                case .newline: p.advance()
                case .comment: p.advance()
                default: try run.statement(&p)
                }
            }
            return run.result
        } catch let e as SyntaxError { throw e } catch { throw SyntaxError(0, "\(error)") }
    }

    private struct Runner {
        var result: Result
        var doc: Document { get { result.document } set { result.document = newValue } }

        mutating func statement(_ p: inout Parser) throws {
            let line = p.line
            guard case .word(let w) = p.current.token else { throw SyntaxError(line, "a statement starts with a kind or a verb", ja: "行は種別か動詞で始めます") }
            p.advance()
            if let kind = Kind(rawValue: w) { return try upsert(kind, &p, line) }
            guard EditScript.verbs.contains(w) else {
                let hint = Schema.suggest(w, EditScript.verbs + Kind.allCases.map(\.rawValue)).map { "; did you mean '\($0)'?" } ?? ""
                throw SyntaxError(line, "unknown statement '\(w)'\(hint)", ja: "'\(w)' という文はありません")
            }
            // Words up to the first `name=` are operands.
            var ids: [String] = []
            while case .word(let id) = p.current.token, !(p.pos + 1 < p.tokens.count && p.tokens[p.pos + 1].token == .symbol("=")) { ids.append(id); p.advance(); _ = p.accept(",") }

            if w == "set" {
                let targets = try existing(ids, line), start = p.pos
                guard !targets.isEmpty else { throw SyntaxError(line, "set needs an id", ja: "set には要素IDが必要です") }
                for id in targets {
                    p.pos = start
                    var e = doc[id]!
                    try p.attributes(into: &e)
                    doc[id] = e
                }
                return try end(&p)
            }
            if w == "unset" {
                let known = ids.filter { doc[$0] != nil }, names = ids.filter { doc[$0] == nil }
                guard !known.isEmpty, !names.isEmpty else { throw SyntaxError(line, "unset needs ids and attribute names", ja: "unset には要素IDと属性名が必要です") }
                for id in known { for a in names {
                    guard Schema.spec(doc[id]!.kind).attr(a) != nil else { throw SyntaxError(line, "\(doc[id]!.kind.rawValue) has no attribute '\(a)'", ja: "属性 '\(a)' はありません") }
                    doc[id]![a] = nil
                } }
                return try end(&p)
            }

            var args: [String: Expr] = [:]
            var chain = Element(kind: .wall, id: "")
            while !p.atLineEnd {
                guard case .word(let k) = p.current.token else { throw SyntaxError(p.line, "expected option=value but found \(p.describe(p.current.token))", ja: "オプション=値 が必要です") }
                if w == "walls", Schema.spec(.wall).attr(k) != nil, k != "from", k != "to" {
                    let one = p.pos
                    p.advance(); try p.expect("=")
                    let v = try p.expression()
                    p.pos = one; p.advance()
                    try Parser.validate(v, Schema.spec(.wall).attr(k)!, line)
                    try p.expect("="); _ = try p.expression()
                    chain[k] = v
                } else { p.advance(); try p.expect("="); args[k] = try p.expression() }
            }
            try end(&p)
            let allowed: [String: [String]] = ["delete": ["on", "kind"], "move": ["by", "stretch", "on", "kind"], "copy": ["by", "to", "on", "kind"], "rotate": ["by", "about", "on", "kind"],
                                               "mirror": ["axis", "at", "on", "kind"], "rename": ["to"], "walls": ["points", "closed"], "split": ["at"]]
            for k in args.keys where !allowed[w]!.contains(k) { throw SyntaxError(line, "\(w) has no option '\(k)'; it takes \(allowed[w]!.joined(separator: ", "))", ja: "\(w) にオプション '\(k)' はありません") }

            func word(_ k: String) -> String? { if case .path(let q)? = args[k], q.count == 1 { q[0] } else { nil } }
            let ev = Evaluator(doc)
            func value(_ k: String) throws -> Value? {
                guard let x = args[k] else { return nil }
                do { return try ev.evaluate(x) } catch { throw SyntaxError(line, "\(k): \(error.message)", ja: error.ja) }
            }
            func point(_ k: String) throws -> Vec2? {
                guard let v = try value(k) else { return nil }
                guard case .point(let q) = v else { throw SyntaxError(line, "\(k) should be (x,y)", ja: "\(k) は (x,y) で指定してください") }
                return q
            }
            func number(_ k: String) throws -> Double? {
                guard let v = try value(k) else { return nil }
                guard case .number(let q) = v else { throw SyntaxError(line, "\(k) should be a number", ja: "\(k) は数値で指定してください") }
                return q
            }
            func need<T>(_ v: T?, _ k: String) throws -> T { if let v { return v }; throw SyntaxError(line, "\(w) needs \(k)=", ja: "\(w) には \(k)= が必要です") }

            switch w {
            case "walls":
                guard ids.count == 1 else { throw SyntaxError(line, "walls needs one id prefix", ja: "walls にはIDの接頭辞が1つ必要です") }
                guard case .list(let pts) = try need(args["points"], "points"), pts.count > 1 else { throw SyntaxError(line, "points should be a list of two or more points", ja: "points には2点以上のリストが必要です") }
                let closed = word("closed") != "false" && pts.count > 2
                for i in 0..<(closed ? pts.count : pts.count - 1) {
                    var e = chain
                    e.id = doc.freshID(.wall, base: nil, numbered: ids[0])
                    e["from"] = pts[i]; e["to"] = pts[(i + 1) % pts.count]
                    e.attrs = e.attrs.filter { $0.name == "level" } + e.attrs.filter { $0.name == "from" || $0.name == "to" } + e.attrs.filter { !["level", "from", "to"].contains($0.name) }
                    doc.insert(e); result.created.append(e.id)
                }
            case "rename":
                guard ids.count == 1, let new = word("to") else { throw SyntaxError(line, "use rename OLD to=NEW", ja: "rename 旧ID to=新ID の形で指定してください") }
                _ = try existing(ids, line)
                guard doc[new] == nil else { throw SyntaxError(line, "'\(new)' already exists", ja: "'\(new)' は既にあります") }
                guard Kind(rawValue: new) == nil else { throw SyntaxError(line, "'\(new)' is a reserved word", ja: "'\(new)' は予約語です") }
                doc = doc.renaming([ids[0]: new])
            case "split":
                let id = try existing(ids, line).first ?? "", at = try need(number("at"), "at")
                try split(id, at, line)
            default:
                let targets = try select(ids, on: word("on"), kind: word("kind"), line)
                guard !targets.isEmpty || ids == ["all"] else { throw SyntaxError(line, "\(w) needs at least one id", ja: "\(w) には要素IDが必要です") }
                let set = Set(targets)
                switch w {
                case "delete":
                    let more = doc.dependents(of: set)
                    if !more.isEmpty { result.remarks.append("also deleted \(more.sorted().joined(separator: " ")) (hosted by or attached to \(targets.joined(separator: " ")))") }
                    doc.remove(set.union(more))
                case "move": try move(set, try need(point("by"), "by"), stretch: word("stretch") != "false")
                case "copy":
                    let to = word("to")
                    if let to, doc[to]?.kind != .level { throw SyntaxError(line, "to=\(to) is not a level", ja: "to=\(to) は階ではありません") }
                    copy(set, by: try point("by") ?? .zero, to: to)
                case "rotate":
                    let deg = try need(number("by"), "by"), about = try point("about") ?? center(set)
                    transform(set, turn: deg, mirror: false) { ($0 - about).rotated(deg * .pi / 180) + about }
                default:
                    guard let axis = word("axis"), axis == "x" || axis == "y" else { throw SyntaxError(line, "mirror needs axis=x or axis=y", ja: "mirror には axis=x か axis=y が必要です") }
                    let at = try need(number("at"), "at")
                    transform(set, turn: axis == "x" ? 180 : 0, mirror: true) { axis == "x" ? Vec2(2 * at - $0.x, $0.y) : Vec2($0.x, 2 * at - $0.y) }
                }
            }
        }

        private func end(_ p: inout Parser) throws {
            guard p.atLineEnd else { throw SyntaxError(p.line, "unexpected \(p.describe(p.current.token))", ja: "余分な \(p.describe(p.current.token)) があります") }
            if case .comment = p.current.token { p.advance() }
            p.advance()
        }
        private func existing(_ ids: [String], _ line: Int) throws -> [String] {
            for id in ids where doc[id] == nil {
                let hint = Schema.suggest(id, doc.elements.map(\.id)).map { "; did you mean '\($0)'?" } ?? ""
                throw SyntaxError(line, "'\(id)' does not exist\(hint)", ja: "'\(id)' は存在しません")
            }
            return ids
        }
        private func select(_ ids: [String], on level: String?, kind: String?, _ line: Int) throws -> [String] {
            guard ids == ["all"] else { return try existing(ids, line) }
            guard let level, doc[level]?.kind == .level else { throw SyntaxError(line, "'all' needs on=LEVEL", ja: "'all' には on=階ID が必要です") }
            let direct = doc.elements.filter { e in e["level"] == .word(level) && e.kind != .note && (kind.map { $0 == e.kind.rawValue } ?? true) }.map(\.id)
            return direct
        }

        private mutating func upsert(_ kind: Kind, _ p: inout Parser, _ line: Int) throws {
            var e = try p.element(kind)
            if e.id.isEmpty {
                guard kind != .param else { throw SyntaxError(line, "param needs a name", ja: "param には名前が必要です") }
                e.id = doc.freshID(kind); result.created.append(e.id)
            }
            if case .comment(let c) = p.current.token { e.trailing = c.trimmingCharacters(in: .whitespaces) }
            if var old = doc[e.id] {
                guard old.kind == kind else { throw SyntaxError(line, "'\(e.id)' is already a \(old.kind.rawValue)", ja: "'\(e.id)' は既に \(old.kind.rawValue) として使われています") }
                for a in e.attrs { old[a.name] = a.value }
                if let l = e.label { old.label = l }
                if let t = e.trailing { old.trailing = t }
                doc[e.id] = old
            } else {
                guard Kind(rawValue: e.id) == nil || kind.isSingleton else { throw SyntaxError(line, "'\(e.id)' is a reserved word", ja: "'\(e.id)' は予約語です") }
                doc.insert(e)
            }
            try end(&p)
        }

        private func shifted(_ x: Expr, _ d: Vec2, _ ev: Evaluator) -> Expr {
            switch x {
            case .point(let a, let b): return .point(a.adding(d.x), b.adding(d.y))
            case .list(let l): return .list(l.map { shifted($0, d, ev) })
            default: return .binary("+", x, .point(d))
            }
        }

        private mutating func move(_ ids: Set<String>, _ d: Vec2, stretch: Bool) throws {
            let before = doc, ev = Evaluator(before)
            for id in ids {
                guard var e = doc[id] else { continue }
                if e.kind == .door || e.kind == .window {
                    guard case .path(let w)? = e["in"], !ids.contains(w[0]) else { continue }
                    guard let a = try? ev.value(w[0], "from")?.point, let b = try? ev.value(w[0], "to")?.point, let at = e["at"] else { continue }
                    e["at"] = at.adding(d.dot((b - a).normalized))
                } else {
                    for a in e.attrs {
                        switch Schema.spec(e.kind).attr(a.name)?.type { case .point, .points, .polygons: e[a.name] = shifted(a.value, d, ev); default: break }
                    }
                }
                doc[id] = e
            }
            guard stretch else { return }
            // Endpoints that were welded to a moved wall follow, if that keeps their wall straight.
            let moved = ids.compactMap { id -> (level: Expr?, a: Vec2, b: Vec2)? in
                guard before[id]?.kind == .wall, let a = try? ev.value(id, "from")?.point, let b = try? ev.value(id, "to")?.point else { return nil }
                return (before[id]?["level"], a, b)
            }
            guard !moved.isEmpty else { return }
            for w in before.all(.wall) where !ids.contains(w.id) {
                guard let a = try? ev.value(w.id, "from")?.point, let b = try? ev.value(w.id, "to")?.point, a.distance(to: b) > 1 else { continue }
                let dir = (b - a).normalized
                let along = d.dot(dir)
                guard abs(d.cross(dir)) < 0.5 else { continue }
                for (key, p) in [("from", a), ("to", b)] {
                    guard moved.contains(where: { $0.level == w["level"] && Geo.distance(p, toSegment: $0.a, $0.b) < 1 && abs((($0.b - $0.a).normalized).cross(dir)) > 0.05 }), let x = w[key] else { continue }
                    doc[w.id]![key] = shifted(x, d, ev)
                    if key == "from" {
                        // Openings are measured from `from`; keep them where they are.
                        for o in before.elements where (o.kind == .door || o.kind == .window) && o["in"] == .word(w.id) { if let at = o["at"] { doc[o.id]!["at"] = at.adding(-along) } }
                    }
                }
            }
        }

        private mutating func copy(_ ids: Set<String>, by d: Vec2, to level: String?) {
            var all = ids
            for e in doc.elements where e.kind == .door || e.kind == .window { if case .path(let w)? = e["in"], ids.contains(w[0]) { all.insert(e.id) } }
            let source = doc, ev = Evaluator(doc)
            var map: [String: String] = [:], copies: [Element] = []
            for e in source.elements where all.contains(e.id) && !e.kind.isSingleton {
                // Keep the author's naming: EXT3 → next free EXTn.
                let stem = String(e.id.reversed().drop { $0.isNumber }.reversed())
                var c = e
                c.leading = []
                c.id = doc.freshID(e.kind, base: nil, numbered: stem.isEmpty ? e.kind.idPrefix : stem)
                map[e.id] = c.id
                if let level, c["level"] != nil { c["level"] = .word(level) }
                for a in c.attrs { switch Schema.spec(c.kind).attr(a.name)?.type { case .point, .points, .polygons: c[a.name] = shifted(a.value, d, ev); default: break } }
                doc.insert(c); copies.append(c)
            }
            for c in copies {
                var e = c
                e.attrs = c.attrs.map { .init(name: $0.name, value: isChoice(c.kind, $0.name) ? $0.value : $0.value.renaming(map)) }
                doc[c.id] = e
            }
            result.created += copies.map(\.id)
        }
        private func isChoice(_ k: Kind, _ a: String) -> Bool { if case .choice = Schema.spec(k).attr(a)?.type { true } else { false } }

        private func center(_ ids: Set<String>) -> Vec2 {
            let ev = Evaluator(doc)
            var pts: [Vec2] = []
            for id in ids { for a in doc[id]?.attrs ?? [] {
                switch try? ev.value(id, a.name) { case .point(let p)?: pts.append(p); case .points(let l)?: pts += l; default: break }
            } }
            return Bounds2(pts)?.center ?? .zero
        }

        /// Rigid transform. Expressions are replaced by numbers because rotated formulas help nobody.
        private mutating func transform(_ ids: Set<String>, turn: Double, mirror: Bool, _ f: (Vec2) -> Vec2) {
            let ev = Evaluator(doc)
            for id in ids {
                guard var e = doc[id] else { continue }
                for a in e.attrs {
                    switch try? ev.value(id, a.name) {
                    case .point(let p)?: e[a.name] = .point(f(p))
                    case .points(let l)?: e[a.name] = .points(l.map(f))
                    case .polygons(let l)?: e[a.name] = .list(l.map { .points($0.map(f)) })
                    default: break
                    }
                }
                let key: String? = switch e.kind { case .item, .column: "rotation"; case .roof, .stair: "direction"; default: nil }
                if let key {
                    let old = (try? ev.value(id, key)?.number) ?? 0
                    var v: Double
                    // Furniture faces −Y, so mirroring left-right negates its angle; directions reflect as vectors.
                    if mirror { v = key == "rotation" ? (turn == 180 ? -old : 180 - old) : turn - old } else { v = old + turn }
                    v = (v.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
                    e[key] = v == 0 && e[key] == nil ? nil : .num(v)
                }
                if mirror, e.kind == .stair { e["turn"] = .word(e["turn"] == .word("right") ? "left" : "right") }
                doc[id] = e
                if mirror, e.kind == .wall {
                    for o in doc.elements where o.kind == .door && o["in"] == .word(id) { doc[o.id]!["side"] = .word(o["side"] == .word("right") ? "left" : "right") }
                }
            }
        }

        private mutating func split(_ id: String, _ at: Double, _ line: Int) throws {
            let ev = Evaluator(doc)
            guard var w = doc[id], w.kind == .wall, let a = try? ev.value(id, "from")?.point, let b = try? ev.value(id, "to")?.point else {
                throw SyntaxError(line, "split needs a wall", ja: "split には壁を指定してください")
            }
            let L = a.distance(to: b)
            guard at > 1, at < L - 1 else { throw SyntaxError(line, "at=\(Expr.format(at)) is outside the \(Expr.format(L.rounded())) mm wall", ja: "at が壁の範囲外です") }
            var second = w
            second.id = doc.freshID(.wall); second.leading = []
            let m = Expr.point(a.lerp(b, at / L))
            second["from"] = m; w["to"] = m
            var moves: [(String, Double)] = []
            for o in doc.elements where (o.kind == .door || o.kind == .window) && o["in"] == .word(id) {
                guard let u = try? ev.value(o.id, "at")?.number, let width = try? ev.value(o.id, "width")?.number else { continue }
                if u - width / 2 < at, u + width / 2 > at { throw SyntaxError(line, "\(o.id) is in the way at \(Expr.format(at))", ja: "\(o.id) の開口と重なるため分割できません") }
                if u > at { moves.append((o.id, u - at)) }
            }
            doc[id] = w; doc.insert(second); result.created.append(second.id)
            for (o, u) in moves { doc[o]!["in"] = .word(second.id); doc[o]!["at"] = .num(u) }
        }
    }
}

extension Document {
    /// `numbered` stem followed by the next free number.
    func freshID(_ kind: Kind, base: String?, numbered stem: String) -> String {
        var n = 1
        while self[stem + String(n)] != nil { n += 1 }
        return stem + String(n)
    }

    /// Renames ids everywhere they are referenced, leaving enum words alone.
    public func renaming(_ map: [String: String]) -> Document {
        Document(elements: elements.map { e in
            var r = e
            r.id = map[e.id] ?? e.id
            r.attrs = e.attrs.map { a in
                if case .choice = Schema.spec(e.kind).attr(a.name)?.type { return a }
                return .init(name: a.name, value: a.value.renaming(map))
            }
            return r
        }, trailer: trailer)
    }
}
