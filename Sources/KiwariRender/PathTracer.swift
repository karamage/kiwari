import Foundation
import Metal
import simd
import CoreGraphics
import KiwariCore

struct PTUniforms {
    var inverseViewProjection = Float4x4(1)
    var sun = SIMD4<Float>(), skyTop = SIMD4<Float>(), skyHorizon = SIMD4<Float>(), ground = SIMD4<Float>(), clip = SIMD4<Float>()
    var width: UInt32 = 0, height: UInt32 = 0, frame: UInt32 = 0, bounces: UInt32 = 6, solidTriangles: UInt32 = 0
}

/// Progressive path tracer on Metal's hardware ray tracing API: sun, sky, glass and
/// diffuse interreflection. For presentation images straight from the model.
public final class PathTracer {
    private let renderer: Renderer
    private let pipeline: MTLComputePipelineState
    private let filter: MTLComputePipelineState

    public init(_ r: Renderer) throws {
        guard r.device.supportsRaytracing else { throw RenderError.failed("this GPU has no ray tracing") }
        renderer = r
        let lib = try r.device.makeLibrary(source: pathTracerSource, options: nil)
        guard let f = lib.makeFunction(name: "pathTrace"), let g = lib.makeFunction(name: "denoise") else { throw RenderError.failed("kernel") }
        pipeline = try r.device.makeComputePipelineState(function: f)
        filter = try r.device.makeComputePipelineState(function: g)
    }

    /// Renders the scene loaded in the renderer. `progress` gets each finished pass; return false to stop early.
    public func image(width: Int, height: Int, samples: Int, camera: Camera, style: RenderStyle, exposure: Float = 1,
                      progress: ((Int, Int) -> Bool)? = nil) throws -> CGImage {
        let dev = renderer.device, w = max(16, min(width, 4096)), h = max(16, min(height, 4096))
        guard let verts = renderer.vertices, !renderer.isEmpty else { throw RenderError.failed("nothing to render") }
        let geo = MTLAccelerationStructureTriangleGeometryDescriptor()
        geo.vertexBuffer = verts; geo.vertexStride = MemoryLayout<GPUVertex>.stride; geo.vertexFormat = .float3
        geo.triangleCount = verts.length / MemoryLayout<GPUVertex>.stride / 3
        let desc = MTLPrimitiveAccelerationStructureDescriptor(); desc.geometryDescriptors = [geo]
        let sizes = dev.accelerationStructureSizes(descriptor: desc)
        guard let accel = dev.makeAccelerationStructure(size: sizes.accelerationStructureSize), let scratch = dev.makeBuffer(length: max(16, sizes.buildScratchBufferSize), options: .storageModePrivate),
              let accum = dev.makeBuffer(length: w * h * 16, options: .storageModeShared), let guide = dev.makeBuffer(length: w * h * 16, options: .storageModeShared), let albedo = dev.makeBuffer(length: w * h * 16, options: .storageModeShared),
              let temp = dev.makeBuffer(length: w * h * 16, options: .storageModeShared), let bcb = renderer.queue.makeCommandBuffer(),
              let be = bcb.makeAccelerationStructureCommandEncoder() else { throw RenderError.failed("acceleration structure") }
        be.build(accelerationStructure: accel, descriptor: desc, scratchBuffer: scratch, scratchBufferOffset: 0)
        be.endEncoding(); bcb.commit()
        for b in [accum, guide, albedo] { memset(b.contents(), 0, b.length) }

        let p = Renderer.palette(false)
        var u = PTUniforms()
        u.inverseViewProjection = camera.matrix(aspect: Float(w) / Float(h)).inverse
        u.sun = SIMD4(normalize(style.sun), 0.012); u.skyTop = SIMD4(p.top * 1.2, 1); u.skyHorizon = SIMD4(p.horizon, 1)
        u.ground = SIMD4(p.ground * 0.82, min(-0.03, renderer.low.z)); u.clip = style.clip ?? .zero
        u.width = UInt32(w); u.height = UInt32(h); u.solidTriangles = UInt32(renderer.solidCount / 3)
        var done = 0
        while done < samples {
            guard let cb = renderer.queue.makeCommandBuffer(), let e = cb.makeComputeCommandEncoder() else { throw RenderError.failed("encoder") }
            // Small batches keep the window server responsive.
            let batch = min(samples - done, max(1, 3_000_000 / (w * h)))
            e.setComputePipelineState(pipeline); e.setBuffer(verts, offset: 0, index: 1); e.setBuffer(accum, offset: 0, index: 2); e.setAccelerationStructure(accel, bufferIndex: 3)
            e.setBuffer(guide, offset: 0, index: 4); e.setBuffer(albedo, offset: 0, index: 5)
            for _ in 0..<batch {
                u.frame = UInt32(done); done += 1
                e.setBytes(&u, length: MemoryLayout<PTUniforms>.stride, index: 0)
                e.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                e.memoryBarrier(scope: .buffers)
            }
            e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
            if let err = cb.error { throw RenderError.failed(err.localizedDescription) }
            if progress?(done, samples) == false { break }
        }
        let n = w * h
        func floats(_ b: MTLBuffer) -> UnsafeMutablePointer<SIMD4<Float>> { b.contents().bindMemory(to: SIMD4<Float>.self, capacity: n) }
        let a = floats(accum), g = floats(guide), k = floats(albedo), spp = Float(done)
        // Divide out albedo; keep a rough noise estimate in w for the filter.
        for i in 0..<n {
            let hits = max(k[i].w, 1)
            k[i] = max(k[i] / hits, SIMD4(repeating: 0.02)); g[i] /= spp
            let c = SIMD3(a[i].x, a[i].y, a[i].z) / max(a[i].w, 1) / SIMD3(k[i].x, k[i].y, k[i].z)
            a[i] = SIMD4(c, 1 / spp.squareRoot())
        }
        guard let cb = renderer.queue.makeCommandBuffer(), let e = cb.makeComputeCommandEncoder() else { throw RenderError.failed("encoder") }
        e.setComputePipelineState(filter); e.setBytes(&u, length: MemoryLayout<PTUniforms>.stride, index: 0); e.setBuffer(guide, offset: 0, index: 4)
        var from = accum, to = temp
        for var step: Int32 in [1, 2, 4, 8] {
            e.setBytes(&step, length: 4, index: 1); e.setBuffer(from, offset: 0, index: 2); e.setBuffer(to, offset: 0, index: 3)
            e.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            e.memoryBarrier(scope: .buffers)
            swap(&from, &to)
        }
        e.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        let f = floats(from)
        for i in 0..<n { f[i] *= k[i] }

        // Expose for the built surfaces, not for the sky seen through a window.
        var logs: Float = 0, count: Float = 0
        for i in stride(from: 0, to: n, by: 7) where g[i].w > 0 { logs += log(0.002 + (f[i].x * 0.3 + f[i].y * 0.6 + f[i].z * 0.1)); count += 1 }
        let mean = count > 0 ? exp(logs / count) : 0.5
        let gain = min(9, max(0.35, 0.36 / mean)) * exposure
        var out = [UInt8](repeating: 255, count: n * 4)
        for i in 0..<n {
            var c = SIMD3(f[i].x, f[i].y, f[i].z) * gain
            c = (c * (2.51 * c + 0.03)) / (c * (2.43 * c + 0.59) + 0.14)
            for j in 0..<3 {
                let v = min(1, max(0, c[j]))
                out[i * 4 + 2 - j] = UInt8((v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055) * 255 + 0.5)
            }
        }
        return try Renderer.cgImage(out, w, h)
    }
}
