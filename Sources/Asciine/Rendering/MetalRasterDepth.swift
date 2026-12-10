import Metal
import simd

/// The GPU attachment stores reversed depth. Decode to forward depth using the same
/// frame's range and viewport mapping. The shader counterpart is RasterDepth.h.
struct MetalRasterDepth {
    let range: RasterRange
    var orthographic = false
    /// The upper end of the surface viewport range. Values below one reserve the
    /// remaining attachment interval for details biased inside the near plane.
    var surfaceMaximum: Float = 1

    /// Packs near, far (zero for infinite perspective), surface maximum, and the
    /// orthographic flag for `RasterDepth.h`.
    var shaderParameters: SIMD4<Float> {
        SIMD4(range.near, range.far.isFinite ? range.far : 0, surfaceMaximum, orthographic ? 1 : 0)
    }

    /// Decodes a covered attachment sample to forward depth in scene units.
    /// Check coverage separately because the depth clear value is zero.
    func linearDepth(_ attachment: Float) -> Float {
        let n = range.near, f = range.far
        // Metal can round a surface at the near plane one attachment ULP upward.
        if attachment > surfaceMaximum.nextUp {
            return n * ((1 - attachment) / (1 - surfaceMaximum))
        }
        if attachment >= surfaceMaximum { return n }
        let z = attachment / surfaceMaximum
        if orthographic { return f - z * (f - n) }
        return f.isFinite ? n * f / (n + z * (f - n)) : n / z
    }

    func setViewport(on encoder: MTLRenderCommandEncoder, width: Int, height: Int, surface: Bool) {
        encoder.setViewport(
            MTLViewport(
                originX: 0, originY: 0, width: Double(width), height: Double(height),
                znear: 0, zfar: surface ? Double(surfaceMaximum) : 1))
    }
}
