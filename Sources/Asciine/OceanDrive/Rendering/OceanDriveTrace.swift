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
    var wind = true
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
        let source = geometry.mesh
        var posedVertices: [Int: OceanDriveIndexedMesh.Vertex] = [:]
        if options.cpuPalms { scene.posePalms { posedVertices[$0] = $1 } }
        let parts = scene.palmParts
        let staticPart = PalmPart(pivotAndPhase: .zero, axisAndPhase: .zero, inverseHeight: -1)
        var materials: [TraceMaterial] = []
        var palette: [MaterialKey: UInt32] = [:]
        var palmParts: [PalmPart] = []

        var windowFaces: [(face: Int, room: Int, lit: TraceFace)] = []

        func materialIndex(
            _ finish: OceanDriveGeometry.Finish, pigment: V3, car: Bool, headlight: Bool
        ) -> UInt32 {
            let key = MaterialKey(pigment: pigment, finish: finish.rawValue, car: car, headlight: headlight)
            if let index = palette[key] { return index }
            let material = UInt32(materials.count)
            palette[key] = material
            let glyph: TraceGlyph
            var emissionChannel: UInt8 = 0
            var instanceGain: TraceEmission.InstanceGain?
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
                if car && finish == .tailLamp { instanceGain = .secondary }
                if headlight { instanceGain = .primary }
            case .paint: glyph = .fixed(61)
            default: glyph = .ramp
            }
            materials.append(
                TraceMaterial(
                    pigment: pigment, reflection: finish == .paving ? .variableGloss : .mirror(0),
                    twoSided: finish.isTwoSided,
                    emission: emissionChannel == 0
                        ? nil
                        : TraceEmission(channel: emissionChannel, instanceGain: instanceGain),
                    glyph: glyph))
            return material
        }

        func mesh(
            _ primitives: [Int], car: Bool = false, deforming: Bool = false, paint: V3 = .zero,
            animateWindows: Bool = false
        ) -> TraceMesh {
            var vertices: [TraceVertex] = []
            var indices: [UInt32] = []
            var faces: [TraceFace] = []
            var remap: [UInt32: UInt32] = [:]
            indices.reserveCapacity(primitives.count * 3)
            faces.reserveCapacity(primitives.count)
            for primitive in primitives {
                let triangle = source.triangles[primitive]
                let pigment = triangle.material.color(paint: paint)
                let headlight = car && triangle.lamp?.isHeadlight == true
                let room = scene.windowIndex(for: triangle.windowKey)
                let finish: OceanDriveGeometry.Finish = animateWindows && room != 0 ? .glass : triangle.material.finish
                let taggedFinish: OceanDriveGeometry.Finish =
                    finish == .tailLamp || finish == .canopyLamp ? .neon : finish
                let owner = car ? 0 : triangle.owner << 8
                if animateWindows && room != 0 {
                    let lit = TraceFace(
                        tag: owner | UInt32(OceanDriveGeometry.Finish.window.rawValue),
                        material: materialIndex(.window, pigment: rgb(252, 180, 116), car: false, headlight: false))
                    windowFaces.append((faces.count, room, lit))
                }
                faces.append(
                    TraceFace(
                        tag: owner | UInt32(taggedFinish.rawValue),
                        material: materialIndex(finish, pigment: pigment, car: car, headlight: headlight)))
                for corner in 0..<3 {
                    let global = triangle.indices[corner]
                    if let local = remap[global] {
                        indices.append(local)
                        continue
                    }
                    let local = UInt32(vertices.count)
                    remap[global] = local
                    indices.append(local)
                    let vertex = posedVertices[Int(global)] ?? source.vertices[Int(global)]
                    vertices.append(TraceVertex(position: vertex.position, normal: vertex.normal))
                    if deforming {
                        palmParts.append(vertex.deformationPart.map { parts[$0] } ?? staticPart)
                    }
                }
            }
            return TraceMesh(vertices: vertices, indices: indices, faces: faces)
        }

        var stationary: [Int] = [], moving: [Int] = []
        for i in geometry.streetTriangles {
            if source.hasDeformation(source.triangles[i]) {
                moving.append(i)
            } else {
                stationary.append(i)
            }
        }
        let street = mesh(stationary, animateWindows: true)
        let palms = mesh(moving, deforming: !options.cpuPalms && options.wind)
        let deformation: TraceDeformation?
        if palmParts.isEmpty {
            deformation = nil
        } else {
            precondition(MemoryLayout<PalmPart>.stride == 48)
            guard
                let parameters = palmParts.withUnsafeBytes({ bytes in
                    device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
                })
            else { throw PathTracingError("Could not allocate palm rig parameters.") }
            deformation = TraceDeformation(
                mesh: street.faces.isEmpty ? 0 : 1,
                pose: { SIMD4(scene.time, scene.windIntensity, scene.weather.wind.x, scene.weather.wind.y) },
                pipeline: try library.computePipeline("pose_trace_palms"), parameters: parameters)
        }
        let windowFaceIndices = Set(windowFaces.map(\.face))
        var emitters: [(face: Int, a: V3, b: V3, c: V3, area: Float)] = []
        for (i, face) in street.faces.enumerated()
        where emission == .transport
            && (windowFaceIndices.contains(i) || materials[Int(face.material)].emission != nil)
        {
            let a = street.vertices[Int(street.indices[i * 3])].position
            let b = street.vertices[Int(street.indices[i * 3 + 1])].position
            let c = street.vertices[Int(street.indices[i * 3 + 2])].position
            let area = 0.5 * simd_length(simd_cross(b - a, c - a))
            if area > 0 { emitters.append((i, a, b, c, area)) }
        }
        func streetAppearance(_ frame: OceanDriveWindows.Frame) -> (faces: [TraceFace], lights: [TraceAreaLight]) {
            var faces = street.faces
            for window in windowFaces where frame.isLit(window.room) {
                faces[window.face] = window.lit
            }
            var area: Float = 0
            var lights: [TraceAreaLight] = []
            for emitter in emitters {
                let face = emitter.face
                let material = faces[face].material
                guard materials[Int(material)].emission != nil else { continue }
                faces[face].sampledEmitter = 1
                area += emitter.area
                lights.append(
                    TraceAreaLight(a: emitter.a, b: emitter.b, c: emitter.c, cumulativeArea: area, material: material))
            }
            return (faces, lights)
        }
        let scenery = [street, palms].filter { !$0.faces.isEmpty }
        let sceneryInstances = scenery.indices.map {
            TraceInstance(
                mesh: $0, tag: 0, materialBase: 0, translation: .zero,
                linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: UInt64.max - UInt64($0))
        }
        let appearances =
            options.frozen
            ? Array(Set(scene.traffic.cars.map(\.appearance))).sorted() : Array(geometry.carMeshes.indices)
        let meshIDs = Dictionary(uniqueKeysWithValues: appearances.enumerated().map { ($1, $0 + scenery.count) })
        let vehicleMaterialStart = materials.count
        var meshes =
            scenery
            + appearances.map {
                mesh(Array(geometry.carMeshes[$0].triangles), car: true, paint: geometry.carMeshes[$0].paint)
            }
        // Each tint gets a contiguous vehicle palette so all cars can still share their meshes.
        let vehicleMaterials = Array(materials[vehicleMaterialStart...])
        var materialOffsets: [StreetCar.HeadlightTint: UInt32] = [:]
        for tint in StreetCar.HeadlightTint.allCases {
            materialOffsets[tint] = UInt32(materials.count - vehicleMaterialStart)
            materials += vehicleMaterials.map { material in
                guard material.emission?.instanceGain == .primary else { return material }
                return TraceMaterial(
                    pigment: tint.pigment, reflection: material.reflection, twoSided: material.twoSided,
                    emission: material.emission, glyph: material.glyph)
            }
        }
        let capacity = scenery.count + scene.traffic.settings.lanes.count * scene.traffic.settings.laneCapacity
        let initialFrame = scene.windowFrame
        let initialAppearance = streetAppearance(initialFrame)
        if !street.faces.isEmpty { meshes[0].faces = initialAppearance.faces }
        let appearanceSource: TraceAppearanceSource?
        if windowFaces.isEmpty {
            appearanceSource = nil
        } else {
            let otherFaces = meshes.dropFirst().flatMap(\.faces)
            appearanceSource = TraceAppearanceSource(initialRevision: initialFrame.revision) { revision in
                let frame = scene.windowFrame
                guard revision != frame.revision else { return nil }
                let appearance = streetAppearance(frame)
                return TraceAppearance(
                    revision: frame.revision, faces: appearance.faces + otherFaces, areaLights: appearance.lights)
            }
        }
        var historyClock = scene.clock
        return TraceScene(
            meshes: meshes, materials: materials, areaLights: initialAppearance.lights,
            bloomThreshold: OceanDriveScene.bloomThreshold,
            instanceCapacity: options.frozen ? nil : capacity, deformation: deformation,
            overlay: try oceanDriveOverlay(scene, options: options, library: library),
            exportsSpotlightIrradiance: options.visibleRain && options.pass == .transport && emission == .transport,
            compositeStyle: options.pass == .transport ? { scene.traceCompositeStyle } : nil,
            needsHistoryReset: {
                defer { historyClock = scene.clock }
                return scene.clock != historyClock
            },
            appearance: appearanceSource,
            instances: {
                sceneryInstances
                    + scene.traffic.cars.map { car in
                        let pose = car.pose(in: scene.traffic.settings.lanes[car.lane])
                        return TraceInstance(
                            mesh: meshIDs[car.appearance]!, tag: car.owner << 8,
                            materialBase: car.headlightTint.flatMap { materialOffsets[$0] } ?? 0,
                            translation: pose.origin,
                            linear: pose.rotation, normal: pose.rotation, id: car.id,
                            emissionGains: SIMD2(car.lampGain, car.tailIntensity))
                    }
            },
            lighting: {
                let env = scene.environment
                let daylight = env.daylight
                let tracedDaylight = options.pass == .transport ? daylight : 0
                // Use the civil-time palette as a tint for skylight. Its display RGB is too dim to light the street.
                let skyGain = 1 + 1.15 * tracedDaylight
                let skyFill = V3(0.12, 0.15, 0.19) * tracedDaylight
                let nightStrength: Float = options.pass == .transport ? 0.48 : 0.12
                let sunStrength = lerp(nightStrength, 0.75, daylight) + 0.47 * tracedDaylight
                let sunGain: Float = options.pass == .transport ? env.daylightGain : 1
                let windows = env.windows * (1 - 0.70 * tracedDaylight)
                let spots =
                    options.pass == .transport && emission == .transport
                    ? scene.vehicleSpotLights() : (lights: [], headlightCount: 0)
                return TraceLighting(
                    direction: norm(env.direction),
                    skyLow: env.skyBottom * skyGain + skyFill,
                    skyHigh: env.skyTop * skyGain + skyFill,
                    directional: sunGain * (env.tint * sunStrength),
                    emissionScale: emission == .off
                        ? .zero : SIMD4(env.neon, windows, env.streetLamps, env.vehicleLamps),
                    diagnosticAmbient: env.ambient, emissionTransport: emission == .transport,
                    gloss: TraceGloss(
                        coverage: options.wetness ?? scene.weather.wetness, roughness: options.roughness,
                        dryRoughness: 0.52, darkening: 0.34),
                    spotLights: spots.lights,
                    toneCompression: options.pass == .transport ? env.daylightCompression : 0,
                    exportedSpotlightCount: options.visibleRain && scene.weather.intensity > 0
                        ? spots.headlightCount : 0)
            })
    }

    private var traceCompositeStyle: ASCIICompositeStyle {
        let daylight = environment.daylight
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
        active: {
            trafficContrast() > 0 || (options.visibleRain && (scene.weather.hasDrops || scene.weather.intensity > 0))
        },
        bind: { encoder in
            var rain = OceanDriveMetalRain(scene, visible: options.visibleRain)
            var values = SIMD4(rain.grid.x, rain.grid.y, rain.grid.z, rain.count)
            let toneMapped = options.pass == .transport && scene.environment.daylight > 0
            let splashExposure = 0.8 / scene.environment.daylightGain
            var traffic = SIMD4(
                OceanDriveGeometry.firstCarOwner, trafficContrast().bitPattern, toneMapped ? 1 : 0,
                splashExposure.bitPattern)
            var splash = rain.splash
            encoder.setBytes(&values, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 0)
            encoder.setBytes(&rain.samples, length: MemoryLayout<simd_float4x4>.stride, index: 1)
            encoder.setBytes(&traffic, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 2)
            encoder.setBytes(&splash, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 3)
        })
}

private struct MaterialKey: Hashable {
    let pigment: V3
    let finish: UInt8
    let car: Bool
    let headlight: Bool
}
