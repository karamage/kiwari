import Foundation
import KiwariCore

public struct Tool: Sendable {
    public var name: String, title: String, description: String
    public var schema: JSON
    public var readOnly: Bool
    var json: JSON {
        ["name": .string(name), "title": .string(title), "description": .string(description), "inputSchema": schema,
         "annotations": ["readOnlyHint": .bool(readOnly), "destructiveHint": false, "openWorldHint": false]]
    }
}

private func object(_ props: [String: JSON], required: [String] = []) -> JSON {
    ["type": "object", "properties": .object(props), "required": .array(required.map { .string($0) }), "additionalProperties": false]
}
private func str(_ d: String, _ options: [String]? = nil) -> JSON {
    var o: [String: JSON] = ["type": "string", "description": .string(d)]
    if let options { o["enum"] = .array(options.map { .string($0) }) }
    return .object(o)
}
private func num(_ d: String) -> JSON { ["type": "number", "description": .string(d)] }
private func flag(_ d: String) -> JSON { ["type": "boolean", "description": .string(d)] }
private func list(_ d: String, of type: String = "string") -> JSON { ["type": "array", "items": ["type": .string(type)], "description": .string(d)] }

/// Few tools, each doing a whole step of the loop. The language carries the variety.
public enum Tools {
    public static let all: [Tool] = [
        Tool(name: "guide", title: "Language guide", description: "The Kiwari language, edit statements and layout advice. Read once before the first edit.",
             schema: object(["topic": str("Default: everything needed to start.", ["start", "elements", "edit", "checks"])]), readOnly: true),
        Tool(name: "read", title: "Read model", description: "Model source, optionally filtered. Shows your proposal if you have one open.",
             schema: object(["level": str("Only elements on this level."), "kinds": list("Only these kinds, e.g. wall, door."), "ids": list("Only these elements."),
                             "summary": flag("Counts, levels, areas and params instead of source.")]), readOnly: true),
        Tool(name: "edit", title: "Edit model", description: "Run an edit script. All or nothing. Returns what changed, new and resolved problems, and headline areas. Example script:\nwalls EXT level=L1 points=[(0,0) (9100,0) (9100,5460) (0,5460)] type=exterior thickness=150\nroom LDK \"LDK\" level=L1 at=(2000,2000) use=ldk",
             schema: object(["script": str("One statement per line."), "message": str("What and why, like a commit message. The person reads this."),
                             "dry_run": flag("Report the result without keeping it."), "render": str("Also return a picture: plan or a view name.")], required: ["script", "message"]), readOnly: false),
        Tool(name: "check", title: "Check model", description: "All problems, compiler style, with fixes where known.",
             schema: object(["severity": str("Minimum severity.", ["error", "warning", "info"]), "fix": flag("Apply every available fix, then report what is left.")]), readOnly: false),
        Tool(name: "render", title: "See the building", description: "Picture of the model. Use plan with ids=true to connect what you see with source; southwest etc. for the outside; section; room for an interior.",
             schema: object(["view": str("What to look at.", Studio.views), "level": str("Plan level; for 3D views, hides everything above and cuts the storey open."), "room": str("Room id for view=room."),
                             "highlight": list("Ids to mark in blue."), "ids": flag("Label elements with their ids (plan)."), "diff": flag("Colour what your proposal changes."),
                             "photo": flag("Path traced, about 5–20 s. For final images."), "mode": str("Surface style.", ["shaded", "clay", "xray"]),
                             "eye": list("Camera position [x,y,z] mm for view=eye.", of: "number"), "target": list("Look-at point [x,y,z] mm for view=eye.", of: "number"),
                             "section": num("Section position 0…1 for view=section."), "crosswise": flag("Section across the other axis."),
                             "month": num("Sun month."), "hour": num("Sun hour, local time."), "width": num("Pixels, default 1200.")]), readOnly: true),
        Tool(name: "report", title: "Quantities and relations", description: "Tables: areas, rooms, doors, windows, quantities. `access` lists which rooms connect through which doors. `sun` gives direct sun hours per window on a day.",
             schema: object(["name": str("Table.", ["areas", "rooms", "doors", "windows", "quantities", "access", "sun"]), "month": num("For sun, default 12.")], required: ["name"]), readOnly: true),
        Tool(name: "context", title: "What the person sees", description: "The person's selection, level, view, open notes and proposal status. Call it when they say this, here or that.", schema: object([:]), readOnly: true),
        Tool(name: "show", title: "Point at elements", description: "Select and zoom to elements on the person's screen, with a short message.",
             schema: object(["ids": list("Elements to show."), "message": str("Shown next to them.")], required: ["ids"]), readOnly: true),
        Tool(name: "review", title: "Proposal", description: "Your open proposal. submit: ask for review with a summary. wait: block up to 50 s for the person's answer. status: changes, conflicts and feedback. withdraw: drop it.",
             schema: object(["action": str("What to do.", ["status", "submit", "wait", "withdraw"]), "text": str("Summary for submit.")], required: ["action"]), readOnly: false),
        Tool(name: "history", title: "History", description: "List revisions, or undo / redo the last one.", schema: object(["action": str("Default list.", ["list", "undo", "redo"])]), readOnly: false),
        Tool(name: "export", title: "Export files", description: "Write files next to the model: ifc (IFC4), glb, usdz, dxf and svg (plans), pdf (A3 drawing set), csv (schedules), png (path traced).",
             schema: object(["format": str("Format.", Studio.formats), "name": str("File name without extension.")], required: ["format"]), readOnly: false),
        Tool(name: "open", title: "Open file", description: "Headless only: open or create a .kiwari file.", schema: object(["path": str("Path ending in .kiwari.")], required: ["path"]), readOnly: false),
    ]
}

/// One connected agent.
public actor Session {
    let host: any ModelHost
    var author = Author("Agent", isAgent: true)
    private var claimed: String?
    private let names: Names?
    func close() async { if let claimed { await names?.release(claimed, author.name) } }
    init(host: any ModelHost, names: Names? = nil) { self.host = host; self.names = names }

    func identify(_ client: JSON?) async {
        guard let n = client?["title"]?.string ?? client?["name"]?.string, !n.isEmpty else { return }
        // "claude-code" → "Claude Code"
        let name = n.split { "-_ ".contains($0) }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        guard name != claimed else { return }
        if let claimed, let names { await names.release(claimed, author.name) }
        claimed = name
        let unique = await names?.claim(name) ?? name
        author = Author(unique, isAgent: true)
    }

    enum Content { case text(String), image(Data) }

    func call(_ name: String, _ a: JSON) async throws -> [Content] {
        let me = author
        switch name {
        case "guide": return [.text(Guide.text(a["topic"]?.string ?? "start"))]
        case "open": return [.text(try await host.open(a["path"]?.string ?? ""))]
        case "read": return [.text(read(try await host.access { $0.view(for: me) }, a))]

        case "edit":
            guard let script = a["script"]?.string else { throw HostError("script is required") }
            let message = a["message"]?.string ?? "Edit", dry = a["dry_run"]?.bool ?? false
            let (before, after, out, count) = try await host.access { w -> (Document, Document, Workspace.Outcome, Int) in
                let before = w.view(for: me)
                if dry {
                    let r = try Workspace.evaluate(script, on: before)
                    return (before, r.document, .init(changes: Change.between(before, r.document), created: r.created, remarks: r.remarks, proposal: nil), 0)
                }
                let o = try w.edit(script, by: me, message: message)
                return (before, w.view(for: me), o, w.proposals.first { $0.id == o.proposal }?.changes.count ?? 0)
            }
            var t = dry ? "dry run, nothing kept" : out.proposal.map { "ok, in proposal \($0) (\(count) changes so far; `review submit` when done)" } ?? "ok"
            t += "\n" + summary(out.changes)
            if !out.created.isEmpty { t += "\ncreated: " + out.created.joined(separator: " ") }
            for r in out.remarks { t += "\nnote: " + r }
            t += "\n" + effect(before, after)
            var c: [Content] = [.text(t)]
            if let v = a["render"]?.string, !v.isEmpty {
                var s = Studio.Shot(); s.view = v; s.ids = v == "plan"
                // Show the storey that was worked on.
                let compiled = Compiled(after)
                if v == "plan" { s.level = out.changes.compactMap { compiled.building.levelOf[$0.id] }.last }
                c.append(.image(try await Studio.shared.image(after, s)))
            }
            return c

        case "check":
            var doc = try await host.access { $0.view(for: me) }
            var t = ""
            if a["fix"]?.bool == true {
                let r = Fixer.fix(doc)
                if !r.applied.isEmpty {
                    let script = r.applied.map(\.script).joined(separator: "\n")
                    _ = try await host.access { w in try w.edit(script, by: me, message: "Apply \(r.applied.count) quick fixes") }
                    doc = try await host.access { $0.view(for: me) }
                }
                t += "applied \(r.applied.count) fixes\n" + r.applied.map { "  \($0.script)\n" }.joined()
            }
            let min = Diagnostic.Severity(rawValue: a["severity"]?.string ?? "info") ?? .info
            let d = Checker.check(Compiled(doc)).filter { $0.severity <= min }
            return [.text(t + (d.isEmpty ? "no problems" : d.map(\.text).joined(separator: "\n") + "\n" + count(d)))]

        case "render":
            let (main, doc) = try await host.access { ($0.document, $0.view(for: me)) }
            var s = Studio.Shot()
            s.view = a["view"]?.string ?? "southwest"; s.level = a["level"]?.string; s.room = a["room"]?.string
            s.highlight = a["highlight"]?.strings ?? []; s.ids = a["ids"]?.bool ?? false; s.photo = a["photo"]?.bool ?? false
            s.mode = .init(rawValue: a["mode"]?.string ?? "shaded") ?? .shaded
            if a["diff"]?.bool == true { s.changes = Change.between(main, doc) }
            func vec(_ k: String) -> Vec3? { let n = a[k]?.array?.compactMap(\.number) ?? []; return n.count == 3 ? Vec3(n[0], n[1], n[2]) : nil }
            s.eye = vec("eye"); s.target = vec("target")
            s.section = Swift.min(0.98, Swift.max(0.02, a["section"]?.number ?? 0.44)); s.crosswise = a["crosswise"]?.bool ?? false
            s.month = Int(Swift.min(12, Swift.max(1, a["month"]?.number ?? 5))); s.hour = Swift.min(24, Swift.max(0, a["hour"]?.number ?? 10))
            s.width = Int(Swift.min(2400, Swift.max(300, a["width"]?.number ?? 1200))); s.height = s.width * 2 / 3
            return [.image(try await Studio.shared.image(doc, s))]

        case "report":
            let c = Compiled(try await host.access { $0.view(for: me) }), n = a["name"]?.string ?? "rooms"
            if n == "access" { return [.text(access(c))] }
            if n == "sun" { return [.text(sunTable(c, month: Int(Swift.min(12, Swift.max(1, a["month"]?.number ?? 12)))))] }
            guard let s = Schedule.all(c).first(where: { $0.id == n }) else { throw HostError("unknown report '\(n)'") }
            return [.text(s.markdown)]

        case "context":
            let (w, view) = try await host.access { ($0, $0.view(for: me)) }
            let c = Compiled(view)
            var t = ""
            if let h = await host.humanContext() {
                t += "file: \(h.file ?? "unsaved")\nlevel on screen: \(h.level ?? "all")\nview: \(h.view)\nselection: " + (h.selection.isEmpty ? "nothing" : "\n" + h.selection.compactMap { view[$0]?.source }.map { "  " + $0 }.joined(separator: "\n")) + "\n"
                t += w.reviewsAgents ? "mode: your edits go into a proposal the person reviews\n" : "mode: your edits apply directly\n"
            } else { t += "headless: nobody is watching, edits are saved to the file directly\n" }
            let notes = c.building.notes.filter { !$0.resolved }
            t += "open notes: " + (notes.isEmpty ? "none" : "\n" + notes.map { "  \($0.id) \($0.about.map { "about \($0) " } ?? "")\($0.author): \($0.text)" }.joined(separator: "\n"))
            if let i = w.active(for: me) { t += "\n" + describe(w.proposals[i]) }
            return [.text(t)]

        case "show":
            let ids = a["ids"]?.strings ?? [], doc = try await host.access { $0.view(for: me) }
            let missing = ids.filter { doc[$0] == nil }
            guard missing.isEmpty, !ids.isEmpty else { throw HostError(ids.isEmpty ? "ids is required" : "no such element: \(missing.joined(separator: " "))") }
            guard await host.humanContext() != nil else { return [.text("nobody is watching (headless)")] }
            await host.show(ids, message: a["message"]?.string ?? "", from: me)
            return [.text("shown")]

        case "review": return [.text(try await review(a["action"]?.string ?? "status", a["text"]?.string))]

        case "history":
            let action = a["action"]?.string ?? "list"
            return [.text(try await host.access { w in
                switch action {
                case "undo", "redo":
                    // Under review, main belongs to the person.
                    if w.reviewsAgents { throw HostError("edits are under review: change your proposal with edit, or drop it with review withdraw") }
                    let r = action == "undo" ? w.undo() : w.redo()
                    return r.map { "\(action): \($0.message)" } ?? "nothing to \(action)"
                default:
                    return w.history.enumerated().suffix(20).map { i, r in "\(i == w.cursor ? "→" : " ") \(r.id) \(r.author.name): \(r.message)" }.joined(separator: "\n")
                }
            })]

        case "export":
            let format = a["format"]?.string ?? "ifc", doc = try await host.access { $0.view(for: me) }
            // Names only: exports stay in the model's folder.
            let raw = a["name"]?.string ?? doc.title
            let safe = raw.map { "/\\:\0".contains($0) ? "-" : $0 }.reduce(into: "") { $0.append($1) }.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            guard format != "kiwari" else { throw HostError("the model file is saved by its owner; use read for the source") }
            let folder = await host.exportFolder(), files = try await Studio.shared.files(doc, format: format, name: safe.isEmpty ? "model" : safe)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for f in files { try f.data.write(to: folder.appendingPathComponent(f.name), options: .atomic) }
            return [.text(files.map { "\(folder.appendingPathComponent($0.name).path) (\(($0.data.count + 1023) / 1024) KB)" }.joined(separator: "\n"))]
        default: throw HostError("unknown tool '\(name)'")
        }
    }

    // MARK: text

    private func summary(_ c: [Change]) -> String {
        if c.isEmpty { return "no change" }
        // Added elements were just written by the agent; only list what it may not expect.
        let added = c.filter { $0.status == .added }.map(\.id), rest = c.filter { $0.status != .added }
        var t: [String] = []
        if !added.isEmpty { t.append("+ " + added.joined(separator: " ")) }
        t += rest.prefix(40).map(\.text)
        if rest.count > 40 { t.append("… and \(rest.count - 40) more") }
        return t.joined(separator: "\n")
    }
    private func count(_ d: [Diagnostic]) -> String {
        Diagnostic.Severity.allCases.compactMap { s in let n = d.filter { $0.severity == s }.count; return n > 0 ? "\(n) \(s.rawValue)\(n > 1 && s != .info ? "s" : "")" : nil }.joined(separator: ", ")
    }
    private func effect(_ a: Document, _ b: Document) -> String {
        let ca = Compiled(a), cb = Compiled(b), da = Checker.check(ca), db = Checker.check(cb)
        let ia = Set(da.map(\.id)), ib = Set(db.map(\.id))
        let new = db.filter { !ia.contains($0.id) }, gone = da.filter { !ib.contains($0.id) }
        var t = ""
        if !new.isEmpty { t += "new problems:\n" + new.prefix(25).map(\.text).joined(separator: "\n") + (new.count > 25 ? "\n… \(new.count - 25) more, see check" : "") + "\n" }
        if !gone.isEmpty { t += "resolved: " + gone.map { "\($0.code)" + ($0.elements.isEmpty ? "" : "[\($0.elements.joined(separator: " "))]") }.joined(separator: " ") + "\n" }
        t += "open problems: " + (db.isEmpty ? "none" : count(db))
        let m = Metrics(cb)
        t += String(format: "\nfloor area %.2f m²", m.floorArea) + (m.siteArea > 0 ? String(format: ", coverage %.1f%%, floor area ratio %.1f%%", m.coverage, m.floorAreaRatio) : "")
        return t
    }

    private func read(_ d: Document, _ a: JSON) -> String {
        let c = Compiled(d)
        if a["summary"]?.bool == true {
            let b = c.building, m = Metrics(c)
            var t = "project \"\(d.title)\" rules=\(b.rules)\n"
            t += "params: " + (b.parameters.isEmpty ? "none" : b.parameters.map { "\($0.id)=\(Expr.format($0.value))" }.joined(separator: " ")) + "\n"
            for p in c.plans {
                t += "\(p.level.id) \"\(p.level.name)\" elevation \(Expr.format(p.level.elevation)): \(p.footprints.count) walls, rooms " + p.rooms.map { "\($0.id) \(String(format: "%.1f", $0.area))m²" }.joined(separator: ", ") + "\n"
            }
            return t + String(format: "floor area %.2f m², building area %.2f m²\n", m.floorArea, m.buildingArea) + "problems: " + (count(Checker.check(c)).nonEmptyOr("none"))
        }
        let ids = a["ids"]?.strings.map(Set.init), kinds = a["kinds"]?.strings.map(Set.init), level = a["level"]?.string
        if ids == nil, kinds == nil, level == nil { return d.elements.isEmpty ? "# empty model" : d.source }
        let e = d.elements.filter { e in
            (ids?.contains(e.id) ?? true) && (kinds?.contains(e.kind.rawValue) ?? true) && (level.map { c.building.levelOf[e.id] == $0 || e.id == $0 } ?? true)
        }
        return e.isEmpty ? "# nothing matches" : e.map(\.source).joined(separator: "\n")
    }

    private func access(_ c: Compiled) -> String {
        let g = AccessGraph(c)
        func name(_ s: AccessGraph.Space) -> String {
            s == .outside ? "outside" : (g.roomSpace.filter { $0.value == s }.keys.sorted().joined(separator: "+")).nonEmptyOr("unnamed")
        }
        return g.links.map { "\(name($0.a)) —\($0.via)— \(name($0.b))" }.sorted().joined(separator: "\n").nonEmptyOr("no doors")
    }
    private func sunTable(_ c: Compiled, month: Int) -> String {
        let h = SunStudy.hours(c, month: month)
        return "Direct sun on the 21st of month \(month), 8:00–16:00, own building shading included, neighbours not:\n" + h.map { "\($0.id): \(String(format: "%.1f", $0.hours)) h" }.joined(separator: "\n").nonEmptyOr("no exterior windows")
    }

    private func describe(_ p: Proposal) -> String {
        var t = "proposal \(p.id) \"\(p.title)\": \(p.status.rawValue), \(p.changes.count) changes"
        for c in p.conflicts { t += "\n  conflict \(c.id).\(c.attribute): person has \(c.ours), you have \(c.theirs)" }
        for m in p.messages { t += "\n  \(m.author.name): \(m.text)" }
        return t
    }

    private func review(_ action: String, _ text: String?) async throws -> String {
        let me = author
        @Sendable func latest(_ w: Workspace) -> Int? { w.proposals.lastIndex { $0.author == me } }
        switch action {
        case "submit":
            return try await host.access { w in
                guard let i = w.active(for: me) else { return w.reviewsAgents ? "you have no open proposal" : "edits apply directly, nothing to submit" }
                w.sync(i)
                w.proposals[i].status = .open
                if let text { w.proposals[i].messages.append(.init(author: me, text: text)) }
                return "submitted \(w.proposals[i].id) with \(w.proposals[i].changes.count) changes. Use review wait for the answer."
            }
        case "withdraw":
            return try await host.access { w in
                guard let i = w.active(for: me) else { return "you have no open proposal" }
                w.proposals[i].status = .rejected
                return "withdrew \(w.proposals[i].id)"
            }
        case "wait":
            for _ in 0..<100 {
                let done = try await host.access { w -> Proposal?? in latest(w).map { w.proposals[$0].status == .open ? nil : w.proposals[$0] } }
                guard let p = done else { return "you have no proposal" }
                if let p { return describe(p) }
                try await Task.sleep(for: .milliseconds(500))
            }
            return "no answer yet; carry on or wait again"
        default:
            return try await host.access { w in latest(w) }.asyncMap { i in describe(try await self.host.access { $0.proposals[i] }) } ?? "you have no proposal"
        }
    }
}

extension String { func nonEmptyOr(_ s: String) -> String { isEmpty ? s : self } }
extension Optional where Wrapped: Sendable {
    func asyncMap<T>(isolation: isolated (any Actor)? = #isolation, _ f: (Wrapped) async throws -> T) async rethrows -> T? { if let v = self { return try await f(v) }; return nil }
}
