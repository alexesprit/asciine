import Metal
import simd

struct TraceVertex {
    let position, normal: V3
}

struct TraceFace {
    var tag: UInt32 = 0
    var material: UInt32 = 0
    // periphery:ignore - Read by path_trace to find the matching area-light PDF.
    var areaLightIndex: UInt32 = 0
}

struct TraceMesh {
    let vertices: [TraceVertex]
    let indices: [UInt32]
    let faces: [TraceFace]
    var samplesEmission = false
}

enum TraceReflection {
    case mirror(Float)
    case variableGloss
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
}

struct TraceInstance: Equatable {
    let mesh: Int
    let tag: UInt32
    let materialBase: UInt32
    let translation: V3
    let linear, normal: simd_float3x3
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

// World-space spotlight. Cone angles are stored as cosines for the Metal shader.
struct TraceSpotLight: Equatable {
    let positionAndRange: SIMD4<Float>
    let directionAndOuterCos: SIMD4<Float>
    let intensityAndInnerCos: SIMD4<Float>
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
    var spotLights: [TraceSpotLight] = []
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

struct TraceDeformation {
    let mesh: Int
    let pose: () -> SIMD4<Float>
    let pipeline: MTLComputePipelineState
    let parameters: MTLBuffer
}

struct TraceOverlay {
    let pipeline: MTLComputePipelineState
    let active: () -> Bool
    let bind: (MTLComputeCommandEncoder) -> Void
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
    var needsHistoryReset: (() -> Bool)?
    var appearance: TraceAppearanceSource?
    let instances: () -> [TraceInstance]
    let lighting: () -> TraceLighting
}
