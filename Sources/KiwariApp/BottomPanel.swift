import SwiftUI
import KiwariCore

struct BottomPanel: View {
    @Bindable var store: Store
    @State private var table = "rooms"
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                let n = store.diagnostics.filter { $0.severity != .info }.count
                tab(.problems, L("Problems", "問題") + (n > 0 ? "  \(n)" : "")); tab(.source, L("Source", "ソース")); tab(.schedules, L("Schedules", "集計表"))
                Spacer()
                if store.bottom == .problems, store.diagnostics.contains(where: { $0.fix != nil }) { Button(L("Fix All", "まとめて修正")) { store.fixAll() }.controlSize(.small) }
                BarButton(symbol: "chevron.down", help: L("Hide panel", "パネルを隠す")) { store.showBottom = false }
            }.padding(.horizontal, 8).padding(.vertical, 4)
            Divider()
            switch store.bottom {
            case .problems: problems
            case .source: SourceEditor(store: store)
            case .schedules: schedules
            }
        }
    }
    private func tab(_ t: BottomTab, _ s: String) -> some View {
        Button { store.bottom = t } label: {
            Text(s).font(.system(size: 12, weight: store.bottom == t ? .semibold : .regular)).padding(.horizontal, 10).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(store.bottom == t ? Color.primary.opacity(0.09) : .clear)).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private var problems: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if store.diagnostics.isEmpty { Label(L("No problems found", "問題は見つかりませんでした"), systemImage: "checkmark.circle").foregroundStyle(.secondary).font(.system(size: 12)).padding(14) }
                ForEach(store.diagnostics) { d in ProblemRow(store: store, d: d).padding(.horizontal, 12).padding(.vertical, 5); Divider().opacity(0.5) }
            }
        }
    }
    private var schedules: some View {
        let all = Schedule.all(store.compiled), s = all.first { $0.id == table } ?? all.first
        return VStack(spacing: 0) {
            Picker("", selection: $table) { ForEach(all) { Text(isJapanese ? $0.ja : $0.title).tag($0.id) } }.pickerStyle(.segmented).labelsHidden().controlSize(.small).padding(8).frame(maxWidth: 520)
            if let s {
                ScrollView([.horizontal, .vertical]) {
                    Grid(alignment: .leading, horizontalSpacing: 22, verticalSpacing: 6) {
                        GridRow { ForEach(Array(s.columns.enumerated()), id: \.offset) { Text($1).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary) } }
                        ForEach(Array(s.rows.enumerated()), id: \.offset) { _, r in
                            GridRow { ForEach(Array(r.enumerated()), id: \.offset) { Text($1).font(.system(size: 12).monospacedDigit()) } }.contentShape(Rectangle())
                                .onTapGesture { if let id = r.first, store.shown[id] != nil { store.selection = [id]; store.focus([id]) } }
                        }
                    }.padding(.horizontal, 14).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// Every revision as a tick: blue for people, vermilion for agents. Click to travel.
struct Timeline: View {
    @Bindable var store: Store
    @State private var hovered: Int?
    var body: some View {
        let w = store.workspace
        HStack(spacing: 8) {
            ScrollViewReader { p in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 2) {
                        ForEach(Array(w.history.enumerated()), id: \.offset) { i, r in
                            Capsule().fill(r.author.isAgent ? Palette.agent : Palette.human).opacity(i > w.cursor ? 0.25 : i == w.cursor ? 1 : 0.6)
                                .frame(width: i == w.cursor ? 14 : 7, height: hovered == i ? 14 : 9).frame(height: 18).contentShape(Rectangle())
                                .onHover { hovered = $0 ? i : nil }.onTapGesture { store.jump(i) }.id(i).help("\(r.author.name): \(r.message)")
                                .accessibilityElement().accessibilityLabel("\(r.author.name): \(r.message)").accessibilityAddTraits(.isButton)
                        }
                    }
                }.frame(maxWidth: 260).onChange(of: w.cursor) { p.scrollTo(w.cursor) }
            }
            let r = w.history[hovered.flatMap { $0 < w.history.count ? $0 : nil } ?? w.cursor]
            Text("\(r.author.name): \(r.message)").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}
