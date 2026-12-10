import Metal

final class GPUStageTimings {
    enum Stage: Int, CaseIterable {
        case geometry, lighting, raster, resolve, postProcessing, composite, trace, temporal

        var title: String {
            switch self {
            case .geometry: return "Geometry preparation"
            case .lighting: return "Deformation, normals + lighting"
            case .raster: return "Vertex + hardware raster"
            case .resolve: return "ASCII resolve + glow seed"
            case .postProcessing: return "Post-processing"
            case .composite: return "Final compositing"
            case .trace: return "Path tracing"
            case .temporal: return "Temporal accumulation"
            }
        }
    }

    let atStageBoundary: Bool
    private let device: MTLDevice
    let atDispatchBoundary: Bool
    private let atDrawBoundary: Bool
    private let samples: MTLCounterSampleBuffer
    private var used: Set<Stage> = []
    private var cpuStart: UInt64 = 0
    private var gpuStart: UInt64 = 0

    init?(device: MTLDevice) {
        atDrawBoundary = device.supportsCounterSampling(.atDrawBoundary)
        atDispatchBoundary = device.supportsCounterSampling(.atDispatchBoundary)
        let supportsStages = device.supportsCounterSampling(.atStageBoundary)
        atStageBoundary = supportsStages && (!atDispatchBoundary || !atDrawBoundary)
        guard atStageBoundary || atDrawBoundary || atDispatchBoundary,
            let timestamp = device.counterSets?.first(where: { $0.name == MTLCommonCounterSet.timestamp.rawValue })
        else { return nil }
        let descriptor = MTLCounterSampleBufferDescriptor()
        descriptor.counterSet = timestamp
        descriptor.storageMode = .shared
        descriptor.sampleCount = Stage.allCases.count * 2
        guard let buffer = try? device.makeCounterSampleBuffer(descriptor: descriptor) else { return nil }
        samples = buffer
        self.device = device
    }

    func begin() {
        used.removeAll(keepingCapacity: true)
        if !atStageBoundary { (cpuStart, gpuStart) = device.sampleTimestamps() }
    }

    func attachRenderSamples(to pass: MTLRenderPassDescriptor, stage: Stage) {
        guard atStageBoundary, let attachment = pass.sampleBufferAttachments[0] else { return }
        attachment.sampleBuffer = samples
        attachment.startOfVertexSampleIndex = stage.rawValue * 2
        attachment.endOfFragmentSampleIndex = stage.rawValue * 2 + 1
        attachment.endOfVertexSampleIndex = MTLCounterDontSample
        attachment.startOfFragmentSampleIndex = MTLCounterDontSample
    }

    func sampleRender(_ encoder: MTLRenderCommandEncoder, stage: Stage, end: Bool) {
        guard atStageBoundary || atDrawBoundary else { return }
        if !end { used.insert(stage) }
        if !atStageBoundary {
            encoder.sampleCounters(
                sampleBuffer: samples, sampleIndex: stage.rawValue * 2 + (end ? 1 : 0),
                barrier: true)
        }
    }

    func makeEncoder(
        _ command: MTLCommandBuffer, stage: Stage,
        start: Bool, end: Bool
    ) -> MTLComputeCommandEncoder? {
        let descriptor = MTLComputePassDescriptor()
        if start || end, let attachment = descriptor.sampleBufferAttachments[0] {
            attachment.sampleBuffer = samples
            attachment.startOfEncoderSampleIndex = start ? stage.rawValue * 2 : MTLCounterDontSample
            attachment.endOfEncoderSampleIndex = end ? stage.rawValue * 2 + 1 : MTLCounterDontSample
        }
        let encoder = command.makeComputeCommandEncoder(descriptor: descriptor)
        encoder?.label = stage.title
        return encoder
    }

    func sampleCompute(_ encoder: MTLComputeCommandEncoder, stage: Stage, end: Bool) {
        guard atStageBoundary || atDispatchBoundary else { return }
        if !end { used.insert(stage) }
        if !atStageBoundary {
            encoder.sampleCounters(
                sampleBuffer: samples, sampleIndex: stage.rawValue * 2 + (end ? 1 : 0),
                barrier: true)
        }
    }

    /// Available logical intervals in seconds, potentially overlapping and non-additive.
    /// Missing entries combine unsupported, unrecorded and invalid observations; equal
    /// valid endpoints are measured zero. Read only after command completion.
    func results() -> [Stage: Double] {
        var secondsPerTick = 1e-9
        // Stage-boundary timestamps are already in nanoseconds on Apple GPUs.
        if !atStageBoundary {
            let (cpuEnd, gpuEnd) = device.sampleTimestamps()
            guard cpuEnd > cpuStart, gpuEnd > gpuStart else { return [:] }
            secondsPerTick *= Double(cpuEnd - cpuStart) / Double(gpuEnd - gpuStart)
        }
        guard let data = try? samples.resolveCounterRange(0..<samples.sampleCount) else { return [:] }
        return data.withUnsafeBytes { bytes in
            let values = bytes.bindMemory(to: MTLCounterResultTimestamp.self)
            var result: [Stage: Double] = [:]
            for stage in used where stage.rawValue * 2 + 1 < values.count {
                let start = values[stage.rawValue * 2].timestamp
                let end = values[stage.rawValue * 2 + 1].timestamp
                if start > 0 && end >= start && end != UInt64.max {
                    result[stage] = Double(end - start) * secondsPerTick
                }
            }
            return result
        }
    }
}
