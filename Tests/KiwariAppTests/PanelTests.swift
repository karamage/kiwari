import AppKit
import SwiftUI
import Testing
import KiwariCore
@testable import KiwariApp

/// Waits for something the main thread does later. Other tests share that thread, so a fixed pause is not enough on a slow machine.
@MainActor func eventually(_ seconds: Double = 15, _ done: () -> Bool) async throws -> Bool {
    let end = ContinuousClock.now + .seconds(seconds)
    while !done() { if ContinuousClock.now > end { return false }; try await Task.sleep(for: .milliseconds(20)) }
    return true
}

/// Lays out and draws every panel. Set KIWARI_SNAPSHOTS=folder to look at the pictures.
@Suite @MainActor struct PanelTests {
    func draw<V: View>(_ v: V, _ name: String, _ w: CGFloat, _ h: CGFloat) throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: v.frame(width: w, height: h).background(Palette.panel(.dark)).environment(\.colorScheme, .dark))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h), styleMask: [.titled], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua); win.contentView = host
        host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if let d = ProcessInfo.processInfo.environment["KIWARI_SNAPSHOTS"] { try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: d).appendingPathComponent(name + ".png")) }
    }
    func store() throws -> Store {
        let s = Store(try Document(source: Templates.starter + "wall X level=L1 from=(0,2000) to=(4400,2000)\nnote NT about=S author=\"Aki\" text=\"Could this be glass?\"\n"))
        s.refresh(force: true); return s
    }
    /// The 3D view once stayed blank when Finder opened a document: frames must not depend on AppKit asking for them.
    @Test func sceneDrawsByItself() async throws {
        let s = try store()
        guard let v = SceneView(s) else { return } // no GPU on this machine
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        v.frame = NSRect(x: 0, y: 0, width: 400, height: 300); win.contentView = v
        #expect(try await eventually { v.frames > 0 })
        // Let frames that are already on their way pass, so the next one comes from the selection.
        try await Task.sleep(for: .milliseconds(300))
        let first = v.frames; s.selection = ["S"]
        #expect(try await eventually { v.frames > first })
    }
    @Test func inspectors() throws {
        let s = try store()
        try draw(Inspector(store: s), "project", 312, 640)
        s.selection = ["S"]; try draw(Inspector(store: s), "wall", 312, 640)
        s.selection = ["WN1", "WN2"]; try draw(Inspector(store: s), "windows", 312, 640)
    }
    @Test func embeddedAgentIgnoresPersonalSetup() throws {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: u) }
        #expect(AgentRunner.isolation(u) == ["--setting-sources", ""])
        try #"{"model":"opus","hooks":{}}"#.write(to: u, atomically: true, encoding: .utf8)
        #expect(AgentRunner.isolation(u) == ["--setting-sources", "", "--model", "opus"])
        try #"{"env":{"ANTHROPIC_BASE_URL":"x"}}"#.write(to: u, atomically: true, encoding: .utf8)
        #expect(AgentRunner.isolation(u).first == "--settings", "sign-in through settings keeps working")
    }
    @Test func bottom() throws {
        let s = try store()
        try draw(BottomPanel(store: s), "problems", 900, 240)
        s.bottom = .source; s.selection = ["P1"]; try draw(BottomPanel(store: s), "source", 900, 300)
        s.bottom = .schedules; try draw(BottomPanel(store: s), "schedules", 900, 240)
    }
    @Test func agentAndSheets() throws {
        let s = try store(), a = Author("Claude", isAgent: true)
        _ = try s.access { try $0.edit("set S thickness=200\ndelete P2\ncolumn level=L1 at=(2000,-1000)", by: a, message: "Open the plan up") }
        #expect(s.reviewing == "P1" && s.cut == .level, "indoor changes are reviewed with the roof off")
        try draw(AgentPanel(store: s), "agent", 312, 640)
        try draw(CommandPalette(store: s), "palette", 660, 420)
        try draw(ConnectSheet(store: s), "connect", 560, 420)
        s.reject("P1"); #expect(s.cut == .none)
    }
}
