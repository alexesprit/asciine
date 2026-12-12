import Metal
import simd

/// Mesh-local vertex. The intersection shader interpolates and transforms the vertex normals.
struct TraceVertex {
    let position, normal: V3
}

struct TraceFace {
    var tag: UInt32 = 0
    var material: UInt32 = 0
    /// One-based index into the prepared area-light table. Zero means no matching emitter.
    // periphery:ignore - Read by path_trace to find the matching area-light PDF.
    var areaLightIndex: UInt32 = 0
}

/// Indexed triangles in mesh space. Each face record shares the primitive index
/// of the corresponding triple in the index buffer.
struct TraceMesh {
    let vertices: [TraceVertex]
    let indices: [UInt32]
    let faces: [TraceFace]
    var samplesEmission = false
}

enum TraceReflection: Equatable {
    case mirror(Float)
    case variableGloss
    case dielectric(Float)
    /// Isotropic GGX reflection. Roughness is perceptual and F0 is linear RGB.
    case ggx(roughness: Float, f0: V3)
    /// Isotropic GGX and reciprocal diffuse reflection using the material's linear RGB pigment.
    case diffuseGGX(roughness: Float, f0: V3)

    var ggxParameters: (roughness: Float, f0: V3)? {
        switch self {
        case .ggx(let roughness, let f0), .diffuseGGX(let roughness, let f0): (roughness, f0)
        case .mirror, .variableGloss, .dielectric: nil
        }
    }
}

struct TraceEmission {
    enum InstanceGain: UInt8 { case primary = 1, secondary }

    let channel: UInt8
    var instanceGain: InstanceGain?
    var angular: TraceAngularEmission?
}

enum TraceGlyph {
    case ramp
    case fixed(UInt8)
    case highlights
}

struct TraceMaterial {
    let pigment: V3
    var reflection: TraceReflection = .mirror(0)
    var twoSided = false
    var emission: TraceEmission?
    var glyph: TraceGlyph = .ramp
    /// Fraction of diffuse transport sent through a two-sided sheet.
    var thinTransmission: Float = 0
}

struct TraceInstance: Equatable {
    let mesh: Int
    let tag: UInt32
    let materialBase: UInt32
    let translation: V3
    /// Mesh-to-world transforms for position vectors and normals, respectively.
    let linear, normal: simd_float3x3
    /// Stable identity used with mesh and tag to establish frame-to-frame correspondence.
    var id: UInt64 = 0
    var emissionGains = SIMD2<Float>(repeating: 1)

    func sameMember(as other: Self) -> Bool { mesh == other.mesh && id == other.id && tag == other.tag }
}

struct TraceGloss: Equatable {
    var coverage: Float = 0
    var roughness: Float = 0
    var dryRoughness: Float = 0
    var darkening: Float = 0
}

/// Analytical distance-dependent atmospheric attenuation and in-scattering for path tracing.
struct TraceAtmosphere: Equatable {
    static let none = Self()
    var hazeColor: V3 = .zero
    var hazeDensity: Float = 0
    var hazeMaxOpacity: Float = 0
    var hazeEmissionKeep: Float = 0
}

struct TraceLighting: Equatable {
    var direction: V3
    var skyLow = V3(0.16, 0.19, 0.25)
    var skyHigh = V3(0.33, 0.39, 0.48)
    var directional = V3(repeating: 0.82)
    var secondaryDirection = V3(0, 1, 0)
    var secondaryDirectional = V3.zero
    var emissionScale: SIMD4<Float> = .zero
    var diagnosticAmbient: Float = 0.18
    var emissionTransport = false
    var gloss = TraceGloss()
    var spotLights: [SpotLight] = []
    var toneCompression: Float = 0
    // Export shadow-tested irradiance from this prefix of spotLights at the primary hit.
    var exportedSpotlightCount: Int = 0
    var sky: SkyField?
    var atmosphere = TraceAtmosphere.none

    func withoutResolveOnlyFields() -> TraceLighting {
        var copy = self
        copy.toneCompression = 0
        copy.exportedSpotlightCount = 0
        return copy
    }

    func hasLightingCut(from previous: TraceLighting) -> Bool {
        let primaryActive = simd_length(previous.directional) > 0.02 && simd_length(directional) > 0.02
        let secondaryActive =
            simd_length(previous.secondaryDirectional) > 0.02 && simd_length(secondaryDirectional) > 0.02
        let skyChanged = (sky ?? .disabled).hasSignificantChange(from: previous.sky ?? .disabled)
        let atmosphereChanged =
            abs(previous.atmosphere.hazeDensity - atmosphere.hazeDensity) > 0.015
            || abs(previous.atmosphere.hazeMaxOpacity - atmosphere.hazeMaxOpacity) > 0.12
            || simd_length(previous.atmosphere.hazeColor - atmosphere.hazeColor) > 0.12
        return skyChanged
            || atmosphereChanged
            || abs(previous.gloss.coverage - gloss.coverage) > 0.04
            || previous.gloss.roughness != gloss.roughness
            || simd_length(previous.skyHigh - skyHigh) > 0.12
            || simd_length(previous.skyLow - skyLow) > 0.12
            || simd_length(previous.directional - directional) > 0.12
            || (primaryActive && simd_length(previous.direction - direction) > 0.08)
            || simd_length(previous.secondaryDirectional - secondaryDirectional) > 0.12
            || (secondaryActive && simd_length(previous.secondaryDirection - secondaryDirection) > 0.08)
            || simd_length(previous.emissionScale - emissionScale) > 0.12
            || previous.emissionTransport != emissionTransport
    }
}

/// Homogeneous medium below a world-space y plane. Absorption and scattering
/// coefficients are per scene unit. Distant lights use a finite optical segment,
/// independent of the ray segment used to test visibility.
struct TraceMedium {
    let absorption: V3
    let boundaryY: Float
    let distantLightDistance: Float
    var refractiveIndex: Float = 1
    var scattering: Float = 0

    var isValid: Bool {
        absorption.x.isFinite && absorption.y.isFinite && absorption.z.isFinite
            && min(absorption.x, absorption.y, absorption.z) >= 0
            && scattering.isFinite && scattering >= 0
            && (max(absorption.x, absorption.y, absorption.z) + scattering).isFinite
            && refractiveIndex.isFinite && refractiveIndex > 0
            && boundaryY.isFinite && distantLightDistance.isFinite && distantLightDistance > 0
    }
}

/// Three sinusoidal height modes. Each record is (wave vector XZ, amplitude, current phase).
struct TraceSurfaceWaves {
    let first, second, third: SIMD4<Float>

    var isValid: Bool {
        [first, second, third].allSatisfy { wave in
            wave.x.isFinite && wave.y.isFinite && wave.z.isFinite && wave.w.isFinite && wave.z >= 0
        }
    }
}

struct TraceDeformation {
    let mesh: Int
    let pose: () -> SIMD4<Float>
    let pipeline: MTLComputePipelineState
    let parameters: MTLBuffer
    /// Use prior triangle motion for adaptive glyphs when temporal history is available.
    var tracksGlyphMotion = false
}

struct TraceOverlay {
    let pipeline: MTLComputePipelineState
    let active: () -> Bool
    let bind: (MTLComputeCommandEncoder) -> Void
    var compositesOverVolume = true
}

/// Replaces face attributes in mesh order and the matching light distribution without changing mesh topology.
struct TraceAppearance {
    let revision: UInt64
    let faces: [TraceFace]
}

struct TraceAppearanceSource {
    let initialRevision: UInt64
    let updateSince: (UInt64) -> TraceAppearance?
}

/// Diffuse reflectance edits keep material indices and all transport semantics fixed.
struct TracePigments {
    let revision: UInt64
    let pigments: [V3]
}

struct TracePigmentSource {
    let initialRevision: UInt64
    let updateSince: (UInt64) -> TracePigments?
}

/// Only pigment and opaque reflection can be overridden. Omitted slots restore their authored values.
struct TraceMaterialOverride: Equatable {
    let pigment: V3
    let reflection: TraceReflection
}

struct TraceMaterialSnapshot {
    let revision: UInt64
    let overrides: [Int: TraceMaterialOverride]
}

/// Opts a transport tracer into GGX-capable specialization for the life of the tracer.
struct TraceMaterialSource {
    let editableSlots: Set<Int>
    let snapshot: () -> TraceMaterialSnapshot
}

/// Maps exposed linear radiance into glyph and glow colors before ASCII composition.
enum TraceOutputTransform: String {
    case legacy
    case boundedPeak = "bounded-peak"
    /// HDR/EDR: stores the SDR-mapped base plus a highlight extension while still
    /// selecting glyphs from the SDR-mapped appearance (see path_resolve_v3).
    case extended = "extended"

    var shaderValue: UInt32 {
        switch self {
        case .legacy: return 0
        case .boundedPeak: return 1
        case .extended: return 2
        }
    }
}

/// Scene-owned geometry and material tables for path tracing. Closures supply the
/// live instance transforms and lighting when the renderer encodes a frame.
struct TraceScene {
    let meshes: [TraceMesh]
    let materials: [TraceMaterial]
    var bloomThreshold: Float = 0
    var instanceCapacity: Int?
    var deformation: TraceDeformation?
    var overlay: TraceOverlay?
    var exportsSpotlightIrradiance = false
    var compositeStyle: (() -> ASCIICompositeStyle)?
    /// Optional display-referred sky field resolved into uncovered ASCII cells without affecting light transport.
    var presentationSky: (() -> SkyField)?
    /// Linear gain for the final transport resolve, before tone compression and glyph selection.
    var resolveExposure: Float = 1
    /// Nil preserves legacy compression. Sampled once per frame; never changes transport history.
    /// Note: when the HDR/EDR output capability is active the renderer overrides
    /// this with `.extended` (scene still owns radiance, exposure and glyph density).
    var outputTransform: (() -> TraceOutputTransform)?
    var needsHistoryReset: (() -> Bool)?
    var appearance: TraceAppearanceSource?
    var pigments: TracePigmentSource?
    var materialEdits: TraceMaterialSource?
    var medium: TraceMedium?
    var surfaceWaves: (() -> TraceSurfaceWaves)?
    let instances: () -> [TraceInstance]
    let lighting: () -> TraceLighting
}
