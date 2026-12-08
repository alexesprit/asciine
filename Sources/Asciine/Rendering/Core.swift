import Foundation
import simd

typealias V3 = SIMD3<Float>

let TAU: Float = 2 * .pi

@inline(__always) func clamp01(_ x: Float) -> Float { min(max(x, 0), 1) }
@inline(__always) func clampf(_ x: Float, _ a: Float, _ b: Float) -> Float { min(max(x, a), b) }
@inline(__always) func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
@inline(__always) func lerp(_ a: V3, _ b: V3, _ t: Float) -> V3 { a + (b - a) * t }

@inline(__always) func smooth(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = clamp01((x - e0) / (e1 - e0))
    return t * t * (3 - 2 * t)
}

@inline(__always) func rgb(_ r: Float, _ g: Float, _ b: Float) -> V3 { V3(r, g, b) / 255 }

@inline(__always) func norm(_ v: V3, _ fallback: V3 = V3(0, 1, 0)) -> V3 {
    let l2 = simd_length_squared(v)
    return l2 > 1e-12 ? v / l2.squareRoot() : fallback
}

@inline(__always) func wrapAngle(_ a: Float) -> Float {
    var x = a
    while x > .pi { x -= TAU }
    while x < -.pi { x += TAU }
    return x
}

@inline(__always) func ch(_ s: Unicode.Scalar) -> UInt8 { UInt8(s.value) }

/// Small deterministic generator (xorshift64*).
struct RNG {
    private var s: UInt64

    init(_ seed: UInt64) {
        s = (seed &+ 0x9E37_79B9_7F4A_7C15) | 1
        for _ in 0..<8 { _ = next() }
    }

    mutating func next() -> UInt64 {
        s ^= s >> 12
        s ^= s << 25
        s ^= s >> 27
        return s &* 2_685_821_657_736_338_717
    }

    mutating func uni() -> Float { Float(next() >> 40) / 16_777_216 }
    mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * uni() }
    mutating func int(_ n: Int) -> Int { Int(next() >> 33) % max(n, 1) }

}

@inline(__always) func hash01(_ x: Int, _ y: Int) -> Float {
    var h = UInt32(truncatingIfNeeded: x) &* 0x85EB_CA6B
    h ^= UInt32(truncatingIfNeeded: y) &* 0xC2B2_AE35
    h ^= h >> 15
    h = h &* 0x2C1B_3C6D
    h ^= h >> 12
    h = h &* 0x297A_2D39
    h ^= h >> 15
    return Float(h >> 8) / 16_777_216
}

/// Value noise in [0, 1].
func vnoise(_ x: Float, _ y: Float) -> Float {
    let xi = x.rounded(.down), yi = y.rounded(.down)
    let fx = x - xi, fy = y - yi
    let ix = Int(xi), iy = Int(yi)
    let u = fx * fx * (3 - 2 * fx)
    let v = fy * fy * (3 - 2 * fy)
    let a = lerp(hash01(ix, iy), hash01(ix + 1, iy), u)
    let b = lerp(hash01(ix, iy + 1), hash01(ix + 1, iy + 1), u)
    return lerp(a, b, v)
}

/// The eye of the scene. Screen space is the character grid: x in columns,
/// y in rows (down), z is the distance along the view axis.
struct Camera: Equatable {
    static let nearDistance: Float = 0.05
    // Clip in world space before Camera.project clamps forward distance.
    func clippedToNearPlane(_ points: [V3]) -> [V3] {
        var result: [V3] = []
        guard var previous = points.last else { return [] }
        var previousDepth = simd_dot(previous - pos, fwd)
        for point in points {
            let depth = simd_dot(point - pos, fwd)
            if (depth >= Self.nearDistance) != (previousDepth >= Self.nearDistance) {
                result.append(lerp(previous, point, (Self.nearDistance - previousDepth) / (depth - previousDepth)))
            }
            if depth >= Self.nearDistance { result.append(point) }
            previous = point
            previousDepth = depth
        }
        return result
    }

    var pos = V3(0, 0.45, 5.6)
    var right = V3(1, 0, 0)
    var up = V3(0, 1, 0)
    var fwd = V3(0, 0, -1)
    var focal: Float = 100  // rows per world unit at distance 1
    var aspect: Float = 2  // cell height / cell width
    var cx: Float = 0
    var cy: Float = 0

    var orthographic = false

    @inline(__always) func project(_ p: V3) -> V3 {
        let d = p - pos
        let z = max(simd_dot(d, fwd), Self.nearDistance)
        let k = orthographic ? focal : focal / z
        return V3(cx + simd_dot(d, right) * k * aspect, cy - simd_dot(d, up) * k, z)
    }
}

func gridProjection(_ cam: Camera, cols: Int, rows: Int) -> simd_float4x4 {
    func row(_ direction: V3) -> SIMD4<Float> {
        SIMD4(direction, -simd_dot(direction, cam.pos))
    }
    let x = row(cam.right * (2 * cam.focal * cam.aspect / Float(cols)))
    let y = row(cam.up * (2 * cam.focal / Float(rows)))
    let depth = row(cam.fwd)
    let w = cam.orthographic ? SIMD4<Float>(0, 0, 0, 1) : depth
    // The raster vertex function maps forward distance to the grid depth range.
    return simd_float4x4(rows: [
        x + w * (2 * cam.cx / Float(cols) - 1), y + w * (1 - 2 * cam.cy / Float(rows)), depth, w,
    ])
}

/// Shared grid-space camera ray basis matching `CameraRay` in `SkyField.h` (80 bytes).
struct CameraRay: Equatable {
    let positionAndNear: SIMD4<Float>
    let forwardAndFar: SIMD4<Float>
    let firstCell: SIMD4<Float>
    let stepX: SIMD4<Float>
    let stepY: SIMD4<Float>

    init(_ camera: Camera) {
        let delta = SIMD2(0.5 - camera.cx, 0.5 - camera.cy)
        let right = camera.right / (camera.focal * camera.aspect)
        let down = -camera.up / camera.focal
        positionAndNear = SIMD4(camera.pos, Camera.nearDistance)
        forwardAndFar = SIMD4(camera.fwd, 64)
        firstCell = SIMD4(right * delta.x + down * delta.y, camera.orthographic ? 1 : 0)
        stepX = SIMD4(right, 0)
        stepY = SIMD4(down, 0)
    }
}

@inline(__always) func threadCPUTime() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000_000
}

final class CPUFrameProfile {
    var geometry = 0.0
    var preparation = 0.0
    var softwareRaster = 0.0
    var resolve = 0.0
    var glow = 0.0
    var previousWait = 0.0
    var previousWaitCPU = 0.0
}
