import simd

/// Things further from the eye sink into the dark water.
@inline(__always) func fog(_ z: Float) -> Float { clampf(1 - (z - 4.7) * 0.3, 0.3, 1) }
@inline(__always) func armFog(_ z: Float) -> Float { clampf(1.04 - (z - 4.9) * 0.36, 0.36, 1) }
