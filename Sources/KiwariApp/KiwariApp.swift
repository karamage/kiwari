import SwiftUI
import KiwariCore
import KiwariMCP
import KiwariRender

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static let store = Store((try? Document(source: Templates.starter)) ?? Document())
    @MainActor static var welcome = true
    private var signals: [any DispatchSourceSignal] = []
    /// Opens the main window. SwiftUI skips it when the app was started by opening a file.
    @MainActor static var openMain: (() -> Void)?
    func applicationWillFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = false
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
        // `KiwariApp house.kiwari` from a terminal.
        if let p = CommandLine.arguments.dropFirst().first(where: { !$0.hasPrefix("-") && $0.hasSuffix(".kiwari") }) { Self.welcome = false; Self.store.open(URL(fileURLWithPath: p)) }
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        Store.setAsideRecovery()
        let s = Self.store
        if !CommandLine.arguments.contains("--background") { NSApp.activate() }
        // `kill` and Ctrl-C quit like the menu does, so a running agent is stopped too.
        for n in [SIGTERM, SIGINT] {
            signal(n, SIG_IGN)
            let x = DispatchSource.makeSignalSource(signal: n, queue: .main)
            x.setEventHandler { MainActor.assumeIsolated { s.agent.stop() }; exit(0) }
            x.resume(); signals.append(x)
        }
        Task { @MainActor in if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) { Self.openMain?() } }
        if !LiveLink.listen(host: AppHost(s), onChange: { n in Task { @MainActor in s.connectedAgents = n } }) {
            s.say(L("Another Kiwari window already serves agents", "別の Kiwari がエージェントの接続先になっています"), error: true)
        }
        // `--ask "…"` hands a first request to the agent, for demos and end-to-end checks.
        if let i = CommandLine.arguments.firstIndex(of: "--ask"), i + 1 < CommandLine.arguments.count { s.sendToAgent(CommandLine.arguments[i + 1]) }
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in Task { @MainActor in s.checkDisk(); s.keepRecoveryCopy() } }
    }
    func application(_ app: NSApplication, open urls: [URL]) {
        guard let u = urls.first(where: { $0.pathExtension == "kiwari" }), Self.store.confirmDiscard() else { return }
        Self.welcome = false; Self.store.open(u)
    }
    func applicationWillTerminate(_ n: Notification) { Self.store.agent.stop() }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply {
        if Self.store.confirmDiscard() { Self.store.discardRecoveryCopy(); return .terminateNow }
        // Cancelled from the close button: the window is already gone, so bring it back.
        Task { @MainActor in if !NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) { Self.openMain?() } }
        return .terminateCancel
    }
}

@main struct KiwariApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        Window("Kiwari", id: "main") { MainWindow(store: AppDelegate.store).frame(minWidth: 1000, minHeight: 640) }
            .windowStyle(.hiddenTitleBar).defaultSize(width: 1480, height: 920)
            .commands { Menus(store: AppDelegate.store) }
    }
}

struct Menus: Commands {
    @Bindable var store: Store
    @Environment(\.openWindow) private var openWindow
    /// Text fields keep their own undo.
    private func undo(_ redo: Bool) {
        if let t = NSApp.keyWindow?.firstResponder as? NSTextView, t.isFieldEditor { redo ? t.undoManager?.redo() : t.undoManager?.undo() } else { redo ? store.redo() : store.undo() }
    }
    var body: some Commands {
        let _ = AppDelegate.openMain = { openWindow(id: "main") }
        CommandGroup(replacing: .newItem) {
            Button(L("New", "新規")) { store.newDocument(Templates.empty) }.keyboardShortcut("n")
            Menu(L("New from Example", "サンプルから新規")) {
                Button("Tiny House") { store.newDocument(Templates.starter) }
                ForEach(Examples.all, id: \.self) { u in Button(Examples.title(u)) { if let s = try? String(contentsOf: u, encoding: .utf8) { store.newDocument(s) } } }
            }
            Button(L("Open…", "開く…")) { store.openPanel() }.keyboardShortcut("o")
        }
        CommandGroup(replacing: .saveItem) {
            Button(L("Save", "保存")) { store.save() }.keyboardShortcut("s")
            Button(L("Save As…", "別名で保存…")) { store.save(as: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
            Menu(L("Export", "書き出し")) { ForEach(Studio.formats.filter { $0 != "kiwari" }, id: \.self) { f in Button(f.uppercased()) { store.export(f) } } }
        }
        CommandGroup(replacing: .undoRedo) {
            Button(L("Undo", "取り消す")) { undo(false) }.keyboardShortcut("z")
            Button(L("Redo", "やり直す")) { undo(true) }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(before: .sidebar) {
            Button(L("Command Palette", "コマンドパレット")) { store.showPalette.toggle() }.keyboardShortcut("k")
            Divider()
            Button(L("Plan", "平面")) { store.layout = .plan }.keyboardShortcut("1")
            Button(L("Plan and 3D", "平面と 3D")) { store.layout = .split }.keyboardShortcut("2")
            Button("3D") { store.layout = .scene }.keyboardShortcut("3")
            Button(store.walk == nil ? L("Walk Through", "歩いてみる") : L("Back to Drafting", "図面に戻る")) { store.walk == nil ? store.startWalk() : store.endWalk() }.keyboardShortcut("4")
            Divider()
            Button(L("Navigator", "ナビゲータ")) { store.showNavigator.toggle() }.keyboardShortcut("0")
            Button(L("Bottom Panel", "下部パネル")) { store.showBottom.toggle() }.keyboardShortcut("j")
            Button(L("Side Panel", "右パネル")) { store.showSide.toggle() }.keyboardShortcut("0", modifiers: [.command, .option])
            Button(L("Edit Source", "ソースを編集")) { store.showBottom = true; store.bottom = .source }.keyboardShortcut("e")
            Divider()
            Button(L("Take a Photo", "写真のように描画")) { store.takePhoto() }.keyboardShortcut("p", modifiers: [.command, .shift])
            Divider()
        }
    }
}

enum Examples {
    static let all: [URL] = {
        let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        for d in [Bundle.main.resourceURL?.appendingPathComponent("Examples"), here].compactMap({ $0 }) {
            if let l = try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil).filter({ $0.pathExtension == "kiwari" }), !l.isEmpty { return l.sorted { $0.path < $1.path } }
        }
        return []
    }()
    static func title(_ u: URL) -> String { (try? Document(source: String(contentsOf: u, encoding: .utf8)))?.title ?? u.deletingPathExtension().lastPathComponent }
}

struct MainWindow: View {
    @Bindable var store: Store
    @Environment(\.colorScheme) private var scheme
    @State private var welcome = AppDelegate.welcome
    @State private var sun = false
    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()
            HStack(spacing: 0) {
                if store.showNavigator, store.walk == nil { Navigator(store: store).frame(width: 212).background(Palette.panel(scheme)); Divider() }
                VSplitView {
                    canvases.frame(minHeight: 260).layoutPriority(1)
                    if store.showBottom, store.walk == nil { BottomPanel(store: store).frame(minHeight: 110, idealHeight: 190, maxHeight: 520).background(Palette.panel(scheme)) }
                }
                if store.showSide { Divider(); side.frame(width: 312).background(Palette.panel(scheme)) }
            }
            Divider()
            statusBar
        }
        .background(Palette.bar(scheme)).ignoresSafeArea(edges: .top)
        .overlay(alignment: .top) { if store.showPalette { ZStack(alignment: .top) { Color.black.opacity(0.18).onTapGesture { store.showPalette = false }; CommandPalette(store: store).padding(.top, 110) } } }
        .overlay(alignment: .bottom) { toast }
        .overlay { if welcome { Welcome(store: store) { welcome = false } } }
        .sheet(isPresented: $store.showConnect) { ConnectSheet(store: store) }
        .sheet(isPresented: Binding(get: { store.noteTarget != nil }, set: { if !$0 { store.noteTarget = nil } })) { NoteSheet(store: store) }
        .sheet(isPresented: Binding(get: { store.photo != nil }, set: { if !$0 { store.photo?.task?.cancel(); store.photo = nil } })) { if let p = store.photo { PhotoSheet(store: store, job: p) } }
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first(where: { $0.pathExtension == "kiwari" }), store.confirmDiscard() else { return false }
            welcome = false; store.open(u); return true
        }
        .onChange(of: store.fileURL) { welcome = false }
        .tint(Palette.human)
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            Color.clear.frame(width: 72, height: 1)
            Text(store.title + (store.isDirty ? " •" : "")).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            BarButton(symbol: "arrow.uturn.backward", help: L("Undo ⌘Z", "取り消す ⌘Z")) { store.undo() }.disabled(!store.canUndo)
            BarButton(symbol: "arrow.uturn.forward", help: L("Redo ⇧⌘Z", "やり直す ⇧⌘Z")) { store.redo() }.disabled(!store.canRedo)
            Spacer()
            Button { store.showPalette = true } label: {
                HStack(spacing: 7) { Image(systemName: "magnifyingglass"); Text(L("Search, run, ask", "検索・実行・依頼")); Text("⌘K").foregroundStyle(.tertiary) }.font(.system(size: 12)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 5).background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.06))).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Spacer()
            Button { store.walk == nil ? store.startWalk() : store.endWalk() } label: {
                Label(store.walk == nil ? L("Walk", "歩く") : L("Drafting", "図面へ"), systemImage: store.walk == nil ? "figure.walk" : "pencil.and.ruler").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 11).padding(.vertical, 5).background(RoundedRectangle(cornerRadius: 7).fill(Palette.agent)).contentShape(Rectangle())
            }.buttonStyle(.plain).help(L("Walk through the building ⌘4", "建物の中を歩いてみる ⌘4"))
            Picker("", selection: $store.layout) { Text(L("Plan", "平面")).tag(CanvasLayout.plan); Text(L("Both", "両方")).tag(CanvasLayout.split); Text("3D").tag(CanvasLayout.scene) }.pickerStyle(.segmented).labelsHidden().frame(width: 150).disabled(store.walk != nil)
            Menu { ForEach(Studio.formats.filter { $0 != "kiwari" }, id: \.self) { f in Button(f.uppercased() + (Self.formats[f].map { " — " + $0 } ?? "")) { store.export(f) } } } label: { Image(systemName: "square.and.arrow.up") }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 30).help(L("Export", "書き出し"))
            BarButton(symbol: "sidebar.left", help: L("Navigator", "ナビゲータ"), active: false) { store.showNavigator.toggle() }
            BarButton(symbol: "rectangle.bottomthird.inset.filled", help: L("Bottom panel ⌘J", "下部パネル ⌘J")) { store.showBottom.toggle() }
            BarButton(symbol: "sidebar.right", help: L("Side panel", "右パネル")) { store.showSide.toggle() }
        }.padding(.horizontal, 10).frame(height: 44)
    }
    private static let formats = ["ifc": L("BIM exchange", "BIM 連携"), "glb": L("3D for the web", "Web 用 3D"), "usdz": L("AR on iPhone", "iPhone の AR"), "dxf": L("CAD plans", "CAD 平面図"), "svg": L("vector plans", "ベクター平面図"), "pdf": L("A3 drawing set", "A3 図面一式"), "csv": L("schedules", "集計表"), "png": L("rendering", "パース")]

    @ViewBuilder private var canvases: some View {
        VStack(spacing: 0) {
            if let p = store.proposal { reviewBar(p) }
            HStack(spacing: 0) {
                if store.layout != .scene, store.walk == nil {
                    PlanCanvas(store: store).clipped()
                        .overlay(alignment: .topLeading) { toolbox.padding(10) }
                        .overlay(alignment: .topTrailing) { levelPicker.padding(10) }
                        .overlay(alignment: .bottomLeading) { toolOptions.padding(10) }
                }
                if store.layout == .split, store.walk == nil { Divider() }
                if store.layout != .plan || store.walk != nil {
                    SceneCanvas(store: store).clipped()
                        .overlay(alignment: .topTrailing) { if store.walk == nil { sceneBar.padding(10) } }
                        .overlay(alignment: .bottomTrailing) { if store.walk == nil { sectionSlider.padding(10) } }
                        .overlay { if let w = store.walk { WalkOverlay(store: store, walk: w) } }
                }
            }
        }
    }
    private func reviewBar(_ p: Proposal) -> some View {
        HStack(spacing: 9) {
            Pill(text: p.id, color: .white); Text(p.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
            Text(store.comparing ? L("showing before", "変更前を表示中") : L("showing the proposal", "提案を表示中")).font(.system(size: 11.5)).opacity(0.85)
            Spacer()
            Button(store.comparing ? L("Show After", "変更後を見る") : L("Show Before", "変更前を見る")) { store.comparing.toggle() }
            Button(L("Reject", "却下")) { store.reject(p.id) }
            Button(L("Accept All", "すべて承認")) { store.accept(p.id) }.disabled(p.changes.isEmpty)
        }.controlSize(.small).foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 6).background(Palette.agent)
    }
    private func floating<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        c().padding(4).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9)).overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.09)))
    }
    private var toolbox: some View {
        floating { VStack(spacing: 2) { ForEach(Tool.allCases, id: \.self) { t in BarButton(symbol: t.symbol, help: "\(t.title)  \(t.key.uppercased())", active: store.tool == t) { store.tool = t } } } }
    }
    private var levelPicker: some View {
        floating {
            HStack(spacing: 2) {
                ForEach(store.levels) { l in
                    Button { store.level = l.id } label: { Text(l.name).font(.system(size: 12, weight: .medium)).padding(.horizontal, 9).padding(.vertical, 4).foregroundStyle(store.level == l.id ? Color.white : .primary).background(RoundedRectangle(cornerRadius: 6).fill(store.level == l.id ? Palette.human : .clear)).contentShape(Rectangle()) }.buttonStyle(.plain)
                }
                Menu { Toggle(L("Dimensions", "寸法"), isOn: $store.showDimensions); Toggle(L("Furniture", "家具"), isOn: $store.showFurniture); Toggle("ID", isOn: $store.showIDs) } label: { Image(systemName: "eye") }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 26).help(L("Show", "表示"))
            }
        }
    }
    @ViewBuilder private var toolOptions: some View {
        if store.tool == .wall {
            floating { Picker("", selection: $store.wallType) { Text(L("Interior", "内壁")).tag("interior"); Text(L("Exterior", "外壁")).tag("exterior"); Text(L("Glass", "ガラス")).tag("glass"); Text(L("Low", "腰壁")).tag("low"); Text(L("Separator", "区切り線")).tag("virtual") }.pickerStyle(.segmented).labelsHidden().controlSize(.small) }
        } else if store.tool == .item {
            floating { Picker("", selection: $store.itemType) { ForEach(Schema.itemTypes, id: \.self) { Text($0).tag($0) } }.labelsHidden().controlSize(.small).frame(width: 150) }
        }
    }
    private var sceneBar: some View {
        floating {
            HStack(spacing: 2) {
                BarButton(symbol: "scissors", help: L("Section", "断面"), active: store.cut == .section) { store.cut = store.cut == .section ? .none : .section }
                BarButton(symbol: "square.3.layers.3d.down.right", help: L("Open up this storey", "この階を切り開く"), active: store.cut == .level) { store.cut = store.cut == .level ? .none : .level }
                BarButton(symbol: "house", help: L("Roof", "屋根"), active: store.showRoof) { store.showRoof.toggle() }
                BarButton(symbol: "sun.max", help: L("Sun", "日射"), active: sun) { sun.toggle() }.popover(isPresented: $sun) { SunPanel(store: store) }
                Menu {
                    Picker(L("Style", "表現"), selection: $store.mode) { Text(L("Materials", "素材")).tag(RenderStyle.Mode.shaded); Text(L("White model", "白模型")).tag(RenderStyle.Mode.clay); Text(L("X-ray", "透過")).tag(RenderStyle.Mode.xray) }.pickerStyle(.inline)
                    Divider(); ForEach(Camera.View.allCases, id: \.self) { v in Button(L(v.rawValue.capitalized, CommandPalette.views[v] ?? "")) { SceneView.current?.look(v) } }
                    Divider(); Menu(L("Stand in", "部屋に立つ")) { ForEach(store.compiled.rooms) { r in Button(r.room.name) { store.startWalk(in: r.id) } } }
                } label: { Image(systemName: "cube") }.menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 28).help(L("Style and views", "表現と視点"))
                BarButton(symbol: "camera.fill", help: L("Take a photo ⇧⌘P", "写真のように描画 ⇧⌘P")) { store.takePhoto() }
            }
        }
    }
    @ViewBuilder private var sectionSlider: some View {
        if store.cut == .section { floating { Slider(value: $store.sectionAt, in: 0.02...0.98).frame(width: 220).controlSize(.small).padding(.horizontal, 6).accessibilityLabel(L("Section position", "断面の位置")) } }
    }
    private var side: some View {
        VStack(spacing: 0) {
            Picker("", selection: $store.side) {
                Text(L("Agent", "エージェント") + (store.activeProposals.isEmpty ? "" : " (\(store.activeProposals.count))")).tag(SideTab.agent); Text(L("Inspector", "インスペクタ")).tag(SideTab.inspector)
            }.pickerStyle(.segmented).labelsHidden().padding(8)
            Divider()
            if store.side == .agent { AgentPanel(store: store) } else { Inspector(store: store) }
        }
    }
    private var statusBar: some View {
        HStack(spacing: 14) {
            Timeline(store: store)
            Spacer()
            Text(store.walk == nil ? store.tool.hint : WalkHint.text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            let e = store.diagnostics.filter { $0.severity == .error }.count, w = store.diagnostics.filter { $0.severity == .warning }.count
            Button { store.showBottom = true; store.bottom = .problems } label: {
                HStack(spacing: 5) {
                    Image(systemName: e + w == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(e > 0 ? Palette.removed : w > 0 ? Palette.changed : Palette.added)
                    Text(e + w == 0 ? L("No problems", "問題なし") : L("\(e) errors, \(w) warnings", "エラー \(e)・警告 \(w)"))
                }
            }.buttonStyle(.plain)
            Button { store.showConnect = true } label: { HStack(spacing: 5) { Circle().fill(store.connectedAgents > 0 ? Palette.agent : Color.gray.opacity(0.5)).frame(width: 7, height: 7); Text(store.connectedAgents > 0 ? L("\(store.connectedAgents) agent(s)", "エージェント \(store.connectedAgents)") : L("Connect agent", "エージェント接続")) } }.buttonStyle(.plain)
        }.font(.system(size: 11)).padding(.horizontal, 12).frame(height: 26)
    }
    @ViewBuilder private var toast: some View {
        if let t = store.toast {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let a = t.author { Pill(text: a, color: Palette.agent) } else if t.isError { Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(Palette.removed) }
                Text(t.text).font(.system(size: 13)).lineLimit(6)
            }.padding(.horizontal, 16).padding(.vertical, 10).frame(maxWidth: 640).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11)).overlay(RoundedRectangle(cornerRadius: 11).stroke(Color.primary.opacity(0.1))).shadow(color: .black.opacity(0.25), radius: 14, y: 5).padding(.bottom, 44)
                .transition(.move(edge: .bottom).combined(with: .opacity)).onTapGesture { store.toast = nil }
        }
    }
}

struct SunPanel: View {
    @Bindable var store: Store
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Sun", "日射") + "  " + String(format: "%d:%02d", Int(store.sunHour), Int(store.sunHour.truncatingRemainder(dividingBy: 1) * 60))).font(.headline.monospacedDigit())
            Slider(value: $store.sunHour, in: 5...19) { Text(L("Time", "時刻")).frame(width: 44, alignment: .leading) }
            Slider(value: $store.sunMonth, in: 1...12, step: 1) { Text(L("\(Int(store.sunMonth))/21", "\(Int(store.sunMonth))月21日")).monospacedDigit().frame(width: 60, alignment: .leading) }
            HStack { ForEach([(6.0, L("Summer", "夏至")), (3, L("Equinox", "春分")), (12, L("Winter", "冬至"))], id: \.0) { m, n in Button(n) { store.sunMonth = m; store.sunHour = 12 } } }.controlSize(.small)
        }.padding(16).frame(width: 330)
    }
}

struct NoteSheet: View {
    let store: Store
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(store.noteTarget?.id.map { L("Note on \($0)", "\($0) へのコメント") } ?? L("Note", "コメント")).font(.headline)
            TextField(L("Visible to people and agents", "人とエージェントの両方に見えます"), text: $text, axis: .vertical).lineLimit(3...8).textFieldStyle(.roundedBorder).focused($focused)
            HStack { Spacer(); Button(L("Cancel", "キャンセル")) { store.noteTarget = nil }.keyboardShortcut(.cancelAction); Button(L("Add", "追加"), action: add).keyboardShortcut(.defaultAction).disabled(text.isEmpty) }
        }.padding(18).frame(width: 400).onAppear { focused = true }
    }
    private func add() {
        guard let t = store.noteTarget else { return }
        let pin = t.id.map { "about=\($0)" } ?? "level=\(store.level ?? "") at=\(Expr.point(t.at).source)"
        store.edit("note \(pin) author=\(Expr.quote(store.me.name)) text=\(Expr.quote(text))", L("Add note", "コメントを追加"))
        store.noteTarget = nil; if store.tool == .note { store.tool = .select }
    }
}

struct PhotoSheet: View {
    let store: Store, job: PhotoJob
    var body: some View {
        VStack(spacing: 14) {
            if let i = job.image { Image(nsImage: i).resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 8)) }
            else if let e = job.error { Text(e).foregroundStyle(Palette.removed).frame(height: 200) }
            else { VStack(spacing: 10) { ProgressView(value: job.progress).frame(width: 300); Text(L("Tracing light…", "光を計算しています…")).foregroundStyle(.secondary) }.frame(height: 240) }
            HStack {
                Spacer()
                Button(job.image == nil ? L("Cancel", "キャンセル") : L("Close", "閉じる")) { job.task?.cancel(); store.photo = nil }.keyboardShortcut(.cancelAction)
                if let d = job.data { Button(L("Save…", "保存…")) { let p = NSSavePanel(); p.allowedContentTypes = [.png]; p.nameFieldStringValue = store.title + ".png"; if p.runModal() == .OK, let u = p.url { do { try d.write(to: u) } catch { store.alert(L("Could not save", "保存できませんでした"), error.localizedDescription) } } }.keyboardShortcut(.defaultAction) }
            }
        }.padding(16).frame(width: 1000)
    }
}

struct Welcome: View {
    let store: Store, close: () -> Void
    var body: some View {
        ZStack {
            Color.black.opacity(0.35).onTapGesture(perform: close)
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Kiwari").font(.system(size: 34, weight: .bold)); Text(L("Buildings as source code, designed by people and agents together.", "建物をソースコードとして、人とエージェントが一緒に設計する。")).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    card("Tiny House", L("Single storey, one parameter", "平屋・パラメータ 1 つ"), "house") { store.newDocument(Templates.starter) }
                    ForEach(Examples.all.prefix(3), id: \.self) { u in card(Examples.title(u), L("Example", "サンプル"), "building.2") { if let s = try? String(contentsOf: u, encoding: .utf8) { store.newDocument(s) } } }
                }
                HStack(spacing: 10) {
                    Button(L("Empty Project", "空のプロジェクト")) { store.newDocument(Templates.empty); store.tool = .wall; close() }
                    Button(L("Open…", "開く…")) { store.openPanel() }
                    Spacer(); Button(L("Connect an Agent", "エージェントを接続")) { close(); store.showConnect = true }
                }.controlSize(.large)
                if FileManager.default.fileExists(atPath: Store.leftover.path) {
                    Button { store.restore(); close() } label: { Label(L("Restore unsaved work from last time", "前回の未保存の作業を復元"), systemImage: "clock.arrow.circlepath").foregroundStyle(Palette.agent) }.buttonStyle(.plain)
                }
                let recent = NSDocumentController.shared.recentDocumentURLs.prefix(4)
                if !recent.isEmpty { VStack(alignment: .leading, spacing: 5) { SectionTitle(L("Recent", "最近使ったファイル")); ForEach(Array(recent), id: \.self) { u in Button { store.open(u) } label: { Label(u.lastPathComponent, systemImage: "doc") }.buttonStyle(.plain) } } }
            }.padding(30).frame(width: 700).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)).shadow(radius: 40)
        }
    }
    private func card(_ t: String, _ d: String, _ s: String, _ f: @escaping () -> Void) -> some View {
        Button { f(); close() } label: {
            VStack(alignment: .leading, spacing: 8) { Image(systemName: s).font(.system(size: 22)).foregroundStyle(Palette.agent); Text(t).font(.system(size: 13.5, weight: .semibold)).lineLimit(1); Text(d).font(.caption).foregroundStyle(.secondary) }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(RoundedRectangle(cornerRadius: 11).fill(Color.primary.opacity(0.06))).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
