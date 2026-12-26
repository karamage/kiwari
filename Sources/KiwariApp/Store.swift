import AppKit
import SwiftUI
import simd
import KiwariCore
import KiwariMCP
import KiwariRender

enum Tool: String, CaseIterable {
    case select, wall, door, window, room, column, slab, item, note, measure
    var symbol: String {
        switch self {
        case .select: "cursorarrow"; case .wall: "line.diagonal"; case .door: "door.left.hand.open"; case .window: "window.vertical.closed"; case .room: "rectangle.inset.filled"
        case .column: "square.fill"; case .slab: "square.dashed"; case .item: "sofa"; case .note: "text.bubble"; case .measure: "ruler"
        }
    }
    var title: String {
        switch self {
        case .select: L("Select", "選択"); case .wall: L("Wall", "壁"); case .door: L("Door", "扉"); case .window: L("Window", "窓"); case .room: L("Room", "部屋")
        case .column: L("Column", "柱"); case .slab: L("Slab", "床"); case .item: L("Furniture", "家具"); case .note: L("Note", "コメント"); case .measure: L("Measure", "計測")
        }
    }
    var key: String {
        switch self { case .select: "v"; case .wall: "w"; case .door: "d"; case .window: "n"; case .room: "r"; case .column: "c"; case .slab: "s"; case .item: "f"; case .note: "t"; case .measure: "m" }
    }
    var hint: String {
        switch self {
        case .select: L("Click to select, drag to move. Scroll pans, pinch or ⌘-scroll zooms.", "クリックで選択、ドラッグで移動。スクロールで画面移動、ピンチか⌘スクロールで拡大縮小。")
        case .wall: L("Click corner after corner. Type a length and press Return. Esc ends.", "角を順にクリック。数字を打って Return で長さ指定。Esc で終了。")
        case .door, .window: L("Click on a wall.", "壁の上をクリック。")
        case .room: L("Click inside an enclosed space.", "壁で囲まれた場所をクリック。")
        case .column: L("Click to place.", "クリックで配置。")
        case .slab: L("Click the outline, Return closes it.", "輪郭を順にクリックし、Return で閉じます。")
        case .item: L("Click to place, R rotates. Snaps its back to walls.", "クリックで配置、R で回転。背面が壁に吸着します。")
        case .note: L("Click an element to leave a note for people and agents.", "要素をクリックしてコメントを残します。人にもエージェントにも届きます。")
        case .measure: L("Click two points.", "2点をクリック。")
        }
    }
}
enum CanvasLayout: String, CaseIterable { case plan, split, scene }
enum BottomTab: String, CaseIterable { case problems, source, schedules }
enum SideTab: String, CaseIterable { case agent, inspector }

struct Toast: Equatable { var text: String; var isError: Bool; var author: String? }

/// Everything the window shows. Views read it, and every change to the building goes
/// through `edit`, which runs the same scripts agents send.
@MainActor @Observable final class Store {
    // MARK: model
    private(set) var workspace: Workspace
    private(set) var compiled: Compiled
    private(set) var diagnostics: [Diagnostic] = []
    /// Bumped whenever the shown building changes.
    private(set) var version = 0
    /// Unsaved state while dragging.
    private var draft: Document?
    var fileURL: URL?
    private var savedDocument: Document
    private var fileStamp: Date?
    private var proposalUndo: [String: [Document]] = [:]

    // MARK: view state
    var selection: Set<String> = [] { didSet { if selection != oldValue, !selection.isEmpty, side == .agent, !agent.isRunning { side = .inspector } } }
    var level: String?
    var tool = Tool.select { didSet { toolVersion += 1 } }
    private(set) var toolVersion = 0
    var itemType = "sofa"
    var layout = CanvasLayout.split
    var bottom = BottomTab.problems
    var showBottom = true
    var showNavigator = true
    var showSide = true
    var side = SideTab.agent
    var showPalette = false
    var showConnect = false
    /// Id of the proposal on screen, nil for main.
    var reviewing: String? { didSet { if reviewing != oldValue { if reviewing == nil, openedForReview { cut = .none; openedForReview = false }; refresh() } } }
    private var openedForReview = false
    var mode = RenderStyle.Mode.shaded
    enum Cut: String, CaseIterable { case none, level, section }
    var cut = Cut.none
    /// Position of the vertical section through the building, 0…1.
    var sectionAt = 0.5
    var showRoof = true
    var showFurniture = true
    var showDimensions = true
    var showIDs = false
    /// Shows the model as it was before the proposal on screen.
    var comparing = false { didSet { if comparing != oldValue { refresh() } } }
    var wallType = "interior"
    /// Element pointed at in any list or canvas.
    var hover: String?
    var sunMonth = 5.0
    var sunHour = 10.0
    var toast: Toast?
    var noteTarget: (id: String?, at: Vec2)?
    /// Request for the canvases to frame something. The counter makes repeats distinct.
    private(set) var focus: (ids: [String], count: Int) = ([], 0)
    var photo: PhotoJob?
    /// Looking around inside the building instead of drafting.
    private(set) var walk: Walk?
    @ObservationIgnored private var panelBeforeWalk = true
    var connectedAgents = 0
    @ObservationIgnored var agent = AgentRunner()
    let me = Author(NSFullUserName().isEmpty ? L("You", "あなた") : NSFullUserName())

    init(_ d: Document = Document()) {
        workspace = Workspace(d); compiled = Compiled(d); savedDocument = d
        level = compiled.building.levels.first?.id
        refresh(force: true)
    }

    var document: Document { workspace.document }
    var shown: Document { compiled.document }
    var isDirty: Bool { document != savedDocument }
    var title: String { fileURL?.deletingPathExtension().lastPathComponent ?? document.title }
    var proposal: Proposal? { reviewing.flatMap { id in workspace.proposals.first { $0.id == id } } }
    var activeProposals: [Proposal] { workspace.proposals.filter { $0.status.isActive && !$0.changes.isEmpty } }
    var levels: [Level] { compiled.building.levels }

    // MARK: updating

    func refresh(force: Bool = false) {
        if let p = proposal, !p.status.isActive { reviewing = nil; return }
        if proposal == nil, comparing { comparing = false; return }
        let d = draft ?? (comparing ? proposal?.base : proposal?.document) ?? document
        guard force || d != compiled.document else { return }
        compiled = Compiled(d)
        version += 1
        if level == nil || compiled.building.level(level!) == nil { level = compiled.building.levels.first?.id }
        selection = selection.filter { d[$0] != nil }
        guard draft == nil else { return }
        let c = compiled, v = version
        Task.detached(priority: .userInitiated) {
            let r = Checker.check(c)
            await MainActor.run { if self.version == v { self.diagnostics = r } }
        }
    }

    /// Shows the result of a script without keeping it. Used while dragging.
    func preview(_ script: String, on base: Document) {
        guard let r = try? EditScript.apply(script, to: base) else { return }
        draft = r.document
        refresh()
    }
    func cancelPreview() { if draft != nil { draft = nil; refresh() } }

    @discardableResult
    func edit(_ script: String, _ message: String) -> [String]? {
        draft = nil
        do {
            let created: [String]
            if let id = reviewing, let i = workspace.proposals.firstIndex(where: { $0.id == id && $0.status.isActive }) {
                // While looking at a proposal, the person edits the proposal.
                let r = try Workspace.evaluate(script, on: workspace.proposals[i].document)
                proposalUndo[id, default: []].append(workspace.proposals[i].document)
                workspace.proposals[i].document = r.document
                created = r.created
            } else {
                created = try workspace.edit(script, by: me, message: message).created
                workspace.syncAll()
            }
            refresh()
            return created
        } catch {
            refresh()
            say(error.diagnostics.map { isJapanese ? $0.ja : $0.message }.joined(separator: "\n"), error: true)
            return nil
        }
    }
    /// `base` is what the text looked like when typing began. Changes that arrived since then are kept.
    func replaceSource(_ typed: Document, typedOver base: Document) {
        let d = shown == base ? typed : Merge(base: base, ours: shown, theirs: typed).document
        guard d != shown else { return }
        if let id = reviewing, let i = workspace.proposals.firstIndex(where: { $0.id == id && $0.status.isActive }) { workspace.proposals[i].document = d }
        else { workspace.commit(d, by: me, L("Edit source", "ソースを編集")); workspace.syncAll() }
        refresh()
    }
    var canUndo: Bool { reviewing.map { !(proposalUndo[$0] ?? []).isEmpty } ?? workspace.canUndo }
    var canRedo: Bool { reviewing == nil && workspace.canRedo }
    func undo() {
        if let id = reviewing, let i = workspace.proposals.firstIndex(where: { $0.id == id }) {
            if let d = proposalUndo[id]?.popLast() { workspace.proposals[i].document = d; refresh() }
            return
        }
        if let r = workspace.undo() { say(L("Undid: ", "取り消し: ") + r.message) }
        workspace.syncAll(); refresh()
    }
    func redo() { guard reviewing == nil else { return }; if let r = workspace.redo() { say(L("Redid: ", "やり直し: ") + r.message) }; workspace.syncAll(); refresh() }
    func jump(_ i: Int) { reviewing = nil; workspace.jump(to: i); workspace.syncAll(); refresh() }

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        let ids = selection.sorted()
        edit("delete " + ids.joined(separator: " "), L("Delete ", "削除 ") + ids.joined(separator: " "))
    }
    func fix(_ d: Diagnostic) { if let f = d.fix { edit(f.script, f.title) } }
    func fixAll() {
        let r = Fixer.fix(shown)
        guard !r.applied.isEmpty else { say(L("Nothing to fix automatically", "自動で直せる項目はありません")); return }
        edit(r.applied.map(\.script).joined(separator: "\n"), L("Apply \(r.applied.count) quick fixes", "クイックフィックス \(r.applied.count) 件"))
    }
    func say(_ t: String, error: Bool = false, from: String? = nil) {
        let x = Toast(text: t, isError: error, author: from)
        toast = x
        Task { try? await Task.sleep(for: .seconds(error ? 6 : 3)); if toast == x { toast = nil } }
    }
    func focus(_ ids: [String]) {
        if let l = ids.compactMap({ compiled.building.levelOf[$0] }).first { level = l }
        focus = (ids, focus.count + 1)
    }
    func reveal(_ d: Diagnostic) {
        if let l = d.level { level = l }
        let ids = d.elements.filter { shown[$0] != nil }
        if !ids.isEmpty { selection = Set(ids); focus(ids) }
    }

    // MARK: walking

    /// Opens the model up to choose where to stand, or goes straight into a room.
    func startWalk(in room: String? = nil) {
        if walk == nil {
            guard compiled.bounds != nil, !compiled.building.walls.isEmpty || !compiled.building.slabs.isEmpty else { say(L("Draw a building first", "先に建物を描いてください")); return }
            comparing = false; tool = .select; selection = []; hover = nil
            panelBeforeWalk = showSide; showSide = false
            walk = Walk(compiled, level: level)
        }
        if let room, let w = walk, let s = w.map.spot(in: room) { w.enter(s) }
        if let v = SceneView.current, v.store === self { v.beginWalk() }
    }
    func endWalk() {
        guard let w = walk else { return }
        if w.phase == .walking, !w.place.level.isEmpty { level = w.place.level }
        walk = nil; showSide = panelBeforeWalk || showSide
    }

    // MARK: agents

    /// Entry point for connected agents, already on the main actor.
    func access<T>(_ body: (inout Workspace) throws -> T) rethrows -> T {
        let before = Dictionary(workspace.proposals.map { ($0.id, $0.document) }, uniquingKeysWith: { a, _ in a }), head = document
        defer {
            // Follow the agent's work as it happens.
            if let p = workspace.proposals.last(where: { $0.status.isActive && $0.document != before[$0.id] }), !p.changes.isEmpty {
                if draft == nil, reviewing == nil || reviewing == p.id {
                    if reviewing != p.id {
                        reviewing = p.id
                        // Changes are usually indoors: lift the roof off while reviewing.
                        if cut == .none, !p.changes.contains(where: { $0.kind == .roof || $0.kind == .site }) { cut = .level; openedForReview = true }
                    }
                    let ids = Change.between(before[p.id] ?? p.base, p.document).map(\.id)
                    if let l = ids.compactMap({ Building.evaluate(p.document).0.levelOf[$0] }).last { level = l }
                }
            }
            if document != head { workspace.syncAll() }
            refresh()
        }
        return try body(&workspace)
    }
    var reviewsAgents: Bool { get { workspace.reviewsAgents } set { workspace.reviewsAgents = newValue; if !newValue { reviewing = nil } } }

    func accept(_ id: String, only: Set<String>? = nil) {
        do {
            try workspace.accept(id, only: only, by: me)
            if !(workspace.proposals.first { $0.id == id }?.status.isActive ?? false) { reviewing = nil }
            workspace.syncAll(); refresh(force: true)
            say(L("Accepted into the model", "モデルに取り込みました"))
        } catch { say(L("Cannot accept only these: ", "この組み合わせでは取り込めません: ") + error.diagnostics.map { isJapanese ? $0.ja : $0.message }.joined(separator: "\n"), error: true) }
    }
    func reject(_ id: String) { workspace.reject(id); if reviewing == id { reviewing = nil }; refresh(force: true) }
    func requestChanges(_ id: String, _ text: String) {
        workspace.requestChanges(id, text, by: me)
        // An agent that is blocked in `review wait` hears this by itself; the built-in one needs a nudge.
        if !agent.isRunning, agent.hasSession { sendToAgent(text) }
    }
    func sendToAgent(_ text: String) {
        side = .agent; showSide = true
        var context = ""
        if !selection.isEmpty { context = "\n\n(selected in the app: \(selection.sorted().joined(separator: " ")))" }
        agent.send(text, context: context)
    }

    // MARK: files

    func newDocument(_ source: String) { guard confirmDiscard() else { return }; load((try? Document(source: source)) ?? Document(), url: nil) }
    func open(_ url: URL) {
        do {
            let (d, errors) = Document.parse(try String(contentsOf: url, encoding: .utf8))
            guard errors.isEmpty else { alert(L("Cannot open \(url.lastPathComponent)", "\(url.lastPathComponent) を開けません"), errors.prefix(8).map(\.description).joined(separator: "\n")); return }
            load(d, url: url)
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        } catch { alert(L("Cannot open file", "ファイルを開けません"), error.localizedDescription) }
    }
    private func load(_ d: Document, url: URL?) {
        let review = workspace.reviewsAgents
        workspace = Workspace(d, author: me); workspace.reviewsAgents = review
        endWalk()
        fileURL = url; savedDocument = d; fileStamp = url.flatMap(Self.modified); selection = []; level = nil; reviewing = nil; draft = nil
        refresh(force: true); focus([])
    }
    func openPanel() {
        guard confirmDiscard() else { return }
        let p = NSOpenPanel(); p.allowedContentTypes = [.init(filenameExtension: "kiwari") ?? .plainText]
        if p.runModal() == .OK, let u = p.url { open(u) }
    }
    @discardableResult func save(as new: Bool = false) -> Bool {
        var target = fileURL
        if new || target == nil {
            let p = NSSavePanel(); p.allowedContentTypes = [.init(filenameExtension: "kiwari") ?? .plainText]; p.nameFieldStringValue = document.title + ".kiwari"
            guard p.runModal() == .OK, let u = p.url else { return false }
            target = u
        }
        do {
            try document.source.write(to: target!, atomically: true, encoding: .utf8)
            fileURL = target; savedDocument = document; fileStamp = Self.modified(target!)
            NSDocumentController.shared.noteNewRecentDocumentURL(target!)
            return true
        } catch { alert(L("Could not save", "保存できませんでした"), error.localizedDescription); return false }
    }
    func confirmDiscard() -> Bool {
        guard isDirty else { return true }
        let a = NSAlert(); a.messageText = L("Save changes to \(title)?", "「\(title)」の変更を保存しますか？")
        a.addButton(withTitle: L("Save", "保存")); a.addButton(withTitle: L("Cancel", "キャンセル")); a.addButton(withTitle: L("Don't Save", "保存しない"))
        switch a.runModal() { case .alertFirstButtonReturn: return save(); case .alertThirdButtonReturn: return true; default: return false }
    }
    func alert(_ t: String, _ m: String) { let a = NSAlert(); a.messageText = t; a.informativeText = m; a.runModal() }
    private static func modified(_ u: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }

    /// Picks up edits made by git, an editor or a headless agent, merging with unsaved work.
    func checkDisk() {
        guard let u = fileURL, let m = Self.modified(u), m != fileStamp, draft == nil else { return }
        fileStamp = m
        guard let s = try? String(contentsOf: u, encoding: .utf8) else { return }
        let (disk, errors) = Document.parse(s)
        guard errors.isEmpty else { say(L("The file on disk has errors; keeping what is on screen", "ディスク上のファイルに誤りがあるため、画面の内容を保持します"), error: true); return }
        guard disk != document else { savedDocument = disk; return }
        let merged = Merge(base: savedDocument, ours: document, theirs: disk)
        let clean = !isDirty
        workspace.commit(clean ? disk : merged.document, by: Author(L("Disk", "ディスク")), L("Changed on disk", "ディスク上の変更"))
        savedDocument = disk; workspace.syncAll(); refresh()
        say(clean ? L("Reloaded from disk", "ディスクから読み込み直しました") : L("Merged changes from disk", "ディスク上の変更を統合しました") + (merged.conflicts.isEmpty ? "" : " (\(merged.conflicts.count))"))
    }

    func export(_ format: String) {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
        p.prompt = L("Export", "書き出す"); p.message = L("Choose a folder for the \(format.uppercased()) files", "\(format.uppercased()) の書き出し先を選んでください"); p.directoryURL = fileURL?.deletingLastPathComponent()
        guard p.runModal() == .OK, let folder = p.url else { return }
        let d = shown, name = title
        Task {
            do {
                let files = try await Studio.shared.files(d, format: format, name: name)
                let urls = files.map { folder.appendingPathComponent($0.name) }
                let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
                if !existing.isEmpty {
                    let a = NSAlert(); a.messageText = L("Replace \(existing.count) existing file(s)?", "既存の \(existing.count) 件のファイルを置き換えますか？"); a.informativeText = existing.map(\.lastPathComponent).joined(separator: "\n")
                    a.addButton(withTitle: L("Replace", "置き換える")); a.addButton(withTitle: L("Cancel", "キャンセル"))
                    guard a.runModal() == .alertFirstButtonReturn else { return }
                }
                for (f, u) in zip(files, urls) { try f.data.write(to: u) }
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            } catch { say("\((error as? HostError)?.message ?? error.localizedDescription)", error: true) }
        }
    }

    // MARK: recovery

    static let recovery = LiveLink.folder.appendingPathComponent("recovery.kiwari")
    /// What the last run left behind. Kept apart, so new work never overwrites it.
    static let leftover = LiveLink.folder.appendingPathComponent("recovered.kiwari")
    /// Called once at launch. A leftover nobody restored stays until a newer one replaces it.
    static func setAsideRecovery(_ from: URL = Store.recovery, _ to: URL = Store.leftover) {
        guard FileManager.default.fileExists(atPath: from.path) else { return }
        try? FileManager.default.removeItem(at: to); try? FileManager.default.moveItem(at: from, to: to)
    }
    private var recovered: Document?
    /// Keeps a copy of unsaved work, so a crash or power cut costs a few seconds at most.
    func keepRecoveryCopy(_ url: URL = Store.recovery) {
        if isDirty, recovered != document {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if (try? document.source.write(to: url, atomically: true, encoding: .utf8)) != nil { recovered = document }
        } else if !isDirty, recovered != nil { discardRecoveryCopy(url) }
    }
    func discardRecoveryCopy(_ url: URL = Store.recovery) { try? FileManager.default.removeItem(at: url); recovered = nil }
    /// Opens the leftover as an unsaved document, and removes it only once a fresh copy is on disk.
    func restore(_ url: URL = Store.leftover, copy: URL = Store.recovery) {
        guard let s = try? String(contentsOf: url, encoding: .utf8), let d = try? Document(source: s) else { return }
        load(d, url: nil); savedDocument = Document(); recovered = nil
        keepRecoveryCopy(copy)
        if recovered == d { try? FileManager.default.removeItem(at: url) }
    }

    var sun: SIMD3<Float> {
        let s = compiled.building.site, d = Sun.direction(latitude: s?.latitude ?? 35.68, longitude: s?.longitude ?? 139.76, north: s?.north ?? 90,
                                                         date: Sun.date(month: Int(sunMonth), day: 21, hour: sunHour, longitude: s?.longitude ?? 139.76))
        return d.z > 0.03 ? SIMD3(Float(d.x), Float(d.y), Float(d.z)) : SIMD3(Float(d.x), Float(d.y), 0.03)
    }
}

/// A running or finished path-traced picture.
@MainActor @Observable final class PhotoJob: Identifiable {
    var progress = 0.0
    var image: NSImage?
    var data: Data?
    var error: String?
    @ObservationIgnored var task: Task<Void, Never>?
}

/// Lets agents reach the store.
final class AppHost: ModelHost {
    let store: Store
    init(_ s: Store) { store = s }
    func access<T: Sendable>(_ body: @Sendable (inout Workspace) throws -> T) async throws -> T { try await MainActor.run { try store.access(body) } }
    func humanContext() async -> HumanContext? {
        await MainActor.run { HumanContext(selection: store.selection.sorted(), level: store.walk?.place.level ?? store.level, view: store.walk?.summary ?? store.layout.rawValue, file: store.fileURL?.path) }
    }
    func show(_ ids: [String], message: String, from author: Author) async {
        await MainActor.run {
            store.selection = Set(ids); store.focus(ids)
            if !message.isEmpty { store.say(message, from: author.name) }
        }
    }
    func exportFolder() async -> URL {
        await MainActor.run { store.fileURL?.deletingLastPathComponent() ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Kiwari Exports") }
    }
    func open(_ path: String) async throws -> String { throw HostError("The person chooses the file in the app; you are already connected to it.") }
}
