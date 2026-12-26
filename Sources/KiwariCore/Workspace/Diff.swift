import Foundation

/// Semantic difference between two documents: elements and attributes, not lines.
public struct Change: Sendable, Identifiable, Hashable {
    public enum Status: String, Sendable { case added, removed, changed }
    public struct Field: Sendable, Hashable { public var name: String; public var old: String?; public var new: String? }
    public var id: String
    public var kind: Kind
    public var status: Status
    public var fields: [Field]

    public var text: String {
        switch status {
        case .added: "+ \(kind.rawValue) \(id) " + fields.map { "\($0.name)=\($0.new ?? "")" }.joined(separator: " ")
        case .removed: "- \(kind.rawValue) \(id)"
        case .changed: "~ \(kind.rawValue) \(id) " + fields.map { "\($0.name): \($0.old ?? "default") → \($0.new ?? "default")" }.joined(separator: ", ")
        }
    }

    public static func between(_ a: Document, _ b: Document) -> [Change] {
        var out: [Change] = []
        for e in b.elements {
            guard let o = a[e.id] else {
                out.append(Change(id: e.id, kind: e.kind, status: .added, fields: fields(nil, e))); continue
            }
            if !o.sameContent(as: e) { out.append(Change(id: e.id, kind: e.kind, status: .changed, fields: fields(o, e))) }
        }
        for e in a.elements where b[e.id] == nil { out.append(Change(id: e.id, kind: e.kind, status: .removed, fields: [])) }
        return out
    }
    private static func fields(_ a: Element?, _ b: Element) -> [Field] {
        var f: [Field] = []
        if a?.kind != nil, a!.kind != b.kind { f.append(Field(name: "kind", old: a!.kind.rawValue, new: b.kind.rawValue)) }
        if a?.label != b.label { f.append(Field(name: "label", old: a?.label.map(Expr.quote), new: b.label.map(Expr.quote))) }
        for x in b.attrs where a?[x.name] != x.value { f.append(Field(name: x.name, old: a?[x.name]?.source, new: x.value.source)) }
        for x in a?.attrs ?? [] where b[x.name] == nil { f.append(Field(name: x.name, old: x.value.source, new: nil)) }
        return f
    }
}

/// Three-way merge at attribute level.
public struct Merge: Sendable {
    public struct Conflict: Sendable, Hashable { public var id: String; public var attribute: String; public var ours: String; public var theirs: String }
    public var document: Document
    public var conflicts: [Conflict]

    /// Applies what `theirs` did since `base` onto `ours`. Where both touched the same
    /// attribute, `theirs` wins and the clash is reported. `only` limits it to some elements.
    public init(base: Document, ours: Document, theirs: Document, only: Set<String>? = nil) {
        var doc = ours, conflicts: [Conflict] = []
        var removed = Set<String>()
        for ch in Change.between(base, theirs) where only?.contains(ch.id) ?? true {
            let id = ch.id
            switch ch.status {
            case .removed:
                guard let mine = ours[id] else { continue }
                if let b = base[id], !mine.sameContent(as: b) {
                    // Never throw away someone's edit silently.
                    conflicts.append(Conflict(id: id, attribute: "*", ours: "edited", theirs: "deleted"))
                } else { removed.insert(id) }
            case .added:
                guard let e = theirs[id] else { continue }
                if let mine = ours[id], !mine.sameContent(as: e) { conflicts.append(Conflict(id: id, attribute: "*", ours: mine.source, theirs: e.source)) }
                doc[id] = e
            case .changed:
                guard let e = theirs[id], let b = base[id] else { continue }
                guard var mine = ours[id] else {
                    conflicts.append(Conflict(id: id, attribute: "*", ours: "deleted", theirs: "edited"))
                    doc[id] = e
                    continue
                }
                for name in Set(e.attrs.map(\.name)).union(b.attrs.map(\.name)).sorted() where e[name] != b[name] {
                    if mine[name] != b[name], mine[name] != e[name] {
                        conflicts.append(Conflict(id: id, attribute: name, ours: mine[name]?.source ?? "default", theirs: e[name]?.source ?? "default"))
                    }
                    mine[name] = e[name]
                }
                if e.label != b.label { mine.label = e.label }
                doc[id] = mine
            }
        }
        doc.remove(removed)
        document = doc
        self.conflicts = conflicts
    }
}
