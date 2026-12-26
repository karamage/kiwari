import Foundation

/// Expression tree. Attribute values keep their source form, so `ken * 2.5`
/// survives editing, diffing and saving.
public indirect enum Expr: Hashable, Sendable {
    case number(Double)
    case string(String)
    /// `ken`, `W1`, `W1.length`, `W1.from.x`
    case path([String])
    case negate(Expr)
    case binary(Character, Expr, Expr)
    case call(String, [Expr])
    case point(Expr, Expr)
    case list([Expr])

    public static func point(_ p: Vec2) -> Expr { .point(.num(p.x), .num(p.y)) }
    public static func points(_ p: [Vec2]) -> Expr { .list(p.map { .point($0) }) }
    public static func word(_ s: String) -> Expr { .path([s]) }
    /// Literal rounded to 0.01 mm, so dragging never leaves float noise in the source.
    public static func num(_ v: Double) -> Expr { let r = (v * 100).rounded() / 100; return .number(r == 0 ? 0 : r) }

    /// True when the value contains no references or arithmetic.
    public var isLiteral: Bool {
        switch self {
        case .number, .string: true
        case .path: false
        case .negate(let e): e.isLiteral
        case .binary, .call: false
        case .point(let a, let b): a.isLiteral && b.isLiteral
        case .list(let l): l.allSatisfy(\.isLiteral)
        }
    }

    /// First segment of every path used, e.g. `W1` for `W1.length`.
    public var references: Set<String> {
        switch self {
        case .number, .string: []
        case .path(let p): [p[0]]
        case .negate(let e): e.references
        case .binary(_, let a, let b), .point(let a, let b): a.references.union(b.references)
        case .call(_, let l), .list(let l): l.reduce(into: []) { $0.formUnion($1.references) }
        }
    }

    public func renaming(_ map: [String: String]) -> Expr {
        switch self {
        case .number, .string: self
        case .path(let p): map[p[0]].map { .path([$0] + p.dropFirst()) } ?? self
        case .negate(let e): .negate(e.renaming(map))
        case .binary(let o, let a, let b): .binary(o, a.renaming(map), b.renaming(map))
        case .call(let f, let l): .call(f, l.map { $0.renaming(map) })
        case .point(let a, let b): .point(a.renaming(map), b.renaming(map))
        case .list(let l): .list(l.map { $0.renaming(map) })
        }
    }

    /// Adds a constant while keeping expressions alive: `ken*2` moved by 100 is `ken*2 + 100`.
    public func adding(_ d: Double) -> Expr {
        if abs(d) < 0.005 { return self }
        switch self {
        case .number(let v): return .num(v + d)
        case .negate(.number(let v)): return .num(d - v)
        case .binary("+", let a, .number(let v)): return a.adding(v + d)
        case .binary("-", let a, .number(let v)): return a.adding(d - v)
        default: return d > 0 ? .binary("+", self, .num(d)) : .binary("-", self, .num(-d))
        }
    }

    public var source: String { render(0) }

    private static func precedence(_ op: Character) -> Int { op == "+" || op == "-" ? 1 : 2 }
    private func render(_ outer: Int) -> String {
        switch self {
        case .number(let v): return Self.format(v)
        case .string(let s): return Self.quote(s)
        case .path(let p): return p.joined(separator: ".")
        case .negate(let e): return "-" + e.render(3)
        case .binary(let op, let a, let b):
            let p = Self.precedence(op)
            // Right operand of - and / needs parentheses at equal precedence.
            let s = a.render(p) + String(op) + b.render(p + 1)
            return p < outer ? "(\(s))" : s
        case .call(let f, let args): return f + "(" + args.map { $0.render(0) }.joined(separator: ", ") + ")"
        case .point(let a, let b): return "(\(a.render(0)),\(b.render(0)))"
        case .list(let l): return "[" + l.map { $0.render(0) }.joined(separator: " ") + "]"
        }
    }
    public static func format(_ v: Double) -> String {
        if v == v.rounded(), abs(v) < 1e15 { return String(Int64(v)) }
        var s = String(format: "%.4f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }
    public static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n") + "\""
    }
}
