import Foundation

/// One statement of source: `kind id "label" key=value …`.
public struct Element: Hashable, Sendable, Identifiable {
    public struct Attr: Hashable, Sendable {
        public var name: String
        public var value: Expr
    }
    public var kind: Kind
    public var id: String
    public var label: String?
    public var attrs: [Attr]
    /// Comment and blank lines directly above the statement, verbatim.
    public var leading: [String] = []
    /// Comment at the end of the line, without `#`.
    public var trailing: String?

    public init(kind: Kind, id: String, label: String? = nil, attrs: [Attr] = []) {
        self.kind = kind; self.id = id; self.label = label; self.attrs = attrs
    }

    public subscript(_ name: String) -> Expr? {
        get { attrs.first { $0.name == name }?.value }
        set {
            if let i = attrs.firstIndex(where: { $0.name == name }) {
                if let v = newValue { attrs[i].value = v } else { attrs.remove(at: i) }
            } else if let v = newValue { attrs.append(Attr(name: name, value: v)) }
        }
    }

    /// The statement without comments.
    public var source: String {
        var s = kind.rawValue
        if !kind.isSingleton { s += " " + id }
        var rest = attrs
        if kind == .param, let v = self["value"] {
            s += " = " + v.source
            rest.removeAll { $0.name == "value" }
        }
        if let l = label { s += " " + Expr.quote(l) }
        for a in rest { s += " \(a.name)=\(a.value.source)" }
        return s
    }

    /// Equality of content, ignoring comments.
    public func sameContent(as o: Element) -> Bool {
        kind == o.kind && id == o.id && label == o.label && attrs.count == o.attrs.count
            && attrs.allSatisfy { a in o[a.name] == a.value }
    }

    /// Every id this element refers to.
    public var references: Set<String> { attrs.reduce(into: []) { r, a in
        if case .choice = Schema.spec(kind).attr(a.name)?.type { return }
        r.formUnion(a.value.references)
    } }
}

/// A whole building as source. This is the only thing that is ever saved, diffed or merged.
public struct Document: Sendable, Equatable {
    public private(set) var elements: [Element]
    /// Comments after the last statement.
    public var trailer: [String]
    private var index: [String: Int]

    public init(elements: [Element] = [], trailer: [String] = []) {
        self.elements = elements
        self.trailer = trailer
        index = [:]
        reindex()
    }
    private mutating func reindex() {
        index = Dictionary(elements.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    public static func == (a: Document, b: Document) -> Bool { a.elements == b.elements && a.trailer == b.trailer }

    public subscript(_ id: String) -> Element? {
        get { index[id].map { elements[$0] } }
        set {
            if let i = index[id] {
                if let v = newValue {
                    elements[i] = v
                    if v.id != id { reindex() }
                } else { elements.remove(at: i); reindex() }
            } else if let v = newValue { insert(v) }
        }
    }

    /// Adds an element next to its own kind, so generated source stays grouped and diffs stay small.
    public mutating func insert(_ e: Element) {
        let order = Kind.allCases.firstIndex(of: e.kind)!
        let at = elements.lastIndex { $0.kind == e.kind }
            ?? elements.lastIndex { Kind.allCases.firstIndex(of: $0.kind)! < order }
        var e = e
        if e.leading.isEmpty, !elements.isEmpty, !elements.contains(where: { $0.kind == e.kind }) { e.leading = [""] }
        elements.insert(e, at: at.map { $0 + 1 } ?? 0)
        reindex()
    }
    public mutating func remove(_ ids: Set<String>) {
        elements.removeAll { ids.contains($0.id) }
        reindex()
    }
    public func all(_ kind: Kind) -> [Element] { elements.filter { $0.kind == kind } }

    /// Next free id with the kind's prefix.
    public func freshID(_ kind: Kind, base: String? = nil) -> String {
        let p = base ?? kind.idPrefix
        if base != nil, self[p] == nil { return p }
        var n = 1
        while self[p + String(n)] != nil { n += 1 }
        return p + String(n)
    }

    /// Ids that cannot exist without `id` (hosted openings, elements of a level, notes).
    public func dependents(of ids: Set<String>) -> Set<String> {
        var out = Set<String>(), frontier = ids
        while !frontier.isEmpty {
            var next = Set<String>()
            for e in elements where !ids.contains(e.id) && !out.contains(e.id) {
                for a in e.attrs {
                    if case .ref = Schema.spec(e.kind).attr(a.name)?.type, case .path(let p) = a.value, frontier.contains(p[0]) {
                        next.insert(e.id)
                    }
                }
            }
            out.formUnion(next); frontier = next
        }
        return out
    }

    /// Canonical text form.
    public var source: String {
        var lines: [String] = []
        for e in elements {
            lines += e.leading
            lines.append(e.source + (e.trailing.map { "  # " + $0 } ?? ""))
        }
        lines += trailer
        return lines.joined(separator: "\n") + "\n"
    }

    /// 1-based line of every element in `source`.
    public var lines: [String: Int] {
        var n = 0, out: [String: Int] = [:]
        for e in elements { n += e.leading.count + 1; out[e.id] = n }
        return out
    }
    public var title: String { self["project"]?.label ?? "Untitled" }
}
