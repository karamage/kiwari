import Foundation
import Metal
import simd
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import KiwariCore

public struct RenderStyle: Sendable, Equatable {
    public enum Mode: String, CaseIterable, Sendable { case shaded, clay, xray }
    public var mode = Mode.shaded
    public var edges = true
    public var shadows = true
    public var ground = true
    public var dark = false
    /// Plain white background for print.
    public var paper = false
    /// Towards the sun.
    public var sun = SIMD3<Float>(-0.45, -0.62, 0.64)
    /// Keeps `n·p <= d` (metres) and paints the cut solid.
    public var clip: SIMD4<Float>?
    /// Tint per element id, e.g. selection or diff colours. Alpha is strength.
    public var tints: [String: SIMD4<Float>] = [:]
    /// Elements drawn faintly.
    public var ghosts: Set<String> = []
    public var hidden: Set<String> = []
    public var edgeWidth: Float = 0.8
    /// Wood grain, tatami, foliage, sky and soft light, for looking around rather than drafting.
    public var lifelike = false
    /// How much of the baked light field to use, 0…1. Needs `Renderer.bakeLight`.
    public var fieldLight: Float = 0
    public var exposure: Float = 0.7
    /// 1 for a garden and sky around the building, 0 for the plain backdrop of a model photo.
    public var scenery: Float = 1
    /// Elements grow out of the plan at height `riseFrom` (metres): 0 flat, 1 built.
    public var rise: Float = 1
    public var riseFrom: Float = 0
    /// How far doors and sashes stand open, 0…1, per element id.
    public var open: [String: Float] = [:]
    public init() {}
}

struct GPUVertex { var position: SIMD4<Float>, normal: SIMD4<Float>, color: SIMD4<Float> }
struct GPUEdge { var a: SIMD4<Float>, b: SIMD4<Float> }
struct ElementStyle { var tint: SIMD4<Float>, params: SIMD4<Float>, motion = SIMD4<Float>() }
struct Uniforms {
    var viewProjection = Float4x4(1), inverseViewProjection = Float4x4(1), lightMatrix = Float4x4(1)
    var eye = SIMD4<Float>(), sun = SIMD4<Float>(), clip = SIMD4<Float>()
    var skyTop = SIMD4<Float>(), skyHorizon = SIMD4<Float>(), groundColor = SIMD4<Float>(), edgeColor = SIMD4<Float>(), pocheColor = SIMD4<Float>()
    var flags = SIMD4<Float>(), viewport = SIMD4<Float>(), sceneCenter = SIMD4<Float>()
    var probeLow = SIMD4<Float>(), probeSpacing = SIMD4<Float>(repeating: 1), look = SIMD4<Float>()
}

public enum RenderError: Error { case noGPU, failed(String) }

/// Rasteriser for the viewport and for offscreen images. No window needed, so agents
/// and the CLI see exactly what the person sees.
public final class Renderer {
    public static let colorFormat = MTLPixelFormat.bgra8Unorm_srgb
    public static let depthFormat = MTLPixelFormat.depth32Float_stencil8
    static let shadowFormat = MTLPixelFormat.depth32Float
    public static let samples = 4

    public let device: MTLDevice
    let queue: MTLCommandQueue
    private let background, surface, glass, edge, shadow, capCount, cap: MTLRenderPipelineState
    private let depthWrite, depthRead, countState, capState: MTLDepthStencilState
    private let shadowMap: MTLTexture

    /// Light for walking around, and the one still being computed.
    private var field: LightField?, nextField: LightField?
    private let noField: MTLTexture
    private lazy var fieldBaker = LightBaker(device)

    // Scene
    private var motions: [Motion?] = [], heights: [Float] = [], delays: [Float] = []
    public private(set) var ids: [String] = []
    private(set) var solidCount = 0
    private var opaqueCount = 0, vertexCount = 0, edgeCount = 0
    private(set) var vertices: MTLBuffer?
    private var edges: MTLBuffer?
    /// Bounds in metres.
    public private(set) var low = SIMD3<Float>(repeating: 0), high = SIMD3<Float>(repeating: 1)
    /// Bounds without site and planting: what a camera should frame.
    public private(set) var focusLow = SIMD3<Float>(repeating: 0), focusHigh = SIMD3<Float>(repeating: 1)
    private var groundHeight: Float = 0
    public var isEmpty: Bool { vertexCount == 0 }

    public init() throws {
        guard let d = MTLCreateSystemDefaultDevice(), let q = d.makeCommandQueue() else { throw RenderError.noGPU }
        device = d; queue = q
        let lib = try d.makeLibrary(source: shaderSource, options: nil)
        func pipeline(_ v: String, _ f: String?, blend: Bool, shadow: Bool = false) throws -> MTLRenderPipelineState {
            let p = MTLRenderPipelineDescriptor()
            p.vertexFunction = lib.makeFunction(name: v)
            p.fragmentFunction = f.flatMap { lib.makeFunction(name: $0) }
            p.depthAttachmentPixelFormat = shadow ? Self.shadowFormat : Self.depthFormat
            if !shadow {
                p.stencilAttachmentPixelFormat = Self.depthFormat
                p.rasterSampleCount = Self.samples
                p.colorAttachments[0].pixelFormat = Self.colorFormat
                if f == "capCountFragment" { p.colorAttachments[0].writeMask = [] }
                if blend {
                    let c = p.colorAttachments[0]!
                    c.isBlendingEnabled = true
                    c.sourceRGBBlendFactor = .sourceAlpha; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                }
            }
            return try d.makeRenderPipelineState(descriptor: p)
        }
        background = try pipeline("fullVertex", "backgroundFragment", blend: false)
        surface = try pipeline("surfaceVertex", "surfaceFragment", blend: false)
        glass = try pipeline("surfaceVertex", "surfaceFragment", blend: true)
        edge = try pipeline("edgeVertex", "edgeFragment", blend: true)
        shadow = try pipeline("shadowVertex", "shadowFragment", blend: false, shadow: true)
        capCount = try pipeline("capCountVertex", "capCountFragment", blend: false)
        cap = try pipeline("capVertex", "capFragment", blend: false)
        func depth(_ write: Bool) -> MTLDepthStencilState {
            let s = MTLDepthStencilDescriptor(); s.depthCompareFunction = .lessEqual; s.isDepthWriteEnabled = write
            return d.makeDepthStencilState(descriptor: s)!
        }
        depthWrite = depth(true); depthRead = depth(false)
        let count = MTLDepthStencilDescriptor(); count.depthCompareFunction = .always
        count.frontFaceStencil = MTLStencilDescriptor(); count.frontFaceStencil.depthStencilPassOperation = .decrementWrap
        count.backFaceStencil = MTLStencilDescriptor(); count.backFaceStencil.depthStencilPassOperation = .incrementWrap
        countState = d.makeDepthStencilState(descriptor: count)!
        let fill = MTLDepthStencilDescriptor(); fill.depthCompareFunction = .lessEqual; fill.isDepthWriteEnabled = true
        let nonzero = MTLStencilDescriptor(); nonzero.stencilCompareFunction = .notEqual
        fill.frontFaceStencil = nonzero; fill.backFaceStencil = nonzero
        capState = d.makeDepthStencilState(descriptor: fill)!
        let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.shadowFormat, width: 2048, height: 2048, mipmapped: false)
        t.usage = [.renderTarget, .shaderRead]; t.storageMode = .private
        guard let m = d.makeTexture(descriptor: t) else { throw RenderError.failed("shadow map") }
        shadowMap = m
        guard let n = LightField.texture(d, 1, 1, 1) else { throw RenderError.failed("light field") }
        noField = n
    }

    static func linear(_ c: (r: Double, g: Double, b: Double)) -> SIMD3<Float> {
        SIMD3(Float(pow(c.r, 2.2)), Float(pow(c.g, 2.2)), Float(pow(c.b, 2.2)))
    }
    static func linear(_ c: RGBA) -> SIMD3<Float> { linear((c.r, c.g, c.b)) }

    /// Which pattern of `materialSource` a material wears.
    private static func pattern(_ material: String, _ kind: Kind) -> Float {
        switch material {
        case "wood", "darkwood": kind == .room || kind == .slab ? 1 : 2
        case "cedar": kind == .slab || kind == .room ? 13 : 2
        case "tatami": 3; case "tile": 4; case "grass": 5; case "gravel": 6; case "leaf": 7; case "fabric", "leather": 8
        case "plaster", "white": 9; case "stone", "concrete": 10; case "brick": 11; case "water": 12
        default: 0
        }
    }

    /// Uploads geometry. Opaque triangles first, glass after.
    public func load(_ meshes: [ElementMesh]) {
        ids = meshes.map(\.id); motions = meshes.map(\.motion)
        heights = []; delays = []
        // Closed building solids come first: they are the ones a section fills in.
        var solid: [GPUVertex] = [], loose: [GPUVertex] = [], clear: [GPUVertex] = [], lines: [GPUEdge] = []
        var lo = SIMD3<Float>(repeating: .infinity), hi = -lo, flo = lo, fhi = hi
        for (i, e) in meshes.enumerated() {
            let w = Float(i)
            let closed = [.wall, .slab, .column, .beam, .roof, .stair, .block, .site].contains(e.kind)
            let framed = e.kind != .site && !(e.kind == .item && e.parts.contains { $0.material == "leaf" })
            // Floors are the plan itself.
            heights.append(e.kind == .room ? -.infinity : Float((e.parts.flatMap { $0.mesh.positions.map(\.z) }.min() ?? 0) / 1000))
            // Walls first, then what hangs in them, then furniture piece by piece.
            delays.append([.wall, .column, .beam].contains(e.kind) ? 0 : [.door, .window].contains(e.kind) ? 0.12 : e.kind == .item ? 0.3 + 0.25 * Float(i % 7) / 7 : 0.2)
            for part in e.parts {
                let m = Material.named(part.material), c = SIMD4(Self.linear(m.color), Float(m.alpha)), pattern = Self.pattern(part.material, e.kind)
                var out: [GPUVertex] = []
                out.reserveCapacity(part.mesh.positions.count)
                for (k, p) in part.mesh.positions.enumerated() {
                    let n = part.mesh.normals[k / 3]
                    let q = SIMD3(Float(p.x / 1000), Float(p.y / 1000), Float(p.z / 1000))
                    lo = min(lo, q); hi = max(hi, q)
                    if framed { flo = min(flo, q); fhi = max(fhi, q) }
                    out.append(GPUVertex(position: SIMD4(q, w), normal: SIMD4(Float(n.x), Float(n.y), Float(n.z), Float(m.roughness) + pattern), color: c))
                }
                if m.alpha < 0.9 { clear += out } else if closed { solid += out } else { loose += out }
                for (a, b) in part.mesh.edges {
                    lines.append(GPUEdge(a: SIMD4(Float(a.x / 1000), Float(a.y / 1000), Float(a.z / 1000), w), b: SIMD4(Float(b.x / 1000), Float(b.y / 1000), Float(b.z / 1000), 0)))
                }
            }
        }
        solidCount = solid.count; solid += loose
        opaqueCount = solid.count; vertexCount = solid.count + clear.count; edgeCount = lines.count
        solid += clear
        vertices = solid.isEmpty ? nil : device.makeBuffer(bytes: solid, length: MemoryLayout<GPUVertex>.stride * solid.count)
        edges = lines.isEmpty ? nil : device.makeBuffer(bytes: lines, length: MemoryLayout<GPUEdge>.stride * lines.count)
        if vertexCount == 0 { lo = SIMD3(repeating: 0); hi = SIMD3(10, 8, 3) }
        if flo.x > fhi.x { flo = lo; fhi = hi }
        low = lo; high = hi; focusLow = flo; focusHigh = fhi
        groundHeight = min(-0.03, lo.z)
    }

    static func palette(_ dark: Bool) -> (top: SIMD3<Float>, horizon: SIMD3<Float>, ground: SIMD3<Float>) {
        dark ? (linear(RGBA(0x2B323B)), linear(RGBA(0x1C2127)), linear(RGBA(0x2A3037))) : (linear(RGBA(0x7FAEDB)), linear(RGBA(0xE9EFF3)), linear(RGBA(0xDAD7CE)))
    }

    private func uniforms(_ camera: Camera, _ s: RenderStyle, _ size: SIMD2<Float>, scale: Float) -> Uniforms {
        var u = Uniforms()
        u.viewProjection = camera.matrix(aspect: size.x / size.y)
        u.inverseViewProjection = u.viewProjection.inverse
        let c = (low + high) / 2, r = max(2, length(high - low) / 2)
        let sun = normalize(s.sun), up: SIMD3<Float> = abs(sun.z) > 0.95 ? SIMD3(0, 1, 0) : SIMD3(0, 0, 1)
        let x = normalize(cross(up, sun)), y = cross(sun, x)
        // Orthographic light fitted to the scene's bounding sphere.
        u.lightMatrix = Float4x4(rows: [SIMD4(x / r, -dot(x, c) / r), SIMD4(y / r, -dot(y, c) / r), SIMD4(-sun / (2 * r), dot(sun, c) / (2 * r) + 0.5), SIMD4(0, 0, 0, 1)])
        let p = s.paper ? (top: SIMD3<Float>(repeating: 1), horizon: SIMD3<Float>(repeating: 1), ground: SIMD3<Float>(repeating: 1)) : Self.palette(s.dark)
        u.eye = SIMD4(camera.eye, 1); u.sun = SIMD4(sun, 0); u.clip = s.clip ?? .zero
        u.skyTop = SIMD4(p.top, 1); u.skyHorizon = SIMD4(p.horizon, 1); u.groundColor = SIMD4(p.ground, s.ground ? 1 : 0)
        u.edgeColor = s.dark && s.mode == .xray ? SIMD4(0.6, 0.75, 0.9, 0.8) : SIMD4(0.012, 0.014, 0.018, s.edges ? 0.85 : 0)
        u.pocheColor = SIMD4(Self.linear(s.dark ? RGBA(0xD8DEE6) : RGBA(0x33363B)), 1)
        u.flags = SIMD4(s.shadows && sun.z > 0.02 ? 1 : 0, s.mode == .clay ? 1 : 0, s.clip == nil ? 0 : 1, camera.orthographic ? 1 : 0)
        u.viewport = SIMD4(size.x, size.y, s.edgeWidth * scale, groundHeight)
        u.sceneCenter = SIMD4(c, max(6, r))
        if camera.orthographic { u.sceneCenter = SIMD4(camera.target, max(6, r)) }
        u.look = SIMD4(s.lifelike ? 1 : 0, s.exposure, s.scenery, 0)
        if let f = field { u.probeLow = SIMD4(f.low, s.fieldLight); u.probeSpacing = SIMD4(f.spacing, 0) }
        return u
    }

    public func commandBuffer() -> MTLCommandBuffer? { queue.makeCommandBuffer() }

    /// Encodes a frame. `scale` is pixels per point.
    public func encode(_ cb: MTLCommandBuffer, pass: MTLRenderPassDescriptor, size: CGSize, camera: Camera, style: RenderStyle, scale: Float = 2) {
        if let f = nextField, f.isReady { field = f; nextField = nil }
        var u = uniforms(camera, style, SIMD2(Float(size.width), Float(size.height)), scale: scale)
        let styles = ids.enumerated().map { i, id -> ElementStyle in
            let t = style.tints[id] ?? .zero
            if style.hidden.contains(id) { return ElementStyle(tint: .zero, params: .zero) }
            let ghost = style.ghosts.contains(id) || (style.mode == .xray && t.w < 0.3)
            var motion = SIMD4<Float>(), up: Float = 1
            if let m = motions[i], let k = style.open[id], k > 0 {
                switch m {
                case .swing(let p, let a): motion = SIMD4(Float(p.x / 1000), Float(p.y / 1000), Float(a) * k, 1)
                case .slide(let d): motion = SIMD4(Float(d.x / 1000) * k, Float(d.y / 1000) * k, 0, 0)
                }
            }
            // Upper storeys stay where they are: the cut hides them.
            if style.rise < 1, heights[i] > style.riseFrom - 0.05, heights[i] < style.clip?.w ?? .infinity {
                let k = min(1, max(0, (style.rise - delays[i]) / 0.45))
                up = max(0.002, k * k * (3 - 2 * k))
            }
            return ElementStyle(tint: t, params: SIMD4(ghost ? 0.16 : 1, ghost ? 0.5 : 1, up, style.riseFrom), motion: motion)
        }
        let anyGhost = styles.contains { $0.params.x < 1 && $0.params.x > 0 }
        let styleBuffer = styles.isEmpty ? nil : device.makeBuffer(bytes: styles, length: MemoryLayout<ElementStyle>.stride * styles.count)

        let sp = MTLRenderPassDescriptor()
        sp.depthAttachment.texture = shadowMap; sp.depthAttachment.loadAction = .clear; sp.depthAttachment.storeAction = .store; sp.depthAttachment.clearDepth = 1
        if let e = cb.makeRenderCommandEncoder(descriptor: sp) {
            if u.flags.x > 0.5, let v = vertices, opaqueCount > 0 {
                e.setRenderPipelineState(shadow); e.setDepthStencilState(depthWrite); e.setDepthBias(1.5, slopeScale: 2, clamp: 0.01)
                e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
                e.setVertexBuffer(v, offset: 0, index: 1); e.setVertexBuffer(styleBuffer, offset: 0, index: 2)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: opaqueCount)
            }
            e.endEncoding()
        }
        guard let e = cb.makeRenderCommandEncoder(descriptor: pass) else { return }
        e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 0)
        e.setFragmentTexture(shadowMap, index: 0); e.setFragmentTexture(field?.texture ?? noField, index: 1)
        e.setRenderPipelineState(background); e.setDepthStencilState(depthWrite)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if let v = vertices {
            e.setVertexBuffer(v, offset: 0, index: 1); e.setVertexBuffer(styleBuffer, offset: 0, index: 2); e.setFragmentBuffer(styleBuffer, offset: 0, index: 2)
            if anyGhost {
                // Solid elements first, then everything translucent on top without writing depth.
                e.setRenderPipelineState(glass)
                e.setDepthStencilState(depthWrite); drawSolid(e, styles, ghost: false)
                e.setDepthStencilState(depthRead); drawSolid(e, styles, ghost: true)
            } else {
                e.setRenderPipelineState(surface); e.setDepthStencilState(depthWrite)
                if opaqueCount > 0 { e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: opaqueCount) }
            }
            if style.clip != nil, solidCount > 0 {
                e.setCullMode(.none); e.setFrontFacing(.counterClockwise)
                e.setRenderPipelineState(capCount); e.setDepthStencilState(countState)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: solidCount)
                e.setRenderPipelineState(cap); e.setDepthStencilState(capState); e.setStencilReferenceValue(0)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            }
            if style.edges || style.mode == .xray, let l = edges {
                e.setRenderPipelineState(edge); e.setDepthStencilState(depthRead)
                e.setVertexBuffer(l, offset: 0, index: 1)
                e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6, instanceCount: edgeCount)
                e.setVertexBuffer(v, offset: 0, index: 1)
            }
            if vertexCount > opaqueCount {
                e.setRenderPipelineState(glass); e.setDepthStencilState(depthRead)
                e.drawPrimitives(type: .triangle, vertexStart: opaqueCount, vertexCount: vertexCount - opaqueCount)
            }
        }
        e.endEncoding()
    }

    /// Draws contiguous runs of opaque triangles whose element is (or is not) a ghost.
    private func drawSolid(_ e: MTLRenderCommandEncoder, _ styles: [ElementStyle], ghost: Bool) {
        guard let v = vertices else { return }
        let p = v.contents().bindMemory(to: GPUVertex.self, capacity: vertexCount)
        var start = 0
        while start < opaqueCount {
            let id = p[start].position.w
            var end = start
            while end < opaqueCount, p[end].position.w == id { end += 3 }
            if (styles[Int(id)].params.x < 1) == ghost { e.drawPrimitives(type: .triangle, vertexStart: start, vertexCount: end - start) }
            start = end
        }
    }

    /// Starts computing how light spreads through the loaded scene. The result is used from the first frame after it
    /// is done; until then the previous one stays. False when this GPU cannot do it.
    @discardableResult
    public func bakeLight(sun: SIMD3<Float>, wait: Bool = false, done: (@Sendable () -> Void)? = nil) -> Bool {
        guard let f = fieldBaker?.bake(self, sun: sun, done: done) else { return false }
        nextField = f
        if wait { f.waitUntilReady() }
        return true
    }
    /// Builds the ray tracing structure of the loaded scene.
    func accelerate(_ queue: MTLCommandQueue) -> MTLAccelerationStructure? {
        guard let v = vertices, vertexCount > 0 else { return nil }
        let geo = MTLAccelerationStructureTriangleGeometryDescriptor()
        geo.vertexBuffer = v; geo.vertexStride = MemoryLayout<GPUVertex>.stride; geo.vertexFormat = .float3; geo.triangleCount = vertexCount / 3
        let desc = MTLPrimitiveAccelerationStructureDescriptor(); desc.geometryDescriptors = [geo]
        let sizes = device.accelerationStructureSizes(descriptor: desc)
        guard let accel = device.makeAccelerationStructure(size: sizes.accelerationStructureSize), let scratch = device.makeBuffer(length: max(16, sizes.buildScratchBufferSize), options: .storageModePrivate),
              let cb = queue.makeCommandBuffer(), let e = cb.makeAccelerationStructureCommandEncoder() else { return nil }
        e.build(accelerationStructure: accel, descriptor: desc, scratchBuffer: scratch, scratchBufferOffset: 0)
        e.endEncoding(); cb.commit()
        return accel
    }

    public func camera(_ view: Camera.View, north: Double = 90, aspect: Float = 1.5) -> Camera {
        .framing(focusLow, focusHigh, view: view, north: north, aspect: aspect)
    }

    /// Renders offscreen.
    public func image(width: Int, height: Int, camera: Camera, style: RenderStyle) throws -> CGImage {
        let w = max(16, min(width, 8192)), h = max(16, min(height, 8192))
        func texture(_ f: MTLPixelFormat, samples: Int, storage: MTLStorageMode) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: f, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget]; d.storageMode = storage
            if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples }
            return device.makeTexture(descriptor: d)
        }
        guard let ms = texture(Self.colorFormat, samples: Self.samples, storage: .private), let ds = texture(Self.depthFormat, samples: Self.samples, storage: .private),
              let out = texture(Self.colorFormat, samples: 1, storage: .shared), let cb = queue.makeCommandBuffer() else { throw RenderError.failed("textures") }
        let p = MTLRenderPassDescriptor()
        p.colorAttachments[0].texture = ms; p.colorAttachments[0].resolveTexture = out
        p.colorAttachments[0].loadAction = .clear; p.colorAttachments[0].storeAction = .multisampleResolve
        p.depthAttachment.texture = ds; p.depthAttachment.loadAction = .clear; p.depthAttachment.storeAction = .dontCare; p.depthAttachment.clearDepth = 1
        p.stencilAttachment.texture = ds; p.stencilAttachment.loadAction = .clear; p.stencilAttachment.storeAction = .dontCare
        encode(cb, pass: p, size: CGSize(width: w, height: h), camera: camera, style: style, scale: Float(max(1, Double(w) / 1100)))
        cb.commit(); cb.waitUntilCompleted()
        if let e = cb.error { throw RenderError.failed(e.localizedDescription) }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        out.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return try Self.cgImage(bytes, w, h)
    }

    static func cgImage(_ bgra: [UInt8], _ w: Int, _ h: Int) throws -> CGImage {
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: Data(bgra) as CFData), let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: cs, bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw RenderError.failed("image") }
        return img
    }
    public static func png(_ image: CGImage) -> Data {
        let d = NSMutableData()
        if let dst = CGImageDestinationCreateWithData(d, UTType.png.identifier as CFString, 1, nil) { CGImageDestinationAddImage(dst, image, nil); CGImageDestinationFinalize(dst) }
        return d as Data
    }

    /// Nearest element under a ray, tested on the CPU.
    public func pick(origin o: SIMD3<Float>, direction d: SIMD3<Float>, style: RenderStyle) -> (id: String, point: SIMD3<Float>)? {
        guard let v = vertices else { return nil }
        let p = v.contents().bindMemory(to: GPUVertex.self, capacity: vertexCount)
        var best = Float.infinity, element = -1
        for i in stride(from: 0, to: vertexCount, by: 3) {
            let a4 = p[i].position, a = SIMD3(a4.x, a4.y, a4.z), b4 = p[i + 1].position, c4 = p[i + 2].position
            let e1 = SIMD3(b4.x, b4.y, b4.z) - a, e2 = SIMD3(c4.x, c4.y, c4.z) - a
            let h = cross(d, e2), det = dot(e1, h)
            if abs(det) < 1e-9 { continue }
            let s = o - a, u = dot(s, h) / det
            if u < 0 || u > 1 { continue }
            let q = cross(s, e1), w = dot(d, q) / det
            if w < 0 || u + w > 1 { continue }
            let t = dot(e2, q) / det
            if t > 0.001, t < best {
                let id = Int(a4.w), hit = o + d * t
                if style.hidden.contains(ids[id]) || style.ghosts.contains(ids[id]) { continue }
                // Through an open door.
                if motions[id] != nil, style.open[ids[id]] ?? 0 > 0.5 { continue }
                if let k = style.clip, dot(hit, SIMD3(k.x, k.y, k.z)) > k.w { continue }
                best = t; element = id
            }
        }
        return element < 0 ? nil : (ids[element], o + d * best)
    }
}
