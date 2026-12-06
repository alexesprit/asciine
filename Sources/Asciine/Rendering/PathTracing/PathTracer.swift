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

private struct TemporalMotion {
    var priorPoint: simd_float4x4
    // periphery:ignore - Read by path_temporal_v2.
    let priorNormal: simd_float3x3

    init(instance: TraceInstance, previous: TraceInstance?, deforming: Bool) {
        priorPoint = matrix_identity_float4x4
        guard let previous, instance.sameMember(as: previous) else {
            priorPoint.columns.3.w = 0
            priorNormal = matrix_identity_float3x3
            return
        }
        if deforming {
            // This transform maps previous mesh-local geometry, not a current world-space hit.
            priorPoint.columns.0 = SIMD4(previous.linear.columns.0, 0)
            priorPoint.columns.1 = SIMD4(previous.linear.columns.1, 0)
            priorPoint.columns.2 = SIMD4(previous.linear.columns.2, 0)
            priorPoint.columns.3 = SIMD4(previous.translation, 1)
            priorNormal = previous.normal
            return
        }
        if previous.linear == instance.linear {
            priorPoint.columns.3 = SIMD4(previous.translation - instance.translation, 1)
        } else {
            let linear = previous.linear * instance.linear.inverse
            priorPoint.columns.0 = SIMD4(linear.columns.0, 0)
            priorPoint.columns.1 = SIMD4(linear.columns.1, 0)
            priorPoint.columns.2 = SIMD4(linear.columns.2, 0)
            priorPoint.columns.3 = SIMD4(previous.translation - linear * instance.translation, 1)
        }
        if previous.normal == instance.normal {
            priorNormal = matrix_identity_float3x3
        } else {
            let determinant = instance.normal.determinant
            if !determinant.isFinite || determinant == 0 {
                priorPoint.columns.3.w = 0
                priorNormal = matrix_identity_float3x3
            } else {
                priorNormal = previous.normal * instance.normal.inverse
            }
        }
    }
}

private struct TemporalResources {
    let pipeline: MTLComputePipelineState
    let frames: MTLBuffer
    let deformedHits: MTLBuffer?
    let historyA, historyB: MTLBuffer
    let motion: MTLBuffer
    let diagnostics: [MTLTexture]

    init(
        device: MTLDevice, capacity: Int, cells: Int, deformation: Bool, pipeline: MTLComputePipelineState,
        diagnostics: [MTLTexture]
    ) throws {
        precondition(MemoryLayout<TemporalMotion>.stride == 112)
        guard let frames = device.makeBuffer(length: cells * 48, options: .storageModePrivate),
            let historyA = device.makeBuffer(length: cells * 80, options: .storageModePrivate),
            let historyB = device.makeBuffer(length: cells * 80, options: .storageModePrivate),
            let motion = device.makeBuffer(
                length: capacity * MemoryLayout<TemporalMotion>.stride,
                options: .storageModeShared)
        else { throw PathTracingError("Could not allocate temporal path tracing resources.") }
        self.pipeline = pipeline
        self.frames = frames
        if deformation {
            guard let hits = device.makeBuffer(length: cells * 12, options: .storageModePrivate)
            else { throw PathTracingError("Could not allocate deforming surface correspondence.") }
            hits.label = "Deforming primary hits"
            deformedHits = hits
        } else {
            deformedHits = nil
        }
        self.historyA = historyA
        self.historyB = historyB
        self.motion = motion
        self.diagnostics = diagnostics
    }
}

private enum TemporalReset: UInt32 {
    case continuous = 0
    case reset = 1
    case camera = 2
    case lighting = 3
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
    private let temporal: TemporalResources?
    private var historyParity = false
    private var previousDeformRefits: Int?
    private var invalidateTransport = true
    private var sampling: RaytraceSampling
    private let stage: UInt32
    private var sampleIndex: UInt32 = 0
    let acceleration: TraceAcceleration
    private var lastProjection: CameraRay?
    private var lastTransportLighting: TraceLighting?
    private var appearanceRevision: UInt64?
    var areaLightCount: Int { acceleration.areaLights.count }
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
        let areaSampling = settings.areaSampling
        adaptiveGlyphs = settings.denoise == .adaptive
        let usesTemporal = settings.temporal == .bounded
        precondition(MemoryLayout<RaytraceSampling>.stride == 20)
        guard
            !usesTemporal
                || (settings.pass == .transport && !settings.accumulate && [1, 2, 4].contains(sampling.samples))
        else {
            throw PathTracingError(
                "Bounded temporal accumulation requires fixed 1, 2, or 4 spp without progressive accumulation.")
        }
        guard !settings.freshOnly || usesTemporal
        else { throw PathTracingError("Fresh-only output requires bounded temporal accumulation.") }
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
        var stratifyLights = areaSampling == .stratified
        constants.setConstantValue(&stratifyLights, type: .bool, index: 11)
        constants.setConstantValue(&mode, type: .uint, index: 0)
        constants.setConstantValue(&progressive, type: .bool, index: 1)
        var multipleImportance = settings.multipleImportance
        constants.setConstantValue(&multipleImportance, type: .bool, index: 12)
        var reflectionHistory = settings.reflectionHistory
        constants.setConstantValue(&reflectionHistory, type: .bool, index: 6)
        var temporalInput = usesTemporal
        var freshOnly = settings.freshOnly
        var temporalDiagnostics = usesTemporal && settings.diagnostics
        acceleration = try TraceAcceleration(
            device: device, queue: queue, scene: input, areaSampling: areaSampling,
            keepPreviousVertices: usesTemporal)
        var deformingVertexBase = acceleration.temporalVertexBase
        constants.setConstantValue(&temporalInput, type: .bool, index: 7)
        constants.setConstantValue(&freshOnly, type: .bool, index: 8)
        constants.setConstantValue(&temporalDiagnostics, type: .bool, index: 9)
        constants.setConstantValue(&deformingVertexBase, type: .uint, index: 10)
        trace = try device.makeComputePipelineState(
            function: library.makeFunction(name: "path_trace_v3", constantValues: constants))
        var stabilize = settings.denoise == .stable || adaptiveGlyphs
        var adapt = adaptiveGlyphs
        var filter = settings.denoise != .off
        constants.setConstantValue(&stabilize, type: .bool, index: 2)
        constants.setConstantValue(&adapt, type: .bool, index: 3)
        constants.setConstantValue(&filter, type: .bool, index: 4)
        var suppressIsolated = settings.suppressIsolated
        constants.setConstantValue(&suppressIsolated, type: .bool, index: 13)
        resolve = try device.makeComputePipelineState(
            function: library.makeFunction(name: "path_resolve_v3", constantValues: constants))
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
        if usesTemporal {
            let pipeline = try device.makeComputePipelineState(
                function: library.makeFunction(name: "path_temporal_v2", constantValues: constants))
            let images =
                settings.diagnostics
                ? [
                    try texture(.rgba32Float), try texture(.rgba32Float), try texture(.rgba32Float),
                    try texture(.r32Uint),
                ]
                : []
            temporal = try TemporalResources(
                device: device, capacity: acceleration.capacity, cells: metrics.cols * metrics.rows,
                deformation: deformingVertexBase != .max, pipeline: pipeline, diagnostics: images)
        } else {
            temporal = nil
        }
    }

    func encode(
        camera: Camera, style: ASCIICompositeStyle, command: MTLCommandBuffer, timings counter: GPUStageTimings?,
        samples: UInt32?, preserveExplicitGlyphs: Bool = false
    ) throws {
        let start = CACurrentMediaTime()
        guard temporal == nil || samples == nil || samples == sampling.samples
        else { throw PathTracingError("A temporal tracer requires its configured fixed sample count.") }
        let cameraCut =
            previousPose.map {
                $0.camera.orthographic != camera.orthographic
                    || (temporal != nil && simd_dot($0.camera.fwd, camera.fwd) < 0.75)
            } ?? false
        if input.needsHistoryReset?() == true || cameraCut {
            resetHistory()
        }
        let instances = input.instances()
        if let revision = appearanceRevision, let appearance = input.appearance?.updateSince(revision) {
            try acceleration.updateAppearance(appearance, instances: instances, scene: input, device: command.device)
            appearanceRevision = appearance.revision
            // Bounded history checks the updated surface identity before reusing a cell.
            if temporal == nil { resetHistory() }
        }
        var frameProjection = CameraRay(camera, grid: metrics)
        let moved = try acceleration.update(instances, command: command, timings: counter)
        let lighting = input.lighting()
        // Tone compression only affects ASCII resolve. Keep the accumulated linear radiance.
        var transportLighting = lighting
        transportLighting.toneCompression = 0
        transportLighting.exportedSpotlightCount = 0
        var temporalReset: TemporalReset = .continuous
        if temporal != nil {
            if cameraCut {
                temporalReset = .camera
            } else if invalidateTransport {
                temporalReset = .reset
            } else if let previous = lastTransportLighting,
                abs(previous.gloss.coverage - transportLighting.gloss.coverage) > 0.04
                    || previous.gloss.roughness != transportLighting.gloss.roughness
                    || simd_length(previous.skyHigh - transportLighting.skyHigh) > 0.12
                    || simd_length(previous.skyLow - transportLighting.skyLow) > 0.12
                    || simd_length(previous.directional - transportLighting.directional) > 0.12
                    || simd_length(previous.direction - transportLighting.direction) > 0.08
                    || simd_length(previous.emissionScale - transportLighting.emissionScale) > 0.12
                    || previous.emissionTransport != transportLighting.emissionTransport
            {
                temporalReset = .lighting
            }
        }
        if moved || frameProjection != lastProjection || transportLighting != lastTransportLighting
            || sampling.history >= 1 << 24
        {
            sampling.history = 0
        }
        lastTransportLighting = transportLighting
        lastProjection = frameProjection
        var uniforms = TraceFrameUniforms(
            lighting, lightCount: areaLightCount,
            lightBins: stage == 4 ? acceleration.areaLights.prepare(lighting) : 0,
            bloomThreshold: input.bloomThreshold,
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
        let currentPose = adaptiveGlyphs || temporal != nil ? (camera: camera, instances: instances) : nil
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
                frame.firstSample = sampleIndex
                encoder.setBytes(&frame, length: MemoryLayout<RaytraceSampling>.stride, index: 8)
                if let accumulation { encoder.setBuffer(accumulation, offset: 0, index: 9) }
                if let temporal { encoder.setBuffer(temporal.frames, offset: 0, index: 12) }
                if let hits = temporal?.deformedHits { encoder.setBuffer(hits, offset: 0, index: 13) }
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
        if let temporal {
            let prior = previousPose
            var priorView = gridProjection(prior?.camera ?? camera, cols: metrics.cols, rows: metrics.rows)
            let priorCamera = prior?.camera ?? camera
            var priorEye = priorCamera.orthographic ? SIMD4(priorCamera.fwd, 1) : SIMD4(priorCamera.pos, 0)
            if temporalReset == .continuous, let prior {
                let byID = Dictionary(uniqueKeysWithValues: prior.instances.map { ($0.id, $0) })
                let deformingMesh = input.deformation?.mesh
                // Renderer waits for the previous frame before reusing CPU-writable buffers.
                let mapped = temporal.motion.contents().bindMemory(
                    to: TemporalMotion.self, capacity: acceleration.capacity)
                for (index, instance) in instances.enumerated() {
                    mapped[index] = TemporalMotion(
                        instance: instance, previous: byID[instance.id], deforming: instance.mesh == deformingMesh)
                }
            }
            var control = SIMD2(temporalReset.rawValue, sampling.samples)
            try dispatch(temporal.pipeline, stage: .temporal) { encoder in
                encoder.setBuffer(temporal.frames, offset: 0, index: 0)
                encoder.setBuffer(historyParity ? temporal.historyB : temporal.historyA, offset: 0, index: 1)
                encoder.setBuffer(historyParity ? temporal.historyA : temporal.historyB, offset: 0, index: 2)
                encoder.setBuffer(temporal.motion, offset: 0, index: 3)
                acceleration.bindGeometry(encoder, index: 4)
                acceleration.bindMaterials(encoder, index: 5)
                encoder.setBytes(&frameProjection, length: MemoryLayout<CameraRay>.stride, index: 6)
                encoder.setBytes(&priorView, length: MemoryLayout<simd_float4x4>.stride, index: 7)
                encoder.setBytes(&control, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 8)
                if let hits = temporal.deformedHits {
                    encoder.setBuffer(hits, offset: 0, index: 9)
                    acceleration.bindDeformationHistory(encoder, index: 10)
                    encoder.setBytes(&priorEye, length: MemoryLayout<SIMD4<Float>>.stride, index: 13)
                }
                for (index, texture) in [rawAttributes, indirect, tags, materialSlots].enumerated() {
                    encoder.setTexture(texture, index: index)
                }
                for (index, texture) in temporal.diagnostics.enumerated() {
                    encoder.setTexture(texture, index: index + 4)
                }
            }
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
                if adaptiveGlyphs, let currentPose {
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
        if let temporal {
            // Keep the snapshot paired with the camera, instances and history published by this draw.
            if temporal.deformedHits != nil && previousDeformRefits != acceleration.deformRefits {
                try acceleration.snapshotDeformation(command)
                previousDeformRefits = acceleration.deformRefits
            }
            historyParity.toggle()
            invalidateTransport = false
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
        if temporal == nil { sampleIndex = 0 }
        invalidateTransport = true
        sampling.history = 0
        hasGlyphHistory = false
        previousPose = nil
    }

    var diagnosticTextures: [MTLTexture] {
        guard let diagnostics, let effects else { return [] }
        return [diagnostics, tags, grid.cells, attributes, effects, materialSlots, rawAttributes]
            + (temporal?.diagnostics ?? [])
    }

    func encodeAccelerationUpdate(_ command: MTLCommandBuffer) throws -> Bool {
        try acceleration.update(input.instances(), command: command)
    }

}

func waitForRaytrace(_ command: MTLCommandBuffer) throws {
    command.waitUntilCompleted()
    guard command.status == .completed else { throw command.error ?? PathTracingError("Metal command failed.") }
}
