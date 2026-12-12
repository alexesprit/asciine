import AsciineRenderToolSupport
import Foundation
import Metal
import simd
import Testing

@testable import AsciineEngine

@MainActor
@Suite(
    .serialized,
    .enabled(
        if: ProcessInfo.processInfo.environment["ASCIINE_RUN_METAL"] == "1", "Run make test-metal to enable this suite")
)
struct GGXTransportTests {
    private struct Fixture {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let grid = GridMetrics(pixels: CGSize(width: 96, height: 64), cellWidth: 8)
        let normal = V3(0, 0, 1)
        let style = ASCIICompositeStyle(top: .zero, bottom: .zero, glowStrength: 0, linearLight: true)
        let pigment = V3(0.5, 0.6, 0.7)
        let f0 = V3(0.08, 0.32, 0.78)

        init() throws {
            device = try #require(MTLCreateSystemDefaultDevice())
            queue = try #require(device.makeCommandQueue())
        }

        private func quad(
            _ x: ClosedRange<Float>, _ y: ClosedRange<Float>, z: Float, material: UInt32, object: UInt32,
            up: Bool, registered: Bool = false, shadingNormal: V3? = nil
        ) -> TraceMesh {
            let vertices = [
                V3(x.lowerBound, y.lowerBound, z), V3(x.upperBound, y.lowerBound, z),
                V3(x.upperBound, y.upperBound, z), V3(x.lowerBound, y.upperBound, z),
            ].map { TraceVertex(position: $0, normal: shadingNormal ?? (up ? normal : -normal)) }
            let face = TraceFace(tag: (object << 8) | 2, material: material)
            return TraceMesh(
                vertices: vertices, indices: up ? [0, 1, 2, 0, 2, 3] : [0, 2, 1, 0, 3, 2],
                faces: [face, face], samplesEmission: registered)
        }

        func terminalScene(roughness: Float, mixed: Bool = false) -> TraceScene {
            let tilt = Float.pi / 9
            let meshes = [
                quad(
                    -0.25...0.25, -0.25...0.25, z: 0, material: 0, object: 1, up: true,
                    shadingNormal: V3(sin(tilt), 0, cos(tilt))),
                quad(0.6...1.05, -0.5...0.5, z: 1, material: 1, object: 2, up: false),
                quad(1.15...1.8, -0.4...0.4, z: 0.5, material: 2, object: 3, up: true, registered: true),
            ]
            let materials = [
                TraceMaterial(pigment: .zero, reflection: .mirror(1)),
                TraceMaterial(
                    pigment: pigment,
                    reflection: mixed ? .diffuseGGX(roughness: roughness, f0: f0) : .ggx(roughness: roughness, f0: f0)),
                TraceMaterial(pigment: V3(0.6, 0.3, 0.8), emission: TraceEmission(channel: 1)),
            ]
            let instances = meshes.indices.map {
                TraceInstance(
                    mesh: $0, tag: 0, materialBase: 0, translation: .zero,
                    linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: UInt64($0))
            }
            let light = TraceLighting(
                direction: normal, skyLow: .zero, skyHigh: .zero, directional: .zero,
                emissionScale: SIMD4(1, 0, 0, 0), emissionTransport: true)
            return TraceScene(meshes: meshes, materials: materials, instances: { instances }, lighting: { light })
        }

        func supportScene(distance: Float) -> TraceScene {
            let meshes = [
                quad(-1...1, -1...1, z: 0, material: 0, object: 1, up: true),
                quad(
                    (0.5 * distance)...(1.5 * distance), (-0.7 * distance)...(0.7 * distance),
                    z: 0.002 + distance, material: 1, object: 2, up: false, registered: true),
            ]
            let materials = [
                TraceMaterial(pigment: pigment, reflection: .ggx(roughness: 1, f0: V3(repeating: 1))),
                TraceMaterial(pigment: V3(0.6, 0.3, 0.8), emission: TraceEmission(channel: 1)),
            ]
            let instances = meshes.indices.map {
                TraceInstance(
                    mesh: $0, tag: 0, materialBase: 0, translation: .zero,
                    linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: UInt64($0))
            }
            let light = TraceLighting(
                direction: normal, skyLow: .zero, skyHigh: .zero, directional: .zero,
                emissionScale: SIMD4(1, 0, 0, 0), emissionTransport: true)
            return TraceScene(meshes: meshes, materials: materials, instances: { instances }, lighting: { light })
        }

        func scene(
            receiver: TraceMaterial, lighting: TraceLighting, registered: Bool? = nil,
            blocker: Bool = false, emitterFront: Bool = true, extra: TraceMaterial? = nil
        ) -> TraceScene {
            let red = TraceMaterial(pigment: V3(0.9, 0.2, 0.1), emission: TraceEmission(channel: 1))
            let blue = TraceMaterial(pigment: V3(0.1, 0.3, 0.9), emission: TraceEmission(channel: 2))
            var meshes = [quad(-3...3, -3...3, z: 0, material: 1, object: 1, up: true)]
            if let registered {
                meshes += [
                    quad(
                        0.5...1.5, -0.7...0.7, z: 1, material: 3, object: 2, up: !emitterFront, registered: registered),
                    quad(
                        -2 ... -0.5, -1...0.5, z: 1.4, material: 4, object: 3, up: !emitterFront, registered: registered
                    ),
                ]
                if blocker {
                    // Inside the legacy 0.001-unit early stop for near-normal rays.
                    meshes += [
                        quad(0.49...1.51, -0.71...0.71, z: 0.9998, material: 0, object: 4, up: false),
                        quad(-2.01 ... -0.49, -1.01...0.51, z: 1.3998, material: 0, object: 5, up: false),
                    ]
                }
            }
            let instances = meshes.indices.map {
                TraceInstance(
                    mesh: $0, tag: 0, materialBase: $0 == 0 ? 1 : 0, translation: .zero,
                    linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: UInt64($0))
            }
            return TraceScene(
                meshes: meshes,
                materials: [TraceMaterial(pigment: .zero), TraceMaterial(pigment: .zero), receiver, red, blue]
                    + (extra.map { [$0] } ?? []),
                exportsSpotlightIrradiance: !lighting.spotLights.isEmpty,
                instances: { instances }, lighting: { lighting })
        }

        func render(
            _ input: TraceScene, settings: PathTracingSettings, frames: Int = 1, updatePigments: Bool = false,
            expectedCDF: [UInt32]? = nil, expectedRevision: UInt64? = nil
        )
            throws
            -> (attributes: SIMD4<Float>, glyph: UInt8, tag: UInt32, slot: UInt32, spot: V3)
        {
            let tracer = try PathTracer(device: device, queue: queue, input: input, metrics: grid, settings: settings)
            if updatePigments {
                var pigments = input.materials.map(\.pigment)
                pigments[0] = V3(0.3, 0.6, 0.1)
                try tracer.acceleration.updatePigments(pigments, scene: input, device: device)
                pigments[2] = V3(0.3, 0.6, 0.1)
                #expect(throws: PathTracingError.self) {
                    try tracer.acceleration.updatePigments(pigments, scene: input, device: device)
                }
            }
            let camera = Camera(pos: V3(0, 0, 2), focal: 8, aspect: 2, cx: 5.5, cy: 1.5)
            for _ in 0..<frames {
                let command = try #require(queue.makeCommandBuffer())
                try tracer.encode(camera: camera, style: style, command: command, timings: nil, samples: nil)
                command.commit()
                try waitForRaytrace(command)
            }
            if let expectedRevision {
                #expect(tracer.materialRevision == expectedRevision && tracer.materialRejection == nil)
            }
            if let expectedCDF {
                let areaLights = tracer.acceleration.areaLights
                try #require(areaLights.count == expectedCDF.count)
                let lights = areaLights.buffer.contents().assumingMemoryBound(to: TraceAreaLight.self)
                for (index, expected) in expectedCDF.enumerated() {
                    // A few bins of rounding are possible from Float area and RGB.
                    #expect(abs(Int(lights[index].cumulative) - Int(expected)) <= 3)
                }
            }
            let layers = try readTraceDiagnostics(tracer, device: device)
            let center = grid.cols + 5
            func value<T>(_ layer: [UInt8], _ type: T.Type) -> T {
                layer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * MemoryLayout<T>.stride, as: type) }
            }
            var spot = V3.zero
            if let export = tracer.spotlightIrradiance {
                let bytes = try readOffscreen([export], queue: queue)
                let rgb = value(bytes[0], SIMD4<Float>.self)
                spot = V3(rgb.x, rgb.y, rgb.z)
            }
            return (
                value(layers[6], SIMD4<Float>.self), layers[2][4 * center + 3],
                value(layers[1], UInt32.self), value(layers[5], UInt32.self), spot
            )
        }
    }

    @Test func packedMaterialAndAnalyticSourcesThroughAllThreeKernels() throws {
        let fixture = try Fixture()
        let first = V3(0.11, 0.21, 0.31)
        let second = V3(0.27, 0.17, 0.09)
        let spot = V3(0.3, 0.5, 0.7)
        let angledSpot = V3(0.6, 0.2, 0.4)
        let lighting = TraceLighting(
            direction: fixture.normal, skyLow: .zero, skyHigh: .zero, directional: first,
            secondaryDirection: V3(0, 0.8, 0.6), secondaryDirectional: second,
            spotLights: [
                SpotLight(
                    positionAndRange: SIMD4(0, 0, 1, 2), directionAndOuterCos: SIMD4(0, 0, -1, 0.5),
                    intensityAndInnerCos: SIMD4(spot, 0.85)),
                SpotLight(
                    positionAndRange: SIMD4(0.75, 0, 1, 2), directionAndOuterCos: SIMD4(0, 0, -1, 0.65),
                    intensityAndInnerCos: SIMD4(angledSpot, 0.95)),
                SpotLight(
                    positionAndRange: SIMD4(0.75, 0, 1, 1.25), directionAndOuterCos: SIMD4(0, 0, -1, 0.65),
                    intensityAndInnerCos: SIMD4(V3(repeating: 10), 0.95)),
            ],
            exportedSpotlightCount: 3)
        let settings = PathTracingSettings(denoise: .off, diagnostics: true, temporal: .bounded)
        let material = TraceMaterial(
            pigment: fixture.pigment, reflection: .ggx(roughness: 1, f0: fixture.f0), glyph: .fixed(65))
        let packed = TraceMaterialUniforms(material)
        withUnsafeBytes(of: packed) { bytes in
            #expect(bytes.count == 80)
            #expect(bytes[24] == 2 && bytes[20] == 65)
            #expect(bytes.loadUnaligned(fromByteOffset: 16, as: Float.self) == 0)
            #expect(bytes.loadUnaligned(fromByteOffset: 64, as: SIMD4<Float>.self) == SIMD4(fixture.f0, 1))
        }
        let result = try fixture.render(fixture.scene(receiver: material, lighting: lighting), settings: settings)
        let aligned = spot * (0.75 * 0.75)
        let fade: Float = 1 - 1.5625 / 4
        let angled = angledSpot * (0.5 * fade * fade / 1.5625)
        let exported = aligned + angled * 0.8
        // At alpha=1 and normal view, the product pi*S simplifies to
        // Fresnel times ci / [2(1+ci)].
        func bridge(_ ci: Float) -> V3 {
            let facetCosine = sqrt((1 + ci) / 2)
            let fresnel = fixture.f0 + (1 - fixture.f0) * pow(1 - facetCosine, 5)
            return fresnel * (ci / (2 * (1 + ci)))
        }
        let expected = bridge(1) * (first + aligned) + bridge(0.6) * second + bridge(0.8) * angled
        let luma = V3(0.2126, 0.7152, 0.0722)
        #expect(result.tag == 0x102 && result.slot == 2 && result.glyph == 33)
        #expect(simd_distance(Self.rgb(result.attributes), expected) < 2e-6)
        #expect(abs(result.attributes.w - simd_dot(expected, luma) / simd_dot(fixture.pigment, luma)) < 2e-6)
        #expect(simd_distance(result.spot, exported) < 2e-6)
        let repacked = try fixture.render(
            fixture.scene(receiver: material, lighting: lighting), settings: settings, updatePigments: true)
        #expect(repacked.attributes == result.attributes && repacked.glyph == result.glyph)
        var mirror = material
        mirror.reflection = .ggx(roughness: 0, f0: fixture.f0)
        let delta = try fixture.render(fixture.scene(receiver: mirror, lighting: lighting), settings: settings)
        #expect(Self.rgb(delta.attributes) == .zero)
        #expect(simd_distance(delta.spot, exported) < 2e-6)

        for roughness: Float in [0, 1] {
            var mixed = material
            mixed.reflection = .diffuseGGX(roughness: roughness, f0: fixture.f0)
            withUnsafeBytes(of: TraceMaterialUniforms(mixed)) { bytes in
                #expect(bytes.count == 80 && bytes[24] == 3 && bytes[20] == 65)
                #expect(bytes.loadUnaligned(fromByteOffset: 0, as: V3.self) == fixture.pigment)
                #expect(bytes.loadUnaligned(fromByteOffset: 64, as: SIMD4<Float>.self) == SIMD4(fixture.f0, roughness))
            }
            let rendered = try fixture.render(fixture.scene(receiver: mixed, lighting: lighting), settings: settings)
            func diffuse(_ ci: Double) -> V3 {
                let normalization = 28 / 23.0 * DiffuseGGXReference.attenuation(1)
                return fixture.pigment * (1 - fixture.f0)
                    * Float(normalization * DiffuseGGXReference.attenuation(ci) * ci)
            }
            let expectedDiffuse = diffuse(1) * (first + aligned) + diffuse(0.6) * second + diffuse(0.8) * angled
            let expectedMixed = expectedDiffuse + (roughness == 1 ? expected : .zero)
            #expect(rendered.tag == 0x102 && rendered.slot == 2 && rendered.glyph == 33)
            #expect(simd_distance(Self.rgb(rendered.attributes), expectedMixed) < 2e-6)
            #expect(simd_distance(rendered.spot, exported) < 2e-6)
        }
    }

    @Test(arguments: [false, true])
    func validationAndLegacyDiagnosticBoundaries(mixed: Bool) throws {
        let fixture = try Fixture()
        let lighting = TraceLighting(direction: fixture.normal, directional: .zero)
        func material(roughness: Float, f0: V3) -> TraceMaterial {
            TraceMaterial(
                pigment: fixture.pigment,
                reflection: mixed ? .diffuseGGX(roughness: roughness, f0: f0) : .ggx(roughness: roughness, f0: f0))
        }
        for (roughness, f0): (Float, V3) in [
            (.nan, fixture.f0), (.infinity, fixture.f0), (-0.1, fixture.f0), (1.1, fixture.f0),
            (0.5, V3(0.1, .nan, 0.5)), (0.5, V3(-0.1, 0.4, 0.5)), (0.5, V3(0.1, 1.1, 0.5)),
        ] {
            let invalid = material(roughness: roughness, f0: f0)
            #expect(throws: PathTracingError.self) {
                try fixture.render(fixture.scene(receiver: invalid, lighting: lighting), settings: .saverPreset)
            }
        }
        let material = material(roughness: 0.5, f0: fixture.f0)
        let scene = fixture.scene(receiver: material, lighting: lighting)
        #expect(throws: PathTracingError.self) {
            try fixture.render(scene, settings: PathTracingSettings(multipleImportance: false))
        }
        #expect(throws: PathTracingError.self) {
            try fixture.render(scene, settings: PathTracingSettings(sampling: RaytraceSampling(bounces: 0)))
        }
        let dielectric = TraceMaterial(pigment: .zero, reflection: .dielectric(1.5))
        #expect(throws: PathTracingError.self) {
            try fixture.render(
                fixture.scene(receiver: material, lighting: lighting, extra: dielectric), settings: .saverPreset)
        }
        var waves = scene
        waves.surfaceWaves = { TraceSurfaceWaves(first: .zero, second: .zero, third: .zero) }
        waves.medium = TraceMedium(absorption: .zero, boundaryY: 0, distantLightDistance: 1)
        #expect(throws: PathTracingError.self) {
            try fixture.render(waves, settings: .saverPreset)
        }
        var transmitting = material
        transmitting.thinTransmission = 0.15
        transmitting.twoSided = true
        #expect(throws: PathTracingError.self) {
            try fixture.render(fixture.scene(receiver: transmitting, lighting: lighting), settings: .saverPreset)
        }
        var emitter = material
        emitter.emission = TraceEmission(channel: 1)
        #expect(throws: PathTracingError.self) {
            try fixture.render(fixture.scene(receiver: emitter, lighting: lighting), settings: .saverPreset)
        }
        let diagnostic = PathTracingSettings(multipleImportance: false, pass: .mirror, diagnostics: true)
        let inspected = try fixture.render(scene, settings: diagnostic)
        let diffuse = try fixture.render(
            fixture.scene(receiver: TraceMaterial(pigment: fixture.pigment), lighting: lighting), settings: diagnostic)
        #expect(inspected.attributes == diffuse.attributes)
        #expect(inspected.glyph == diffuse.glyph)
    }

    @Test func mixedMISAndBSDFOnlyMatchPanelQuadrature() throws {
        let fixture = try Fixture()
        let mixed = TraceMaterial(pigment: fixture.pigment, reflection: .diffuseGGX(roughness: 1, f0: fixture.f0))
        let lighting = TraceLighting(
            direction: fixture.normal, skyLow: .zero, skyHigh: .zero, directional: .zero,
            emissionScale: SIMD4(3, 0.35, 0, 0), emissionTransport: true)
        func panel(_ x: ClosedRange<Double>, _ y: ClosedRange<Double>, height: Double) -> V3 {
            let steps = 96
            let dx = (x.upperBound - x.lowerBound) / Double(steps)
            let dy = (y.upperBound - y.lowerBound) / Double(steps)
            var sum = SIMD3<Double>.zero
            for row in 0..<steps {
                for column in 0..<steps {
                    let offset = SIMD3(
                        x.lowerBound + dx * (Double(column) + 0.5), y.lowerBound + dy * (Double(row) + 0.5), height)
                    let direction = simd_normalize(offset)
                    let brdf = DiffuseGGXReference.evaluate(
                        pigment: SIMD3<Double>(fixture.pigment), f0: SIMD3<Double>(fixture.f0), alpha: 1,
                        view: SIMD3(0, 0, 1), toward: direction
                    ).brdf
                    sum += brdf * (direction.z * direction.z / simd_length_squared(offset))
                }
            }
            return V3(sum * (dx * dy))
        }
        let expected =
            panel(0.5...1.5, -0.7...0.7, height: 0.998) * V3(2.7, 0.6, 0.3)
            + panel(-2 ... -0.5, -1...0.5, height: 1.398) * V3(0.035, 0.105, 0.315)
        try #require(expected.min() > 0.015)
        let settings = PathTracingSettings(
            areaSampling: .power, denoise: .off, sampling: RaytraceSampling(samples: 32, bounces: 1, seed: 861),
            accumulate: true, diagnostics: true)
        for registered in [true, false] {
            let result = try fixture.render(
                fixture.scene(receiver: mixed, lighting: lighting, registered: registered),
                settings: settings, frames: registered ? 256 : 768)
            #expect(result.tag == 0x102)
            #expect(simd_distance(Self.rgb(result.attributes), expected) < (registered ? 0.005 : 0.012))
        }
    }

    @Test func emitterMISMatchesAreaQuadratureAndBSDFOnly() throws {
        let fixture = try Fixture()
        let material = TraceMaterial(pigment: fixture.pigment, reflection: .ggx(roughness: 1, f0: V3(repeating: 1)))
        var lighting = TraceLighting(
            direction: fixture.normal, skyLow: .zero, skyHigh: .zero, directional: .zero,
            emissionScale: SIMD4(3, 0.35, 0, 0), emissionTransport: true)
        let expected =
            Self.panelIntegral(x: 0.5...1.5, y: -0.7...0.7, z: 1) * V3(2.7, 0.6, 0.3)
            + Self.panelIntegral(x: -2 ... -0.5, y: -1...0.5, z: 1.4) * V3(0.035, 0.105, 0.315)
        #expect(expected.min() > 0.015)
        for seed: UInt32 in [37, 861] {
            let settings = PathTracingSettings(
                areaSampling: .power, denoise: .off, sampling: RaytraceSampling(samples: 32, bounces: 1, seed: seed),
                accumulate: true, diagnostics: true)
            for registered in [true, false] {
                // Two equal triangles in each panel. Decimal input powers per
                // triangle are 0.71736 and 0.11844, quantized over 2^24 bins.
                let cdf: [UInt32]? = registered ? [7_199_870, 14_399_740, 15_588_478, 16_777_216] : nil
                // Integrating each proposal's first and second moments gives
                // RGB RMS error bounds of 0.00091 (8192 MIS attempts) and
                // 0.00248 (32768 BSDF-only attempts). Sum the MIS strategies'
                // standard deviations per channel to allow for covariance.
                let frames = registered ? 256 : 1024
                let budget: Float = registered ? 0.005 : 0.012
                let result = try fixture.render(
                    fixture.scene(receiver: material, lighting: lighting, registered: registered),
                    settings: settings, frames: frames, expectedCDF: cdf)
                #expect(result.tag == 0x102)
                #expect(simd_distance(Self.rgb(result.attributes), expected) < budget)
            }
        }
        let settings = PathTracingSettings(
            denoise: .off, sampling: RaytraceSampling(samples: 32, bounces: 1), diagnostics: true)
        for blocked in [true, false] {
            let absent = try fixture.render(
                fixture.scene(
                    receiver: material, lighting: lighting, registered: true, blocker: blocked,
                    emitterFront: blocked), settings: settings)
            #expect(Self.rgb(absent.attributes) == .zero)
        }
        lighting.emissionTransport = false
        let disabled = try fixture.render(
            fixture.scene(receiver: material, lighting: lighting, registered: true), settings: settings)
        #expect(Self.rgb(disabled.attributes) == .zero)
    }

    @Test func terminalLightOnlyAndWeightedDeltaHit() throws {
        let fixture = try Fixture()
        let theta = 2 * Double.pi / 9
        let mu = cos(theta)
        let receiverX = 0.998 * tan(theta)
        let emission = V3(0.6, 0.3, 0.8)
        let settings = PathTracingSettings(
            denoise: .off, sampling: RaytraceSampling(samples: 32, bounces: 1),
            accumulate: true, diagnostics: true)
        let finite = try fixture.render(fixture.terminalScene(roughness: 1), settings: settings, frames: 192)
        #expect(finite.tag == 0x102)
        // Integrate the panel independently from the reflected receiver position.
        // Unit-F0 alpha=1 has projected BRDF ci/(2*pi*(ci+co)). For this
        // tinted material, multiply by Schlick evaluated at the half angle.
        let steps = 128
        var integral = SIMD3<Double>.zero
        let f0 = SIMD3<Double>(fixture.f0)
        for row in 0..<steps {
            for col in 0..<steps {
                let u = 1.15 + 0.65 * (Double(col) + 0.5) / Double(steps) - receiverX
                let v = -0.4 + 0.8 * (Double(row) + 0.5) / Double(steps)
                let d2 = u * u + v * v + 0.498 * 0.498
                let ci = 0.498 / sqrt(d2)
                let dot = (-sin(theta) * u + mu * 0.498) / sqrt(d2)
                let fresnel = f0 + (1 - f0) * pow(1 - sqrt((1 + dot) / 2), 5)
                integral += fresnel * (ci * ci / (2 * .pi * (ci + mu) * d2))
            }
        }
        let expected = V3(integral * (0.65 * 0.8 / Double(steps * steps))) * emission
        #expect(simd_distance(Self.rgb(finite.attributes), expected) < 0.001)
        let terminalDelta = try fixture.render(fixture.terminalScene(roughness: 0), settings: settings)
        #expect(Self.rgb(terminalDelta.attributes) == .zero)
        var continues = settings
        continues.sampling.bounces = 2
        let deltaHit = try fixture.render(fixture.terminalScene(roughness: 0), settings: continues)
        let deltaWeight = fixture.f0 + (1 - fixture.f0) * pow(Float(1 - mu), 5)
        #expect(simd_distance(Self.rgb(deltaHit.attributes), emission * deltaWeight) < 1e-6)

        var diffuseIntegral = 0.0
        for row in 0..<steps {
            for col in 0..<steps {
                let u = 1.15 + 0.65 * (Double(col) + 0.5) / Double(steps) - receiverX
                let v = -0.4 + 0.8 * (Double(row) + 0.5) / Double(steps)
                let d2 = u * u + v * v + 0.498 * 0.498
                let ci = 0.498 / sqrt(d2)
                diffuseIntegral += DiffuseGGXReference.attenuation(ci) * ci * ci / d2
            }
        }
        let normalization = 28 / (23 * Double.pi) * DiffuseGGXReference.attenuation(mu)
        let diffuse =
            fixture.pigment * (1 - fixture.f0) * emission
            * Float(normalization * diffuseIntegral * (0.65 * 0.8 / Double(steps * steps)))
        #expect(diffuse.min() > 0.005)
        for roughness: Float in [0, 1] {
            let mixed = try fixture.render(
                fixture.terminalScene(roughness: roughness, mixed: true), settings: settings, frames: 192)
            #expect(mixed.tag == 0x102)
            #expect(simd_distance(Self.rgb(mixed.attributes), diffuse + (roughness == 1 ? expected : .zero)) < 0.001)
        }
        let mixedDelta = try fixture.render(
            fixture.terminalScene(roughness: 0, mixed: true), settings: continues, frames: 512)
        #expect(mixedDelta.tag == 0x102)
        #expect(simd_distance(Self.rgb(mixedDelta.attributes), diffuse + emission * deltaWeight) < 0.013)
    }

    @Test func disjointNearAndFarEmitterProposalSupport() throws {
        let fixture = try Fixture()
        let settings = PathTracingSettings(
            denoise: .off, sampling: RaytraceSampling(samples: 32, bounces: 1),
            accumulate: true, diagnostics: true)
        // Preserve the emitter solid angle while putting every connection
        // outside one strategy's distance support.
        let expected = Self.panelIntegral(x: 0.5...1.5, y: -0.7...0.7, z: 1.002) * V3(0.6, 0.3, 0.8)
        let near = try fixture.render(fixture.supportScene(distance: 0.0008), settings: settings, frames: 384)
        let far = try fixture.render(fixture.supportScene(distance: 70), settings: settings, frames: 128)
        #expect(near.tag == 0x102 && far.tag == 0x102)
        #expect(simd_distance(Self.rgb(near.attributes), expected) < 0.004)
        #expect(simd_distance(Self.rgb(far.attributes), expected) < 0.001)
    }

    @Test func whiteEnvironmentUsesAllAttemptsAndRGBDeltaWeight() throws {
        let fixture = try Fixture()
        let lighting = TraceLighting(
            direction: fixture.normal, skyLow: V3(repeating: 1), skyHigh: V3(repeating: 1), directional: .zero)
        let smooth = TraceMaterial(pigment: fixture.pigment, reflection: .ggx(roughness: 0, f0: fixture.f0))
        var rough = smooth
        rough.reflection = .ggx(roughness: 1, f0: V3(repeating: 1))
        let settings = PathTracingSettings(
            denoise: .off, sampling: RaytraceSampling(samples: 32, bounces: 1),
            accumulate: true, diagnostics: true)
        let delta = try fixture.render(fixture.scene(receiver: smooth, lighting: lighting), settings: settings)
        #expect(simd_distance(Self.rgb(delta.attributes), fixture.f0) < 1e-6)
        let finite = try fixture.render(
            fixture.scene(receiver: rough, lighting: lighting), settings: settings, frames: 256)
        let expected = 1 - log(Float(2))
        #expect(simd_distance(Self.rgb(finite.attributes), V3(repeating: expected)) < 0.017)
    }

    @Test func authoredAndLiveMixturesMatchAndPreservePureLimits() throws {
        let fixture = try Fixture()
        let lighting = TraceLighting(
            direction: fixture.normal, skyLow: V3(0.25, 0.5, 0.9), skyHigh: V3(0.8, 0.6, 0.3),
            directional: V3(0.3, 0.2, 0.4), emissionScale: SIMD4(3, 0.35, 0, 0), emissionTransport: true)
        let settings = PathTracingSettings(
            denoise: .off, sampling: RaytraceSampling(samples: 32, bounces: 2, seed: 734), diagnostics: true)
        for roughness: Float in [0, 0.7] {
            let reflection = TraceReflection.diffuseGGX(roughness: roughness, f0: fixture.f0)
            let mixed = TraceMaterial(pigment: fixture.pigment, reflection: reflection)
            let authored = try fixture.render(
                fixture.scene(receiver: mixed, lighting: lighting, registered: true), settings: settings)
            var dynamic = fixture.scene(
                receiver: TraceMaterial(pigment: .zero), lighting: lighting, registered: true)
            let edit = TraceMaterialOverride(pigment: fixture.pigment, reflection: reflection)
            dynamic.materialEdits = TraceMaterialSource(
                editableSlots: [2], snapshot: { TraceMaterialSnapshot(revision: 1, overrides: [2: edit]) })
            let updated = try fixture.render(dynamic, settings: settings, expectedRevision: 1)
            #expect(updated.tag == 0x102 && updated.slot == 2)
            #expect(updated.attributes == authored.attributes && updated.glyph == authored.glyph)

            for (pigment, f0) in [(V3.zero, fixture.f0), (fixture.pigment, V3(repeating: 1))] {
                let pure = TraceMaterial(pigment: pigment, reflection: .ggx(roughness: roughness, f0: f0))
                let limit = TraceMaterial(pigment: pigment, reflection: .diffuseGGX(roughness: roughness, f0: f0))
                let pureResult = try fixture.render(
                    fixture.scene(receiver: pure, lighting: lighting, registered: true), settings: settings)
                let limitResult = try fixture.render(
                    fixture.scene(receiver: limit, lighting: lighting, registered: true), settings: settings)
                #expect(pureResult.tag == 0x102 && limitResult.tag == 0x102)
                #expect(Self.rgb(pureResult.attributes).max() > 0.01)
                #expect(pureResult.attributes == limitResult.attributes && pureResult.glyph == limitResult.glyph)
            }
        }
    }

    // At alpha=1 and normal incidence the projected BRDF reduces to
    // mu/(2*pi*(1+mu)). The panel supplies projected solid angle dA*cos(theta)/r².
    private static func panelIntegral(x: ClosedRange<Double>, y: ClosedRange<Double>, z: Double) -> Float {
        let steps = 128
        let dx = (x.upperBound - x.lowerBound) / Double(steps)
        let dy = (y.upperBound - y.lowerBound) / Double(steps)
        let height = z - 0.002
        var integral = 0.0
        for row in 0..<steps {
            let v = y.lowerBound + (Double(row) + 0.5) * dy
            for col in 0..<steps {
                let u = x.lowerBound + (Double(col) + 0.5) * dx
                let d2 = u * u + v * v + height * height
                let mu = height / sqrt(d2)
                integral += mu * mu / (2 * .pi * (1 + mu) * d2)
            }
        }
        return Float(integral * dx * dy)
    }

    private static func rgb(_ attributes: SIMD4<Float>) -> V3 {
        V3(attributes.x, attributes.y, attributes.z) * attributes.w
    }
}
