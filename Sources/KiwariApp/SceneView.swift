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
    // Walking: `doll` looks at the opened-up model, `descent` goes from there (0) into the room (1).
    private var doll = Camera(target: .zero, distance: 20, yaw: -90, pitch: 60), descent: Float = 0, dollLevel: String?
    private var intro: (from: Camera, start: CFTimeInterval)?, veil: PlanVeil?
    private var lastTick: CFTimeInterval = 0, lit = "", walked = -1
    /// Whether to skip camera flights; nil follows the system setting. Tests cover both, whatever the machine is set to.
    var calm: Bool?
    private var isCalm: Bool { calm ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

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
        if let w = s.walk { syncWalk(w); return }
        if dollLevel != nil { leaveWalk() }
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
        // Started from the plan alone, this view is newer than the walk.
        if store.walk != nil { DispatchQueue.main.async { [weak self] in self?.takeKeys() } }
        redraw()
    }
    override func setFrameSize(_ n: NSSize) {
        super.setFrameSize(n)
        if store.walk != nil, dollLevel != nil {
            fitDoll()
            // The paper has to match the new size. The view itself stays: this runs during layout, where AppKit
            // does not put up with views coming and going.
            if let v = veil, let top = topCamera() { intro?.from = top; v.top = top; v.needsDisplay = true }
        } else if follows { home() }
        redraw()
    }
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
        if let w = store.walk { advance(w) } else if let f = flight {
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

    // MARK: walking

    private func syncWalk(_ w: Walk) {
        let s = store, c = s.compiled
        if dollLevel == nil {
            // Start as the plan, seen from right above. The paper goes on first: loading the model takes a moment.
            flight = nil; follows = false; seenFocus = s.focus.count; descent = 0
            dollLevel = s.level ?? c.building.levels.first?.id ?? ""
            w.wake = { [weak self] in self?.animate() }
            takeKeys()
            _ = (s.version, s.showFurniture, s.reviewing, s.sun, s.selection, w.phase)
            open()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.store.walk === w else { return }
                if let i = self.intro { self.intro = (i.from, .infinity) }
                self.syncWalk(w)
                if let i = self.intro { self.intro = (i.from, CACurrentMediaTime()) }
            }
            return
        }
        takeKeys()
        let changes = s.proposal?.changes ?? [], key = "walk|\(s.version)|\(s.showFurniture)|\(s.reviewing ?? "")"
        if key != loaded {
            loaded = key
            var o = SolidOptions(); o.ceilings = true; o.movable = true; o.furniture = s.showFurniture
            renderer.load(c.solids(o)); lit = ""
            if walked >= 0, walked != s.version { Task { w.update(c) } }
            walked = s.version
        }
        let sun = s.sun, light = "\(key)|\(sun)"
        if light != lit {
            lit = light
            renderer.bakeLight(sun: sun) { [weak self] in Task { @MainActor in self?.redraw() } }
        }
        style = RenderStyle(); style.lifelike = true; style.edges = false; style.sun = sun
        for x in changes where x.status != .removed { style.tints[x.id] = x.status == .added ? SIMD4(0.03, 0.55, 0.15, 0.6) : SIMD4(0.9, 0.35, 0.03, 0.55) }
        for id in s.selection { style.tints[id] = SIMD4(0.03, 0.26, 1, 0.62) }
        if w.phase == .choosing, descent == 0, let l = s.level, l != dollLevel {
            dollLevel = l; w.markers = []
            intro = (doll, CACurrentMediaTime() - 0.35); fitDoll()
        }
        animate()
    }
    /// Walking is done with the keyboard, unless someone is typing to the agent.
    private func takeKeys() { if let window, !(window.firstResponder is NSTextView) { window.makeFirstResponder(self) } }
    /// Puts the paper on before the window rearranges itself, or the old picture would be stretched for a moment.
    func beginWalk() { if let w = store.walk, dollLevel == nil { syncWalk(w) } }
    private func leaveWalk() {
        dollLevel = nil; intro = nil; veil?.removeFromSuperview(); veil = nil; walked = -1; descent = 0
        ticker?.invalidate(); ticker = nil
        style = RenderStyle(); loaded = ""; follows = true
    }
    private var floorHeight: Float { Float((store.compiled.building.level(dollLevel ?? "")?.elevation ?? 0) / 1000) }
    private func fitDoll() {
        guard let b = store.compiled.bounds else { return }
        let z = floorHeight
        doll = .framing(SIMD3(Float(b.min.x / 1000), Float(b.min.y / 1000), z), SIMD3(Float(b.max.x / 1000), Float(b.max.y / 1000), z + 1.5), view: .southwest, north: store.compiled.building.site?.north ?? 90, aspect: aspect)
        doll.pitch = 42; doll.distance *= 1.12
    }
    /// Right above the plan.
    private func topCamera() -> Camera? {
        guard let b = store.compiled.bounds else { return nil }
        let half = max(b.size.y, b.size.x / Double(aspect)) / 2000
        var top = Camera(target: SIMD3(Float(b.center.x / 1000), Float(b.center.y / 1000), floorHeight), distance: 10, yaw: -90, pitch: 89.9)
        top.distance = Float(half * 1.25) / tan(top.fov * .pi / 360)
        return top
    }
    /// Lays the drawing over the model and lets the walls grow out of it.
    private func open() {
        fitDoll()
        guard let top = topCamera(), !isCalm, store.walk?.phase == .choosing else { return }
        camera = top
        intro = (top, CACurrentMediaTime())
        var o = PlanDrawing.Options(); o.notes = false
        if let d = PlanDrawing(store.compiled, level: dollLevel ?? "", options: o) {
            let v = PlanVeil(d, camera: top); v.frame = bounds; v.autoresizingMask = [.width, .height]
            addSubview(v); veil = v
        }
    }
    private func animate() {
        if ticker == nil { lastTick = CACurrentMediaTime(); ticker = displayLink(target: self, selector: #selector(tick)); ticker?.add(to: .main, forMode: .common) }
        redraw()
    }
    /// One frame of walking: time passes, then camera and style follow.
    private func advance(_ w: Walk) {
        let now = CACurrentMediaTime(), dt = min(0.05, max(0, now - lastTick)); lastTick = now
        func ramp(_ a: Double, _ b: Double, _ t: Double) -> Float { Self.ramp(a, b, t) }
        var busy = false
        style.rise = 1; style.riseFrom = floorHeight
        if let i = intro {
            let t = now - i.start
            // The paper stays for a moment, then the walls come up while the camera swings round.
            veil?.alphaValue = 1 - CGFloat(ramp(0.25, 0.8, t))
            style.rise = Float(min(1, max(0, (t - 0.4) / 1.7)))
            if descent == 0 { camera = Self.mix(i.from, doll, ramp(0.55, 2.2, t)) }
            busy = true
            if t > 2.2 || w.phase == .walking { finishIntro() }
        } else if descent == 0 { camera = doll }

        let goal: Float = w.phase == .walking ? 1 : 0
        if descent != goal {
            if isCalm { descent = goal }
            else if goal == 1 { descent = min(1, descent + Float(dt / 2.1)) } else {
                if descent == 1, store.level != w.place.level || dollLevel != w.place.level { dollLevel = w.place.level; fitDoll(); store.level = w.place.level }
                descent = max(0, descent - Float(dt / 1.2))
            }
            busy = true
        }
        if !(window?.isKeyWindow ?? false) { w.keys = [] }
        if descent == 1 { busy = w.tick(dt) || busy }
        if descent > 0 { camera = descent == 1 ? w.camera : Self.dive(doll, w.camera, Double(descent)) }
        style.open = w.open
        // The cut stays below the eye until it is under the ceiling, then the walls close above.
        let close = max(0, (descent - 0.86) / 0.14)
        style.clip = descent == 1 ? nil : SIMD4(0, 0, 1, floorHeight + 1.5 + close * close * max(4, renderer.high.z - floorHeight))
        let inside = ramp(0.45, 0.95, Double(descent))
        style.scenery = inside; style.fieldLight = inside; style.exposure = 0.40 + 0.30 * inside
        place(w)
        if !busy { ticker?.invalidate(); ticker = nil }
    }
    private func finishIntro() { intro = nil; style.rise = 1; veil?.removeFromSuperview(); veil = nil }
    private static func mix(_ a: Camera, _ b: Camera, _ k: Float) -> Camera {
        func m(_ x: Float, _ y: Float) -> Float { x + (y - x) * k }
        return Camera(target: a.target + (b.target - a.target) * k, distance: m(a.distance, b.distance), yaw: a.yaw + remainder(b.yaw - a.yaw, 360) * k, pitch: m(a.pitch, b.pitch), fov: m(a.fov, b.fov))
    }
    private static func ramp(_ a: Double, _ b: Double, _ t: Double) -> Float { let k = Float(min(1, max(0, (t - a) / (b - a)))); return k * k * (3 - 2 * k) }
    /// From above the model down to eye level, circling in on the spot. The camera stays above the point it circles,
    /// and that is above the cut, so no wall gets in the way.
    private static func dive(_ a: Camera, _ b: Camera, _ t: Double) -> Camera {
        let near = ramp(0, 0.7, t), tilt = ramp(0.5, 1, t), close = ramp(0, 1, t)
        var c = a
        c.yaw = a.yaw + remainder(b.yaw - a.yaw, 360) * close; c.pitch = a.pitch + (b.pitch - a.pitch) * tilt; c.fov = a.fov + (b.fov - a.fov) * tilt
        let eye = a.target + (b.eye - a.target) * near + c.back * (a.distance * (1 - close))
        c.distance = 1; c.target = eye - c.back
        return c
    }
    /// Puts the marks over the spots of the storey on screen.
    private func place(_ w: Walk) {
        var out: [Walk.Marker] = []
        if w.phase == .choosing, descent == 0, intro == nil {
            let m = camera.matrix(aspect: aspect)
            for s in w.map.spots where s.place.level == dollLevel {
                let p = m * SIMD4(Float(s.stand.at.x / 1000), Float(s.stand.at.y / 1000), Float(s.stand.z / 1000) + 0.9, 1)
                guard p.w > 0 else { continue }
                out.append(.init(id: s.id, title: Walk.title(s.place) ?? s.id, at: CGPoint(x: CGFloat(p.x / p.w + 1) / 2 * bounds.width, y: CGFloat(1 - p.y / p.w) / 2 * bounds.height)))
            }
        }
        if out != w.markers { w.markers = out }
    }
    private func walkClick(_ w: Walk, _ e: NSEvent) {
        let r = camera.ray(ndc: ndc(e), aspect: aspect), hit = renderer.pick(origin: r.origin, direction: r.direction, style: style)
        let kind = hit.flatMap { store.shown[$0.id]?.kind }
        var p = hit?.point
        if p == nil, r.direction.z < -0.02 { p = r.origin + r.direction * min(30, r.origin.z / -r.direction.z) }
        guard w.phase == .walking || descent == 0 else { return }
        if w.phase == .choosing {
            let z = store.compiled.building.level(dollLevel ?? "")?.elevation ?? 0
            if let p, let s = w.map.nearest(to: Vec2(Double(p.x) * 1000, Double(p.y) * 1000), z: z) { w.enter(s) }
        } else if let p, kind == nil || [.room, .slab, .site, .stair, .block].contains(kind!) {
            store.selection = []
            Task { await w.go(to: Vec2(Double(p.x) * 1000, Double(p.y) * 1000), z: Double(p.z) * 1000) }
        } else if let id = hit?.id { store.selection = store.selection == [id] ? [] : [id] }
    }
    /// By position, so that the keys work on every keyboard layout and with a Japanese input method.
    private static let walkKeys: [UInt16: Walk.Key] = [13: .forward, 126: .forward, 1: .back, 125: .back, 0: .left, 2: .right, 123: .turnLeft, 124: .turnRight, 12: .turnLeft, 14: .turnRight]
    override func keyUp(with e: NSEvent) { if let w = store.walk, let k = Self.walkKeys[e.keyCode] { w.keys.remove(k) } else { super.keyUp(with: e) } }
    override func flagsChanged(with e: NSEvent) { store.walk?.hurry = e.modifierFlags.contains(.shift); super.flagsChanged(with: e) }
    override func resignFirstResponder() -> Bool { store.walk?.keys = []; return super.resignFirstResponder() }

    func look(_ v: Camera.View) { fly(renderer.camera(v, north: store.compiled.building.site?.north ?? 90, aspect: aspect)) }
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
        if let w = store.walk, w.phase == .walking { if descent == 1 { w.turn(Double(e.deltaX) * 0.0042, Double(e.deltaY) * 0.0042) }; return }
        if store.walk != nil { finishIntro(); camera = doll }
        defer { if store.walk != nil { doll = camera; animate() } }
        if e.modifierFlags.contains(.shift) { pan(e) } else {
            camera.orthographic = false
            camera.yaw -= Float(e.deltaX) * 0.35; camera.pitch = max(-85, min(89.9, camera.pitch + Float(e.deltaY) * 0.35))
        }
        redraw()
    }
    override func mouseUp(with e: NSEvent) {
        guard !dragged else { return }
        if let w = store.walk { walkClick(w, e); return }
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
        if let w = store.walk { if w.phase == .walking { if descent == 1 { w.turn(Double(e.deltaX) * 0.0042, Double(e.deltaY) * 0.0042) }; return }; finishIntro(); camera = doll }
        defer { if store.walk != nil { doll = camera; animate() } }
        flight = nil; follows = false
        let k = 2 * camera.distance * tan(camera.fov * .pi / 360) / Float(max(1, bounds.height))
        camera.target -= camera.right * Float(e.deltaX) * k - camera.up * Float(e.deltaY) * k
        redraw()
    }
    override func scrollWheel(with e: NSEvent) {
        if let w = store.walk, w.phase == .walking { if descent == 1, e.scrollingDeltaY != 0 { w.step(Double(e.scrollingDeltaY) * (e.hasPreciseScrollingDeltas ? 6 : 60)) }; return }
        zoom(Float(exp(-e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.006 : 0.06))))
    }
    override func magnify(with e: NSEvent) {
        if let w = store.walk, w.phase == .walking { w.zoom(1 + Double(e.magnification)); return }
        zoom(1 / Float(1 + e.magnification))
    }
    private func zoom(_ f: Float) {
        if store.walk != nil { finishIntro(); doll.distance = max(3, min(400, doll.distance * f)); animate(); return }
        flight = nil; follows = false; camera.distance = max(0.5, min(400, camera.distance * f)); redraw()
    }
    override func keyDown(with e: NSEvent) {
        if let w = store.walk {
            if e.keyCode == 53 { if w.phase == .walking { w.choose() } else { store.endWalk() } }
            else if e.keyCode == 49 { if !e.isARepeat { w.toggleTour() } }
            else if let k = Self.walkKeys[e.keyCode], e.modifierFlags.intersection([.command, .control]).isEmpty { w.keys.insert(k); w.hurry = e.modifierFlags.contains(.shift); animate() }
            else { super.keyDown(with: e) }
            return
        }
        if e.keyCode == 51 || e.keyCode == 117 { store.deleteSelection() }
        else if e.keyCode == 53 { store.selection = [] }
        else if e.characters == "0" { look(.southwest) }
        else if let k = e.characters?.lowercased(), e.modifierFlags.intersection([.command, .control]).isEmpty, let t = Tool.allCases.first(where: { $0.key == k }) { store.tool = t }
        else { super.keyDown(with: e) }
    }
}

/// The drawing on paper, exactly over the model below it.
final class PlanVeil: NSView {
    private let drawing: PlanDrawing
    var top: Camera
    init(_ d: PlanDrawing, camera: Camera) { drawing = d; top = camera; super.init(frame: .zero); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ p: NSPoint) -> NSView? { nil }
    override func draw(_ r: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        g.setFillColor(CGColor(srgbRed: 0.950, green: 0.937, blue: 0.902, alpha: 1)); g.fill(bounds)
        let k = Double(bounds.height) / 2 / Double(top.distance * tan(top.fov * .pi / 360)) / 1000
        PlanPainter.draw(drawing, in: g, toView: CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: bounds.width / 2 - Double(top.target.x) * 1000 * k, ty: bounds.height / 2 - Double(top.target.y) * 1000 * k), paper: 3.4, theme: .paper)
    }
}

/// Path-traces off the main thread with its own GPU resources.
actor PhotoStudio {
    static let shared = PhotoStudio()
    private var renderer: Renderer?
    func shoot(_ c: Compiled, _ o: SolidOptions, _ camera: Camera, _ style: RenderStyle, width: Int, height: Int, samples: Int, progress: @escaping @Sendable (Double) -> Void) throws -> Data? {
        let r = try renderer ?? Renderer(); renderer = r
        r.load(c.solids(o).map { $0.opened(Double(style.open[$0.id] ?? 0)) })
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
        if walk != nil { o.roofs = true; o.ceilings = true; o.movable = true }
        else if cut == .level, let l = level, let i = levels.firstIndex(where: { $0.id == l }) { o.levels = Set(levels[...i].map(\.id)) }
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
