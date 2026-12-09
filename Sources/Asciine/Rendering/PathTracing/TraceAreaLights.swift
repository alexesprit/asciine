import Metal
import simd

// Match AreaLight in PathTrace.metal. Index zero in TraceFace means no registered emitter.
struct TraceAreaLight {
    // periphery:ignore - Read by path_trace.
    let a: V3
    // periphery:ignore - Read by path_trace.
    let b: V3
    // periphery:ignore - Read by path_trace.
    let c: V3
    // periphery:ignore - Read by path_trace.
    let area: Float
    // periphery:ignore - Read by path_trace.
    let material: UInt32
    // periphery:ignore - Read by path_trace.
    let gain: Float
    // periphery:ignore - Read by path_trace.
    var cumulative: UInt32 = 0
    // World-space profile tangent, independent of reorderable instance slots.
    var emissionTangent = V3.zero
}

final class TraceAreaLights {
    static let bins: UInt32 = 1 << 24

    let buffer: MTLBuffer
    let count: Int
    private let sources: [(area: Double, luminance: Double, channel: Int)]
    private let sampling: PathTracingSettings.AreaSampling
    private var previousScales: SIMD4<Float>?
    private var total: UInt32 = 0

    init(
        device: MTLDevice, meshes: [TraceMesh], materials: [TraceMaterial], registered: [Int: TraceInstance],
        sampling: PathTracingSettings.AreaSampling, faces: inout [TraceFace]
    ) throws {
        self.sampling = sampling
        var lights: [TraceAreaLight] = []
        var sources: [(Double, Double, Int)] = []
        var faceOffset = 0
        for (meshIndex, mesh) in meshes.enumerated() {
            defer { faceOffset += mesh.faces.count }
            guard let instance = registered[meshIndex] else { continue }
            for faceIndex in mesh.faces.indices {
                let face = faces[faceOffset + faceIndex]
                let materialIndex = instance.materialBase + face.material
                let material = materials[Int(materialIndex)]
                guard let emission = material.emission else { continue }
                func point(_ corner: Int) -> V3 {
                    let vertex = mesh.vertices[Int(mesh.indices[faceIndex * 3 + corner])]
                    return instance.translation + instance.linear * vertex.position
                }
                let (a, b, c) = (point(0), point(1), point(2))
                let area = 0.5 * simd_length(simd_cross(b - a, c - a))
                let gain = emission.instanceGain.map { instance.emissionGains[Int($0.rawValue) - 1] } ?? 1
                let luminance = Double(simd_dot(material.pigment, V3(0.2126, 0.7152, 0.0722))) * Double(gain)
                guard area.isFinite, luminance.isFinite else {
                    throw PathTracingError("Non-finite area emitter.")
                }
                guard area > 0, luminance > 0 else { continue }
                guard lights.count < 1 << 20 else {
                    throw PathTracingError("Path tracing supports up to 1048576 area emitter triangles.")
                }
                lights.append(
                    TraceAreaLight(
                        a: a, b: b, c: c, area: area, material: materialIndex, gain: gain,
                        emissionTangent: material.emission?.angular.map { instance.linear * $0.tangent } ?? .zero))
                sources.append((Double(area) * (material.twoSided ? 2 : 1), luminance, Int(emission.channel) - 1))
                faces[faceOffset + faceIndex].areaLightIndex = UInt32(lights.count)
            }
        }
        count = lights.count
        self.sources = sources
        if lights.isEmpty {
            lights.append(TraceAreaLight(a: .zero, b: .zero, c: .zero, area: 0, material: 0, gain: 0))
        }
        guard
            let buffer = lights.withUnsafeBytes({ bytes in
                device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
            })
        else { throw PathTracingError("Could not allocate the area emitter buffer.") }
        self.buffer = buffer
    }

    // Renderer waits for its previous command before encoding and updating this buffer.
    func prepare(_ lighting: TraceLighting) -> UInt32 {
        guard !sources.isEmpty, lighting.emissionTransport else { return 0 }
        let scales = lighting.emissionScale
        guard scales != previousScales else { return total }
        previousScales = scales
        let weights = sources.map { source in
            let scale = scales[source.channel]
            guard scale.isFinite, scale > 0 else { return 0.0 }
            return source.area * (sampling == .area ? 1 : source.luminance * Double(scale))
        }
        let sum = weights.reduce(0, +)
        guard sum > 0 else {
            total = 0
            return 0
        }
        // Assign each active emitter a representable 24-bit interval. The shader uses its actual mass.
        let active = weights.reduce(0) { $0 + ($1 > 0 ? 1 : 0) }
        let available = Double(Self.bins - UInt32(active))
        let data = buffer.contents().assumingMemoryBound(to: TraceAreaLight.self)
        var prefix = 0.0
        var seen: UInt32 = 0
        for (index, weight) in weights.enumerated() {
            prefix += weight
            if weight > 0 { seen += 1 }
            data[index].cumulative = UInt32(min(available, (prefix / sum * available).rounded())) + seen
        }
        total = Self.bins
        return total
    }
}
