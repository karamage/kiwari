/// Applies quick fixes one at a time, re-checking after each, until none is left.
public enum Fixer {
    public static func fix(_ doc: Document, limit: Int = 60) -> (document: Document, applied: [Diagnostic.Fix]) {
        var doc = doc, applied: [Diagnostic.Fix] = [], tried = Set<String>()
        for _ in 0..<limit {
            let all = Checker.check(Compiled(doc))
            guard let f = all.compactMap(\.fix).first(where: { !tried.contains($0.script) }) else { break }
            tried.insert(f.script)
            guard let r = try? Workspace.evaluate(f.script, on: doc) else { continue }
            // Keep a fix only if it helps.
            func badness(_ d: [Diagnostic]) -> Int { d.reduce(0) { $0 + ($1.severity == .error ? 100 : $1.severity == .warning ? 10 : 1) } }
            if badness(Checker.check(Compiled(r.document))) < badness(all) { doc = r.document; applied.append(f) }
        }
        return (doc, applied)
    }
}
