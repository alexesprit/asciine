import Metal

/// Extended-range (HDR/EDR) presentation state for the experimental output path.
///
/// HDR is treated as an *output capability*, orthogonal to rendering technique
/// and execution backend. This state is owned by the host (one per view/display)
/// and applied to the renderer; scenes do not author HDR policy. Offscreen tools
/// and tests may construct it directly to force the extended-range data path with
/// an assumed headroom, independent of any physical display.
struct HDRPresentation: Equatable {
    /// Whether the extended-range pipeline is active. The host leaves this false
    /// (SDR fallback) when the target display exposes no EDR headroom.
    var enabled: Bool
    /// How far highlight values extend above reference white (1.0) into the
    /// output range. One preserves the experimental payload; zero keeps the SDR
    /// base. Raster scales values above white; trace extends its SDR-mapped knee.
    var gain: Float
    /// EDR headroom on the target display (values > 1 are usable only with EDR).
    var headroom: Float

    static let off = HDRPresentation(enabled: false, gain: 1, headroom: 1)

    /// The composite render-target format: extended half-float in HDR mode,
    /// otherwise the historical 8-bit surface.
    var surfacePixelFormat: MTLPixelFormat { enabled ? .rgba16Float : .bgra8Unorm }

    /// Grid cell/glow format: extended half-float in HDR mode, else 8-bit.
    var gridPixelFormat: MTLPixelFormat { enabled ? .rgba16Float : .rgba8Unorm }
}

/// Shared display-domain knee for the HDR highlight extension: the SDR
/// tone-mapped display value at and below which HDR keeps the exact SDR
/// appearance. Values above the knee receive an extension; sufficiently bright
/// payloads exceed reference white. Fixed output-stage constant (not scene-specific).
let hdrExtensionKnee: Float = 0.75
