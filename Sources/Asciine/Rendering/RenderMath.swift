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
