import simd

/// Things further from the eye sink into the dark water.
@inline(__always) func fog(_ z: Float) -> Float { clampf(1 - (z - 4.7) * 0.3, 0.3, 1) }
@inline(__always) func armFog(_ z: Float) -> Float { clampf(1.04 - (z - 4.9) * 0.36, 0.36, 1) }

let lightDir: V3 = norm(V3(-0.3, 0.9, 0.35))
/// The light the anemone's arms are shaded with comes more from the side,
/// so that each arm is round rather than flat.
let sideLight: V3 = norm(V3(-0.75, 0.5, 0.45))
