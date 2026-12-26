import SwiftUI
import KiwariCore
import KiwariMCP
import KiwariRender

/// ⌘K: commands, elements, edit scripts and requests to the agent, all in one field.
struct CommandPalette: View {
    @Bindable var store: Store
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool
    struct Entry: Identifiable { var id: String { title + detail }; var symbol: String, title: String, detail = "", color = Color.secondary, run: () -> Void }

    var body: some View {
        let list = entries
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "command").foregroundStyle(.secondary)
                TextField(L("Command, element, or script such as  move W1 by=(910,0)", "コマンド、要素名、または move W1 by=(910,0) のようなスクリプト"), text: $query).textFieldStyle(.plain).font(.system(size: 16)).focused($focused)
                    .onSubmit { run(list) }.onChange(of: query) { index = 0 }
                    .onKeyPress(.downArrow) { index = min(list.count - 1, index + 1); return .handled }.onKeyPress(.upArrow) { index = max(0, index - 1); return .handled }
                    .onExitCommand { store.showPalette = false }
            }.padding(14)
            Divider()
            ScrollViewReader { p in
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(Array(list.enumerated()), id: \.offset) { i, e in
                            HStack(spacing: 10) {
                                Image(systemName: e.symbol).foregroundStyle(e.color).frame(width: 20); Text(e.title).lineLimit(1); Spacer(); Text(e.detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                            }.font(.system(size: 13)).padding(.horizontal, 12).padding(.vertical, 7).background(RoundedRectangle(cornerRadius: 7).fill(i == index ? Palette.human.opacity(0.22) : .clear)).contentShape(Rectangle()).id(i)
                                .onTapGesture { index = i; run(list) }
                        }
                    }.padding(6)
                }.frame(maxHeight: 340).onChange(of: index) { p.scrollTo(index) }
            }
        }
        .frame(width: 620).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13)).overlay(RoundedRectangle(cornerRadius: 13).stroke(Color.primary.opacity(0.12))).shadow(color: .black.opacity(0.35), radius: 30, y: 12)
        .onAppear { focused = true }
    }
    private func run(_ l: [Entry]) { guard l.indices.contains(index) else { return }; store.showPalette = false; l[index].run() }

    private var entries: [Entry] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var out: [Entry] = []
        if let w = q.split(separator: " ").first, q.contains(" "), let r = try? Workspace.evaluate(q, on: store.shown), r.document != store.shown {
            let n = Change.between(store.shown, r.document).count
            out.append(Entry(symbol: "terminal", title: L("Run  \(q)", "実行  \(q)"), detail: L("\(n) change(s)", "\(n) 件の変更"), color: Palette.human) { store.edit(q, String(w) + "…") })
        }
        out += commands.filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) || $0.detail.localizedCaseInsensitiveContains(q) }
        if !q.isEmpty {
            out += store.shown.elements.filter { $0.id.localizedCaseInsensitiveContains(q) || ($0.label ?? "").localizedCaseInsensitiveContains(q) }.prefix(30).map { e in
                Entry(symbol: e.kind.symbol, title: e.label.map { "\(e.id)  \($0)" } ?? e.id, detail: e.kind.title) { store.selection = [e.id]; store.focus([e.id]) }
            }
            out.append(Entry(symbol: "sparkles", title: L("Ask the agent: \(q)", "エージェントに頼む: \(q)"), color: Palette.agent) { store.sendToAgent(q) })
        }
        return out
    }
    private var commands: [Entry] {
        var c = Tool.allCases.map { t in Entry(symbol: t.symbol, title: t.title, detail: t.key.uppercased()) { store.tool = t } }
        c += [
            Entry(symbol: "wand.and.stars", title: L("Fix all problems", "問題をまとめて修正")) { store.fixAll() },
            Entry(symbol: "camera", title: L("Take a photo", "写真のように描画"), detail: "⇧⌘P") { if store.layout == .plan { store.layout = .split }; Task { try? await Task.sleep(for: .milliseconds(300)); store.takePhoto() } },
            Entry(symbol: "figure.walk", title: L("Walk through", "歩いてみる"), detail: "⌘4") { store.startWalk() },
            Entry(symbol: "scissors", title: L("Section", "断面")) { store.cut = store.cut == .section ? .none : .section; if store.layout == .plan { store.layout = .scene } },
            Entry(symbol: "square.3.layers.3d.down.right", title: L("Open up this storey", "この階を切り開く")) { store.cut = store.cut == .level ? .none : .level; if store.layout == .plan { store.layout = .scene } },
            Entry(symbol: "link", title: L("Connect an agent", "エージェントを接続")) { store.showConnect = true },
        ]
        c += Camera.View.allCases.map { v in Entry(symbol: "video", title: L("View from \(v.rawValue)", "視点: \(Self.views[v] ?? v.rawValue)")) { if store.layout == .plan { store.layout = .split }; SceneView.current?.look(v) } }
        c += store.compiled.rooms.map { r in Entry(symbol: "figure.stand", title: L("Stand in \(r.room.name)", "\(r.room.name) の中に立つ"), detail: r.id) { store.startWalk(in: r.id) } }
        c += Studio.formats.filter { $0 != "kiwari" }.map { f in Entry(symbol: "square.and.arrow.up", title: L("Export \(f.uppercased())", "\(f.uppercased()) を書き出す")) { store.export(f) } }
        return c
    }
    static let views: [Camera.View: String] = [.southeast: "南東", .southwest: "南西", .northeast: "北東", .northwest: "北西", .top: "真上", .south: "南立面", .north: "北立面", .east: "東立面", .west: "西立面"]
}
