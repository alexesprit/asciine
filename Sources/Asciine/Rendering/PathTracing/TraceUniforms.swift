import simd

/// Mirrors `Material` in `PathTrace.metal`. `TraceAcceleration` uploads the material table.
struct TraceMaterialUniforms: Equatable {
    private enum Mode: UInt8 { case legacy, variableGloss, ggx, diffuseGGX }

    // periphery:ignore - Read by the Metal path tracing kernels.
    let pigment: V3
    // periphery:ignore - Read by the Metal path tracing kernels.
    let reflectivity: Float
    // periphery:ignore - Read by the Metal path tracing kernels.
    let glyph: UInt8
    // periphery:ignore - Read by the Metal path tracing kernels.
    let emissionChannel: UInt8
    // periphery:ignore - Read by the Metal path tracing kernels.
    let instanceEmission: UInt8
    // periphery:ignore - Read by the Metal path tracing kernels.
    let twoSided: UInt8
    let mode: UInt8
    // periphery:ignore - Read by the Metal path tracing kernels.
    let highlightGlyph: UInt8
    /// Diffuse transmission probability packed as UNorm16.
    let thinTransmission: UInt16
    let indexOfRefraction: Float

    // xyz: mesh-local tangent; w: power normalization (zero selects Lambertian).
    let emissionTangent: SIMD4<Float>
    let emissionLobe: SIMD4<Float>
    /// Linear RGB F0 and effective alpha. Zero alpha makes the GGX lobe a delta.
    let ggx: SIMD4<Float>

    init(_ material: TraceMaterial) {
        let angular = material.emission?.angular
        emissionTangent = SIMD4(angular?.tangent ?? .zero, angular?.normalization ?? 0)
        emissionLobe = angular?.lobe ?? .zero
        pigment = material.pigment
        switch material.reflection {
        case .mirror(let probability):
            reflectivity = probability
            mode = Mode.legacy.rawValue
            indexOfRefraction = 0
            ggx = .zero
        case .variableGloss:
            reflectivity = 0
            mode = Mode.variableGloss.rawValue
            indexOfRefraction = 0
            ggx = .zero
        case .dielectric(let index):
            reflectivity = 0
            mode = Mode.legacy.rawValue
            indexOfRefraction = index
            ggx = .zero
        case .ggx(let roughness, let f0), .diffuseGGX(let roughness, let f0):
            reflectivity = 0
            if case .diffuseGGX = material.reflection {
                mode = Mode.diffuseGGX.rawValue
            } else {
                mode = Mode.ggx.rawValue
            }
            indexOfRefraction = 0
            let width = roughness == 0 ? 0 : max(roughness, 0.01)
            ggx = SIMD4(f0, width * width)
        }
        switch material.glyph {
        case .ramp:
            glyph = 0
            highlightGlyph = 0
        case .fixed(let character):
            glyph = character
            highlightGlyph = 0
        case .highlights:
            glyph = 0
            highlightGlyph = 1
        }
        emissionChannel = material.emission?.channel ?? 0
        instanceEmission = material.emission?.instanceGain?.rawValue ?? 0
        twoSided = material.twoSided ? 1 : 0
        thinTransmission = UInt16((material.thinTransmission * 65535).rounded())
    }
}

/// Mirrors `ResolvePresentation` in `PathTraceResolve.h`, bound by `PathTracer` at resolve buffer 9.
struct TraceResolveUniforms {
    // periphery:ignore - Read by the Metal resolve kernel.
    let linearLight: UInt32
    let exposure: Float
    let outputTransform: UInt32
    /// Scene-authored SDR output transform (legacy=0, boundedPeak=1); HDR's
    /// extended payload reuses it for the preserved SDR base and glyph thresholds.
    let sdrTransform: UInt32
    /// HDR intensity: scales the display-domain extension above the knee.
    let hdrGain: Float
    /// Display-domain extension knee (shared HDR output-stage constant).
    let hdrKnee: Float
}

/// Mirrors `Lighting` in `PathTrace.metal`. `PathTracer` binds it for trace and glyph resolve.
struct TraceFrameUniforms {
    // periphery:ignore - Read by the Metal path tracing kernels.
    let direction: V3
    // periphery:ignore - Read by the Metal path tracing kernels.
    let skyLow: V3
    // periphery:ignore - Read by the Metal path tracing kernels.
    let skyHigh: V3
    // periphery:ignore - Read by the Metal path tracing kernels.
    let directional: V3
    // periphery:ignore - Read by the Metal path tracing kernels.
    let emissionScale: SIMD4<Float>
    // periphery:ignore - Read by the Metal path tracing kernels.
    let diagnosticAmbient: Float
    // periphery:ignore - Read by the Metal path tracing kernels.
    let bloomThreshold: Float
    // periphery:ignore - Read by the Metal path tracing kernels.
    let lightCount: UInt32
    // periphery:ignore - Read by the Metal path tracing kernels.
    let emissionTransport: UInt32
    // periphery:ignore - Read by the Metal path tracing kernels.
    let glossCoverage: Float
    // periphery:ignore - Read by the Metal path tracing kernels.
    let glossRoughness: Float
    // periphery:ignore - Read by the Metal path tracing kernels.
    let dryRoughness: Float
    // periphery:ignore - Read by the Metal path tracing kernels.
    let glossDarkening: Float
    // periphery:ignore - Read by the Metal path tracing kernel.
    let spotCount: UInt32
    // periphery:ignore - Read by the Metal resolve kernel.
    let toneCompression: Float
    let exportedSpotlightCount: UInt32
    // periphery:ignore - Read by path_trace_v3.
    let lightBins: UInt32
    let secondaryDirection: V3
    let secondaryDirectional: V3

    init(
        _ lighting: TraceLighting, lightCount: Int, lightBins: UInt32,
        bloomThreshold: Float, exportsSpotlightIrradiance: Bool = false
    ) {
        direction = lighting.direction
        skyLow = lighting.skyLow
        skyHigh = lighting.skyHigh
        directional = lighting.directional
        emissionScale = lighting.emissionScale
        diagnosticAmbient = lighting.diagnosticAmbient
        self.bloomThreshold = bloomThreshold
        self.lightCount = UInt32(lightCount)
        emissionTransport = lighting.emissionTransport ? 1 : 0
        glossCoverage = lighting.gloss.coverage
        glossRoughness = lighting.gloss.roughness
        dryRoughness = lighting.gloss.dryRoughness
        glossDarkening = lighting.gloss.darkening
        spotCount = UInt32(lighting.spotLights.count)
        toneCompression = lighting.toneCompression
        exportedSpotlightCount =
            exportsSpotlightIrradiance
            ? UInt32(max(0, min(lighting.exportedSpotlightCount, lighting.spotLights.count))) : 0
        self.lightBins = lightBins
        secondaryDirection = lighting.secondaryDirection
        secondaryDirectional = lighting.secondaryDirectional
    }
}

struct TraceAtmosphereUniforms {
    // periphery:ignore - Read by path_trace_v3.
    let hazeColorAndDensity: SIMD4<Float>
    // periphery:ignore - Read by path_trace_v2.
    let hazeMaxAndEmissionKeep: SIMD4<Float>

    init(_ atmosphere: TraceAtmosphere) {
        hazeColorAndDensity = SIMD4(atmosphere.hazeColor, atmosphere.hazeDensity)
        hazeMaxAndEmissionKeep = SIMD4(atmosphere.hazeMaxOpacity, atmosphere.hazeEmissionKeep, 0, 0)
    }
}
