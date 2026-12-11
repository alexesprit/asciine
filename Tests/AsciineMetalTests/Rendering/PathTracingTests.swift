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
struct PathTracingTests {
    @Test func boundedOutputPreservesHdrAndHistoryWhenSwitchedLive() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let grid = GridMetrics(pixels: CGSize(width: 384, height: 192), cellWidth: 8)
        let pigment = V3(1, 0.25, 0.02)
        let mesh = TraceMesh(
            vertices: [V3(-4, -4, 0), V3(4, -4, 0), V3(4, 4, 0), V3(-4, 4, 0)].map {
                TraceVertex(position: $0, normal: V3(0, 0, 1))
            }, indices: [0, 1, 2, 0, 2, 3], faces: [TraceFace(), TraceFace()])
        var mode = TraceOutputTransform.legacy
        var modeSamples = 0
        let style = ASCIICompositeStyle(top: .zero, bottom: .zero, glowStrength: 0.19, linearLight: true)
        let input = TraceScene(
            meshes: [mesh], materials: [TraceMaterial(pigment: pigment)],
            outputTransform: {
                modeSamples += 1; return mode
            },
            instances: {
                [
                    TraceInstance(
                        mesh: 0, tag: 0x102, materialBase: 0, translation: .zero,
                        linear: matrix_identity_float3x3, normal: matrix_identity_float3x3)
                ]
            },
            lighting: {
                TraceLighting(
                    direction: V3(0, 0, 1), skyLow: V3(repeating: 0.1), skyHigh: V3(repeating: 0.1),
                    directional: V3(repeating: 1), toneCompression: 0)
            })
        let tracer = try PathTracer(
            device: device, queue: queue, input: input, metrics: grid,
            settings: PathTracingSettings(diagnostics: true, temporal: .bounded))
        let camera = Camera(pos: V3(0, 0, 2), focal: 24, aspect: 2, cx: 24, cy: 6)
        func draw() throws -> [[UInt8]] {
            let command = try #require(queue.makeCommandBuffer())
            try tracer.encode(camera: camera, style: style, command: command, timings: nil, samples: nil)
            command.commit()
            try waitForRaytrace(command)
            return try readTraceDiagnostics(tracer, device: device)
        }
        _ = try draw()
        let legacy = try draw()
        let counts = [tracer.acceleration.rebuilds, tracer.acceleration.refits, tracer.acceleration.deformRefits]
        mode = .boundedPeak
        let bounded = try draw()
        #expect(modeSamples == 3)
        #expect(legacy[6] == bounded[6])
        #expect(legacy[8] == bounded[8])
        let cell = 24 + 6 * grid.cols
        let age = bounded[9].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cell * 16, as: Float.self) }
        #expect(age == 3)
        let rgb =
            V3(Float(bounded[2][cell * 4]), Float(bounded[2][cell * 4 + 1]), Float(bounded[2][cell * 4 + 2])) / 255
        #expect(simd_length(rgb - pigment * (1.1 / 2.1)) < 0.007)
        #expect(bounded[2][cell * 4 + 3] != legacy[2][cell * 4 + 3])
        #expect(bounded[2][cell * 4 + 3] == ch("#") - 32)
        mode = .legacy
        let restored = try draw()
        #expect(restored[2] == legacy[2])
        #expect(modeSamples == 4)
        #expect(counts == [tracer.acceleration.rebuilds, tracer.acceleration.refits, tracer.acceleration.deformRefits])
    }

    @Test func tropicalDiagnosticsSeparateTentacleBodyFromTipsAndKeepTransportDefaults() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let reef = ReefScene(cols: 48, rows: 24, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        reef.advance(7.25)
        let input = try reef.makeTraceInput(device: device)
        let style = try #require(input.compositeStyle?())
        let neutral = ReefSunlit.style(
            environment: reef.environment, water: reef.waterBackdrop,
            diagnostics: ReefDiagnosticPayload.decode(["waterPalette": 1]))
        let armSlots = Set(input.meshes[0].faces.filter { $0.tag >> 8 >= 100 }.map { Int($0.material) })
        let body = try #require(armSlots.min())
        let tip = try #require(armSlots.max())
        reef.configureDiagnostics(
            ReefDiagnosticPayload.decode([
                "anemoneBody": 0.5, "anemoneTip": 1, "waterPalette": 2, "sand": 3, "sandWarmth": 2,
            ]))
        let changed = try #require(input.pigments?.updateSince(0))
        #expect(simd_distance(changed.pigments[body], input.materials[body].pigment * (0.5 / 0.7)) < 1e-6)
        #expect(changed.pigments[tip] == input.materials[tip].pigment)
        #expect(input.compositeStyle?().top.y == neutral.top.y * 4.5)
        #expect(input.compositeStyle?().bottom.y == neutral.bottom.y * 3.2)
        #expect(input.needsHistoryReset?() == false)
        #expect(input.medium?.absorption == ReefSunlit.absorption)
        #expect(input.medium?.scattering == ReefSunlit.scattering)
        reef.configureDiagnostics(ReefRenderParameters())
        let reset = try #require(input.pigments?.updateSince(changed.revision))
        #expect(reset.pigments == input.materials.map(\.pigment))
        #expect(input.compositeStyle?().top == style.top)
    }

    @Test func liveAquariumPigmentsResetHistoryWithoutRebuildingGeometry() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let grid = GridMetrics(pixels: CGSize(width: 384, height: 384), cellWidth: 8)
        let reef = ReefScene(cols: grid.cols, rows: grid.rows, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        reef.advance(7.25)
        let input = try reef.makeTraceInput(device: device)
        let tracer = try PathTracer(
            device: device, queue: queue, input: input, metrics: grid,
            settings: PathTracingSettings(diagnostics: true, temporal: .bounded))
        let style = try #require(input.compositeStyle?())
        func draw() throws -> [[UInt8]] {
            let command = try #require(queue.makeCommandBuffer())
            try tracer.encode(camera: reef.cam, style: style, command: command, timings: nil, samples: nil)
            command.commit()
            try waitForRaytrace(command)
            return try readTraceDiagnostics(tracer, device: device)
        }
        _ = try draw()
        let before = try draw()
        let counts = [tracer.acceleration.rebuilds, tracer.acceleration.refits, tracer.acceleration.deformRefits]
        let camera = reef.cam
        let time = reef.time
        reef.configureDiagnostics(ReefDiagnosticPayload.decode(["anemone": 0.6]))
        let changed = try draw()
        #expect(before[8] != changed[8])
        // Temporal diagnostics store history age in the first float of each cell.
        let ages = Data(changed[9]).withUnsafeBytes { bytes in
            stride(from: 0, to: bytes.count, by: 16).map { bytes.loadUnaligned(fromByteOffset: $0, as: Float.self) }
        }
        #expect(ages.allSatisfy { $0 <= 1 })
        #expect(counts == [tracer.acceleration.rebuilds, tracer.acceleration.refits, tracer.acceleration.deformRefits])
        #expect(reef.cam == camera && reef.time == time && reef.environment.seconds == 43_200)
        reef.configureDiagnostics(ReefRenderParameters())
        _ = try draw()
        #expect(input.pigments?.updateSince(reef.pigmentRevision) == nil)
        #expect(throws: PathTracingError.self) {
            try tracer.acceleration.updatePigments([], scene: input, device: device)
        }
        var invalid = input.materials.map(\.pigment)
        invalid[0].x = .nan
        #expect(throws: PathTracingError.self) {
            try tracer.acceleration.updatePigments(invalid, scene: input, device: device)
        }
    }

    @Test func aquariumCaptureProbesKeepGeometryAndProductionInputs() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let reef = ReefScene(cols: 48, rows: 24, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        reef.advance(7.25)
        let original = try reef.makeTraceInput(device: device)
        let probe = try reef.makeTraceInput(
            device: device, pass: .transport,
            options: ReefTraceInspection.decode([
                "anemone": 0.5, "absorptionRed": 0.5, "scattering": 0.5, "exposure": 0.8,
            ]))
        #expect(probe.medium?.absorption.x == ReefSunlit.absorption.x * 0.5)
        #expect(probe.medium?.absorption.y == ReefSunlit.absorption.y)
        #expect(probe.medium?.scattering == ReefSunlit.scattering * 0.5)
        #expect(original.resolveExposure == 1)
        #expect(original.outputTransform?() == .boundedPeak)
        #expect(probe.resolveExposure == 1)
        #expect(probe.lighting() == original.lighting())
        #expect(probe.overlay?.active() == false)
        #expect(original.overlay?.active() == true)
        let emptyInspection = try reef.makeTraceInput(
            device: device, pass: .transport, options: ReefTraceInspection.decode([:]))
        #expect(emptyInspection.overlay?.active() == false)
        for (before, after) in zip(original.meshes, probe.meshes) {
            #expect(before.indices == after.indices)
            #expect(before.vertices.map(\.position) == after.vertices.map(\.position))
            #expect(before.faces.map(\.material) == after.faces.map(\.material))
        }
        let arm = try #require(original.meshes[0].faces.first { $0.tag >> 8 >= 100 })
        let slot = Int(arm.material)
        #expect(probe.materials[slot].pigment == original.materials[slot].pigment * 0.5)
        let fish = try #require(original.meshes[0].faces.first { $0.tag >> 8 == 1 })
        #expect(probe.materials[Int(fish.material)].pigment == original.materials[Int(fish.material)].pigment)
        let restored = try reef.makeTraceInput(device: device)
        #expect(restored.medium?.absorption == original.medium?.absorption)
        #expect(restored.medium?.scattering == original.medium?.scattering)
        #expect(restored.resolveExposure == original.resolveExposure)
        #expect(restored.materials.map(\.pigment) == original.materials.map(\.pigment))
        reef.configureDiagnostics(ReefDiagnosticPayload.decode(["keySide": 0.5]))
        let side = try reef.makeTraceInput(device: device)
        let optics = try reef.makeTraceInput(
            device: device, pass: .transport, options: ReefTraceInspection.decode(["absorptionRed": 0.5]))
        #expect(side.lighting().direction == optics.lighting().direction)

        reef.configureDiagnostics(ReefDiagnosticPayload.decode(["keySide": 0.5, "waterOptics": false]))
        let bypass = try reef.makeTraceInput(device: device)
        #expect(bypass.medium == nil)
        #expect(bypass.surfaceWaves == nil)
        #expect(bypass.overlay?.active() == false)
        #expect(bypass.lighting() == side.lighting())
        #expect(bypass.compositeStyle?().top == side.compositeStyle?().top)
        #expect(bypass.instances().count == side.instances().count)
    }

    @Test func aquariumSandGlyphsSwitchWithoutRebuildingGeometry() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let metrics = GridMetrics(pixels: CGSize(width: 384, height: 384), cellWidth: 6)
        let renderer = try #require(SceneRenderer(device: device, pixelFormat: .bgra8Unorm))
        renderer.layout(metrics)
        let reef = ReefScene(cols: 64, rows: 32, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        reef.advance(7.25)
        reef.configureDiagnostics(ReefDiagnosticPayload.decode(["sandRamp": false]))
        let input = try reef.makeTraceInput(device: device)
        let settings = PathTracingSettings(
            sampling: RaytraceSampling(samples: 4, bounces: 1, seed: 7), diagnostics: true, temporal: .bounded)
        let tracer = try renderer.makePathTracer(input: input, settings: settings)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 384, height: 384, mipmapped: false)
        descriptor.usage = .renderTarget
        let target = try #require(device.makeTexture(descriptor: descriptor))
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        func draw(_ selected: PathTracer? = nil) throws -> [[UInt8]] {
            let selected = selected ?? tracer
            try waitForRaytrace(
                renderer.drawTrace(selected, camera: reef.cam, style: reef.style, pass: pass, present: nil))
            return try readTraceDiagnostics(selected, device: device)
        }
        let first = try draw()
        let before = try draw()
        let counters = [tracer.acceleration.rebuilds, tracer.acceleration.refits, tracer.acceleration.deformRefits]
        let camera = reef.cam
        let time = reef.time
        reef.configureDiagnostics(ReefRenderParameters())
        let appearance = try #require(input.appearance?.updateSince(0))
        let sandOffset = input.meshes[0].faces.count
        let originalSlot = Int(input.meshes[1].faces[0].material)
        let rampSlot = Int(appearance.faces[sandOffset].material)
        #expect(originalSlot != rampSlot)
        #expect(input.materials[originalSlot].pigment == input.materials[rampSlot].pigment)
        guard case .fixed = input.materials[originalSlot].glyph,
            case .ramp = input.materials[rampSlot].glyph
        else {
            Issue.record("Sand must retain paired fixed and light-responsive glyph policies.")
            return
        }
        let changed = try draw()
        #expect(before[1] == changed[1])
        #expect(before[2] != changed[2])
        let matched = try draw(renderer.makePathTracer(input: reef.makeTraceInput(device: device), settings: settings))
        // Independent AS traversal can differ by a few ulps; compare matching fresh sample indices.
        let originalRadiance = Data(first[6])
        let rampRadiance = Data(matched[6])
        for offset in stride(from: 0, to: originalRadiance.count, by: 4) {
            let a = originalRadiance.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Float.self) }
            let b = rampRadiance.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Float.self) }
            #expect(abs(a - b) < 0.0001)
        }
        #expect(
            counters == [tracer.acceleration.rebuilds, tracer.acceleration.refits, tracer.acceleration.deformRefits])
        #expect(reef.cam == camera && reef.time == time && reef.environment.seconds == 43_200)
        reef.configureDiagnostics(
            ReefDiagnosticPayload.decode([
                "sand": 3
            ]))
        let pigments = try #require(input.pigments?.updateSince(0))
        #expect(pigments.pigments[originalSlot] == pigments.pigments[rampSlot])
        _ = try draw()
        reef.configureDiagnostics(ReefDiagnosticPayload.decode(["sandRamp": false]))
        let restored = try #require(input.appearance?.updateSince(appearance.revision))
        #expect(restored.faces[sandOffset].material == input.meshes[1].faces[0].material)
        _ = try draw()
        #expect(
            counters == [tracer.acceleration.rebuilds, tracer.acceleration.refits, tracer.acceleration.deformRefits])
        #expect(ReefDiagnosticPayload.decode(["directional": 8]).directional == 4)
        #expect(ReefRenderParameters().sandRamp)
    }

    @Test func aquariumBodyCenterlineNormalsPointOutward() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let reef = ReefScene(cols: 48, rows: 24, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        let input = try reef.makeTraceInput(device: device)
        let deformation = try #require(input.deformation)
        let vertices = input.meshes[deformation.mesh].vertices
        let length = vertices.count * MemoryLayout<TraceVertex>.stride
        let rest = try #require(
            vertices.withUnsafeBytes {
                device.makeBuffer(bytes: $0.baseAddress!, length: length, options: .storageModeShared)
            })
        let posed = try #require(device.makeBuffer(length: length, options: .storageModeShared))
        _ = deformation.pose()
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        encoder.setComputePipelineState(deformation.pipeline)
        encoder.setBuffer(rest, offset: 0, index: 0)
        encoder.setBuffer(posed, offset: 0, index: 1)
        encoder.setBuffer(deformation.parameters, offset: 0, index: 2)
        encoder.dispatchThreads(
            MTLSize(width: vertices.count, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: deformation.pipeline.threadExecutionWidth, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        #expect(command.status == .completed)
        let result = posed.contents().bindMemory(to: TraceVertex.self, capacity: vertices.count)
        let centerline = vertices.indices.filter {
            let p = vertices[$0].position
            return abs(p.x) < 0.2 && abs(p.y) > 0.1 && abs(p.z) < 1e-6
        }
        #expect(!centerline.isEmpty)
        for i in centerline {
            let outward = vertices[i].position.y > 0 ? reef.world.fish.U : -reef.world.fish.U
            #expect(simd_dot(result[i].normal, outward) > 0.8)
            #expect(abs(simd_length(result[i].normal) - 1) < 1e-5)
        }
    }

    @Test func supportedDeviceRunsTheProductionFixtures() throws {
        let device = try #require(MTLCreateSystemDefaultDevice(), "Path tracing requires a real Metal device.")
        if let reason = PathTracingUnavailable.check(device) { throw PathTracingError(reason.message) }
        let selection = RenderConfiguration(technique: .pathTracing, backend: .gpu).resolve(
            sceneSupportsPathTracing: true, device: device)
        #expect(selection.effective.technique == .pathTracing)
        try checkPathTrace()
    }

    @Test func oceanNightFillChangesTransportEndpointsWithoutChangingPresentationSky() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let street = try OceanDriveScene(
            cols: 48, rows: 24, cellAspect: 2, seed: 7, trafficEnabled: false,
            clock: .fixed(0), weatherOverride: WeatherOverride(preset: .clear), celestial: .fullMoon)
        let dark = try street.makeTraceInput(device: device, options: OceanDriveTraceOptions())
        let filled = try street.makeTraceInput(device: device, options: OceanDriveTraceOptions(nightSkyFill: 0.28))
        let darkSky = try #require(dark.lighting().sky)
        let filledSky = try #require(filled.lighting().sky)
        let fill = SIMD4<Float>(0.72, 0.84, 1, 0) * 0.28
        #expect(simd_distance(filledSky.skyLow - darkSky.skyLow, fill * 0.65) < 1e-6)
        #expect(simd_distance(filledSky.skyHigh - darkSky.skyHigh, fill) < 1e-6)
        #expect(dark.presentationSky?() == filled.presentationSky?())

        #expect(filled.needsHistoryReset?() == false)
        street.configureMoon(phase: 0.25, angle: .pi)
        #expect(filled.needsHistoryReset?() == true)
        street.configureMoon(phase: 0.75, angle: .pi)
        #expect(filled.needsHistoryReset?() == true)
        street.advance(1.0 / 60.0)
        #expect(filled.needsHistoryReset?() == false)
    }

    @Test func aquariumDiagnosticInputsChangeInPlaceAndResetHistoryOnlyForTransport() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let reef = ReefScene(cols: 48, rows: 24, cellAspect: 2, seed: 7, clock: .fixed(43_200))
        reef.advance(7.25)
        let input = try reef.makeTraceInput(device: device)
        let dt = reef.time
        let camera = reef.cam
        let lighting = input.lighting()
        let waves = try #require(input.surfaceWaves?())
        let style = try #require(input.compositeStyle?())
        #expect(input.needsHistoryReset?() == false)
        reef.configureDiagnostics(ReefDiagnosticPayload.decode(["background": 0, "glow": 0, "backgroundVariation": 0]))
        #expect(input.compositeStyle?().top == .zero)
        #expect(input.compositeStyle?().glowStrength == 0)
        #expect(reef.waterBackdrop.strength == 0)
        #expect(input.needsHistoryReset?() == false)

        reef.configureDiagnostics(ReefDiagnosticPayload.decode(["directional": 0.5, "sky": 0, "waves": 0]))
        #expect(input.lighting().directional == lighting.directional * 0.125)
        #expect(input.lighting().skyLow == .zero)
        #expect(input.lighting().skyHigh == .zero)
        #expect(input.surfaceWaves?().first.z == 0)
        #expect(input.surfaceWaves?().first.w == waves.first.w)
        #expect(input.needsHistoryReset?() == true)
        #expect(input.needsHistoryReset?() == false)

        reef.configureDiagnostics(ReefRenderParameters())
        #expect(input.lighting() == lighting)
        #expect(input.surfaceWaves?().first == waves.first)
        #expect(input.compositeStyle?().top == style.top)
        #expect(input.compositeStyle?().glowStrength == style.glowStrength)
        #expect(input.needsHistoryReset?() == true)
        #expect(reef.time == dt && reef.cam == camera && reef.environment.seconds == 43_200)
    }

    @Test func accelerationRejectsOwnersThatCannotFitInTemporalHistory() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        func face(_ tag: UInt32) -> TraceFace { TraceFace(tag: tag) }
        func instance(_ tag: UInt32) -> TraceInstance {
            TraceInstance(
                mesh: 0, tag: tag, materialBase: 0, translation: .zero,
                linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: UInt64.max)
        }
        func scene(face faceTag: UInt32, instance instanceTag: UInt32) -> TraceScene {
            TraceScene(
                meshes: [
                    TraceMesh(
                        vertices: [V3.zero, V3(1, 0, 0), V3(0, 1, 0)].map {
                            TraceVertex(position: $0, normal: V3(0, 0, 1))
                        }, indices: [0, 1, 2], faces: [face(faceTag)])
                ],
                materials: [TraceMaterial(pigment: V3(repeating: 1))],
                instances: { [instance(instanceTag)] },
                lighting: { TraceLighting(direction: V3(0, 1, 0)) })
        }
        let validTag: UInt32 = 0x00ff_ff00
        let collidingTag: UInt32 = 0x0100_0100
        #expect(throws: PathTracingError.self) {
            try TraceAcceleration(device: device, queue: queue, scene: scene(face: collidingTag, instance: 0))
        }
        #expect(throws: PathTracingError.self) {
            try TraceAcceleration(device: device, queue: queue, scene: scene(face: 0, instance: collidingTag))
        }
        let valid = scene(face: 0, instance: validTag)
        let acceleration = try TraceAcceleration(device: device, queue: queue, scene: valid)
        let command = try #require(queue.makeCommandBuffer())
        #expect(throws: PathTracingError.self) {
            try acceleration.update([instance(collidingTag)], command: command)
        }
        #expect(throws: PathTracingError.self) {
            try acceleration.updateAppearance(
                TraceAppearance(revision: 1, faces: [face(collidingTag)]),
                instances: valid.instances(), scene: valid, device: device)
        }
    }

    @Test func shaderUploadLayoutsMatch() {
        #expect(MemoryLayout<TraceMaterialUniforms>.stride == 80)
        #expect(MemoryLayout<TraceMaterialUniforms>.alignment == 16)
        #expect(MemoryLayout<TraceMaterialUniforms>.offset(of: \.mode) == 24)
        #expect(MemoryLayout<TraceMaterialUniforms>.offset(of: \.ggx) == 64)
        #expect(MemoryLayout<TraceMaterialUniforms>.offset(of: \.thinTransmission) == 26)
        #expect(MemoryLayout<TraceMaterialUniforms>.offset(of: \.indexOfRefraction) == 28)
        #expect(MemoryLayout<TraceMedium>.offset(of: \.refractiveIndex) == 24)
        #expect(MemoryLayout<TraceMedium>.offset(of: \.scattering) == 28)
        #expect(MemoryLayout<TraceSurfaceWaves>.stride == 48)
        #expect(MemoryLayout<TraceMaterialUniforms>.offset(of: \.reflectivity) == 16)
        #expect(MemoryLayout<TraceMaterialUniforms>.offset(of: \.emissionChannel) == 21)
        #expect(MemoryLayout<TraceMaterialUniforms>.offset(of: \.emissionTangent) == 32)
        #expect(MemoryLayout<TraceMaterialUniforms>.offset(of: \.emissionLobe) == 48)
        #expect(MemoryLayout<TraceAreaLight>.offset(of: \.emissionTangent) == 64)
        #expect(MemoryLayout<TraceFrameUniforms>.stride == 160)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.emissionScale) == 64)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.lightCount) == 88)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.glossCoverage) == 96)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.spotCount) == 112)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.toneCompression) == 116)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.exportedSpotlightCount) == 120)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.lightBins) == 124)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.secondaryDirection) == 128)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.secondaryDirectional) == 144)
        #expect(MemoryLayout<TraceResolveUniforms>.stride == 24)
        #expect(MemoryLayout<TraceResolveUniforms>.offset(of: \.exposure) == 4)
        #expect(MemoryLayout<TraceResolveUniforms>.offset(of: \.outputTransform) == 8)
        #expect(MemoryLayout<TraceResolveUniforms>.offset(of: \.sdrTransform) == 12)
        #expect(MemoryLayout<TraceResolveUniforms>.offset(of: \.hdrGain) == 16)
        #expect(MemoryLayout<TraceResolveUniforms>.offset(of: \.hdrKnee) == 20)
        #expect(MemoryLayout<TraceAreaLight>.stride == 80)
        #expect(MemoryLayout<TraceAreaLight>.offset(of: \.area) == 48)
        #expect(MemoryLayout<TraceAreaLight>.offset(of: \.cumulative) == 60)
        #expect(MemoryLayout<TraceFace>.offset(of: \.areaLightIndex) == 8)
        #expect(MemoryLayout<SpotLight>.stride == 48)
        #expect(MemoryLayout<SpotLight>.offset(of: \.positionAndRange) == 0)
        #expect(MemoryLayout<SpotLight>.offset(of: \.directionAndOuterCos) == 16)
        #expect(MemoryLayout<SpotLight>.offset(of: \.intensityAndInnerCos) == 32)
        #expect(MemoryLayout<SkyField>.stride == 176)
        #expect(MemoryLayout<CameraRay>.stride == 80)
        #expect(MemoryLayout<TraceAtmosphereUniforms>.stride == 32)
        #expect(MemoryLayout<OceanDriveRasterAtmosphere>.stride == 64)
    }
}
