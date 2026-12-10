import Testing

@testable import AsciineEngine

struct DiagnosticTimingHUDTests {
    private func lines(
        technique: RenderTechnique = .pathTracing, active: Bool = true,
        stages: [GPUStageTimings.Stage: Double] = [:]
    ) -> [String] {
        var sample = AsciineView.PerformanceSample()
        var frame = AsciineView.FrameTiming(entry: 0, entryCPU: 0)
        frame.exit = 0.5
        frame.backend = .gpu
        frame.technique = technique
        frame.temporalActive = active
        frame.gpuStages = stages
        sample.previous = frame
        sample.record(nextEntry: 1, nextEntryCPU: 0, processCPU: 0, viewLines: [])
        return sample.lines
    }

    @Test func stageMeansUseOnlyObservedFrames() {
        var sample = AsciineView.PerformanceSample()
        let frames: [[GPUStageTimings.Stage: Double]] = [
            [.trace: 0.001, .temporal: 0.002, .resolve: 0],
            [.trace: 0.003], [.trace: 0.005, .temporal: 0.004], [.trace: 0.007],
        ]
        for (index, stages) in frames.enumerated() {
            let entry = Double(index) * 0.25
            var frame = AsciineView.FrameTiming(entry: entry, entryCPU: 0)
            frame.exit = entry + 0.125
            frame.backend = .gpu
            frame.technique = .pathTracing
            frame.temporalActive = true
            frame.gpuStages = stages
            sample.previous = frame
            sample.record(nextEntry: entry + 0.25, nextEntryCPU: 0, processCPU: 0, viewLines: [])
        }
        #expect(sample.lines.contains("GPU Path tracing 4.000 ms   n=4/4"))
        #expect(sample.lines.contains("GPU Temporal accumulation 3.000 ms   n=2/4"))
        #expect(!sample.lines.contains { $0.contains("Temporal accumulation 1.500 ms") })
        #expect(sample.lines.contains("GPU ASCII resolve + glow seed 0.000 ms   n=1/4"))
        #expect(sample.lines.contains("GPU Geometry preparation unavailable   n=0/4"))
    }

    @Test func temporalAvailabilityAndTechnique() {
        #expect(lines(stages: [.temporal: 0.002]).contains("GPU Temporal accumulation 2.000 ms   n=1/1"))
        #expect(lines(stages: [.temporal: 0]).contains("GPU Temporal accumulation 0.000 ms   n=1/1"))
        #expect(lines().contains("GPU Temporal accumulation unavailable   n=0/1"))
        #expect(!lines(active: false).contains { $0.contains("Temporal accumulation") })
        let raster = lines(technique: .rasterization)
        #expect(!raster.contains { $0.contains("Temporal accumulation") || $0.contains("Path tracing") })
        #expect(!raster.contains { $0.contains("camera update") })
        #expect(raster.contains { $0.hasPrefix("CPU scene preparation") })
    }
}
