import AppKit
import SwiftUI
import Testing
import KiwariCore
import KiwariRender
@testable import KiwariApp

@Suite @MainActor struct WalkTests {
    func house() throws -> Store {
        let u = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/house.kiwari")
        return Store(try Document(source: String(contentsOf: u, encoding: .utf8)))
    }
    /// Lets time pass without waiting for it.
    func run(_ w: Walk, _ seconds: Double, until done: () -> Bool = { false }) {
        for _ in 0..<Int(seconds * 60) { w.tick(1 / 60); if done() { return } }
    }

    @Test func keysWalkAndWallsStop() throws {
        let s = try house(); s.startWalk(in: "BR1")
        let w = try #require(s.walk); #expect(w.phase == .walking && w.place.room == "BR1" && w.stand.z == 3400)
        w.turn(-Double.pi / 2 - w.yaw, 0)
        let from = w.stand.at
        w.keys = [.forward]; run(w, 0.5)
        #expect(w.stand.at.y < from.y - 300 && abs(w.stand.at.x - from.x) < 80, "forward is where the eyes point")
        w.keys = [.turnLeft]; run(w, 0.5); #expect(w.yaw > -Double.pi / 2)
        w.keys = []; run(w, 3); #expect(!w.tick(1 / 60), "at rest the view stops drawing")
    }
    @Test func walksToAClickedPlaceThroughADoor() async throws {
        let s = try house(); s.startWalk(in: "LDK")
        let w = try #require(s.walk); #expect(w.place.zone == .kitchen)
        let jp = try #require(w.map.spots.first { $0.place.room == "JP" })
        await w.go(to: jp.stand.at, z: jp.stand.z)
        var opened: Set<String> = []
        run(w, 30) { opened.formUnion(w.open.keys); return w.stand == jp.stand }
        #expect(w.stand == jp.stand && w.place.room == "JP" && !opened.isEmpty)
        run(w, 4); #expect(w.open["D3"] == nil, "doors close behind people")
    }
    @Test func theTourSeesTheRoomsPeopleLiveInAndAKeyEndsIt() async throws {
        let s = try house(); s.startWalk(); let w = try #require(s.walk)
        w.toggleTour(); #expect(w.touring && w.phase == .walking && w.place.zone == .kitchen)
        var seen: Set<String> = []
        for _ in 0..<4000 where w.touring { run(w, 0.25); if let r = w.place.room { seen.insert(r) }; await Task.yield(); if w.tick(1 / 60), w.open.isEmpty { try await Task.sleep(for: .milliseconds(1)) } }
        #expect(!w.touring && seen.isSuperset(of: ["LDK", "JP", "BR1", "BR2", "BR3", "STUDY"]), "\(seen)")
        w.toggleTour(); w.keys = [.back]; w.tick(1 / 60); #expect(!w.touring)
    }
    @Test func editsArriveWhileWalking() throws {
        let s = try house(); s.startWalk(in: "BR1"); let w = try #require(s.walk), p = w.stand.at
        s.edit("item level=L2 type=closet at=(\(Int(p.x)),\(Int(p.y))) width=900", "in the way"); w.update(s.compiled)
        #expect(w.stand.at != p && w.map.stand(at: w.stand.at, from: w.stand.z) != nil, "steps aside")
        #expect(w.summary.contains("room BR1"))
        s.endWalk(); #expect(s.walk == nil && s.level == "L2" && s.showSide)
    }
    @Test func nothingToWalkIn() throws { let s = Store(try Document(source: "level L1\n")); s.startWalk(); #expect(s.walk == nil) }

    /// The whole way with a real view: plan, model, room, and back. Set KIWARI_SNAPSHOTS=folder to look at it.
    /// `calm` is the system setting "Reduce motion": no drawing on top and no flight, but the same way in and out.
    @Test(arguments: [false, true]) func fromThePlanIntoTheKitchen(calm: Bool) async throws {
        let s = try house()
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720), styleMask: [.titled], backing: .buffered, defer: false)
        guard let v = SceneView(s) else { return } // no GPU on this machine
        v.calm = calm; v.frame = win.contentView!.bounds; win.contentView = v
        try await Task.sleep(for: .milliseconds(200))
        s.startWalk(); v.beginWalk()
        let w = try #require(s.walk)
        if calm { #expect(v.subviews.isEmpty) } else {
            let paper = try #require(v.subviews.first as? PlanVeil, "the drawing covers the view at once"), before = paper.top
            // The panels close and the view grows. Swapping views during layout once crashed the app.
            v.setFrameSize(NSSize(width: 600, height: 720)); #expect(v.subviews == [paper] && paper.top.distance > before.distance)
            v.setFrameSize(NSSize(width: 1280, height: 720))
        }
        // Display links do not fire for a window nobody sees, so the test asks for the frames.
        #expect(try await eventually { v.draw(v.bounds); return !w.markers.isEmpty && v.shot.style.lifelike })
        let names = Set(w.markers.map(\.title)); #expect(names.isSuperset(of: [L("Kitchen", "キッチン"), L("Living", "リビング"), "和室"]) && !names.contains("主寝室"), "\(names)")
        #expect(w.markers.allSatisfy { v.bounds.contains($0.at) } && v.subviews.isEmpty)
        try await snap(v, WalkOverlay(store: s, walk: w), "app-choosing")
        // A click on the floor under the mark goes in.
        let k = try #require(w.markers.first { $0.id == "LDK.kitchen" }), foot = CGPoint(x: k.at.x, y: v.bounds.height - k.at.y - 30)
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let e = NSEvent.mouseEvent(with: t, location: foot, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            t == .leftMouseDown ? v.mouseDown(with: e) : v.mouseUp(with: e)
        }
        #expect(w.phase == .walking && w.place.room == "LDK", "\(w.place)")
        if calm { v.draw(v.bounds); #expect(v.shot.style.clip == nil, "there at once") }
        for i in 0..<400 where v.shot.style.clip != nil { v.draw(v.bounds); try await Task.sleep(for: .milliseconds(10)); if i % 10 == 9 { try await snap(v, EmptyView(), "app-enter\(i / 10)") } }
        try await snap(v, WalkOverlay(store: s, walk: w), "app-walking")
        #expect(v.shot.style.clip == nil && v.shot.style.lifelike)
        func key(_ c: UInt16, _ t: NSEvent.EventType) { let e = NSEvent.keyEvent(with: t, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: win.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: c)!; t == .keyDown ? v.keyDown(with: e) : v.keyUp(with: e) }
        key(13, .keyDown); #expect(w.keys == [.forward]); key(13, .keyUp); #expect(w.keys.isEmpty)
        key(53, .keyDown); #expect(w.phase == .choosing); key(53, .keyDown); #expect(s.walk == nil)
        #expect(try await eventually { !v.shot.style.lifelike } && v.subviews.isEmpty)
    }
    private static var pictures: Renderer?
    private func snap<O: View>(_ v: SceneView, _ overlay: O, _ name: String) async throws {
        guard v.calm != true, let d = ProcessInfo.processInfo.environment["KIWARI_SNAPSHOTS"] else { return }
        let s = v.shot, size = v.bounds.size
        if Self.pictures == nil, let r = try? Renderer() {
            var o = SolidOptions(); o.ceilings = true; o.movable = true
            r.load(v.store.compiled.solids(o)); r.bakeLight(sun: s.style.sun, wait: true); Self.pictures = r
        }
        guard let r = Self.pictures else { return }
        let i = try r.image(width: Int(size.width), height: Int(size.height), camera: s.camera, style: s.style)
        let host = NSHostingView(rootView: ZStack { Image(decorative: i, scale: 1).resizable(); overlay }.frame(width: size.width, height: size.height))
        host.frame = CGRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false); win.contentView = host
        host.layoutSubtreeIfNeeded(); try await Task.sleep(for: .milliseconds(O.self == EmptyView.self ? 20 : 500))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds)); host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: d).appendingPathComponent(name + ".png"))
    }
}
