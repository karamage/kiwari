import Foundation
import Metal
import simd

struct FieldUniforms { var low = SIMD4<Float>(), spacing = SIMD4<Float>(); var slices: UInt32 = 0, first: UInt32 = 0, rays: UInt32 = 0 }

/// Light arriving from six sides at a grid of points. Surfaces blend the points around them, which gives
/// rooms soft daylight at full frame rate. Computed once per model and sun position.
final class LightField: @unchecked Sendable {
    let texture: MTLTexture
    /// Corner and cell size in metres.
    let low: SIMD3<Float>, spacing: SIMD3<Float>
    private var last: MTLCommandBuffer?

    fileprivate init(_ t: MTLTexture, low: SIMD3<Float>, spacing: SIMD3<Float>) { texture = t; self.low = low; self.spacing = spacing }
    fileprivate func finish(with cb: MTLCommandBuffer) { last = cb }
    var isReady: Bool { last?.status == .completed }
    func waitUntilReady() { last?.waitUntilCompleted() }

    /// The six directions lie behind each other in z.
    static func texture(_ d: MTLDevice, _ x: Int, _ y: Int, _ z: Int) -> MTLTexture? {
        let t = MTLTextureDescriptor(); t.textureType = .type3D; t.pixelFormat = .rgba16Float
        t.width = x; t.height = y; t.depth = z * 6; t.usage = [.shaderRead, .shaderWrite]; t.storageMode = .private
        return d.makeTexture(descriptor: t)
    }
}

final class LightBaker {
    private let pipeline: MTLComputePipelineState, queue: MTLCommandQueue

    init?(_ d: MTLDevice) {
        guard d.supportsRaytracing, let l = try? d.makeLibrary(source: pathTracerSource, options: nil), let f = l.makeFunction(name: "lightField"),
              let p = try? d.makeComputePipelineState(function: f), let q = d.makeCommandQueue() else { return nil }
        pipeline = p; queue = q
    }

    func bake(_ r: Renderer, sun: SIMD3<Float>, done: (@Sendable () -> Void)?) -> LightField? {
        let low = r.focusLow - 0.7, size = r.focusHigh + 0.7 - low
        // 20 cm keeps the two sides of a partition apart. Large buildings get a coarser grid.
        let cell = max(0.2, cbrt(size.x * size.y * size.z / 160_000)), n = SIMD3<Int>(Int((size.x / cell).rounded(.up)), Int((size.y / cell).rounded(.up)), Int((size.z / cell).rounded(.up)))
        guard let verts = r.vertices, !r.isEmpty, n.x < 2048, n.y < 2048, n.z * 6 < 2048, let t = LightField.texture(r.device, n.x, n.y, n.z), let accel = r.accelerate(queue) else { return nil }
        let field = LightField(t, low: low, spacing: SIMD3(repeating: cell))
        let p = Renderer.palette(false)
        var u = PTUniforms()
        u.sun = SIMD4(normalize(sun), 0.012); u.skyTop = SIMD4(p.top * 1.2, 1); u.skyHorizon = SIMD4(p.horizon, 1); u.ground = SIMD4(p.ground * 0.5, min(-0.03, r.low.z))
        var f = FieldUniforms(low: SIMD4(low, 0), spacing: SIMD4(field.spacing, 0), slices: UInt32(n.z), first: 0, rays: 288)
        // One layer at a time, so the window keeps drawing meanwhile.
        for z in 0..<n.z {
            guard let cb = queue.makeCommandBuffer(), let e = cb.makeComputeCommandEncoder() else { return nil }
            f.first = UInt32(z)
            e.setComputePipelineState(pipeline); e.setTexture(t, index: 0)
            e.setBytes(&u, length: MemoryLayout<PTUniforms>.stride, index: 0); e.setBuffer(verts, offset: 0, index: 1)
            e.setBytes(&f, length: MemoryLayout<FieldUniforms>.stride, index: 2); e.setAccelerationStructure(accel, bufferIndex: 3)
            e.dispatchThreads(MTLSize(width: n.x, height: n.y, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            e.endEncoding()
            if z == n.z - 1 { if let done { cb.addCompletedHandler { _ in done() } }; field.finish(with: cb) }
            cb.commit()
        }
        return field
    }
}
