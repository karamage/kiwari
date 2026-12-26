import Foundation
import simd
import KiwariCore

public typealias Float4x4 = simd_float4x4

/// Orbit camera in metres, Z up.
public struct Camera: Sendable, Equatable {
    public var target: SIMD3<Float>
    public var distance: Float
    /// Degrees. Yaw 0 looks from +X, pitch 90 looks straight down.
    public var yaw: Float
    public var pitch: Float
    public var fov: Float = 34
    public var orthographic = false

    public init(target: SIMD3<Float>, distance: Float, yaw: Float, pitch: Float, fov: Float = 34, orthographic: Bool = false) {
        self.target = target; self.distance = distance; self.yaw = yaw; self.pitch = pitch; self.fov = fov; self.orthographic = orthographic
    }
    public var back: SIMD3<Float> {
        let y = yaw * .pi / 180, p = pitch * .pi / 180
        return SIMD3(cos(p) * cos(y), cos(p) * sin(y), sin(p))
    }
    public var eye: SIMD3<Float> { target + back * distance }
    public var right: SIMD3<Float> { let y = yaw * .pi / 180; return SIMD3(-sin(y), cos(y), 0) }
    public var up: SIMD3<Float> { cross(back, right) }

    public func matrix(aspect: Float) -> Float4x4 {
        let b = back, r = right, u = up, e = eye
        let view = Float4x4(rows: [SIMD4(r, -dot(r, e)), SIMD4(u, -dot(u, e)), SIMD4(b, -dot(b, e)), SIMD4(0, 0, 0, 1)])
        let h = tan(fov * .pi / 360)
        if orthographic {
            let s = distance * h, near = -distance * 4 - 60, far = distance * 6 + 200
            // Metal clip space: z in 0…1.
            return Float4x4(rows: [SIMD4(1 / (s * aspect), 0, 0, 0), SIMD4(0, 1 / s, 0, 0), SIMD4(0, 0, -1 / (far - near), -near / (far - near)), SIMD4(0, 0, 0, 1)]) * view
        }
        let near = max(0.03, distance * 0.01), far = distance * 12 + 300
        return Float4x4(rows: [SIMD4(1 / (h * aspect), 0, 0, 0), SIMD4(0, 1 / h, 0, 0), SIMD4(0, 0, far / (near - far), near * far / (near - far)), SIMD4(0, 0, -1, 0)]) * view
    }

    /// World-space ray through a point in normalised device coordinates.
    public func ray(ndc: SIMD2<Float>, aspect: Float) -> (origin: SIMD3<Float>, direction: SIMD3<Float>) {
        let inv = matrix(aspect: aspect).inverse
        let a = inv * SIMD4(ndc.x, ndc.y, 0, 1), b = inv * SIMD4(ndc.x, ndc.y, 1, 1)
        let o = SIMD3(a.x, a.y, a.z) / a.w, f = SIMD3(b.x, b.y, b.z) / b.w
        return (o, normalize(f - o))
    }

    // MARK: presets

    /// Named viewpoints shared by the app, the CLI and agents.
    public enum View: String, CaseIterable, Sendable {
        case southeast, southwest, northeast, northwest, top, south, north, east, west
    }
    /// Frames a box (metres). `north` rotates compass names onto the model.
    public static func framing(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>, view: View, north: Double = 90, aspect: Float = 1.5) -> Camera {
        let c = (lo + hi) / 2, n = Float(north)
        let elevation = [.south, .north, .east, .west].contains(view)
        let yaw: Float = switch view {
        case .south: n + 180; case .north: n; case .east: n - 90; case .west: n + 90
        case .southeast: n - 127; case .southwest: n + 127; case .northeast: n - 53; case .northwest: n + 53
        case .top: -90
        }
        // Elevations look square at the facade rather than at true compass directions.
        var cam = Camera(target: c, distance: 10, yaw: elevation ? (yaw / 90).rounded() * 90 : yaw, pitch: elevation ? 0 : view == .top ? 89.9 : 28, orthographic: elevation || view == .top)
        let h = tan(cam.fov * .pi / 360)
        var need: Float = 1
        for i in 0..<8 {
            let p = SIMD3(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z) - c
            let x = abs(dot(p, cam.right)) / (h * aspect), y = abs(dot(p, cam.up)) / h
            need = max(need, max(x, y) + (cam.orthographic ? 0 : dot(p, cam.back)))
        }
        cam.distance = need * (cam.orthographic ? 1.12 : 1.08)
        return cam
    }
    /// Standing at `eye` looking at `target`, both in metres.
    public static func standing(_ eye: SIMD3<Float>, lookingAt t: SIMD3<Float>, fov: Float = 68) -> Camera {
        let d = eye - t, l = max(0.05, length(d))
        return Camera(target: t, distance: l, yaw: atan2(d.y, d.x) * 180 / .pi, pitch: asin(max(-1, min(1, d.z / l))) * 180 / .pi, fov: fov)
    }
}
