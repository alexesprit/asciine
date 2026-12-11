import simd

/// Shared 48-byte spotlight descriptor mirrored by Shaders/SpotLight.h.
/// XYZ lanes carry world position, unit emission axis and authored RGB intensity.
/// W lanes carry range in scene units, outer cone cosine and inner cone cosine.
struct SpotLight: Equatable {
    let positionAndRange: SIMD4<Float>
    let directionAndOuterCos: SIMD4<Float>
    let intensityAndInnerCos: SIMD4<Float>
}
