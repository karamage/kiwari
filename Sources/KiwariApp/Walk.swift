import SwiftUI
import KiwariCore
import KiwariMCP
import KiwariRender

/// Someone walking through the building. Knows nothing about windows or GPUs: `tick` moves time on,
/// and the 3D view draws whatever `camera` says.
@MainActor @Observable final class Walk {
    enum Phase { case choosing, walking }
    enum Key: Hashable { case forward, back, left, right, turnLeft, turnRight }
    struct Marker: Identifiable, Equatable { var id: String, title: String, at: CGPoint }

    private(set) var phase = Phase.choosing
    private(set) var map: WalkMap
    private(set) var stand: WalkMap.Stand
    private(set) var place: WalkMap.Place
    /// Radians, 0 looks along +X.
    private(set) var yaw = -Double.pi / 2
    private(set) var pitch = -0.05
    private(set) var fov = 58.0
    private(set) var touring = false
    /// Where the good spots are on screen while choosing.
    var markers: [Marker] = []

    @ObservationIgnored var keys: Set<Key> = []
    @ObservationIgnored var hurry = false
    /// Tells the view that something moves again.
    @ObservationIgnored var wake: () -> Void = {}
    /// How far each door stands open.
    @ObservationIgnored private(set) var open: [String: Float] = [:]
    @ObservationIgnored private var velocity = Vec2.zero
    @ObservationIgnored private var eye: Double
    /// The way ahead, and what to look at on arrival.
    @ObservationIgnored private var route: [WalkMap.Stand] = []
    @ObservationIgnored private var look: Vec2?
    @ObservationIgnored private var pace = 1150.0
    @ObservationIgnored private var speed = 0.0
    /// Places the tour still visits, and seconds to stay at this one.
    @ObservationIgnored private var queue: [WalkMap.Spot] = []
    @ObservationIgnored private var rest = 0.0
    /// Seconds during which the head stays where the person turned it.
    @ObservationIgnored private var glance = 0.0
    /// Counts requests, so that a slow search cannot override a newer one.
    @ObservationIgnored private var search = 0

    init(_ c: Compiled, level: String?) {
        let m = WalkMap(c)
        let l = c.building.level(level ?? "") ?? c.building.levels.first
        let z = l?.elevation ?? 0
        let p = c.plan(l?.id ?? "")?.rooms.first?.label ?? c.bounds?.center ?? .zero
        let s = m.nearest(to: p, z: z) ?? WalkMap.Stand(at: p, z: z)
        map = m; stand = s; eye = s.z + WalkMap.eyeHeight; place = m.place(s)
    }

    /// The model changed under our feet, by hand or by an agent.
    func update(_ c: Compiled) {
        map = WalkMap(c)
        stand = map.nearest(to: stand.at, z: stand.z) ?? stand
        route = []; queue = []; touring = false; search += 1
        place = map.place(stand); wake()
    }

    var camera: Camera {
        let e = SIMD3(Float(stand.at.x), Float(stand.at.y), Float(eye)) / 1000
        return .standing(e, lookingAt: e + SIMD3(Float(cos(yaw) * cos(pitch)), Float(sin(yaw) * cos(pitch)), Float(sin(pitch))), fov: Float(fov))
    }
    var title: String? { Self.title(place) }
    static func title(_ p: WalkMap.Place) -> String? {
        switch p.zone {
        case .kitchen: L("Kitchen", "キッチン")
        case .living: L("Living", "リビング")
        case .dining: L("Dining", "ダイニング")
        case nil: p.name
        }
    }
    /// For agents, so that "make this window wider" can be understood.
    var summary: String {
        guard phase == .walking else { return "choosing where to stand in 3D" }
        let compass = (yaw * 180 / .pi).rounded()
        return "walking inside the model: standing at (\(Int(stand.at.x)),\(Int(stand.at.y)))" + (place.room.map { " in room \($0)" } ?? "") + ", looking along \(Int(compass))° (0 = +X, counter-clockwise)"
    }

    // MARK: going places

    func enter(_ s: WalkMap.Spot) { enter(s.stand, look: s.look) }
    func enter(_ s: WalkMap.Stand, look: Vec2? = nil) {
        halt(); keys = []
        stand = s; eye = s.z + WalkMap.eyeHeight; pitch = -0.05; place = map.place(s)
        if let l = look ?? map.spots.filter({ $0.place.room == place.room }).first?.look, l.distance(to: s.at) > 1 { yaw = (l - s.at).angle }
        phase = .walking; wake()
    }
    /// Back to the model from above.
    func choose() { halt(); keys = []; phase = .choosing; wake() }
    private func halt() { route = []; queue = []; touring = false; look = nil; rest = 0; velocity = .zero; speed = 0; search += 1 }

    /// Walks to a point on the floor, around whatever is in the way.
    func go(to p: Vec2, z: Double) async { queue = []; touring = false; await travel(to: p, z: z, look: nil) }
    private func travel(to p: Vec2, z: Double, look: Vec2?) async {
        guard let goal = map.nearest(to: p, z: z) ?? map.nearest(to: p, z: stand.z) else { rest = 0.4; return }
        search += 1
        let ticket = search, m = map, from = stand
        let r = await Task.detached(priority: .userInitiated) { m.route(from: from, to: goal) }.value
        // Something else was asked for in the meantime.
        guard ticket == search, r.count > 1 else { if ticket == search { rest = 0.4 }; return }
        let length = zip(r, r.dropFirst()).reduce(0) { $0 + $1.0.at.distance(to: $1.1.at) }
        route = Array(r.dropFirst()); self.look = look; pace = min(2600, max(1150, length / 7)); wake()
    }

    func toggleTour() {
        if touring { halt(); wake(); return }
        let all = map.tour(from: stand)
        guard !all.isEmpty else { return }
        halt()
        if phase == .choosing {
            // Start in the kitchen where there is one: that is the question people ask.
            let here = all.filter { $0.place.level == place.level }
            let first = here.first { $0.place.zone == .kitchen } ?? here.first ?? all[0]
            enter(first); queue = map.tour(from: first.stand).filter { $0.id != first.id }
        } else { queue = all.filter { $0.stand.at.distance(to: stand.at) > 300 || abs($0.stand.z - stand.z) > 300 } }
        touring = true; rest = 2.2; wake()
    }

    func turn(_ dx: Double, _ dy: Double) {
        yaw = remainder(yaw + dx, 2 * .pi); pitch = max(-1.3, min(1.3, pitch + dy)); glance = 1.6; wake()
    }
    func zoom(_ f: Double) { fov = max(28, min(85, fov / f)); wake() }
    /// Steps forward by mm, for the scroll wheel.
    func step(_ d: Double) { halt(); stand = map.move(stand, by: .polar(yaw, max(-400, min(400, d)))); place = map.place(stand); wake() }

    // MARK: time

    /// Moves on by `dt` seconds. False once everything has come to rest.
    @discardableResult func tick(_ dt: Double) -> Bool {
        guard phase == .walking, dt > 0 else { return phase == .walking }
        var busy = false
        func has(_ k: Key) -> Double { keys.contains(k) ? 1 : 0 }
        let ahead = has(.forward) - has(.back), aside = has(.right) - has(.left), spin = has(.turnLeft) - has(.turnRight)
        if ahead != 0 || aside != 0 || spin != 0, !route.isEmpty || touring { halt() }
        if spin != 0 { yaw = remainder(yaw + spin * 1.7 * dt, 2 * .pi); busy = true }

        let wish = Vec2(ahead, -aside), goal = wish.length > 0 ? wish.normalized.rotated(yaw) * (hurry ? 2900 : 1450) : .zero
        velocity = velocity + (goal - velocity) * (1 - exp(-dt * 11))
        if velocity.length > 4 { stand = map.move(stand, by: velocity * dt); busy = true } else { velocity = .zero }

        if !route.isEmpty { follow(dt); busy = true }
        else if let l = look {
            busy = true
            if l.distance(to: stand.at) < 1 || face((l - stand.at).angle, dt) { look = nil }
        }
        if touring, route.isEmpty {
            busy = true; rest -= dt
            if rest <= 0 {
                if queue.isEmpty { touring = false }
                else {
                    let n = queue.removeFirst()
                    rest = .infinity
                    Task { await travel(to: n.stand.at, z: n.stand.z, look: n.look) }
                }
            }
        }
        glance = max(0, glance - dt)
        let up = stand.z + WalkMap.eyeHeight
        if abs(up - eye) > 1 { eye += (up - eye) * (1 - exp(-dt * 8)); busy = true } else { eye = up }
        for p in map.passages {
            let near = abs(p.z - stand.z) < 700 && p.at.distance(to: stand.at) < (p.isDoor ? 1350 : 950)
            let was = open[p.id] ?? 0, now = max(0, min(1, was + Float(dt) * (near ? 2 : -1.4)))
            if now != was { open[p.id] = now == 0 ? nil : now; busy = true }
        }
        let here = map.place(stand)
        if here != place { place = here }
        return busy
    }
    /// Turns towards an angle. True once it is there.
    private func face(_ a: Double, _ dt: Double) -> Bool {
        guard glance <= 0 else { return false }
        let d = remainder(a - yaw, 2 * .pi)
        yaw = remainder(yaw + d * (1 - exp(-dt * 2.4)), 2 * .pi)
        pitch += (-0.05 - pitch) * (1 - exp(-dt * 1.5))
        return abs(d) < 0.01
    }
    private func follow(_ dt: Double) {
        let left = zip([stand] + route, route).reduce(0) { $0 + $1.0.at.distance(to: $1.1.at) }
        // Set off and stop gently.
        speed += (min(pace, 220 + left * 1.5) - speed) * (1 - exp(-dt * 4))
        var d = speed * dt
        while d > 0, let n = route.first {
            let l = n.at.distance(to: stand.at)
            if l <= d {
                stand = map.stand(at: n.at, from: stand.z) ?? n
                route.removeFirst(); d -= l
            } else {
                let p = stand.at.lerp(n.at, d / l)
                stand = .init(at: p, z: map.floor(at: p, from: stand.z) ?? stand.z); d = 0
            }
        }
        // Look where the path leads, and at the end at what there is to see.
        var aim = stand.at, reach = 1100.0
        for n in route {
            let l = n.at.distance(to: aim)
            if l >= reach { aim = aim.lerp(n.at, reach / l); reach = 0; break }
            aim = n.at; reach -= l
        }
        if let l = look, left < 1500 { aim = l }
        if aim.distance(to: stand.at) > 60 { _ = face((aim - stand.at).angle, dt) }
        if route.isEmpty { speed = 0; if touring { rest = 3 } }
    }
}

// MARK: - what is on screen

struct WalkOverlay: View {
    @Bindable var store: Store
    let walk: Walk
    @State private var sun = false
    /// The words come once the model stands beside them.
    @State private var ready = false
    private static let ink = Color(red: 0.08, green: 0.24, blue: 0.20)

    var body: some View {
        ZStack {
            if walk.phase == .choosing { choosing.transition(.opacity) } else { walking.transition(.opacity) }
        }
        .animation(.easeInOut(duration: 0.35), value: walk.phase)
        .overlay(alignment: .topTrailing) { bar.padding(12) }
    }

    private var bar: some View {
        HStack(spacing: 2) {
            if walk.phase == .walking { BarButton(symbol: "view.3d", help: L("Choose another place  Esc", "場所を選び直す  Esc")) { walk.choose() } }
            BarButton(symbol: walk.touring ? "pause.fill" : "play.fill", help: walk.touring ? L("Stop here", "ここで止まる") : L("Show me around", "おまかせで歩く"), active: walk.touring, tint: Palette.agent) { walk.toggleTour() }
            BarButton(symbol: "sun.max", help: L("Sun", "日射"), active: sun) { sun.toggle() }.popover(isPresented: $sun) { SunPanel(store: store) }
            if walk.phase == .walking { BarButton(symbol: "camera.fill", help: L("Take a photo ⇧⌘P", "写真のように描画 ⇧⌘P")) { store.takePhoto() } }
            BarButton(symbol: "xmark", help: L("Back to drafting", "図面に戻る")) { store.endWalk() }
        }.padding(4).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
    }

    private var choosing: some View {
        ZStack(alignment: .topLeading) {
            ForEach(walk.markers) { m in
                Button { if let s = walk.map.spots.first(where: { $0.id == m.id }) { walk.enter(s) } } label: { SpotMarker(title: m.title) }
                    .buttonStyle(.plain).position(m.at).help(L("Stand here", "ここに立つ"))
            }
            VStack(alignment: .leading, spacing: 14) {
                Text(L("Where would you\nlike to stand?", "どこに\n立ちますか？")).font(.system(size: 34, weight: .bold, design: .serif)).lineSpacing(6).foregroundStyle(Self.ink)
                Text(L("Click a mark or any floor. Drag to turn the model.", "印か床をクリック。ドラッグで模型を回せます。")).font(.system(size: 12.5)).foregroundStyle(Self.ink.opacity(0.75))
                if store.levels.count > 1 {
                    HStack(spacing: 4) {
                        ForEach(store.levels) { l in
                            Button { store.level = l.id } label: {
                                Text(l.name).font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 12).padding(.vertical, 6)
                                    .foregroundStyle(store.level == l.id ? .white : Self.ink).background(RoundedRectangle(cornerRadius: 6).fill(store.level == l.id ? Self.ink : Self.ink.opacity(0.08))).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                if !walk.map.spots.isEmpty {
                    Button { walk.toggleTour() } label: {
                        Label(L("Show me around", "おまかせで歩く"), systemImage: "figure.walk").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 10).background(RoundedRectangle(cornerRadius: 7).fill(Self.ink)).contentShape(Rectangle())
                    }.buttonStyle(.plain).padding(.top, 4)
                }
            }.padding(32).opacity(ready ? 1 : 0)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onChange(of: walk.markers.isEmpty) { _, none in if !none { withAnimation(.easeOut(duration: 0.4)) { ready = true } } }
            // A storey without rooms has no marks, but still needs its buttons.
            .task { try? await Task.sleep(for: .seconds(2.4)); withAnimation(.easeOut(duration: 0.4)) { ready = true } }
    }

    private var walking: some View {
        ZStack {
            LinearGradient(colors: [.clear, .black.opacity(0.42)], startPoint: .init(x: 0.5, y: 0.78), endPoint: .bottom).allowsHitTesting(false)
            VStack { Spacer(); HStack(alignment: .bottom) { label; Spacer(); MiniPlan(store: store, walk: walk) } }.padding(22)
            VStack { Spacer(); WalkHint() }.padding(.bottom, 24).allowsHitTesting(false)
        }
    }
    @ViewBuilder private var label: some View {
        if let t = walk.title {
            HStack(spacing: 11) {
                Circle().fill(Palette.agent).frame(width: 9, height: 9)
                Text(t).font(.system(size: 25, weight: .semibold, design: .serif)).foregroundStyle(.white).shadow(color: .black.opacity(0.5), radius: 5, y: 1).contentTransition(.opacity)
            }.animation(.easeInOut(duration: 0.3), value: t).allowsHitTesting(false)
        }
    }
}

struct SpotMarker: View {
    var title: String
    @State private var hover = false
    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: "eye").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).frame(width: 34, height: 34)
                .background(Circle().fill(Palette.agent)).overlay(Circle().stroke(.white, lineWidth: 2)).shadow(color: .black.opacity(0.28), radius: 5, y: 2)
            Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize().foregroundStyle(.black.opacity(0.8)).padding(.horizontal, 7).padding(.vertical, 2.5).background(Capsule().fill(.white.opacity(0.92)))
        }.scaleEffect(hover ? 1.14 : 1).animation(.spring(duration: 0.22), value: hover).onHover { hover = $0 }.contentShape(Rectangle())
    }
}

/// How to move, for the first few seconds.
struct WalkHint: View {
    static let text = L("WASD or arrows to walk · drag to look · click a floor to go there · Space for a tour · Esc to go back", "WASD・矢印で歩く　ドラッグで見回す　床をクリックでそこへ　Space でおまかせ　Esc で戻る")
    @State private var shown = true
    var body: some View {
        Text(Self.text)
            .font(.system(size: 12, weight: .medium)).foregroundStyle(.white).padding(.horizontal, 14).padding(.vertical, 7).background(Capsule().fill(.black.opacity(0.5)))
            .opacity(shown ? 1 : 0).task { try? await Task.sleep(for: .seconds(7)); withAnimation(.easeOut(duration: 0.8)) { shown = false } }
    }
}

/// The plan in the corner: where you are, which way you look. Click it to walk there.
struct MiniPlan: View {
    let store: Store, walk: Walk
    @State private var drawn: (key: String, image: CGImage, bounds: Bounds2)?

    var body: some View {
        let key = "\(store.version)|\(walk.place.level)"
        ZStack {
            if let d = drawn {
                let k = min(216 / d.bounds.size.x, 160 / d.bounds.size.y), size = CGSize(width: d.bounds.size.x * k, height: d.bounds.size.y * k)
                Image(decorative: d.image, scale: 1).resizable().interpolation(.high).frame(width: size.width, height: size.height)
                    .overlay { Canvas { g, _ in Self.draw(walk, d.bounds, k, in: g) } }
                    .contentShape(Rectangle())
                    .onTapGesture { p in
                        let q = Vec2(d.bounds.min.x + p.x / k, d.bounds.max.y - p.y / k), z = store.compiled.building.level(walk.place.level)?.elevation ?? walk.stand.z
                        Task { await walk.go(to: q, z: z) }
                    }
                    .clipped().padding(7).background(RoundedRectangle(cornerRadius: 7).fill(Color.white)).shadow(color: .black.opacity(0.35), radius: 9, y: 3)
                    .help(L("Click to walk there", "クリックでそこへ歩きます"))
            }
        }
        .accessibilityLabel(L("Where you are on the plan", "平面図上の現在地"))
        .task(id: key) {
            var o = PlanDrawing.Options(); o.dimensions = false; o.labels = false; o.grids = false; o.site = false; o.notes = false
            guard var d = PlanDrawing(store.compiled, level: walk.place.level, options: o), let b = store.compiled.bounds else { drawn = nil; return }
            // The house, not the whole garden.
            d.bounds = b.inset(by: -200)
            guard let i = try? PlanPainter.image(d, width: 720) else { drawn = nil; return }
            drawn = (key, i, d.bounds.inset(by: -400))
        }
    }
    private static func draw(_ w: Walk, _ b: Bounds2, _ k: Double, in g: GraphicsContext) {
        let c = CGPoint(x: (w.stand.at.x - b.min.x) * k, y: (b.max.y - w.stand.at.y) * k), r = 46.0, half = 0.55
        var cone = Path(); cone.move(to: c)
        cone.addArc(center: c, radius: r, startAngle: .radians(-w.yaw - half), endAngle: .radians(-w.yaw + half), clockwise: false); cone.closeSubpath()
        g.fill(cone, with: .radialGradient(Gradient(colors: [Palette.agent.opacity(0.75), Palette.agent.opacity(0.05)]), center: c, startRadius: 0, endRadius: r))
        let dot = Path(ellipseIn: CGRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10))
        g.fill(dot, with: .color(Palette.agent)); g.stroke(dot, with: .color(.white), lineWidth: 1.8)
    }
}
