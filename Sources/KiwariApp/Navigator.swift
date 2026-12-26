import SwiftUI
import KiwariCore

struct Navigator: View {
    @Bindable var store: Store
    @State private var filter = ""
    @State private var closed: Set<String> = []
    var body: some View {
        let b = store.compiled.building, doc = store.shown
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11))
                TextField(L("Filter", "絞り込み"), text: $filter).textFieldStyle(.plain).font(.system(size: 12))
            }.padding(8)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(b.levels.reversed()) { l in
                        let mine = doc.elements.filter { b.levelOf[$0.id] == l.id && $0.kind != .level && matches($0) }
                        header(l)
                        if !closed.contains(l.id) || !filter.isEmpty { groups(mine, l.id) }
                    }
                    let rest = doc.elements.filter { $0.kind != .level && b.levelOf[$0.id] == nil && matches($0) }
                    if !rest.isEmpty {
                        SectionTitle(L("Project", "プロジェクト")).padding(.horizontal, 10).padding(.top, 10)
                        groups(rest, "")
                    }
                }.padding(.vertical, 6)
            }
            Divider()
            Button { addLevel() } label: { Label(L("Add Level", "階を追加"), systemImage: "plus").font(.system(size: 11.5)) }.buttonStyle(.plain).foregroundStyle(.secondary).padding(8).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func matches(_ e: Element) -> Bool {
        filter.isEmpty || [e.id, e.label ?? "", e.kind.rawValue, e.kind.title, e["type"]?.source ?? "", e["use"]?.source ?? ""].contains { $0.localizedCaseInsensitiveContains(filter) }
    }
    private func addLevel() {
        let b = store.compiled.building, id = store.shown.freshID(.level), top = b.levels.last
        let z = top.map { "\($0.id).elevation+\($0.id).height" } ?? "0"
        if store.edit("level \(id) \"\(b.levels.count + 1)F\" elevation=\(z)", L("Add level", "階を追加")) != nil { store.level = id }
    }
    private func header(_ l: Level) -> some View {
        HStack(spacing: 6) {
            Button { closed.formSymmetricDifference([l.id]) } label: { Image(systemName: closed.contains(l.id) ? "chevron.right" : "chevron.down").font(.system(size: 9, weight: .bold)).frame(width: 14) }.buttonStyle(.plain).foregroundStyle(.secondary)
            Text(l.name).font(.system(size: 12.5, weight: .semibold))
            Text(L("FL +", "FL+") + Int(l.elevation).formatted()).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary)
            Spacer()
            if store.level == l.id { Circle().fill(Palette.human).frame(width: 6, height: 6) }
        }
        .padding(.horizontal, 8).padding(.vertical, 5).contentShape(Rectangle())
        .background(store.selection == [l.id] ? Palette.human.opacity(0.18) : .clear)
        .onTapGesture { store.level = l.id; store.selection = [l.id] }
    }
    /// Lazy stacks need ids that are unique across storeys.
    private struct Group: Identifiable { var level: String, kind: Kind; var id: String { level + "/" + kind.rawValue } }
    @ViewBuilder private func groups(_ all: [Element], _ level: String) -> some View {
        ForEach(Kind.allCases.filter { k in all.contains { $0.kind == k } }.map { Group(level: level, kind: $0) }) { g in
            let k = g.kind, list = all.filter { $0.kind == k }, key = level + k.rawValue, open = !filter.isEmpty || closed.contains("+" + key) || (k == .room)
            HStack(spacing: 6) {
                Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary).frame(width: 10)
                Image(systemName: k.symbol).font(.system(size: 10.5)).foregroundStyle(.secondary).frame(width: 16)
                Text(k.title).font(.system(size: 12)); Spacer(); Text("\(list.count)").font(.system(size: 10).monospacedDigit()).foregroundStyle(.tertiary)
            }.padding(.leading, 18).padding(.trailing, 10).padding(.vertical, 3).contentShape(Rectangle()).onTapGesture { closed.formSymmetricDifference(["+" + key]) }
            if open { ForEach(list) { row($0) } }
        }
    }
    private func row(_ e: Element) -> some View {
        let on = store.selection.contains(e.id)
        return HStack(spacing: 6) {
            Text(e.id).font(.system(size: 11, design: .monospaced)).foregroundStyle(on ? .primary : .secondary)
            Text(e.label ?? e["type"]?.source ?? e["value"]?.source ?? "").font(.system(size: 11.5)).lineLimit(1).foregroundStyle(e.label == nil ? .tertiary : .primary)
            Spacer(minLength: 0)
        }
        .padding(.leading, 52).padding(.trailing, 8).padding(.vertical, 2.5)
        .background(on ? Palette.human.opacity(0.22) : store.hover == e.id ? Color.primary.opacity(0.06) : .clear).contentShape(Rectangle())
        .onHover { store.hover = $0 ? e.id : (store.hover == e.id ? nil : store.hover) }
        .onTapGesture {
            if NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty { store.selection = [e.id]; store.focus([e.id]) } else { store.selection.formSymmetricDifference([e.id]) }
        }
    }
}
