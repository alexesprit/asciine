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
        let street = OceanDriveScene(
            cols: 48, rows: 24, cellAspect: 2, seed: 7, trafficEnabled: false,
            weatherOverride: WeatherOverride(preset: .clear), celestial: .fullMoon)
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
        #expect(MemoryLayout<TraceMaterialUniforms>.stride == 64)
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
        #expect(MemoryLayout<TraceAreaLight>.stride == 80)
        #expect(MemoryLayout<TraceAreaLight>.offset(of: \.area) == 48)
        #expect(MemoryLayout<TraceAreaLight>.offset(of: \.cumulative) == 60)
        #expect(MemoryLayout<TraceFace>.offset(of: \.areaLightIndex) == 8)
        #expect(MemoryLayout<TraceSpotLight>.stride == 48)
        #expect(MemoryLayout<SkyField>.stride == 176)
        #expect(MemoryLayout<CameraRay>.stride == 80)
        #expect(MemoryLayout<TraceAtmosphereUniforms>.stride == 32)
        #expect(MemoryLayout<OceanDriveRasterAtmosphere>.stride == 64)
    }
}
