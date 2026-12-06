import Metal
import simd

struct OceanDriveTraceOptions {
    enum Emission: String { case off, visible, transport }
    enum RoadGlyph: String { case fixed, radiance, highlight }

    var emission: Emission = .transport
    var roadGlyph: RoadGlyph = .highlight
    var pass: PathTracingSettings.Pass = .transport
    var wetness: Float?
    var roughness: Float = 0.16
    var cpuPalms = false
    var frozen = false
    var visibleRain = true
}

extension OceanDriveScene: PathTracingScene {
    var pathTracing: PathTracingScene? { self }

    func makeTraceInput(device: MTLDevice) throws -> TraceScene {
        try makeTraceInput(device: device, options: OceanDriveTraceOptions())
    }

    func makeTraceInput(device: MTLDevice, options: OceanDriveTraceOptions) throws -> TraceScene {
        let scene = self
        let library = try ShaderLibrary.load("OceanDriveTrace", device: device)
        let geometry = scene.geometry
        let emission = options.emission
        let streetCount = geometry.carMeshes.first?.vertices.lowerBound ?? geometry.vertices.count
        var positions = geometry.vertices[..<streetCount].map(\.position)
        if options.cpuPalms { scene.posePalms { index, surface in positions[index] = surface.position } }
        var materials: [TraceMaterial] = []
        var palette: [MaterialKey: UInt32] = [:]

        func mesh(quadStarts: [Int], car: Bool, posed: Bool = false) -> TraceMesh {
            var vertices: [TraceVertex] = []
            vertices.reserveCapacity(quadStarts.count * 4)
            var indices: [UInt32] = []
            indices.reserveCapacity(quadStarts.count * 6)
            var faces: [TraceFace] = []
            for start in quadStarts {
                let first = start / 4 * 6
                let base = UInt32(vertices.count)
                indices += geometry.indices[first..<first + 6].map { base + ($0 - UInt32(start)) }
                let source = geometry.vertices[start]
                let finish = OceanDriveGeometry.Finish(rawValue: UInt8(truncatingIfNeeded: source.tag))
                let tag =
                    finish == .tailLamp || finish == .canopyLamp
                    ? UInt32(OceanDriveGeometry.Finish.neon.rawValue) | (source.tag & ~255) : source.tag
                let key = MaterialKey(pigment: source.pigment, finish: UInt8(truncatingIfNeeded: source.tag), car: car)
                let material: UInt32
                if let index = palette[key] {
                    material = index
                } else {
                    material = UInt32(materials.count)
                    palette[key] = material
                    let glyph: TraceGlyph
                    var emissionChannel: UInt8 = 0
                    switch finish {
                    case .paving:
                        switch options.roadGlyph {
                        case .fixed: glyph = .fixed(46)
                        case .radiance: glyph = .ramp
                        case .highlight: glyph = .highlights
                        }
                    case .glass: glyph = .fixed(58)
                    case .window: glyph = .fixed(35); emissionChannel = 2
                    case .neon, .tailLamp, .canopyLamp:
                        glyph = .fixed(64)
                        emissionChannel = car ? 4 : (finish == .canopyLamp ? 3 : 1)
                    case .paint: glyph = .fixed(61)
                    default: glyph = .ramp
                    }
                    materials.append(
                        TraceMaterial(
                            pigment: source.pigment, reflection: finish == .paving ? .variableGloss : .mirror(0),
                            twoSided: finish?.isTwoSided == true,
                            emission: emissionChannel == 0
                                ? nil
                                : TraceEmission(channel: emissionChannel, usesInstanceGain: finish == .tailLamp),
                            glyph: glyph))
                }
                let face = TraceFace(tag: car ? tag & 255 : tag, material: material)
                faces += [face, face]
                let normal =
                    posed
                    ? norm(simd_cross(positions[start + 1] - positions[start], positions[start + 2] - positions[start]))
                    : source.normal
                for index in start..<start + 4 {
                    vertices.append(
                        TraceVertex(
                            position: car ? geometry.vertices[index].position : positions[index], normal: normal))
                }
            }
            return TraceMesh(vertices: vertices, indices: indices, faces: faces)
        }

        var palmQuads: [Int] = []
        var palmParts: [TracePalmPart] = []
        func append(_ range: Range<Int>, part: TracePalmPart) {
            for start in stride(from: range.lowerBound, to: range.upperBound, by: 4) {
                palmQuads.append(start)
                palmParts.append(part)
            }
        }
        for palm in geometry.palms {
            append(
                palm.upperTrunk,
                part: TracePalmPart(
                    pivotAndPhase: SIMD4(palm.hinge, palm.phase), axisAndPhase: .zero,
                    inverseHeight: 1 / (palm.crown.y - palm.hinge.y)))
            for frond in palm.fronds {
                append(
                    frond.vertices,
                    part: TracePalmPart(
                        pivotAndPhase: SIMD4(palm.crown, palm.phase), axisAndPhase: SIMD4(frond.axis, frond.phase),
                        inverseHeight: 0))
            }
        }
        let moving = Set(palmQuads)
        let streetQuads = stride(from: 0, to: streetCount, by: 4).filter { !moving.contains($0) }
        var street = mesh(quadStarts: streetQuads, car: false)
        let palms = mesh(quadStarts: palmQuads, car: false, posed: options.cpuPalms)
        let deformation: TraceDeformation?
        if options.cpuPalms {
            deformation = nil
        } else {
            precondition(MemoryLayout<TracePalmPart>.stride == 48)
            guard
                let parameters = palmParts.withUnsafeBytes({ bytes in
                    device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
                })
            else { throw PathTracingError("Could not allocate palm rig parameters.") }
            deformation = TraceDeformation(
                mesh: 1,
                pose: { SIMD4(scene.time, scene.windIntensity, scene.weather.wind.x, scene.weather.wind.y) },
                pipeline: try library.computePipeline("pose_trace_palms"), parameters: parameters)
        }
        var area: Float = 0
        var lights: [TraceAreaLight] = []
        for (i, face) in street.faces.enumerated()
        where emission == .transport && materials[Int(face.material)].emission != nil {
            let a = street.vertices[Int(street.indices[i * 3])].position
            let b = street.vertices[Int(street.indices[i * 3 + 1])].position
            let c = street.vertices[Int(street.indices[i * 3 + 2])].position
            let triangleArea = 0.5 * simd_length(simd_cross(b - a, c - a))
            if triangleArea > 0 {
                street.faces[i].sampledEmitter = 1
                area += triangleArea
                lights.append(TraceAreaLight(a: a, b: b, c: c, cumulativeArea: area, material: face.material))
            }
        }
        let areaLights = lights
        let staticInstance = TraceInstance(
            mesh: 0, tag: 0, materialBase: 0, translation: .zero,
            linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: .max)
        let palmInstance = TraceInstance(
            mesh: 1, tag: 0, materialBase: 0, translation: .zero,
            linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: .max - 1)
        let appearances =
            options.frozen
            ? Array(Set(scene.traffic.cars.map(\.appearance))).sorted() : Array(geometry.carMeshes.indices)
        let meshIDs = Dictionary(uniqueKeysWithValues: appearances.enumerated().map { ($1, $0 + 2) })
        let meshes =
            [street, palms]
            + appearances.map { appearance in
                let car = geometry.carMeshes[appearance]
                return mesh(
                    quadStarts: Array(stride(from: car.vertices.lowerBound, to: car.vertices.upperBound, by: 4)),
                    car: true)
            }
        let capacity = 2 + scene.traffic.settings.lanes.count * scene.traffic.settings.laneCapacity
        var historyClock = scene.clock
        return TraceScene(
            meshes: meshes, materials: materials, areaLights: areaLights,
            bloomThreshold: OceanDriveScene.bloomThreshold,
            instanceCapacity: options.frozen ? nil : capacity, deformation: deformation,
            overlay: try oceanDriveOverlay(scene, options: options, library: library),
            compositeStyle: options.pass == .transport ? { scene.traceCompositeStyle } : nil,
            needsHistoryReset: {
                defer { historyClock = scene.clock }
                return scene.clock != historyClock
            },
            instances: {
                [staticInstance, palmInstance]
                    + scene.traffic.cars.map { car in
                        let pose = car.pose(in: scene.traffic.settings.lanes[car.lane])
                        return TraceInstance(
                            mesh: meshIDs[car.appearance]!, tag: car.owner << 8, materialBase: 0,
                            translation: pose.origin,
                            linear: pose.rotation, normal: pose.rotation, id: car.id, emissionGain: car.tailIntensity)
                    }
            },
            lighting: {
                let env = scene.environment
                let daylight = clamp01((env.ambient - 0.32) / 0.23)
                let tracedDaylight = options.pass == .transport ? daylight : 0
                // Use the civil-time palette as a tint for skylight. Its display RGB is too dim to light the street.
                let skyGain = 1 + 1.15 * tracedDaylight
                let skyFill = V3(0.12, 0.15, 0.19) * tracedDaylight
                let sunStrength = lerp(0.12, 0.75, daylight) + 0.47 * tracedDaylight
                let windows = env.windows * (1 - 0.70 * tracedDaylight)
                return TraceLighting(
                    direction: norm(env.direction),
                    skyLow: env.skyBottom * skyGain + skyFill,
                    skyHigh: env.skyTop * skyGain + skyFill,
                    directional: env.tint * sunStrength,
                    emissionScale: emission == .off
                        ? .zero : SIMD4(env.neon, windows, env.streetLamps, env.vehicleLamps),
                    diagnosticAmbient: env.ambient, emissionTransport: emission == .transport,
                    gloss: TraceGloss(
                        coverage: options.wetness ?? scene.weather.wetness, roughness: options.roughness,
                        dryRoughness: 0.52, darkening: 0.34))
            })
    }

    private var traceCompositeStyle: ASCIICompositeStyle {
        let daylight = clamp01((environment.ambient - 0.32) / 0.23)
        return ASCIICompositeStyle(
            top: lerp(style.top, rgb(76, 151, 217) * environment.tint, daylight),
            bottom: lerp(style.bottom, rgb(166, 210, 232) * environment.tint, daylight),
            compactGlow: style.compactGlow, glowStrength: style.glowStrength,
            surfaceBacking: style.surfaceBacking)
    }

}

private func oceanDriveOverlay(
    _ scene: OceanDriveScene, options: OceanDriveTraceOptions, library: MTLLibrary
) throws -> TraceOverlay {
    func trafficContrast() -> Float {
        guard options.pass == .transport, !scene.traffic.cars.isEmpty else { return 0 }
        return 1 - smooth(0.32, 0.50, scene.environment.ambient)
    }
    return TraceOverlay(
        pipeline: try library.computePipeline("trace_ocean_overlay"),
        active: { trafficContrast() > 0 || (options.visibleRain && scene.weather.hasDrops) },
        bind: { encoder in
            var rain = OceanDriveMetalRain(scene, visible: options.visibleRain)
            var values = SIMD4(rain.grid.x, rain.grid.y, rain.grid.z, rain.count)
            var traffic = SIMD2(OceanDriveGeometry.firstCarOwner, trafficContrast().bitPattern)
            encoder.setBytes(&values, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 0)
            encoder.setBytes(&rain.samples, length: MemoryLayout<simd_float4x4>.stride, index: 1)
            encoder.setBytes(&traffic, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 2)
        })
}

private struct MaterialKey: Hashable {
    let pigment: V3
    let finish: UInt8
    let car: Bool
}

private struct TracePalmPart {
    // periphery:ignore - Read by pose_trace_palms.
    let pivotAndPhase: SIMD4<Float>
    // periphery:ignore - Read by pose_trace_palms.
    let axisAndPhase: SIMD4<Float>
    // periphery:ignore - Read by pose_trace_palms.
    let inverseHeight: Float
}
