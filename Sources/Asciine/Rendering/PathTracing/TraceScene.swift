import Metal
import simd

struct TraceVertex {
    let position, normal: V3
}

struct TraceFace {
    var tag: UInt32 = 0
    var material: UInt32 = 0
    // periphery:ignore - Read by path_trace to partition explicitly sampled emission.
    var sampledEmitter: UInt32 = 0
}

struct TraceMesh {
    let vertices: [TraceVertex]
    let indices: [UInt32]
    var faces: [TraceFace]
}

enum TraceReflection {
    case mirror(Float)
    case variableGloss
}

struct TraceEmission {
    enum InstanceGain: UInt8 { case primary = 1, secondary }

    let channel: UInt8
    var instanceGain: InstanceGain?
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

// World-space area distribution. Triangle order defines the cumulative area.
struct TraceAreaLight {
    // periphery:ignore - Read from the Metal path tracing buffers.
    let a: V3
    // periphery:ignore - Read from the Metal path tracing buffers.
    let b: V3
    // periphery:ignore - Read from the Metal path tracing buffers.
    let c: V3
    // periphery:ignore - Read from the Metal path tracing buffers.
    let cumulativeArea: Float
    // periphery:ignore - Read from the Metal path tracing buffers.
    let material: UInt32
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

struct TraceLighting: Equatable {
    var direction: V3
    var skyLow = V3(0.16, 0.19, 0.25)
    var skyHigh = V3(0.33, 0.39, 0.48)
    var directional = V3(repeating: 0.82)
    var emissionScale: SIMD4<Float> = .zero
    var diagnosticAmbient: Float = 0.18
    var emissionTransport = false
    var gloss = TraceGloss()
    var spotLights: [TraceSpotLight] = []
    var toneCompression: Float = 0
    // Export shadow-tested irradiance from this prefix of spotLights at the primary hit.
    var exportedSpotlightCount: Int = 0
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
    let areaLights: [TraceAreaLight]
}

struct TraceAppearanceSource {
    let initialRevision: UInt64
    let updateSince: (UInt64) -> TraceAppearance?
}

struct TraceScene {
    let meshes: [TraceMesh]
    let materials: [TraceMaterial]
    var areaLights: [TraceAreaLight] = []
    var bloomThreshold: Float = 0
    var instanceCapacity: Int?
    var deformation: TraceDeformation?
    var overlay: TraceOverlay?
    var exportsSpotlightIrradiance = false
    var compositeStyle: (() -> ASCIICompositeStyle)?
    var needsHistoryReset: (() -> Bool)?
    var appearance: TraceAppearanceSource?
    let instances: () -> [TraceInstance]
    let lighting: () -> TraceLighting
}
