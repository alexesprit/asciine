import Metal
import QuartzCore
import simd

private struct CameraRay: Equatable {
    // periphery:ignore - Read by path_trace.
    let positionAndNear: SIMD4<Float>
    // periphery:ignore - Read by path_trace.
    let forwardAndFar: SIMD4<Float>
    // periphery:ignore - Read by path_trace.
    let firstCell: SIMD4<Float>
    // periphery:ignore - Read by path_trace.
    let stepX: SIMD4<Float>
    // periphery:ignore - Read by path_trace.
    let stepY: SIMD4<Float>

    init(_ camera: Camera, grid: GridMetrics) {
        // Camera.project returns grid coordinates. Match them to the presenter's pixel-space grid.
        let pitch = SIMD2(Float(grid.cellW), Float(grid.cellH))
        let origin = SIMD2(grid.originX, grid.originY)
        let lens = origin + SIMD2(camera.cx, camera.cy) * pitch
        let delta = (origin + 0.5 * pitch - lens) / pitch
        let right = camera.right / (camera.focal * camera.aspect)
        let down = -camera.up / camera.focal
        positionAndNear = SIMD4(camera.pos, Camera.nearDistance)
        forwardAndFar = SIMD4(camera.fwd, 64)
        firstCell = SIMD4(right * delta.x + down * delta.y, camera.orthographic ? 1 : 0)
        stepX = SIMD4(right, 0)
        stepY = SIMD4(down, 0)
    }
}

struct RaytraceSampling {
    var samples: UInt32 = 1
    var bounces: UInt32 = 2
    var seed: UInt32 = 7
    // periphery:ignore - Read by path_trace.
    var firstSample: UInt32 = 0
    var history: UInt32 = 0
}

final class PathTracer {
    private let input: TraceScene
    private let overlay: TraceOverlay?
    private let metrics: GridMetrics
    private let trace, resolve, blur: MTLComputePipelineState
    private let attributes, rawAttributes, tags, materialSlots, glowA, glowB: MTLTexture
    private let diagnostics, effects, indirect: MTLTexture?
    let spotlightIrradiance: MTLTexture?
    private let glyphHistory: MTLBuffer?
    private let historyGuide: MTLTexture?
    private var hasGlyphHistory = false
    private let adaptiveGlyphs: Bool
    private var previousPose: (camera: Camera, instances: [TraceInstance])?
    let grid: ASCIIGridTextures
    var coverage: MTLTexture { tags }
    var compositeStyle: ASCIICompositeStyle? { input.compositeStyle?() }
    private let accumulation: MTLBuffer?
    private var sampling: RaytraceSampling
    private let stage: UInt32
    private var sampleIndex: UInt32 = 0
    let acceleration: TraceAcceleration
    private var lastProjection: CameraRay?
    private var lastTransportLighting: TraceLighting?
    private var appearanceRevision: UInt64?
    var areaLightCount: Int { acceleration.areaLightCount }
    private(set) var updateCPU = 0.0

    init(
        device: MTLDevice, queue: MTLCommandQueue, input: TraceScene, metrics: GridMetrics,
        settings: PathTracingSettings
    ) throws {
        if let failure = PathTracingUnavailable.check(device) { throw PathTracingError(failure.message) }
        self.metrics = metrics
        self.input = input
        appearanceRevision = input.appearance?.initialRevision
        overlay = input.overlay
        sampling = settings.sampling
        stage = settings.pass.rawValue
        adaptiveGlyphs = settings.denoise == .adaptive
        precondition(MemoryLayout<RaytraceSampling>.stride == 20)
        if settings.accumulate {
            guard
                let buffer = device.makeBuffer(
                    length: metrics.cols * metrics.rows * MemoryLayout<SIMD4<Float>>.stride,
                    options: .storageModePrivate)
            else { throw PathTracingError("Could not allocate the progressive radiance buffer.") }
            accumulation = buffer
        } else {
            accumulation = nil
        }
        precondition(MemoryLayout<CameraRay>.stride == 80 && MemoryLayout<TraceFrameUniforms>.stride == 128)
        precondition(MemoryLayout<TraceFrameUniforms>.offset(of: \.exportedSpotlightCount) == 120)
        let library = try ShaderLibrary.load("PathTrace", device: device)
        let constants = MTLFunctionConstantValues()
        var mode = stage
        var progressive = accumulation != nil
        constants.setConstantValue(&mode, type: .uint, index: 0)
        constants.setConstantValue(&progressive, type: .bool, index: 1)
        var reflectionHistory = settings.reflectionHistory
        constants.setConstantValue(&reflectionHistory, type: .bool, index: 6)
        trace = try device.makeComputePipelineState(
            function: library.makeFunction(name: "path_trace_v2", constantValues: constants))
        var stabilize = settings.denoise == .stable || adaptiveGlyphs
        var adapt = adaptiveGlyphs
        var filter = settings.denoise != .off
        constants.setConstantValue(&stabilize, type: .bool, index: 2)
        constants.setConstantValue(&adapt, type: .bool, index: 3)
        constants.setConstantValue(&filter, type: .bool, index: 4)
        resolve = try device.makeComputePipelineState(
            function: library.makeFunction(name: "path_resolve_v2", constantValues: constants))
        blur = try library.computePipeline("grid_blur")
        func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: metrics.cols, height: metrics.rows, mipmapped: false)
            desc.storageMode = .private
            desc.usage = [.shaderRead, .shaderWrite]
            guard let texture = device.makeTexture(descriptor: desc)
            else { throw PathTracingError("Could not allocate the ray tracing grid textures.") }
            return texture
        }

        attributes = try texture(.rgba32Float)
        rawAttributes = filter ? try texture(.rgba32Float) : attributes
        tags = try texture(.r32Uint)
        materialSlots = try texture(.r32Uint)
        historyGuide = reflectionHistory ? try texture(.r32Uint) : nil
        glowA = try texture(.rgba32Float)
        glowB = try texture(.rgba32Float)
        let needsGuides = settings.diagnostics || settings.denoise != .off
        diagnostics = needsGuides ? try texture(.rgba32Float) : nil
        effects = needsGuides ? try texture(.rgba32Float) : nil
        indirect = settings.denoise != .off ? try texture(.rgba32Float) : nil
        spotlightIrradiance =
            input.exportsSpotlightIrradiance && settings.pass == .transport
            ? try texture(.rgba32Float) : nil
        if settings.denoise == .stable || adaptiveGlyphs {
            let length = metrics.cols * metrics.rows * 48
            guard let history = device.makeBuffer(length: length, options: .storageModePrivate)
            else { throw PathTracingError("Could not allocate glyph history.") }
            glyphHistory = history
        } else {
            glyphHistory = nil
        }
        grid = try ASCIIGridTextures(cells: texture(.rgba8Unorm), glow: texture(.rgba8Unorm))
        acceleration = try TraceAcceleration(device: device, queue: queue, scene: input)
    }

    func encode(
        camera: Camera, style: ASCIICompositeStyle, command: MTLCommandBuffer, timings counter: GPUStageTimings?,
        samples: UInt32?, preserveExplicitGlyphs: Bool = false
    ) throws {
        let start = CACurrentMediaTime()
        if input.needsHistoryReset?() == true
            || previousPose.map({ $0.camera.orthographic != camera.orthographic }) == true
        {
            resetHistory()
        }
        let instances = input.instances()
        if let revision = appearanceRevision, let appearance = input.appearance?.updateSince(revision) {
            try acceleration.updateAppearance(appearance, instances: instances, device: command.device)
            appearanceRevision = appearance.revision
            resetHistory()
        }
        var frameProjection = CameraRay(camera, grid: metrics)
        let moved = try acceleration.update(instances, command: command, timings: counter)
        let lighting = input.lighting()
        // Tone compression only affects ASCII resolve. Keep the accumulated linear radiance.
        var transportLighting = lighting
        transportLighting.toneCompression = 0
        transportLighting.exportedSpotlightCount = 0
        if moved || frameProjection != lastProjection || transportLighting != lastTransportLighting
            || sampling.history >= 1 << 24
        {
            sampling.history = 0
        }
        lastTransportLighting = transportLighting
        lastProjection = frameProjection
        var uniforms = TraceFrameUniforms(
            lighting, lightCount: areaLightCount, bloomThreshold: input.bloomThreshold,
            exportsSpotlightIrradiance: spotlightIrradiance != nil)
        // Metal copies up to 4 KiB of inline data. Larger scenes need a dedicated buffer.
        let spotBuffer = try lighting.spotLights.withUnsafeBytes { bytes -> MTLBuffer? in
            guard bytes.count > 4096 else { return nil }
            guard let buffer = command.device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count) else {
                throw PathTracingError("Could not allocate the spotlight buffer.")
            }
            return buffer
        }
        updateCPU = CACurrentMediaTime() - start
        func dispatch(
            _ pipeline: MTLComputePipelineState, stage: GPUStageTimings.Stage, start: Bool = true, end: Bool = true,
            bind: (MTLComputeCommandEncoder) -> Void
        ) throws {
            let encoder: MTLComputeCommandEncoder?
            if let counter, counter.atStageBoundary {
                encoder = counter.makeEncoder(command, stage: stage, start: start, end: end)
            } else {
                encoder = command.makeComputeCommandEncoder()
            }
            guard let encoder else { throw PathTracingError("Could not encode a ray tracing compute pass.") }
            encoder.label = stage.title
            encoder.setComputePipelineState(pipeline)
            bind(encoder)
            let width = pipeline.threadExecutionWidth
            let height = min(4, pipeline.maxTotalThreadsPerThreadgroup / width)
            if start { counter?.sampleCompute(encoder, stage: stage, end: false) }
            encoder.dispatchThreads(
                MTLSize(width: metrics.cols, height: metrics.rows, depth: 1),
                threadsPerThreadgroup: MTLSize(width: width, height: height, depth: 1))
            if end { counter?.sampleCompute(encoder, stage: stage, end: true) }
            encoder.endEncoding()
        }
        let currentPose = adaptiveGlyphs ? (camera: camera, instances: instances) : nil
        try dispatch(trace, stage: .trace) { encoder in
            acceleration.bind(encoder)
            acceleration.bindLights(encoder)
            if let spotBuffer {
                encoder.setBuffer(spotBuffer, offset: 0, index: 11)
            } else {
                lighting.spotLights.withUnsafeBytes { bytes in
                    if !bytes.isEmpty {
                        encoder.setBytes(bytes.baseAddress!, length: bytes.count, index: 11)
                    } else {
                        // Metal requires a binding even when the light loop has zero iterations.
                        encoder.setBytes(&uniforms, length: MemoryLayout<TraceFrameUniforms>.stride, index: 11)
                    }
                }
            }
            encoder.setBytes(&frameProjection, length: MemoryLayout<CameraRay>.stride, index: 6)
            encoder.setBytes(&uniforms, length: MemoryLayout<TraceFrameUniforms>.stride, index: 7)
            if stage == 4 {
                var frame = sampling
                frame.samples = samples ?? frame.samples
                frame.firstSample = accumulation == nil ? sampleIndex : frame.history
                encoder.setBytes(&frame, length: MemoryLayout<RaytraceSampling>.stride, index: 8)
                if let accumulation { encoder.setBuffer(accumulation, offset: 0, index: 9) }
            }
            encoder.setTexture(rawAttributes, index: 0)
            encoder.setTexture(tags, index: 1)
            encoder.setTexture(diagnostics, index: 2)
            encoder.setTexture(effects, index: 3)
            encoder.setTexture(indirect, index: 4)
            encoder.setTexture(materialSlots, index: 5)
            encoder.setTexture(spotlightIrradiance, index: 7)
            if let historyGuide { encoder.setTexture(historyGuide, index: 6) }
        }
        try dispatch(resolve, stage: .resolve) { encoder in
            for (index, texture) in [grid.cells, glowA, indirect == nil ? nil : attributes, tags].enumerated() {
                encoder.setTexture(texture, index: index)
            }
            acceleration.bindMaterials(encoder, index: 2)
            encoder.setTexture(materialSlots, index: 7)
            if let historyGuide { encoder.setTexture(historyGuide, index: 9) }
            encoder.setBytes(&uniforms, length: MemoryLayout<TraceFrameUniforms>.stride, index: 6)
            encoder.setTexture(rawAttributes, index: 8)
            if let indirect {
                encoder.setTexture(indirect, index: 4)
                encoder.setTexture(diagnostics, index: 5)
                encoder.setTexture(effects, index: 6)
                if let glyphHistory {
                    encoder.setBuffer(glyphHistory, offset: 0, index: 0)
                    acceleration.bindGeometry(encoder, index: 7)
                    var hasHistory: UInt32 = hasGlyphHistory ? 1 : 0
                    encoder.setBytes(&hasHistory, length: MemoryLayout<UInt32>.stride, index: 1)
                }
                if let currentPose {
                    let prior = previousPose ?? currentPose
                    var priorView = gridProjection(prior.camera, cols: metrics.cols, rows: metrics.rows)
                    let priorByID = Dictionary(uniqueKeysWithValues: prior.instances.map { ($0.id, $0) })
                    let offsets = currentPose.instances.map { instance in
                        let old = priorByID[instance.id]?.translation ?? instance.translation
                        return SIMD4<Float>(old - instance.translation, 0)
                    }
                    encoder.setBytes(&frameProjection, length: MemoryLayout<CameraRay>.stride, index: 3)
                    encoder.setBytes(&priorView, length: MemoryLayout<simd_float4x4>.stride, index: 4)
                    offsets.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 5) }
                }
            }
        }
        if let overlay, overlay.active() {
            guard let encoder = command.makeComputeCommandEncoder() else {
                throw PathTracingError("Could not encode the scene overlay.")
            }
            encoder.setComputePipelineState(overlay.pipeline)
            encoder.setTexture(grid.cells, index: 0)
            encoder.setTexture(attributes, index: 1)
            encoder.setTexture(tags, index: 2)
            encoder.setTexture(spotlightIrradiance, index: 3)
            overlay.bind(encoder)
            var atlasFlag = preserveExplicitGlyphs ? UInt32(explicitGlyphBit) : 0
            encoder.setBytes(&atlasFlag, length: MemoryLayout<UInt32>.stride, index: 7)
            let width = overlay.pipeline.threadExecutionWidth
            encoder.dispatchThreads(
                MTLSize(width: metrics.cols, height: metrics.rows, depth: 1),
                threadsPerThreadgroup: MTLSize(width: width, height: 4, depth: 1))
            encoder.endEncoding()
        }
        let glowTextures = MetalGridGlow(seed: glowA, scratch: glowB, output: grid.glow)
        let glowSteps = MetalGridGlow.steps(compact: style.compactGlow)
        for (index, step) in glowSteps.enumerated() {
            let final = index == glowSteps.count - 1
            try dispatch(blur, stage: .postProcessing, start: index == 0, end: final) {
                glowTextures.bind(step, index: index, final: final, on: $0)
            }
        }
        previousPose = currentPose
        hasGlyphHistory = glyphHistory != nil
        if stage == 4 {
            let count = samples ?? sampling.samples
            sampleIndex &+= count
            if accumulation != nil { sampling.history += count }
        }
    }

    func resetHistory() {
        sampleIndex = 0
        sampling.history = 0
        hasGlyphHistory = false
        previousPose = nil
    }

    var diagnosticTextures: [MTLTexture] {
        guard let diagnostics, let effects else { return [] }
        return [diagnostics, tags, grid.cells, attributes, effects, materialSlots, rawAttributes]
    }

    func encodeAccelerationUpdate(_ command: MTLCommandBuffer) throws -> Bool {
        try acceleration.update(input.instances(), command: command)
    }

}

func waitForRaytrace(_ command: MTLCommandBuffer) throws {
    command.waitUntilCompleted()
    guard command.status == .completed else { throw command.error ?? PathTracingError("Metal command failed.") }
}
