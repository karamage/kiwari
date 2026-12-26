import Foundation

/// An evaluated attribute.
public enum Value: Sendable, Equatable {
    case number(Double)
    case point(Vec2)
    case points([Vec2])
    case polygons([[Vec2]])
    case text(String)
    /// Reference to an element or a bare word such as `gable`.
    case word(String)

    public var number: Double? { if case .number(let v) = self { v } else { nil } }
    public var point: Vec2? { if case .point(let v) = self { v } else { nil } }
}

public struct EvaluationError: Error, Sendable {
    public var message: String
    public var ja: String
}

/// Lazily evaluates attribute expressions, following references between elements
/// (`W1.length / 2`, `level.height`) and reporting cycles.
public final class Evaluator {
    private struct Key: Hashable { var id: String, attr: String }
    private let document: Document
    private var memo: [Key: Result<Value, EvaluationError>] = [:]
    private var visiting: [Key] = []
    private var depth = 0
    /// 10 km. Beyond this it is a typing mistake, and exporters would choke on it.
    public static let limit = 1e7

    public init(_ document: Document) { self.document = document }

    /// Tasks run on 512 KB of stack. Release builds never get near it; debug frames are fifteen times larger.
    private static var hasStack: Bool {
        let t = pthread_self(), end = UInt(bitPattern: pthread_get_stackaddr_np(t)) - UInt(pthread_get_stacksize_np(t))
        return withUnsafeTemporaryAllocation(byteCount: 1, alignment: 1) { UInt(bitPattern: $0.baseAddress!) > end + 96 * 1024 }
    }

    /// Value of `attr` on element `id`: explicit, derived (`length`, `angle`, `top`), or schema default.
    public func value(_ id: String, _ attr: String) throws(EvaluationError) -> Value? {
        let key = Key(id: id, attr: attr)
        if let m = memo[key] { return try m.get() }
        guard let e = document[id] else {
            throw EvaluationError(message: "'\(id)' does not exist", ja: "'\(id)' は存在しません")
        }
        if let i = visiting.firstIndex(of: key) {
            let loop = (visiting[i...] + [key]).map { "\($0.id).\($0.attr)" }.joined(separator: " → ")
            throw EvaluationError(message: "circular reference \(loop)", ja: "循環参照: \(loop)")
        }
        // Values are remembered, so only long chains of forward references get here.
        guard depth < 120, Self.hasStack else { throw EvaluationError(message: "references are nested too deeply", ja: "参照の連鎖が深すぎます") }
        visiting.append(key)
        defer { visiting.removeLast() }
        do {
            guard let v = try compute(e, attr) else { return nil }
            memo[key] = .success(v)
            return v
        } catch {
            memo[key] = .failure(error)
            throw error
        }
    }

    private func compute(_ e: Element, _ attr: String) throws(EvaluationError) -> Value? {
        let spec = Schema.spec(e.kind).attr(attr)
        if let x = e[attr] {
            if case .choice = spec?.type, case .path(let p) = x { return .word(p[0]) }
            if case .ref = spec?.type, case .path(let p) = x { return .word(p[0]) }
            let v = try evaluate(x)
            if let t = spec?.type { return try coerce(v, t, attr) }
            return v
        }
        if let f = spec?.fallback {
            if let d = Double(f) { return .number(d) }
            let parts = f.split(separator: ".").map(String.init)
            if parts.count == 2 {
                guard case .word(let host)? = try value(e.id, parts[0]) else { return nil }
                return try value(host, parts[1])
            }
            return .word(f)
        }
        // Derived, read-only properties.
        if Schema.spec(e.kind).attr("from") != nil, attr == "length" || attr == "angle" {
            guard let a = try value(e.id, "from")?.point, let b = try value(e.id, "to")?.point else { return nil }
            return .number(attr == "length" ? a.distance(to: b) : (b - a).angle * 180 / .pi)
        }
        if e.kind == .level, attr == "top", let a = try value(e.id, "elevation")?.number, let h = try value(e.id, "height")?.number {
            return .number(a + h)
        }
        return nil
    }

    private func coerce(_ v: Value, _ t: AttrType, _ attr: String) throws(EvaluationError) -> Value {
        switch (t, v) {
        case (.number, .number(let n)) where !n.isFinite: throw EvaluationError(message: "\(attr) is not a finite number", ja: "\(attr) が有限の数値になりません")
        case (.number, .number(let n)) where abs(n) > Self.limit: throw tooLarge(attr)
        case (.point, .point(let p)) where !fits(p): throw tooLarge(attr)
        case (.points, .points(let p)) where !p.allSatisfy(fits): throw tooLarge(attr)
        case (.polygons, .polygons(let p)) where !p.allSatisfy({ $0.allSatisfy(fits) }): throw tooLarge(attr)
        case (.number, .number), (.point, .point), (.string, .text), (.points, .points), (.polygons, .polygons), (.bool, .word): return v
        case (.polygons, .points(let p)) where p.isEmpty: return .polygons([])
        default: throw EvaluationError(message: "\(attr) should be \(t.name)", ja: "\(attr) は \(t.name) で指定してください")
        }
    }

    private func fits(_ p: Vec2) -> Bool { abs(p.x) <= Self.limit && abs(p.y) <= Self.limit }
    private func tooLarge(_ attr: String) -> EvaluationError { EvaluationError(message: "\(attr) is out of range; the limit is 10 km", ja: "\(attr) が範囲外です（上限は 10 km）") }

    public func evaluate(_ x: Expr) throws(EvaluationError) -> Value {
        depth += 1; defer { depth -= 1 }
        func num(_ e: Expr) throws(EvaluationError) -> Double {
            guard case .number(let v) = try evaluate(e) else {
                throw EvaluationError(message: "'\(e.source)' is not a number", ja: "'\(e.source)' は数値ではありません")
            }
            return v
        }
        switch x {
        case .number(let v): return .number(v)
        case .string(let s): return .text(s)
        case .negate(let e):
            switch try evaluate(e) {
            case .number(let v): return .number(-v)
            case .point(let p): return .point(-p)
            default: throw EvaluationError(message: "cannot negate '\(e.source)'", ja: "'\(e.source)' の符号は反転できません")
            }
        case .point(let a, let b): return .point(Vec2(try num(a), try num(b)))
        case .list(let items):
            if items.isEmpty { return .points([]) }
            var pts: [Vec2] = [], polys: [[Vec2]] = []
            for i in items {
                switch try evaluate(i) {
                case .point(let p): pts.append(p)
                case .points(let p): polys.append(p)
                default: throw EvaluationError(message: "lists hold points; '\(i.source)' is not one", ja: "リストには点を指定してください: '\(i.source)'")
                }
            }
            if !pts.isEmpty, !polys.isEmpty { throw EvaluationError(message: "list mixes points and lists", ja: "点とリストが混在しています") }
            return polys.isEmpty ? .points(pts) : .polygons(polys)
        case .binary(let op, let a, let b):
            let l = try evaluate(a), r = try evaluate(b)
            switch (l, op, r) {
            case (.number(let p), "+", .number(let q)): return .number(p + q)
            case (.number(let p), "-", .number(let q)): return .number(p - q)
            case (.number(let p), "*", .number(let q)): return .number(p * q)
            case (.number(let p), "/", .number(let q)):
                guard q != 0 else { throw EvaluationError(message: "division by zero in '\(x.source)'", ja: "ゼロ除算です: '\(x.source)'") }
                return .number(p / q)
            case (.point(let p), "+", .point(let q)): return .point(p + q)
            case (.point(let p), "-", .point(let q)): return .point(p - q)
            case (.point(let p), "*", .number(let q)): return .point(p * q)
            case (.number(let q), "*", .point(let p)): return .point(p * q)
            case (.point(let p), "/", .number(let q)) where q != 0: return .point(p * (1 / q))
            default: throw EvaluationError(message: "cannot compute '\(x.source)'", ja: "'\(x.source)' は計算できません")
            }
        case .call(let f, let args):
            var v: [Double] = []
            for a in args { v.append(try num(a)) }
            switch (f, v.count) {
            case ("min", 1...): return .number(v.min()!)
            case ("max", 1...): return .number(v.max()!)
            case ("abs", 1): return .number(abs(v[0]))
            case ("sqrt", 1) where v[0] >= 0: return .number(v[0].squareRoot())
            case ("floor", 1): return .number(v[0].rounded(.down))
            case ("ceil", 1): return .number(v[0].rounded(.up))
            case ("round", 1): return .number(v[0].rounded())
            case ("round", 2) where v[1] != 0: return .number((v[0] / v[1]).rounded() * v[1])
            case ("sin", 1): return .number(sin(v[0] * .pi / 180))
            case ("cos", 1): return .number(cos(v[0] * .pi / 180))
            case ("tan", 1): return .number(tan(v[0] * .pi / 180))
            default: throw EvaluationError(message: "unknown function \(f) with \(v.count) argument(s); available: min max abs sqrt floor ceil round sin cos tan",
                                           ja: "関数 \(f)（引数\(v.count)個）は使えません")
            }
        case .path(let p):
            guard let e = document[p[0]] else {
                let known = document.elements.map(\.id)
                let hint = Schema.suggest(p[0], known).map { "; did you mean '\($0)'?" } ?? ""
                throw EvaluationError(message: "'\(p[0])' is not defined\(hint)", ja: "'\(p[0])' は定義されていません")
            }
            if p.count == 1 {
                guard e.kind == .param, let v = try value(e.id, "value") else {
                    throw EvaluationError(message: "'\(p[0])' is a \(e.kind.rawValue), not a value; use a property such as \(p[0]).length", ja: "'\(p[0])' は値ではありません")
                }
                return v
            }
            guard let v = try value(p[0], p[1]) else {
                throw EvaluationError(message: "\(p[0]) has no property '\(p[1])'", ja: "\(p[0]) に属性 '\(p[1])' はありません")
            }
            if p.count == 2 { return v }
            if p.count == 3, case .point(let q) = v {
                if p[2] == "x" { return .number(q.x) }
                if p[2] == "y" { return .number(q.y) }
            }
            throw EvaluationError(message: "cannot read '\(x.source)'", ja: "'\(x.source)' は参照できません")
        }
    }
}
