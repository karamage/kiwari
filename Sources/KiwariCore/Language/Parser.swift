import Foundation

enum Token: Equatable {
    case word(String), number(Double), string(String), symbol(Character), comment(String), newline
}

struct Lexeme { var token: Token; var line: Int; var spaceBefore: Bool }

public struct SyntaxError: Error, Sendable, CustomStringConvertible {
    public var line: Int
    public var message: String
    public var ja: String
    public var description: String { "line \(line): \(message)" }
    init(_ line: Int, _ message: String, ja: String? = nil) { self.line = line; self.message = message; self.ja = ja ?? message }
    public var diagnostic: Diagnostic { Diagnostic("E001", .error, message, ja: ja, line: line) }
}

func lex(_ text: String) throws -> [Lexeme] {
    var out: [Lexeme] = []
    let s = Array(text.unicodeScalars)
    var i = 0, line = 1, depth = 0, space = false
    func isWordStart(_ c: Unicode.Scalar) -> Bool { c == "_" || c.properties.isAlphabetic }
    func isDigit(_ c: Unicode.Scalar) -> Bool { c >= "0" && c <= "9" }
    func add(_ t: Token) { out.append(Lexeme(token: t, line: line, spaceBefore: space)); space = false }
    while i < s.count {
        let c = s[i]
        switch c {
        case "\n":
            // Newlines inside brackets are whitespace, so long outlines can wrap.
            if depth == 0 { add(.newline) } else { space = true }
            line += 1; i += 1
        case " ", "\t", "\r", "\u{3000}": space = true; i += 1
        case "#":
            var j = i + 1
            while j < s.count, s[j] != "\n" { j += 1 }
            var t = String(String.UnicodeScalarView(s[(i + 1)..<j]))
            if t.hasSuffix("\r") { t.removeLast() }
            if depth == 0 { add(.comment(t)) }
            i = j
        case "\"":
            var j = i + 1, v = String.UnicodeScalarView()
            while true {
                guard j < s.count, s[j] != "\n" else { throw SyntaxError(line, "unterminated string", ja: "文字列が閉じられていません") }
                if s[j] == "\"" { break }
                if s[j] == "\\", j + 1 < s.count { j += 1; v.append(s[j] == "n" ? "\n" : s[j]) } else { v.append(s[j]) }
                j += 1
            }
            add(.string(String(v))); i = j + 1
        case _ where isDigit(c) || (c == "." && i + 1 < s.count && isDigit(s[i + 1])):
            var j = i
            while j < s.count, isDigit(s[j]) || s[j] == "." { j += 1 }
            guard var v = Double(String(String.UnicodeScalarView(s[i..<j]))) else { throw SyntaxError(line, "bad number", ja: "数値が不正です") }
            var k = j
            while k < s.count, isWordStart(s[k]) || isDigit(s[k]) { k += 1 }
            let unit = String(String.UnicodeScalarView(s[j..<k]))
            switch unit {
            case "", "mm": break
            case "cm": v *= 10
            case "m": v *= 1000
            default: throw SyntaxError(line, "unknown unit '\(unit)'; use mm, cm or m", ja: "単位 '\(unit)' は使えません（mm, cm, m）")
            }
            add(.number(v)); i = k
        case _ where isWordStart(c):
            var j = i
            while j < s.count, isWordStart(s[j]) || isDigit(s[j]) || s[j].properties.generalCategory == .nonspacingMark { j += 1 }
            add(.word(String(String.UnicodeScalarView(s[i..<j])))); i = j
        case "(", "[": depth += 1; add(.symbol(Character(c))); i += 1
        case ")", "]": depth = max(0, depth - 1); add(.symbol(Character(c))); i += 1
        case "=", ",", "+", "-", "*", "/", ".", ";":
            if c == ";" { add(.newline) } else { add(.symbol(Character(c))) }
            i += 1
        default: throw SyntaxError(line, "unexpected character '\(c)'", ja: "使えない文字 '\(c)' があります")
        }
    }
    add(.newline)
    return out
}

/// Recursive-descent parser shared by documents and edit scripts.
struct Parser {
    var tokens: [Lexeme]
    var pos = 0
    /// Everything downstream walks expressions recursively, so a hostile file must not make them deep.
    static let maxDepth = 64
    private var depth = 0
    /// Height of the expression parsed last.
    private var height = 0
    private mutating func grow(_ h: Int) throws {
        height = h + 1
        if height > Self.maxDepth { throw SyntaxError(line, "expression is too complex; split it into params", ja: "式が複雑すぎます。param に分けてください") }
    }

    init(_ text: String) throws { tokens = try lex(text) }
    init(tokens: [Lexeme]) { self.tokens = tokens }

    var current: Lexeme { pos < tokens.count ? tokens[pos] : Lexeme(token: .newline, line: tokens.last?.line ?? 1, spaceBefore: false) }
    var line: Int { current.line }
    var atEnd: Bool { pos >= tokens.count }
    var atLineEnd: Bool { switch current.token { case .newline, .comment: true; default: atEnd } }
    mutating func advance() { pos += 1 }
    func isSymbol(_ c: Character) -> Bool { current.token == .symbol(c) }
    mutating func accept(_ c: Character) -> Bool { if isSymbol(c) { advance(); return true }; return false }
    mutating func expect(_ c: Character) throws {
        guard accept(c) else { throw SyntaxError(line, "expected '\(c)' but found \(describe(current.token))", ja: "'\(c)' が必要です（\(describe(current.token)) がありました）") }
    }
    func describe(_ t: Token) -> String {
        switch t {
        case .word(let w): "'\(w)'"; case .number(let n): "\(Expr.format(n))"; case .string(let s): "\"\(s)\""
        case .symbol(let c): "'\(c)'"; case .comment: "a comment"; case .newline: "end of line"
        }
    }
    mutating func skipLine() { while !atEnd, current.token != .newline { advance() }; advance() }

    // MARK: expressions

    mutating func expression() throws -> Expr {
        var e = try term()
        while case .symbol(let c) = current.token, c == "+" || c == "-" { advance(); let h = height; e = .binary(c, e, try term()); try grow(max(h, height)) }
        return e
    }
    private mutating func term() throws -> Expr {
        var e = try factor()
        while case .symbol(let c) = current.token, c == "*" || c == "/" { advance(); let h = height; e = .binary(c, e, try factor()); try grow(max(h, height)) }
        return e
    }
    private mutating func factor() throws -> Expr {
        let l = line
        depth += 1; defer { depth -= 1 }
        try grow(depth - 1)
        height = 1
        switch current.token {
        case .symbol("-"):
            advance()
            let e = try factor()
            try grow(height)
            if case .number(let v) = e { return .number(-v) }
            return .negate(e)
        case .number(let v): advance(); return .number(v)
        case .string(let s): advance(); return .string(s)
        case .word(let w):
            advance()
            if isSymbol("("), !current.spaceBefore {
                advance()
                var args: [Expr] = []
                var h = 0
                if !isSymbol(")") { repeat { args.append(try expression()); h = max(h, height) } while accept(",") }
                try expect(")"); try grow(h)
                return .call(w, args)
            }
            var path = [w]
            while isSymbol(".") {
                advance()
                guard case .word(let p) = current.token else { throw SyntaxError(line, "expected a property name after '.'", ja: "'.' の後に属性名が必要です") }
                advance(); path.append(p)
            }
            return .path(path)
        case .symbol("("):
            advance()
            let a = try expression()
            if accept(",") {
                let h = height, b = try expression()
                try expect(")"); try grow(max(h, height))
                return .point(a, b)
            }
            try expect(")")
            return a
        case .symbol("["):
            advance()
            var items: [Expr] = [], h = 0
            while !isSymbol("]") {
                if atEnd { throw SyntaxError(l, "'[' is never closed", ja: "'[' が閉じられていません") }
                // List items are whitespace separated, so `[(0,0) (1,0)]` must not read as a call or product.
                items.append(try expression()); h = max(h, height)
                _ = accept(",")
            }
            advance(); try grow(h)
            return .list(items)
        default: throw SyntaxError(l, "expected a value but found \(describe(current.token))", ja: "値が必要です（\(describe(current.token)) がありました）")
        }
    }

    // MARK: statements

    /// Parses `id "label" key=value …` after the kind word. Unnamed when the id is omitted.
    mutating func element(_ kind: Kind) throws -> Element {
        let l = line
        var e = Element(kind: kind, id: kind.isSingleton ? kind.rawValue : "")
        if !kind.isSingleton, case .word(let w) = current.token, !(pos + 1 < tokens.count && tokens[pos + 1].token == .symbol("=") && kind != .param) {
            e.id = w; advance()
        }
        if kind == .param {
            guard !e.id.isEmpty else { throw SyntaxError(l, "param needs a name", ja: "param には名前が必要です") }
            try expect("=")
            e["value"] = try expression()
        }
        try attributes(into: &e)
        return e
    }

    mutating func attributes(into e: inout Element) throws {
        let spec = Schema.spec(e.kind)
        while !atLineEnd {
            switch current.token {
            case .string(let s): advance(); e.label = s
            case .word(let name):
                let l = line
                advance()
                guard let a = spec.attr(name) else {
                    let names = spec.attrs.map(\.name)
                    let hint = Schema.suggest(name, names).map { "; did you mean '\($0)'?" } ?? "; it has " + names.joined(separator: ", ")
                    throw SyntaxError(l, "\(e.kind.rawValue) has no attribute '\(name)'\(hint)", ja: "\(e.kind.rawValue) に属性 '\(name)' はありません")
                }
                try expect("=")
                let v = try expression()
                try Self.validate(v, a, l)
                e[name] = v
            default: throw SyntaxError(line, "expected attribute=value but found \(describe(current.token))", ja: "属性=値 が必要です（\(describe(current.token)) がありました）")
            }
        }
    }

    /// Shape check that needs no evaluation: catches typos where they are written.
    static func validate(_ v: Expr, _ a: AttrSpec, _ line: Int) throws {
        func fail(_ m: String, _ ja: String) throws -> Never { throw SyntaxError(line, "\(a.name): \(m)", ja: "\(a.name): \(ja)") }
        switch a.type {
        case .choice(let options):
            guard case .path(let p) = v, p.count == 1 else { try fail("expected one of \(options.joined(separator: ", "))", "\(options.joined(separator: ", ")) のいずれかを指定してください") }
            if !options.contains(p[0]) {
                let hint = Schema.suggest(p[0], options).map { "; did you mean '\($0)'?" } ?? "; use \(options.joined(separator: ", "))"
                try fail("'\(p[0])' is not valid\(hint)", "'\(p[0])' は使えません（\(options.joined(separator: ", "))）")
            }
        case .ref: guard case .path(let p) = v, p.count == 1 else { try fail("expected an element id", "要素IDが必要です") }
        case .bool: guard v == .word("true") || v == .word("false") else { try fail("expected true or false", "true か false を指定してください") }
        case .string: guard case .string = v else { try fail("expected a quoted string", "引用符付きの文字列が必要です") }
        case .number:
            switch v { case .string, .point, .list: try fail("expected a number", "数値が必要です"); default: break }
        case .point:
            switch v { case .string, .number, .list: try fail("expected a point like (0,0)", "(0,0) の形の点が必要です"); default: break }
        case .points, .polygons:
            guard case .list(let l) = v else { try fail("expected a list like [(0,0) (1000,0)]", "[(0,0) (1000,0)] の形のリストが必要です") }
            if a.type == .polygons, !l.allSatisfy({ if case .list = $0 { true } else { false } }) { try fail("expected a list of lists", "リストのリストが必要です") }
        }
    }
}

extension Document {
    /// Parses source, recovering at each line so that all mistakes are reported at once.
    public static func parse(_ text: String) -> (document: Document, errors: [SyntaxError]) {
        var errors: [SyntaxError] = []
        var p: Parser
        do { p = try Parser(text) } catch { return (Document(), [error as! SyntaxError]) }
        var elements: [Element] = [], leading: [String] = []
        var seen: [String: Int] = [:]
        while !p.atEnd {
            switch p.current.token {
            case .newline: p.advance(); if !p.atEnd { leading.append("") }
            case .comment(let c): leading.append("#" + c); p.advance(); p.advance()
            default:
                let line = p.line
                do {
                    guard case .word(let w) = p.current.token else { throw SyntaxError(line, "a statement starts with a kind such as wall or door", ja: "行は wall や door などの種別で始めます") }
                    guard let kind = Kind(rawValue: w) else {
                        let hint = Schema.suggest(w, Kind.allCases.map(\.rawValue)).map { "; did you mean '\($0)'?" } ?? ""
                        throw SyntaxError(line, "unknown kind '\(w)'\(hint)", ja: "種別 '\(w)' はありません")
                    }
                    p.advance()
                    var e = try p.element(kind)
                    if e.id.isEmpty { throw SyntaxError(line, "\(w) needs an id", ja: "\(w) にはIDが必要です") }
                    if let first = seen[e.id] { throw SyntaxError(line, "id '\(e.id)' is already used on line \(first)", ja: "ID '\(e.id)' は \(first) 行目で使われています") }
                    seen[e.id] = line
                    if case .comment(let c) = p.current.token { e.trailing = c.trimmingCharacters(in: .whitespaces); p.advance() }
                    e.leading = leading; leading = []
                    elements.append(e)
                    p.advance()
                } catch {
                    errors.append(error as! SyntaxError)
                    p.skipLine()
                }
            }
        }
        while leading.last == "" { leading.removeLast() }
        return (Document(elements: elements, trailer: leading), errors)
    }

    public init(source: String) throws {
        let (d, e) = Self.parse(source)
        if let f = e.first { throw f }
        self = d
    }
}
