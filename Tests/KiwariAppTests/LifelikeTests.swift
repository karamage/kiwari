import AppKit
import CoreGraphics
import Testing
import KiwariCore
@testable import KiwariRender

/// The real-time look used for walking. Set KIWARI_SNAPSHOTS=folder to look at the pictures.
@Suite struct LifelikeTests {
    static func example(_ n: String) throws -> Compiled {
        let u = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples/\(n).kiwari")
        return Compiled(try Document(source: String(contentsOf: u, encoding: .utf8)))
    }
    static func save(_ i: CGImage, _ name: String) throws {
        if let d = ProcessInfo.processInfo.environment["KIWARI_SNAPSHOTS"] { try Renderer.png(i).write(to: URL(fileURLWithPath: d).appendingPathComponent(name + ".png")) }
    }
    /// Mean brightness 0…1 of a part of the picture, given in fractions.
    static func brightness(_ i: CGImage, _ r: CGRect) throws -> Double {
        let c = try #require(i.cropping(to: CGRect(x: r.minX * CGFloat(i.width), y: r.minY * CGFloat(i.height), width: r.width * CGFloat(i.width), height: r.height * CGFloat(i.height))))
        var px = [UInt8](repeating: 0, count: 4)
        let ctx = try #require(CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.interpolationQuality = .high; ctx.draw(c, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(Int(px[0]) + Int(px[1]) + Int(px[2])) / 765
    }

    @Test func roomsAreLitThroughTheirWindows() throws {
        guard let r = try? Renderer() else { return } // no GPU on this machine
        let c = try Self.example("house"), m = WalkMap(c)
        var o = SolidOptions(); o.ceilings = true; o.movable = true
        r.load(c.solids(o))
        var s = RenderStyle(); s.lifelike = true; s.edges = false; s.sun = SIMD3(-0.45, -0.62, 0.64)
        let t = Date()
        guard r.bakeLight(sun: s.sun, wait: true) else { return } // no ray tracing
        print("light field:", Date().timeIntervalSince(t))
        s.fieldLight = 1
        for spot in m.spots {
            let e = SIMD3(Float(spot.stand.at.x), Float(spot.stand.at.y), Float(spot.stand.z + WalkMap.eyeHeight)) / 1000
            let cam = Camera.standing(e, lookingAt: SIMD3(Float(spot.look.x) / 1000, Float(spot.look.y) / 1000, e.z - 0.2), fov: 58)
            let i = try r.image(width: 1280, height: 720, camera: cam, style: s)
            try Self.save(i, "walk-\(spot.id)")
            let b = try Self.brightness(i, CGRect(x: 0, y: 0, width: 1, height: 1))
            #expect(b > 0.2 && b < 0.85, "\(spot.id) \(b)")
        }
    }
    @Test func wallsRiseFromThePlan() throws {
        guard let r = try? Renderer() else { return }
        let c = try Self.example("house")
        var o = SolidOptions(); o.ceilings = true; o.movable = true
        r.load(c.solids(o))
        var s = RenderStyle(); s.lifelike = true; s.edges = false; s.sun = SIMD3(-0.45, -0.62, 0.64); s.clip = SIMD4(0, 0, 1, 2.0); s.riseFrom = 0.5; s.scenery = 0; s.exposure = 0.4
        let cam = Camera.framing(SIMD3(-1, -1.5, 0), SIMD3(10, 7, 2), view: .southwest, aspect: 1.6)
        for k in [Float(0), 0.3, 0.6, 1] { s.rise = k; try Self.save(try r.image(width: 960, height: 600, camera: cam, style: s), "rise-\(Int(k * 10))") }
    }
}
