import SwiftUI
import KiwariCore

/// Properties of the selection, generated from the language schema. Fields take
/// expressions: typing `ken*2.5` keeps the relation, not the number.
struct Inspector: View {
    @Bindable var store: Store
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                let ids = store.selection.sorted()
                if ids.isEmpty { ProjectInspector(store: store) } else { ElementInspector(store: store, ids: ids).id(ids) }
            }.padding(14)
        }
    }
}

struct ElementInspector: View {
    let store: Store, ids: [String]
    var body: some View {
        let elements = ids.compactMap { store.shown[$0] }, kinds = Set(elements.map(\.kind))
        if let e = elements.first {
            HStack(spacing: 9) {
                Image(systemName: e.kind.symbol).font(.system(size: 15)).foregroundStyle(Palette.human).frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 7).fill(Palette.human.opacity(0.13)))
                VStack(alignment: .leading, spacing: 1) {
                    if ids.count == 1 {
                        CommitField(text: e.id, placeholder: "ID", mono: true) { n in if n != e.id { if store.edit("rename \(e.id) to=\(n)", L("Rename \(e.id)", "\(e.id) の名前を変更")) != nil { store.selection = [n] } } }
                    } else { Text(L("\(ids.count) elements", "\(ids.count) 要素")).font(.headline) }
                    Text(kinds.count == 1 ? e.kind.title : L("Mixed kinds", "複数の種別")).font(.caption).foregroundStyle(.secondary)
                }
            }
            if kinds.count == 1 {
                if ids.count == 1, e.kind != .note, e.kind != .param {
                    Row(label: L("Name", "名前"), help: "") {
                        CommitField(text: e.label ?? "", placeholder: L("none", "なし")) { store.edit("\(e.kind.rawValue)\(e.kind.isSingleton ? "" : " " + e.id) \(Expr.quote($0))", L("Name \(e.id)", "\(e.id) に名前を付ける")) }
                    }
                }
                Facts(store: store, id: e.id, count: ids.count)
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Schema.spec(e.kind).attrs, id: \.name) { a in AttributeRow(store: store, elements: elements, spec: a) }
                }
            }
            let problems = store.diagnostics.filter { !Set($0.elements).isDisjoint(with: ids) }
            if !problems.isEmpty {
                VStack(alignment: .leading, spacing: 6) { SectionTitle(L("Problems", "問題")); ForEach(problems) { ProblemRow(store: store, d: $0) } }
            }
            let notes = store.compiled.building.notes.filter { n in n.about.map(ids.contains) ?? false }
            if !notes.isEmpty { VStack(alignment: .leading, spacing: 6) { SectionTitle(L("Notes", "コメント")); ForEach(notes) { NoteRow(store: store, note: $0) } } }
            HStack {
                Button { store.noteTarget = (ids[0], .zero) } label: { Label(L("Note", "コメント"), systemImage: "text.bubble") }
                Button { store.side = .agent } label: { Label(L("Ask Agent", "エージェントに頼む"), systemImage: "sparkles") }
                Spacer()
                Button(role: .destructive) { store.deleteSelection() } label: { Image(systemName: "trash") }.help(L("Delete", "削除"))
            }.controlSize(.small)
        }
    }
}

/// Derived numbers worth seeing next to the attributes.
struct Facts: View {
    let store: Store, id: String, count: Int
    var body: some View {
        let c = store.compiled, b = c.building
        if count == 1, let r = c.rooms.first(where: { $0.id == id }) {
            HStack(spacing: 0) {
                fact(String(format: "%.2f m²", r.area), L("area", "床面積")); fact(String(format: "%.1f", r.jo) + L(" jo", " 帖"), L("tatami", "帖数")); fact(String(format: "%.2f m²", r.netArea), L("net", "内法"))
            }
        } else if count == 1, let w = b.wall(id) {
            HStack(spacing: 0) { fact("\(Int(w.length.rounded()).formatted()) mm", L("length", "長さ")); fact("\(b.openings(in: id).count)", L("openings", "開口")) }
        }
    }
    private func fact(_ v: String, _ l: String) -> some View {
        VStack(alignment: .leading, spacing: 1) { Text(v).font(.system(size: 13, weight: .semibold).monospacedDigit()); Text(l).font(.caption2).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Row<C: View>: View {
    var label: String, help: String
    @ViewBuilder var content: C
    var body: some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1).frame(width: 82, alignment: .leading).help(help)
            content.frame(maxWidth: .infinity)
        }
    }
}

struct AttributeRow: View {
    let store: Store, elements: [Element], spec: AttrSpec
    private var ids: String { elements.map(\.id).joined(separator: " ") }
    private func set(_ v: String) { store.edit("set \(ids) \(spec.name)=\(v)", "\(elements.count == 1 ? elements[0].id : L("\(elements.count) elements", "\(elements.count) 要素")): \(isJapanese ? spec.ja : spec.name)") }
    var body: some View {
        let values = Set(elements.map { $0[spec.name]?.source ?? "" }), mixed = values.count > 1, v = mixed ? "" : values.first ?? ""
        Row(label: isJapanese ? spec.ja : spec.name, help: "\(spec.name): \(spec.doc)") {
            HStack(spacing: 4) {
                switch spec.type {
                case .choice(let c): picker(c, v, mixed)
                case .bool: picker(["true", "false"], v, mixed)
                case .ref(let kinds) where !kinds.isEmpty: picker(store.shown.elements.filter { kinds.contains($0.kind) }.map(\.id), v, mixed)
                case .string: CommitField(text: (try? unquote(v)) ?? v, placeholder: mixed ? L("mixed", "混在") : "") { set(Expr.quote($0)) }
                default:
                    CommitField(text: v, placeholder: mixed ? L("mixed", "混在") : shownDefault, mono: true) { n in
                        if n.isEmpty { if !spec.required, !v.isEmpty { store.edit("unset \(ids) \(spec.name)", L("Reset \(spec.name)", "\(spec.ja) を既定値に戻す")) } } else { set(n) }
                    }
                    if let x = evaluated(v) { Text(x).font(.system(size: 10).monospacedDigit()).foregroundStyle(.tertiary).lineLimit(1).fixedSize() }
                }
                if !spec.required, !v.isEmpty {
                    Button { store.edit("unset \(ids) \(spec.name)", L("Reset \(spec.name)", "\(spec.ja) を既定値に戻す")) } label: { Image(systemName: "arrow.uturn.backward").font(.system(size: 9)) }
                        .buttonStyle(.plain).foregroundStyle(.tertiary).help(L("Back to default", "既定値に戻す"))
                }
            }
        }
    }
    private var shownDefault: String {
        guard let e = elements.first, let n = (try? Evaluator(store.shown).value(e.id, spec.name))??.number else { return spec.fallback ?? "" }
        return Expr.format(n)
    }
    private func evaluated(_ v: String) -> String? {
        guard elements.count == 1, elements[0][spec.name]?.isLiteral == false, let n = (try? Evaluator(store.shown).value(elements[0].id, spec.name))??.number else { return nil }
        return "= " + Expr.format((n * 10).rounded() / 10)
    }
    private func unquote(_ v: String) throws -> String { if case .string(let s)? = elements.first?[spec.name] { s } else { v } }
    private func picker(_ all: [String], _ v: String, _ mixed: Bool) -> some View {
        Picker("", selection: Binding(get: { mixed ? "\u{0}" : v.isEmpty ? (spec.fallback ?? "") : v }, set: { if $0 != "\u{0}" { set($0) } })) {
            if mixed { Text(L("mixed", "混在")).tag("\u{0}") }
            if !mixed, v.isEmpty, spec.fallback == nil { Text("—").tag("") }
            ForEach(all, id: \.self) { Text($0).tag($0) }
        }.labelsHidden().controlSize(.small).fixedSize().frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Text field that commits on Return or when it loses focus, and forgets on Esc.
struct CommitField: View {
    var text: String, placeholder: String, mono = false
    var commit: (String) -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool
    var body: some View {
        TextField("", text: $draft, prompt: Text(placeholder).foregroundStyle(.tertiary)).textFieldStyle(.plain).font(mono ? .system(size: 11.5, design: .monospaced) : .system(size: 12))
            .focused($focused).padding(.horizontal, 6).padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(focused ? 0.09 : 0.05)))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(focused ? Palette.human : .clear, lineWidth: 1))
            .onAppear { draft = text }.onChange(of: text) { draft = text }
            .onSubmit(finish).onExitCommand { draft = text; focused = false }
            .onChange(of: focused) { if !focused { finish() } }
    }
    private func finish() { let t = draft.trimmingCharacters(in: .whitespacesAndNewlines); if t != text { commit(t); draft = text } }
}

struct ProjectInspector: View {
    @Bindable var store: Store
    @State private var sliding: (id: String, value: Double, base: Document)?
    var body: some View {
        let b = store.compiled.building, m = Metrics(store.compiled)
        VStack(alignment: .leading, spacing: 3) {
            CommitField(text: b.title, placeholder: L("Project", "プロジェクト")) { store.edit("project \(Expr.quote($0))", L("Rename project", "プロジェクト名を変更")) }.font(.headline)
            Picker(L("Checks", "検査"), selection: Binding(get: { b.rules }, set: { store.edit("project rules=\($0)", L("Change checks", "検査ルールを変更")) })) {
                Text(L("General practice", "一般")).tag("general"); Text(L("+ Japanese building code (simplified)", "＋ 建築基準法（簡易）")).tag("jp")
            }.controlSize(.small).padding(.top, 4)
        }
        VStack(alignment: .leading, spacing: 7) {
            SectionTitle(L("Areas", "面積"))
            stat(L("Total floor area", "延べ面積"), m.floorArea, "m²")
            ForEach(m.storeys, id: \.level.id) { s in stat("  " + s.level.name, s.floorArea, "m²") }
            stat(L("Building area", "建築面積"), m.buildingArea, "m²")
            if m.siteArea > 0 {
                stat(L("Site", "敷地面積"), m.siteArea, "m²")
                ratio(L("Coverage", "建蔽率"), m.coverage, b.site?.coverage); ratio(L("Floor area ratio", "容積率"), m.floorAreaRatio, b.site?.far)
            }
        }
        if !b.parameters.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                SectionTitle(L("Parameters", "寸法パラメータ"))
                ForEach(b.parameters) { p in parameter(p) }
            }
        } else {
            Text(L("Tip: `param ken = 1820` gives you a slider that reshapes everything written in terms of ken.", "ヒント: ソースに `param ken = 1820` と書くと、ken を使った寸法をまとめて変えられるスライダーになります。")).font(.caption).foregroundStyle(.secondary)
        }
    }
    private func stat(_ l: String, _ v: Double, _ u: String) -> some View {
        HStack { Text(l).foregroundStyle(.secondary); Spacer(); Text(String(format: "%.2f %@", v, u)).monospacedDigit() }.font(.system(size: 12))
    }
    private func ratio(_ l: String, _ v: Double, _ limit: Double?) -> some View {
        VStack(spacing: 3) {
            HStack { Text(l).foregroundStyle(.secondary); Spacer(); Text(String(format: "%.1f%%", v) + (limit.map { " / \(Expr.format($0))%" } ?? "")).monospacedDigit() }.font(.system(size: 12))
            if let limit { ProgressView(value: min(1, v / max(1, limit))).tint(v > limit ? Palette.removed : Palette.added).controlSize(.small) }
        }
    }
    @ViewBuilder private func parameter(_ p: Parameter) -> some View {
        let v = sliding?.id == p.id ? sliding!.value : p.value
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(p.id).font(.system(size: 12, weight: .semibold, design: .monospaced)); Text(p.label ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                CommitField(text: store.shown[p.id]?["value"]?.source ?? "", placeholder: "", mono: true) { store.edit("set \(p.id) value=\($0)", "\(p.id) = \($0)") }.frame(width: 76)
            }
            if p.isLiteral, let lo = p.min, let hi = p.max, hi > lo {
                Slider(value: Binding(get: { v }, set: { n in
                    let s = p.step ?? (hi - lo) / 100, x = min(hi, max(lo, lo + ((n - lo) / s).rounded() * s))
                    if sliding == nil { sliding = (p.id, x, store.shown) }
                    sliding!.value = x
                    store.preview("set \(p.id) value=\(Expr.num(x).source)", on: sliding!.base)
                }), in: lo...hi) { editing in
                    if !editing, let s = sliding { sliding = nil; store.edit("set \(s.id) value=\(Expr.num(s.value).source)", "\(s.id) = \(Expr.format(s.value))") }
                }.controlSize(.small).tint(Palette.human).accessibilityLabel(p.label ?? p.id)
            }
        }
    }
}

struct NoteRow: View {
    let store: Store, note: Note
    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "text.bubble.fill").font(.system(size: 11)).foregroundStyle(Palette.changed).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                if !note.author.isEmpty { Text(note.author).font(.system(size: 11, weight: .semibold)) }
                Text(note.text).font(.system(size: 12)).textSelection(.enabled)
            }
            Spacer(minLength: 0)
            Button(note.resolved ? L("Reopen", "再開") : L("Resolve", "解決")) { store.edit("set \(note.id) status=\(note.resolved ? "open" : "resolved")", L("Resolve note", "コメントを解決")) }.controlSize(.mini)
        }.padding(8).background(RoundedRectangle(cornerRadius: 7).fill(Palette.changed.opacity(0.10)))
    }
}
struct ProblemRow: View {
    let store: Store, d: Diagnostic
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: d.severity.symbol).foregroundStyle(d.severity.color).font(.system(size: 11))
            Text(isJapanese ? d.ja : d.message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Text(d.elements.joined(separator: " ")).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 4)
            if let f = d.fix { Button(L("Fix", "修正")) { store.fix(d) }.controlSize(.small).help(f.title + "\n" + f.script) }
            Text(d.code).font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
        }.contentShape(Rectangle()).onTapGesture { store.reveal(d) }
    }
}
