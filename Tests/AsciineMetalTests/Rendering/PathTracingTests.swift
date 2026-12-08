import AsciineRenderToolSupport
import Foundation
import Metal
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

    @Test func shaderUploadLayoutsMatch() {
        #expect(MemoryLayout<TraceMaterialUniforms>.stride == 32)
        #expect(MemoryLayout<TraceMaterialUniforms>.offset(of: \.reflectivity) == 16)
        #expect(MemoryLayout<TraceMaterialUniforms>.offset(of: \.emissionChannel) == 21)
        #expect(MemoryLayout<TraceFrameUniforms>.stride == 128)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.emissionScale) == 64)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.lightCount) == 88)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.glossCoverage) == 96)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.spotCount) == 112)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.toneCompression) == 116)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.exportedSpotlightCount) == 120)
        #expect(MemoryLayout<TraceFrameUniforms>.offset(of: \.lightBins) == 124)
        #expect(MemoryLayout<TraceAreaLight>.stride == 64)
        #expect(MemoryLayout<TraceAreaLight>.offset(of: \.area) == 48)
        #expect(MemoryLayout<TraceAreaLight>.offset(of: \.cumulative) == 60)
        #expect(MemoryLayout<TraceFace>.offset(of: \.areaLightIndex) == 8)
        #expect(MemoryLayout<TraceSpotLight>.stride == 48)
    }
}
