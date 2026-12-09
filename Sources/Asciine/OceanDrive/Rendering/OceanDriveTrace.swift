import Metal
import simd

struct OceanDriveTraceOptions {
    enum Emission: String { case off, visible, transport }
    enum RoadGlyph: String { case fixed, radiance, highlight }
    enum LampMode: String { case off, dark, bsdf, area }
    enum LampEmission {
        case lambertian, asymmetric
        case custom(TraceAngularEmission)

        func profile() throws -> TraceAngularEmission? {
            switch self {
            case .lambertian: return nil
            case .asymmetric:
                return try TraceAngularEmission(
                    tangent: V3(0, 0, 1), aimDegrees: 20, exponent: 2, transverseSharpness: 10)
            case .custom(let profile): return profile
            }
        }
    }

    struct LampDiagnostic {
        var mode = LampMode.off
        var lamp = OceanDriveStreetLamp()
    }

    static let productionNightSkyFill: Float = 0.28

    var emission: Emission = .transport
    var roadGlyph: RoadGlyph = .highlight
    var pass: PathTracingSettings.Pass = .transport
    var wetness: Float?
    var roughness: Float = 0.16
    var cpuPalms = false
    var wind = true
    var frozen = false
    var visibleRain = true
    var lampDiagnostic: LampDiagnostic?
    var lampEmission: LampEmission = .asymmetric
    var nightSkyFill: Float = 0
}

extension OceanDriveScene: PathTracingScene {
    var pathTracing: PathTracingScene? { self }

    func makeTraceInput(device: MTLDevice) throws -> TraceScene {
        try makeTraceInput(
            device: device, options: OceanDriveTraceOptions(nightSkyFill: OceanDriveTraceOptions.productionNightSkyFill)
        )
    }

    func makeTraceInput(device: MTLDevice, options: OceanDriveTraceOptions) throws -> TraceScene {
        let scene = self
        let library = try ShaderLibrary.load("OceanDriveTrace", device: device)
        let geometry = scene.geometry
        let emission = options.emission
        let lampAngular = try options.lampEmission.profile()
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
        for i in geometry.streetTrianglesBeforeLamps {
            if source.hasDeformation(source.triangles[i]) {
                moving.append(i)
            } else {
                stationary.append(i)
            }
        }
        var street = mesh(stationary, animateWindows: true)
        street.samplesEmission = emission == .transport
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
        var scenery = [street, palms].filter { !$0.faces.isEmpty }
        let streetMeshCount = scenery.count
        var lampGains: [Float] = []
        var unlitLensMaterials: [UInt32: UInt32] = [:]
        if let diagnostic = options.lampDiagnostic {
            if diagnostic.mode != .off {
                let asset = try OceanDriveGeometry.checkedAsset(OceanDriveStreetLamp.assetPath)
                var fixture = OceanDriveIndexedMesh()
                fixture.append(diagnostic.lamp.placedMesh(asset.mesh), owner: 60)
                scenery.append(
                    traceStreetLamp(
                        vertices: fixture.vertices[...], triangles: fixture.triangles[...], lamp: diagnostic.lamp,
                        mode: diagnostic.mode, emission: emission, angular: lampAngular,
                        materials: &materials))
                lampGains.append(streetLampTraceGain(diagnostic.lamp))
            }
        } else {
            for fixture in geometry.streetLampMeshes {
                let firstMaterial = materials.count
                let lamp = traceStreetLamp(
                    vertices: source.vertices[fixture.vertices], triangles: source.triangles[fixture.triangles],
                    lamp: fixture.lamp, mode: .area, emission: emission, angular: lampAngular,
                    materials: &materials)
                for index in firstMaterial..<materials.count where materials[index].emission != nil {
                    var lens = materials[index]
                    lens.emission = nil
                    lens.glyph = .ramp
                    unlitLensMaterials[UInt32(index)] = UInt32(materials.count)
                    materials.append(lens)
                }
                scenery.append(lamp)
                lampGains.append(streetLampTraceGain(fixture.lamp))
            }
        }
        let sceneryInstances = scenery.indices.map {
            TraceInstance(
                mesh: $0, tag: 0, materialBase: 0, translation: .zero,
                linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: UInt64.max - UInt64($0),
                emissionGains: SIMD2($0 >= streetMeshCount ? lampGains[$0 - streetMeshCount] : 1, 1))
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
        func lampsAreOn() -> Bool { unlitLensMaterials.isEmpty || scene.environment.roadLampsOn }
        func appearanceKey(_ frame: OceanDriveWindows.Frame, lampsOn: Bool) -> UInt64 {
            (frame.revision << 1) | (lampsOn ? 1 : 0)
        }
        func unlitFaces(_ faces: [TraceFace]) -> [TraceFace] {
            faces.map { face in
                guard let material = unlitLensMaterials[face.material] else { return face }
                var unlit = face
                unlit.material = material
                return unlit
            }
        }
        func streetFaces(_ frame: OceanDriveWindows.Frame) -> [TraceFace] {
            var faces = street.faces
            for window in windowFaces where frame.isLit(window.room) {
                faces[window.face] = window.lit
            }
            return faces
        }
        let initialLampsOn = lampsAreOn()
        let otherFaces = meshes.dropFirst(street.faces.isEmpty ? 0 : 1).flatMap(\.faces)
        let daytimeFaces = unlitLensMaterials.isEmpty ? otherFaces : unlitFaces(otherFaces)
        if !street.faces.isEmpty {
            meshes[0] = TraceMesh(
                vertices: street.vertices, indices: street.indices, faces: streetFaces(initialFrame),
                samplesEmission: street.samplesEmission)
        }
        if !initialLampsOn {
            for i in streetMeshCount..<scenery.count {
                let lamp = meshes[i]
                meshes[i] = TraceMesh(
                    vertices: lamp.vertices, indices: lamp.indices, faces: unlitFaces(lamp.faces),
                    samplesEmission: lamp.samplesEmission)
            }
        }
        let appearanceSource: TraceAppearanceSource?
        if windowFaces.isEmpty && unlitLensMaterials.isEmpty {
            appearanceSource = nil
        } else {
            let initialRevision = appearanceKey(initialFrame, lampsOn: initialLampsOn)
            appearanceSource = TraceAppearanceSource(initialRevision: initialRevision) { revision in
                let frame = scene.windowFrame
                let lampsOn = lampsAreOn()
                let next = appearanceKey(frame, lampsOn: lampsOn)
                guard revision != next else { return nil }
                return TraceAppearance(
                    revision: next, faces: streetFaces(frame) + (lampsOn ? otherFaces : daytimeFaces))
            }
        }
        var historyClock = scene.clock
        var historyLampsOn = initialLampsOn
        var historySolarPath = scene.solarPathOverride
        var historyLunarOverride = scene.lunarOverrideRevision
        return TraceScene(
            meshes: meshes, materials: materials,
            bloomThreshold: OceanDriveScene.bloomThreshold,
            instanceCapacity: options.frozen ? nil : capacity, deformation: deformation,
            overlay: try oceanDriveOverlay(scene, options: options, library: library),
            exportsSpotlightIrradiance: options.visibleRain && options.pass == .transport && emission == .transport,
            compositeStyle: options.pass == .transport ? { scene.traceCompositeStyle } : nil,
            presentationSky: {
                let env = scene.environment
                return env.skyField(exposure: options.pass == .transport ? env.tracePresentationLift : 1)
            },
            needsHistoryReset: {
                let lampsOn = lampsAreOn()
                let solarPath = scene.solarPathOverride
                defer {
                    historyClock = scene.clock
                    historyLampsOn = lampsOn
                    historySolarPath = solarPath
                    historyLunarOverride = scene.lunarOverrideRevision
                }
                return scene.clock != historyClock || lampsOn != historyLampsOn || solarPath != historySolarPath
                    || scene.lunarOverrideRevision != historyLunarOverride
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
                let cloudOpacity = env.cloudOpacity
                let stormDim = max(
                    0.42, 1 - 0.32 * env.rainIntensity * (0.4 + 0.6 * daylight) - 0.14 * cloudOpacity * daylight)
                let nightFill = V3(0.72, 0.84, 1) * (options.nightSkyFill * (1 - tracedDaylight))
                // Scale the weather-driven sky palette into linear path-tracing radiance.
                // Overcast raises relative diffuse sky fill while strong clouds/rain moderate overall day brightness.
                let skyExposure = lerp(0.72, 2.25 + 1.15 * cloudOpacity, tracedDaylight) * stormDim
                let sunDirectional: V3
                let moonDirectional: V3
                if options.pass == .transport {
                    let sunGain = lerp(1.15, 13.5, env.daylightCompression)
                    sunDirectional = env.sunIntensity > 0.001 ? env.sunColor * (sunGain * env.sunIntensity) : .zero
                    let moonGain: Float = 0.44 * lerp(1.0, 0.35, tracedDaylight)
                    moonDirectional = env.moonIntensity > 0.001 ? env.moonColor * (moonGain * env.moonIntensity) : .zero
                } else {
                    sunDirectional = env.sunIntensity > 0.001 ? env.sunColor * env.sunRasterStrength : .zero
                    moonDirectional = env.moonIntensity > 0.001 ? env.moonColor * env.moonRasterStrength : .zero
                }
                let windows = env.windows * (1 - 0.70 * tracedDaylight * (1 - 0.82 * env.ambientGloom))
                let spots =
                    options.pass == .transport && emission == .transport
                    ? scene.vehicleSpotLights() : (lights: [], headlightCount: 0)
                let traceSky: SkyField? =
                    options.pass == .transport || options.pass == .mirror
                    ? env.skyField(
                        exposure: skyExposure, diskRadianceScale: 1.45,
                        cloudShadowStrength: options.pass == .transport ? env.cloudShadowStrength : 0,
                        nightFill: nightFill) : nil
                let traceAtmosphere =
                    options.pass == .transport ? env.traceAtmosphere(toneCompression: env.daylightCompression) : .none
                return TraceLighting(
                    direction: env.sunDirection,
                    directional: sunDirectional,
                    secondaryDirection: env.moonDirection,
                    secondaryDirectional: moonDirectional,
                    emissionScale: emission == .off
                        ? .zero : SIMD4(env.neon, windows, env.streetLamps, env.vehicleLamps),
                    diagnosticAmbient: env.ambient, emissionTransport: emission == .transport,
                    gloss: TraceGloss(
                        coverage: options.wetness ?? scene.weather.wetness, roughness: options.roughness,
                        dryRoughness: 0.52, darkening: 0.34),
                    spotLights: spots.lights,
                    toneCompression: options.pass == .transport ? env.daylightCompression : 0,
                    exportedSpotlightCount: options.visibleRain && scene.weather.intensity > 0
                        ? spots.headlightCount : 0,
                    sky: traceSky,
                    atmosphere: traceAtmosphere)
            })
    }

    private var traceCompositeStyle: ASCIICompositeStyle {
        let lift = environment.tracePresentationLift
        return ASCIICompositeStyle(
            top: simd_clamp(style.top * lift, .zero, .one),
            bottom: simd_clamp(style.bottom * lift, .zero, .one),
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
            let splashExposure = scene.environment.roadLightExposure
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

private func streetLampTraceGain(_ lamp: OceanDriveStreetLamp) -> Float {
    // Keep total emission at the original panel's reference level when the authored lens shrinks.
    let reference = OceanDriveStreetLamp.referenceSize, authored = OceanDriveStreetLamp.authoredSize
    let referenceArea = reference.x * reference.y
    let authoredArea = authored.x * authored.y
    return lamp.intensity * referenceArea / (authoredArea * OceanDriveStreetLamp.lensReflectance)
}

private func traceStreetLamp(
    vertices: ArraySlice<OceanDriveIndexedMesh.Vertex>, triangles: ArraySlice<OceanDriveIndexedMesh.Triangle>,
    lamp: OceanDriveStreetLamp, mode: OceanDriveTraceOptions.LampMode, emission: OceanDriveTraceOptions.Emission,
    angular: TraceAngularEmission?, materials: inout [TraceMaterial]
) -> TraceMesh {
    var indices: [UInt32] = []
    var faces: [TraceFace] = []
    var bodyMaterials: [V3: UInt32] = [:]
    var lensMaterials: [V3: UInt32] = [:]
    let orientation =
        simd_quatf(angle: lamp.yaw * .pi / 180, axis: V3(0, 1, 0))
        * simd_quatf(angle: -lamp.tilt * .pi / 180, axis: V3(1, 0, 0))
    let light =
        mode == .dark || emission == .off
        ? nil : TraceEmission(channel: 3, instanceGain: .primary, angular: angular?.rotated(orientation))
    let base = UInt32(vertices.startIndex)
    for triangle in triangles {
        let isLens = triangle.lamp == .canopy
        let pigment =
            isLens
            ? (lamp.color ?? triangle.material.color()) * OceanDriveStreetLamp.lensReflectance
            : triangle.material.color()
        let existing = isLens ? lensMaterials[pigment] : bodyMaterials[pigment]
        let slot = existing ?? UInt32(materials.count)
        if existing == nil {
            materials.append(
                TraceMaterial(pigment: pigment, emission: isLens ? light : nil, glyph: isLens ? .fixed(64) : .ramp))
            if isLens { lensMaterials[pigment] = slot } else { bodyMaterials[pigment] = slot }
        }
        let finish = isLens ? OceanDriveGeometry.Finish.canopyLamp : triangle.material.finish
        faces.append(TraceFace(tag: triangle.owner << 8 | UInt32(finish.rawValue), material: slot))
        indices.append(contentsOf: [triangle.indices.x - base, triangle.indices.y - base, triangle.indices.z - base])
    }
    return TraceMesh(
        vertices: vertices.map { TraceVertex(position: $0.position, normal: $0.normal) },
        indices: indices, faces: faces, samplesEmission: mode == .area && emission == .transport)
}
