import AppKit
import Testing
import KiwariCore
@testable import KiwariApp

/// Drives the drafting canvas with real mouse and key events in an offscreen window.
@MainActor final class Bench {
    let store: Store, view: PlanView, window: NSWindow
    init(_ source: String) throws {
        _ = NSApplication.shared
        store = Store(try Document(source: source))
        view = PlanView(store)
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = view
        view.setFrameSize(NSSize(width: 900, height: 700))
    }
    func event(_ t: NSEvent.EventType, _ p: Vec2, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.mouseEvent(with: t, location: view.convert(view.view(p), to: nil), modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    func click(_ x: Double, _ y: Double, _ flags: NSEvent.ModifierFlags = []) {
        let p = Vec2(x, y)
        view.mouseMoved(with: event(.mouseMoved, p)); view.mouseDown(with: event(.leftMouseDown, p, flags)); view.mouseUp(with: event(.leftMouseUp, p, flags))
    }
    func drag(_ a: Vec2, _ b: Vec2, _ flags: NSEvent.ModifierFlags = []) {
        view.mouseDown(with: event(.leftMouseDown, a, flags))
        for t in [0.3, 0.7, 1] { view.mouseDragged(with: event(.leftMouseDragged, a.lerp(b, t), flags)) }
        view.mouseUp(with: event(.leftMouseUp, b, flags))
    }
    func key(_ s: String, code: UInt16 = 0) {
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: code)!)
    }
    var b: Building { store.compiled.building }
}

@Suite @MainActor struct CanvasTests {
    static let box = """
    param m = 1000
    level L1 height=2800
    wall S level=L1 from=(0,0) to=(m*6,0)
    wall E level=L1 from=(m*6,0) to=(m*6,m*4)
    wall N level=L1 from=(m*6,m*4) to=(0,m*4)
    wall W level=L1 from=(0,m*4) to=(0,0)
    room R level=L1 at=(1000,3000)

    """
    @Test func drawsWallsThatKeepExpressions() throws {
        let t = try Bench(Self.box)
        t.key("w"); #expect(t.store.tool == .wall)
        t.click(6010, 30); t.click(8000, 20)
        let w = try #require(t.store.document.all(.wall).last)
        #expect(w["from"]?.source == "(m*6,0)", "a wall drawn from a corner follows the parameter")
        #expect(t.b.wall(w.id)?.to == Vec2(8000, 0))
    }
    @Test func typedLengthAndClosedLoop() throws {
        let t = try Bench("level L1\n")
        t.store.tool = .wall
        t.click(0, 0)
        t.view.mouseMoved(with: t.event(.mouseMoved, Vec2(2100, 40)))
        for c in "3640" { t.key(String(c)) }
        t.key("\r", code: 36)
        #expect(t.b.walls.first?.to == Vec2(3640, 0))
        t.click(3640, 2700); t.click(0, 2700); t.click(0, 0)
        #expect(t.b.walls.count == 4 && t.store.compiled.plans[0].faces.count == 1)
        t.click(1000, 1000)
        #expect(t.b.walls.count == 4, "closing the loop ends the chain")
    }
    @Test func draggingAWallStretchesTheRoomAndUndoes() throws {
        let t = try Bench(Self.box)
        t.drag(Vec2(6000, 2000), Vec2(7000, 2300))
        #expect(abs(t.store.compiled.rooms[0].area - 28) < 0.01, "\(t.store.compiled.rooms[0].area)")
        #expect(t.store.document["E"]?["from"]?.source == "(m*6+1000,0)")
        #expect(t.store.workspace.history.count == 2, "one drag is one step")
        t.store.undo()
        #expect(t.store.compiled.rooms[0].area == 24)
    }
    @Test func draggingACornerMovesBothWalls() throws {
        let t = try Bench(Self.box)
        t.click(3000, 0); #expect(t.store.selection == ["S"])
        t.drag(Vec2(6000, 0), Vec2(6600, -500))
        #expect(t.b.wall("S")!.to == t.b.wall("E")!.from && t.b.wall("S")!.to != Vec2(6000, 0))
        #expect(t.store.compiled.rooms.count == 1)
    }
    @Test func placesDoorWindowFurnitureRoom() throws {
        let t = try Bench(Self.box)
        t.store.tool = .door; t.click(3000, 60)
        #expect(t.b.openings.first?.wall == "S" && t.b.openings.first?.at == 3000 && t.b.openings.first?.opensLeft == true)
        t.store.tool = .window; t.click(3000, 3950)
        #expect(t.b.openings.count == 2)
        t.store.tool = .item; t.store.itemType = "sofa"; t.click(1500, 3500)
        let i = try #require(t.b.items.first)
        #expect(i.rotation == 0 && abs(i.at.y - (4000 - 60 - 425)) < 0.1, "its back touches the wall")
        t.store.tool = .room; t.click(5000, 2000)
        #expect(t.b.rooms.count == 1 && t.store.selection == ["R"], "an enclosed space has one room")
    }
    @Test func marqueeCopyDeleteNudge() throws {
        let t = try Bench(Self.box + "item A level=L1 type=chair at=(2000,2000)\nitem B level=L1 type=chair at=(3000,2000)\n")
        t.drag(Vec2(1300, 1200), Vec2(3600, 2700))
        #expect(t.store.selection == ["A", "B"])
        t.key("", code: 124)
        #expect(t.b.items.map(\.at.x) == [2010, 3010])
        t.drag(Vec2(2010, 2000), Vec2(2010, 3000), .option)
        #expect(t.b.items.count == 4)
        t.key("", code: 51)
        #expect(t.b.items.count == 2)
    }
    @Test func escapeCancelsADrag() throws {
        let t = try Bench(Self.box)
        t.view.mouseDown(with: t.event(.leftMouseDown, Vec2(6000, 2000)))
        for x in [6500.0, 7000] { t.view.mouseDragged(with: t.event(.leftMouseDragged, Vec2(x, 2000))) }
        #expect(t.store.compiled.rooms[0].area > 24)
        t.key("", code: 53)
        t.view.mouseUp(with: t.event(.leftMouseUp, Vec2(7000, 2000)))
        #expect(t.store.compiled.rooms[0].area == 24 && t.store.workspace.history.count == 1)
    }
    @Test func resizesOpeningsAndSlabs() throws {
        let t = try Bench(Self.box + "window A in=S at=3000 width=1000\nslab F level=L1 boundary=[(0,-1000) (m*6,-1000) (m*6,-3000) (0,-3000)]\n")
        t.store.selection = ["A"]
        t.drag(Vec2(3500, 0), Vec2(4000, 0))
        #expect(t.b.openings[0].width == 1500 && t.b.openings[0].at == 3250)
        t.store.selection = ["F"]
        t.drag(Vec2(6000, -3000), Vec2(6000, -2400), .shift)
        #expect(t.store.document["F"]?["boundary"]?.source == "[(0,-1000) (m*6,-1000) (m*6,-2400) (0,-3000)]")
    }
    @Test func theAgentsProposalIsShownAndReviewed() async throws {
        let t = try Bench(Self.box), host = AppHost(t.store), agent = Author("Claude", isAgent: true)
        _ = try await host.access { try $0.edit("set S thickness=200", by: agent, message: "thicker") }
        #expect(t.store.reviewing == "P1" && t.store.shown["S"]?["thickness"] == .number(200) && t.store.document["S"]?["thickness"] == nil)
        t.store.comparing = true
        #expect(t.store.shown["S"]?["thickness"] == nil)
        t.store.accept("P1")
        #expect(t.store.reviewing == nil && !t.store.comparing && t.store.document["S"]?["thickness"] == .number(200))
    }
    @Test func paintsEveryToolWithoutTrouble() throws {
        let t = try Bench(Self.box + "note NT about=S text=\"hi\"\n")
        let rep = try #require(t.view.bitmapImageRepForCachingDisplay(in: t.view.bounds))
        for tool in Tool.allCases { t.store.tool = tool; t.click(3000, 100); t.click(3500, 1500); t.view.cacheDisplay(in: t.view.bounds, to: rep) }
    }
    @Test func typingDoesNotEraseWhatOthersChanged() throws {
        let s = Store(try Document(source: Self.box)), start = s.shown
        s.edit("set E thickness=300", "someone else")
        s.replaceSource(try Document(source: Self.box.replacingOccurrences(of: "height=2800", with: "height=2700")), typedOver: start)
        #expect(s.document["L1"]?["height"] == .number(2700) && s.document["E"]?["thickness"] == .number(300))
    }
    @Test func recoversUnsavedWork() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("kiwari-\(UUID().uuidString)/r.kiwari")
        defer { try? FileManager.default.removeItem(at: u.deletingLastPathComponent()) }
        let s = Store(try Document(source: Self.box))
        s.keepRecoveryCopy(u); #expect(!FileManager.default.fileExists(atPath: u.path), "nothing to recover yet")
        s.edit("set E thickness=300", "x"); s.keepRecoveryCopy(u)
        let old = u.deletingLastPathComponent().appendingPathComponent("old.kiwari")
        Store.setAsideRecovery(u, old)
        let other = Store(try Document(source: Self.box)); other.edit("set E thickness=200", "x"); other.keepRecoveryCopy(u)
        #expect(try Document(source: String(contentsOf: old, encoding: .utf8)) == s.document, "new work leaves the leftover alone")
        let t = Store(); t.restore(old, copy: u)
        #expect(t.document == s.document && t.isDirty && !FileManager.default.fileExists(atPath: old.path))
        #expect(try Document(source: String(contentsOf: u, encoding: .utf8)) == s.document)
        s.undo(); s.keepRecoveryCopy(u); #expect(!FileManager.default.fileExists(atPath: u.path))
    }
    @Test func mergesChangesFromDisk() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kiwari-\(UUID().uuidString).kiwari")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.box.write(to: url, atomically: true, encoding: .utf8)
        let s = Store(); s.open(url)
        s.edit("set S thickness=200", "mine")
        try Self.box.replacingOccurrences(of: "height=2800", with: "height=3000").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(9)], ofItemAtPath: url.path)
        s.checkDisk()
        #expect(s.document["L1"]?["height"] == .number(3000) && s.document["S"]?["thickness"] == .number(200))
        #expect(s.isDirty)
    }
}
