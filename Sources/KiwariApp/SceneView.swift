import AppKit
import MetalKit
import SwiftUI
import KiwariCore
import KiwariMCP
import KiwariRender

/// Live 3D view. Draws only when something changed.
final class SceneView: MTKView {
    let store: Store
    private let renderer: Renderer
    private var camera = Camera(target: .init(4, 3, 2), distance: 20, yaw: -127, pitch: 28)
    private var style = RenderStyle()
    private var loaded = "", seenFocus = 0
    /// Frames the whole building until someone moves the camera.
    private var follows = true
    private var flight: (from: Camera, to: Camera, start: CFTimeInterval)?
    private var ticker: CADisplayLink?
    private var press = CGPoint.zero, dragged = false
    static weak var current: SceneView?

    init?(_ s: Store) {
        guard let r = try? Renderer() else { return nil }
        store = s; renderer = r
        super.init(frame: .zero, device: r.device)
        colorPixelFormat = Renderer.colorFormat; depthStencilPixelFormat = Renderer.depthFormat; sampleCount = Renderer.samples
        isPaused = true; enableSetNeedsDisplay = false
        Self.current = self
        track(self) { $0.sync() }
    }
    required init(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); sync() }

    private var aspect: Float { bounds.height > 1 ? Float(bounds.width / bounds.height) : 1.5 }

    private func sync() {
        let s = store, c = s.compiled, b = c.building
        var o = SolidOptions(); o.roofs = s.showRoof && s.cut != .level; o.furniture = s.showFurniture
        if s.cut == .level, let l = s.level, let i = b.levels.firstIndex(where: { $0.id == l }) { o.levels = Set(b.levels[...i].map(\.id)) }
        let key = "\(s.version)|\(o.roofs)\(o.furniture)\(o.levels?.sorted().joined() ?? "*")|\(s.reviewing ?? "")\(s.comparing)"
        let changes = s.comparing ? [] : s.proposal?.changes ?? []
        if key != loaded {
            loaded = key
            var meshes = c.solids(o)
            let gone = Set(changes.filter { $0.status == .removed }.map(\.id))
            if !gone.isEmpty, let base = s.proposal?.base { meshes += Compiled(base).solids(o).filter { gone.contains($0.id) } }
            renderer.load(meshes)
        }
        style.mode = s.mode; style.sun = s.sun; style.tints = [:]; style.ghosts = []
        style.dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        for x in changes {
            style.tints[x.id] = x.status == .added ? SIMD4(0.03, 0.55, 0.15, 0.6) : x.status == .removed ? SIMD4(0.85, 0.06, 0.05, 0.9) : SIMD4(0.9, 0.35, 0.03, 0.55)
            if x.status == .removed { style.ghosts.insert(x.id) }
        }
        if let h = s.hover { style.tints[h] = SIMD4(0.03, 0.26, 1, 0.3) }
        for id in s.selection { style.tints[id] = SIMD4(0.03, 0.26, 1, 0.62) }
        style.clip = nil
        if s.cut == .level, let l = s.level.flatMap(b.level) { style.clip = SIMD4(0, 0, 1, Float((l.elevation + 1500) / 1000)) }
        _ = s.sectionAt
        if s.focus.count != seenFocus { seenFocus = s.focus.count; frame(s.focus.ids) }
        if follows { home() }
        redraw()
    }

    // `needsDisplay` is not reliable here: when Finder starts the app with a document, AppKit never calls
    // draw for it and the view stays blank. So frames are requested explicitly, at most one per turn of the run loop.
    private var queued = false
    /// Frames shown so far.
    private(set) var frames = 0
    private func redraw() {
        guard !queued else { return }
        queued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.queued = false
            if self.window != nil, self.bounds.width > 1, self.bounds.height > 1 { self.draw() }
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window { NotificationCenter.default.addObserver(self, selector: #selector(tick), name: NSWindow.didChangeOcclusionStateNotification, object: window) }
        redraw()
    }
    override func setFrameSize(_ n: NSSize) { super.setFrameSize(n); if follows { home() }; redraw() }
    private func home() {
        guard bounds.width > 50, !renderer.isEmpty else { return }
        camera = renderer.camera(.southwest, north: store.compiled.building.site?.north ?? 90, aspect: aspect)
    }

    private func updateSection() {
        guard store.cut == .section else { return }
        // The section always faces the viewer, on whichever axis is closer.
        let k = camera.back, n = abs(k.x) > abs(k.y) ? SIMD3<Float>(k.x > 0 ? 1 : -1, 0, 0) : SIMD3<Float>(0, k.y > 0 ? 1 : -1, 0)
        let a = dot(n, renderer.focusLow), b = dot(n, renderer.focusHigh)
        style.clip = SIMD4(n, min(a, b) + abs(b - a) * Float(store.sectionAt))
    }

    override func draw(_ rect: CGRect) {
        if let f = flight {
            let t = Float(min(1, (CACurrentMediaTime() - f.start) / 0.45)), k = t * t * (3 - 2 * t)
            func mix(_ a: Float, _ b: Float) -> Float { a + (b - a) * k }
            camera = f.to
            camera.target = f.from.target + (f.to.target - f.from.target) * k
            camera.distance = mix(f.from.distance, f.to.distance); camera.pitch = mix(f.from.pitch, f.to.pitch); camera.fov = mix(f.from.fov, f.to.fov)
            camera.yaw = f.from.yaw + remainder(f.to.yaw - f.from.yaw, 360) * k
            camera.orthographic = t < 1 ? false : f.to.orthographic
            if t >= 1 { flight = nil; ticker?.invalidate(); ticker = nil }
        }
        updateSection()
        guard let pass = currentRenderPassDescriptor, let d = currentDrawable, let cb = renderer.commandBuffer() else { return }
        renderer.encode(cb, pass: pass, size: drawableSize, camera: camera, style: style, scale: Float(window?.backingScaleFactor ?? 2))
        cb.present(d); cb.commit(); frames += 1
    }
    private func fly(_ to: Camera) {
        follows = false
        flight = (camera, to, CACurrentMediaTime())
        ticker?.invalidate()
        ticker = displayLink(target: self, selector: #selector(tick)); ticker?.add(to: .main, forMode: .common)
    }
    @objc private func tick() { redraw() }

    func look(_ v: Camera.View) { fly(renderer.camera(v, north: store.compiled.building.site?.north ?? 90, aspect: aspect)) }
    func enter(_ room: RoomShape) { fly(Studio.interior(room, store.compiled)) }
    private func frame(_ ids: [String]) {
        guard !ids.isEmpty else { follows = true; return }
        var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
        for m in store.compiled.solids() where ids.contains(m.id) {
            for p in m.merged.positions { let q = SIMD3(Float(p.x), Float(p.y), Float(p.z)) / 1000; lo = min(lo, q); hi = max(hi, q) }
        }
        guard lo.x <= hi.x else { return }
        var c = camera
        c.target = (lo + hi) / 2; c.fov = 34; c.orthographic = false
        c.distance = max(9, length(hi - lo) * 2.4)
        fly(c)
    }
    var shot: (camera: Camera, style: RenderStyle, size: CGSize) { updateSection(); var s = style; s.tints = [:]; return (camera, s, bounds.size) }

    // MARK: input

    private func ndc(_ e: NSEvent) -> SIMD2<Float> {
        let p = convert(e.locationInWindow, from: nil)
        return SIMD2(Float(p.x / bounds.width) * 2 - 1, Float(p.y / bounds.height) * 2 - 1)
    }
    override func mouseDown(with e: NSEvent) { window?.makeFirstResponder(self); press = e.locationInWindow; dragged = false }
    override func mouseDragged(with e: NSEvent) {
        if !dragged, hypot(e.locationInWindow.x - press.x, e.locationInWindow.y - press.y) < 3 { return }
        dragged = true; flight = nil; follows = false
        if e.modifierFlags.contains(.shift) { pan(e) } else {
            camera.orthographic = false
            camera.yaw -= Float(e.deltaX) * 0.35; camera.pitch = max(-85, min(89.9, camera.pitch + Float(e.deltaY) * 0.35))
        }
        redraw()
    }
    override func mouseUp(with e: NSEvent) {
        guard !dragged else { return }
        let hit = pick(e)
        if e.modifierFlags.contains(.shift) { if let hit { store.selection.formSymmetricDifference([hit]) } }
        else if e.clickCount == 2, let hit { store.focus([hit]) }
        else { store.selection = hit.map { [$0] } ?? []; if let l = hit.flatMap({ store.compiled.building.levelOf[$0] }) { store.level = l } }
    }
    private func pick(_ e: NSEvent) -> String? {
        let r = camera.ray(ndc: ndc(e), aspect: aspect)
        return renderer.pick(origin: r.origin, direction: r.direction, style: style)?.id
    }
    override func rightMouseDown(with e: NSEvent) { press = e.locationInWindow; dragged = false }
    override func rightMouseDragged(with e: NSEvent) { dragged = true; pan(e) }
    override func rightMouseUp(with e: NSEvent) {
        guard !dragged else { return }
        if let h = pick(e), !store.selection.contains(h) { store.selection = [h] }
        NSMenu.popUpContextMenu(ElementMenu.make(store, at: nil), with: e, for: self)
    }
    override func otherMouseDragged(with e: NSEvent) { pan(e) }
    private func pan(_ e: NSEvent) {
        flight = nil; follows = false
        let k = 2 * camera.distance * tan(camera.fov * .pi / 360) / Float(max(1, bounds.height))
        camera.target -= camera.right * Float(e.deltaX) * k - camera.up * Float(e.deltaY) * k
        redraw()
    }
    override func scrollWheel(with e: NSEvent) { zoom(Float(exp(-e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.006 : 0.06)))) }
    override func magnify(with e: NSEvent) { zoom(1 / Float(1 + e.magnification)) }
    private func zoom(_ f: Float) { flight = nil; follows = false; camera.distance = max(0.5, min(400, camera.distance * f)); redraw() }
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 51 || e.keyCode == 117 { store.deleteSelection() }
        else if e.keyCode == 53 { store.selection = [] }
        else if e.characters == "0" { look(.southwest) }
        else if let k = e.characters?.lowercased(), e.modifierFlags.intersection([.command, .control]).isEmpty, let t = Tool.allCases.first(where: { $0.key == k }) { store.tool = t }
        else { super.keyDown(with: e) }
    }
}

/// Path-traces off the main thread with its own GPU resources.
actor PhotoStudio {
    static let shared = PhotoStudio()
    private var renderer: Renderer?
    func shoot(_ c: Compiled, _ o: SolidOptions, _ camera: Camera, _ style: RenderStyle, width: Int, height: Int, samples: Int, progress: @escaping @Sendable (Double) -> Void) throws -> Data? {
        let r = try renderer ?? Renderer(); renderer = r
        r.load(c.solids(o))
        let inside = o.ceilings
        let i = try PathTracer(r).image(width: width, height: height, samples: samples, camera: camera, style: style, exposure: inside ? 1.25 : 1) { a, b in progress(Double(a) / Double(b)); return !Task.isCancelled }
        return Task.isCancelled ? nil : Renderer.png(i)
    }
}

extension Store {
    func takePhoto() {
        guard let v = SceneView.current, photo == nil else { return }
        let s = v.shot, job = PhotoJob(), c = compiled
        var o = SolidOptions(); o.roofs = showRoof && cut != .level; o.furniture = showFurniture
        let e = Vec2(Double(s.camera.eye.x) * 1000, Double(s.camera.eye.y) * 1000), z = Double(s.camera.eye.z) * 1000
        // Standing in a room: close the ceiling.
        o.ceilings = c.plans.contains { p in z > p.level.elevation && z < p.level.elevation + p.level.height && p.room(at: e) != nil }
        if cut == .level, let l = level, let i = levels.firstIndex(where: { $0.id == l }) { o.levels = Set(levels[...i].map(\.id)) }
        let k = 1600 / max(1, s.size.width), options = o
        photo = job
        job.task = Task {
            do {
                let d = try await PhotoStudio.shared.shoot(c, options, s.camera, s.style, width: 1600, height: Int(s.size.height * k), samples: options.ceilings ? 160 : 96) { p in Task { @MainActor in job.progress = p } }
                if let d { job.data = d; job.image = NSImage(data: d) }
            } catch { job.error = "\(error)" }
        }
    }
}

struct PlanCanvas: NSViewRepresentable {
    let store: Store
    func makeNSView(context: Context) -> PlanView { PlanView(store) }
    func updateNSView(_ v: PlanView, context: Context) {}
}
struct SceneCanvas: NSViewRepresentable {
    let store: Store
    func makeNSView(context: Context) -> NSView { SceneView(store) ?? NSTextField(labelWithString: L("This Mac has no supported GPU", "対応する GPU がありません")) }
    func updateNSView(_ v: NSView, context: Context) {}
}
