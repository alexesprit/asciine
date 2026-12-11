import Metal
import QuartzCore
import simd

struct RaytraceSampling: Equatable {
    var samples: UInt32 = 1
    var bounces: UInt32 = 2
    var seed: UInt32 = 7
    /// First sample index in the deterministic random sequence for the current frame.
    // periphery:ignore - Read by path_trace_v3.
    var firstSample: UInt32 = 0
    /// Number of previous samples in the progressive radiance average.
    var history: UInt32 = 0
}

private struct TemporalMotion {
    /// Maps a rigid current-world hit or a deforming prior-mesh point into prior world.
    /// A zero in the last column’s w marks unavailable correspondence.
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
    let frames: MTLBuffer  // TemporalFrame inputs written by path_trace_v3
    let deformedHits: MTLBuffer?
    let glyphMotionMargins: MTLBuffer?
    let historyA, historyB: MTLBuffer  // TemporalHistory, ping-ponged by path_temporal_v2
    let motion: MTLBuffer
    let diagnostics: [MTLTexture]

    init(
        device: MTLDevice, capacity: Int, cells: Int, deformation: Bool, pipeline: MTLComputePipelineState,
        diagnostics: [MTLTexture], tracksGlyphMotion: Bool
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
        if tracksGlyphMotion {
            guard
                let margins = device.makeBuffer(
                    length: cells * MemoryLayout<Float>.stride, options: .storageModePrivate)
            else { throw PathTracingError("Could not allocate deforming glyph motion margins.") }
            margins.label = "Deforming glyph motion margins"
            glyphMotionMargins = margins
        } else {
            glyphMotionMargins = nil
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

/// Owns the acceleration and frame resources for one trace grid. Bounded radiance
/// history follows validated surfaces across cells. Glyph history uses same-cell
/// hysteresis during resolve, with a motion-dependent margin for supported deforming surfaces.
final class PathTracer {
    private let input: TraceScene
    private let overlay: TraceOverlay?
    private let medium: TraceMedium?
    private let attenuatesLight: Bool
    private let metrics: GridMetrics
    private let trace, resolve, blur: MTLComputePipelineState
    // Both use the packed radiance/illumination representation in resolveInput.
    private let filteredAttributes, unfilteredAttributes: MTLTexture
    private let tags, packedMaterialSlots: MTLTexture
    private let glowA, glowB: MTLTexture
    private let diagnostics, effects, sampledRadiance: MTLTexture?
    private let volume: MTLTexture?
    let spotlightIrradiance: MTLTexture?
    private let glyphHistory: MTLBuffer?  // Same-cell hysteresis in path_resolve_v3.
    private var hasGlyphHistory = false
    private var lastOutputTransform: TraceOutputTransform?
    private let adaptiveGlyphs: Bool
    private var previousPose: (camera: Camera, instances: [TraceInstance])?
    let grid: ASCIIGridTextures
    var coverage: MTLTexture { tags }
    /// Primary-hit world shading normal (XYZ) and camera-forward depth (W).
    /// The guide is written independently of the surface transport gate.
    var shadingNormalDepthGuide: MTLTexture? { diagnostics }
    var preSpatialSurfaceRadiance: MTLTexture? {
        stage == PathTracingSettings.Pass.transport.rawValue ? unfilteredAttributes : nil
    }
    var postSpatialSurfaceRadiance: MTLTexture? {
        preSpatialSurfaceRadiance != nil && unfilteredAttributes !== filteredAttributes ? filteredAttributes : nil
    }
    func surfaceRadianceSampling(samples: UInt32?) -> String {
        let policy =
            if accumulation != nil { "Progressive sampling" } else if temporal == nil {
                "Temporal accumulation off"
            } else if freshTemporalOutput { "Fresh output with maintained temporal history" } else {
                "Bounded temporal accumulation"
            }
        return "\(samples ?? sampling.samples) spp · \(policy)"
    }
    var compositeStyle: ASCIICompositeStyle? {
        guard var style = input.compositeStyle?() else { return nil }
        if stage != PathTracingSettings.Pass.transport.rawValue { style.linearLight = false }
        return style
    }
    private let accumulation: MTLBuffer?
    private let temporal: TemporalResources?
    private let freshTemporalOutput: Bool
    private var radianceHistoryParity = false
    private var previousDeformRefits: Int?
    private var invalidateTransport = true
    private var sampling: RaytraceSampling
    private let stage: UInt32
    private var sampleIndex: UInt32 = 0
    let acceleration: TraceAcceleration
    private var lastProjection: CameraRay?
    private var lastTransportLighting: TraceLighting?
    private var appearanceRevision: UInt64?
    private var pigmentRevision: UInt64?
    private(set) var materialRevision: UInt64?
    private(set) var materialRejection: (revision: UInt64, message: String)?
    var areaLightCount: Int { acceleration.areaLights.count }
    private(set) var updateCPU = 0.0

    init(
        device: MTLDevice, queue: MTLCommandQueue, input: TraceScene, metrics: GridMetrics,
        settings: PathTracingSettings, hdr: HDRPresentation = .off
    ) throws {
        if let failure = PathTracingUnavailable.check(device) { throw PathTracingError(failure.message) }
        self.metrics = metrics
        self.input = input
        appearanceRevision = input.appearance?.initialRevision
        pigmentRevision = input.pigments?.initialRevision
        overlay = input.overlay
        sampling = settings.sampling
        stage = settings.pass.rawValue
        freshTemporalOutput = settings.freshOnly
        guard input.resolveExposure.isFinite && input.resolveExposure > 0 else {
            throw PathTracingError("Invalid path tracing resolve exposure.")
        }
        if let configured = input.medium, !configured.isValid {
            throw PathTracingError("Invalid path tracing medium.")
        }
        let indices = Set(
            input.materials.compactMap { material -> Float? in
                if case .dielectric(let index) = material.reflection { return index }
                return nil
            })
        guard indices.count <= 1, indices.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            throw PathTracingError("Dielectric volumes must share one finite positive index of refraction.")
        }
        let thinMaterials = input.materials.filter { $0.thinTransmission != 0 }
        guard
            thinMaterials.allSatisfy({ material in
                if case .dielectric = material.reflection { return false }
                return material.twoSided && (0...1).contains(material.thinTransmission)
            })
        else {
            throw PathTracingError("Thin transmission requires a two-sided surface and a fraction from zero to one.")
        }
        var usesThinTransmission = settings.pass == .transport && !thinMaterials.isEmpty
        var usesDielectrics = settings.pass == .transport && !indices.isEmpty
        var scattersLight = settings.pass == .transport && (input.medium?.scattering ?? 0) > 0
        var focusesLight = settings.pass == .transport && input.surfaceWaves != nil
        var usesGGX =
            settings.pass == .transport
            && (input.materialEdits != nil
                || input.materials.contains {
                    if case .ggx = $0.reflection { return true }
                    return false
                })
        if input.materialEdits != nil && !usesGGX {
            throw PathTracingError("Live reflection editing requires the transport pass.")
        }
        if usesGGX, !settings.multipleImportance || sampling.bounces == 0 || focusesLight || usesDielectrics {
            throw PathTracingError(
                "GGX transport requires MIS, positive bounces, and no focused waves or closed dielectrics.")
        }
        if focusesLight, input.medium == nil { throw PathTracingError("Surface waves require a trace medium.") }
        attenuatesLight =
            scattersLight
            || (settings.pass == .transport && input.medium.map { $0.absorption != .zero } == true)
        medium =
            attenuatesLight || usesDielectrics || focusesLight
            ? input.medium ?? TraceMedium(absorption: .zero, boundaryY: 0, distantLightDistance: 64)
            : nil
        precondition(
            MemoryLayout<TraceMedium>.stride == 32 && MemoryLayout<TraceMedium>.offset(of: \.boundaryY) == 16
                && MemoryLayout<TraceMedium>.offset(of: \.refractiveIndex) == 24
                && MemoryLayout<TraceMedium>.offset(of: \.scattering) == 28)
        let areaSampling = settings.areaSampling
        adaptiveGlyphs = settings.denoise == .adaptive
        let usesTemporal = settings.temporal == .bounded
        precondition(MemoryLayout<RaytraceSampling>.stride == 20)
        if let issue = settings.temporalCompatibilityIssue { throw PathTracingError(issue) }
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
        precondition(
            MemoryLayout<CameraRay>.stride == 80 && MemoryLayout<TraceFrameUniforms>.stride == 160
                && MemoryLayout<SkyField>.stride == 176 && MemoryLayout<TraceAtmosphereUniforms>.stride == 32)
        precondition(
            MemoryLayout<TraceFrameUniforms>.offset(of: \.exportedSpotlightCount) == 120
                && MemoryLayout<TraceFrameUniforms>.offset(of: \.secondaryDirection) == 128
                && MemoryLayout<TraceFrameUniforms>.offset(of: \.secondaryDirectional) == 144)
        precondition(
            MemoryLayout<TraceResolveUniforms>.stride == 24
                && MemoryLayout<TraceResolveUniforms>.offset(of: \.exposure) == 4
                && MemoryLayout<TraceResolveUniforms>.offset(of: \.outputTransform) == 8
                && MemoryLayout<TraceResolveUniforms>.offset(of: \.sdrTransform) == 12
                && MemoryLayout<TraceResolveUniforms>.offset(of: \.hdrGain) == 16
                && MemoryLayout<TraceResolveUniforms>.offset(of: \.hdrKnee) == 20)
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
        var temporalInput = usesTemporal
        var freshOnly = settings.freshOnly
        var temporalDiagnostics = usesTemporal && settings.diagnostics
        acceleration = try TraceAcceleration(
            device: device, queue: queue, scene: input, areaSampling: areaSampling,
            keepPreviousVertices: usesTemporal)
        var deformingVertexBase = acceleration.temporalVertexBase
        var usesMedium = attenuatesLight
        constants.setConstantValue(&usesMedium, type: .bool, index: 15)
        constants.setConstantValue(&usesDielectrics, type: .bool, index: 16)
        constants.setConstantValue(&usesThinTransmission, type: .bool, index: 17)
        constants.setConstantValue(&scattersLight, type: .bool, index: 18)
        constants.setConstantValue(&focusesLight, type: .bool, index: 19)
        constants.setConstantValue(&usesGGX, type: .bool, index: 21)
        var tracksGlyphMotion =
            deformingVertexBase != .max && adaptiveGlyphs && input.deformation?.tracksGlyphMotion == true
        constants.setConstantValue(&tracksGlyphMotion, type: .bool, index: 14)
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
        var suppressIsolated = settings.effectiveFireflyFilter
        constants.setConstantValue(&suppressIsolated, type: .bool, index: 13)
        var hdrCells = hdr.enabled
        constants.setConstantValue(&hdrCells, type: .bool, index: gridHDRCellsFunctionConstant)
        resolve = try device.makeComputePipelineState(
            function: library.makeFunction(name: "path_resolve_v3", constantValues: constants))
        blur = try library.computePipeline("grid_blur", extendedRange: hdr.enabled)
        func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: metrics.cols, height: metrics.rows, mipmapped: false)
            desc.storageMode = .private
            desc.usage = [.shaderRead, .shaderWrite]
            guard let texture = device.makeTexture(descriptor: desc)
            else { throw PathTracingError("Could not allocate the ray tracing grid textures.") }
            return texture
        }

        // The trace or temporal pass writes directly to the final attributes when filtering is off.
        filteredAttributes = try texture(.rgba32Float)
        unfilteredAttributes = filter ? try texture(.rgba32Float) : filteredAttributes
        tags = try texture(.r32Uint)
        packedMaterialSlots = try texture(.r32Uint)
        glowA = try texture(.rgba32Float)
        glowB = try texture(.rgba32Float)
        let needsGuides = settings.diagnostics || settings.denoise != .off
        diagnostics = needsGuides ? try texture(.rgba32Float) : nil
        effects = needsGuides ? try texture(.rgba32Float) : nil
        sampledRadiance = settings.denoise != .off ? try texture(.rgba32Float) : nil
        volume = scattersLight ? try texture(.rgba32Float) : nil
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
        grid = try ASCIIGridTextures(
            cells: texture(hdr.gridPixelFormat), glow: texture(hdr.gridPixelFormat))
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
                deformation: deformingVertexBase != .max, pipeline: pipeline, diagnostics: images,
                tracksGlyphMotion: tracksGlyphMotion)
        } else {
            temporal = nil
        }
    }

    /// Encodes acceleration updates, tracing, optional temporal reuse, glyph resolve,
    /// and glow in command order. The caller must complete the preceding frame
    /// before reusing CPU-writable buffers. The caller submits the command buffer.
    func encode(
        camera: Camera, style: ASCIICompositeStyle, command: MTLCommandBuffer, timings counter: GPUStageTimings?,
        samples: UInt32?, preserveExplicitGlyphs: Bool = false, hdr: HDRPresentation = .off
    ) throws {
        let start = CACurrentMediaTime()
        // HDR is an output capability owned by the renderer: when active it forces
        // the extended output transform; the scene's authored SDR transform is
        // retasked as the base curve for the HDR payload and glyph thresholds.
        let sdrTransform = stage == 4 ? input.outputTransform?() ?? .legacy : .legacy
        let outputTransform = hdr.enabled ? .extended : sdrTransform
        if outputTransform == .boundedPeak && !style.linearLight {
            throw PathTracingError("Bounded output requires linear-light ASCII composition.")
        }
        if lastOutputTransform != outputTransform { hasGlyphHistory = false }
        lastOutputTransform = outputTransform
        guard temporal == nil || samples == nil || samples == sampling.samples
        else { throw PathTracingError("A temporal tracer requires its configured fixed sample count.") }
        let waves = stage == 4 ? input.surfaceWaves?() : nil
        if let waves, !waves.isValid { throw PathTracingError("Invalid path tracing surface waves.") }
        let cameraCut =
            previousPose.map {
                $0.camera.orthographic != camera.orthographic
                    || (temporal != nil && simd_dot($0.camera.fwd, camera.fwd) < 0.75)
            } ?? false
        if input.needsHistoryReset?() == true || cameraCut {
            resetHistory()
        }
        applyMaterialEdits(device: command.device)
        let instances = input.instances()
        if let revision = pigmentRevision, let pigments = input.pigments?.updateSince(revision) {
            try acceleration.updatePigments(pigments.pigments, scene: input, device: command.device)
            pigmentRevision = pigments.revision
            resetHistory()
        }
        if let revision = appearanceRevision, let appearance = input.appearance?.updateSince(revision) {
            try acceleration.updateAppearance(appearance, instances: instances, scene: input, device: command.device)
            appearanceRevision = appearance.revision
            // Bounded history checks the updated surface identity before reusing a cell.
            if temporal == nil { resetHistory() }
        }
        var frameProjection = CameraRay(camera)
        let moved = try acceleration.update(instances, command: command, timings: counter)
        let lighting = input.lighting()
        // Tone compression only affects ASCII resolve. Keep the accumulated linear radiance.
        let transportLighting = lighting.withoutResolveOnlyFields()
        var temporalReset: TemporalReset = .continuous
        if temporal != nil {
            if cameraCut {
                temporalReset = .camera
            } else if invalidateTransport {
                temporalReset = .reset
            } else if let previous = lastTransportLighting, transportLighting.hasLightingCut(from: previous) {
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
        var skyField = lighting.sky ?? .disabled
        var presentationSky = input.presentationSky?() ?? .disabled
        var atmosphereUniforms = TraceAtmosphereUniforms(lighting.atmosphere)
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
        let priorByID: [UInt64: TraceInstance] =
            if let previousPose, adaptiveGlyphs || (temporal != nil && temporalReset == .continuous) {
                Dictionary(uniqueKeysWithValues: previousPose.instances.map { ($0.id, $0) })
            } else {
                [:]
            }
        // path_trace_v3 writes visibility plus trace attributes or TemporalFrame records.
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
            encoder.setBytes(&skyField, length: MemoryLayout<SkyField>.stride, index: 14)
            encoder.setBytes(&atmosphereUniforms, length: MemoryLayout<TraceAtmosphereUniforms>.stride, index: 15)
            if stage == 4 {
                var frame = sampling
                frame.samples = samples ?? frame.samples
                frame.firstSample = sampleIndex
                encoder.setBytes(&frame, length: MemoryLayout<RaytraceSampling>.stride, index: 8)
                if let accumulation { encoder.setBuffer(accumulation, offset: 0, index: 9) }
                if let temporal { encoder.setBuffer(temporal.frames, offset: 0, index: 12) }
                if let hits = temporal?.deformedHits { encoder.setBuffer(hits, offset: 0, index: 13) }
                if var medium { encoder.setBytes(&medium, length: MemoryLayout<TraceMedium>.stride, index: 16) }
                if var surface = waves {
                    encoder.setBytes(&surface, length: MemoryLayout<TraceSurfaceWaves>.stride, index: 17)
                }
            }
            encoder.setTexture(unfilteredAttributes, index: 0)
            encoder.setTexture(tags, index: 1)
            encoder.setTexture(diagnostics, index: 2)
            encoder.setTexture(effects, index: 3)
            encoder.setTexture(sampledRadiance, index: 4)
            encoder.setTexture(packedMaterialSlots, index: 5)
            encoder.setTexture(spotlightIrradiance, index: 7)
            if let volume { encoder.setTexture(volume, index: 8) }
        }
        // Bounded history reads the previous surface's radiance and writes a new per-cell history.
        if let temporal {
            let prior = previousPose
            var priorView = gridProjection(prior?.camera ?? camera, cols: metrics.cols, rows: metrics.rows)
            let priorCamera = prior?.camera ?? camera
            var priorEye = priorCamera.orthographic ? SIMD4(priorCamera.fwd, 1) : SIMD4(priorCamera.pos, 0)
            if temporalReset == .continuous, prior != nil {
                let deformingMesh = input.deformation?.mesh
                let mapped = temporal.motion.contents().bindMemory(
                    to: TemporalMotion.self, capacity: acceleration.capacity)
                for (index, instance) in instances.enumerated() {
                    mapped[index] = TemporalMotion(
                        instance: instance, previous: priorByID[instance.id], deforming: instance.mesh == deformingMesh)
                }
            }
            var control = SIMD2(temporalReset.rawValue, sampling.samples)
            try dispatch(temporal.pipeline, stage: .temporal) { encoder in
                encoder.setBuffer(temporal.frames, offset: 0, index: 0)
                encoder.setBuffer(radianceHistoryParity ? temporal.historyB : temporal.historyA, offset: 0, index: 1)
                encoder.setBuffer(radianceHistoryParity ? temporal.historyA : temporal.historyB, offset: 0, index: 2)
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
                if let margins = temporal.glyphMotionMargins { encoder.setBuffer(margins, offset: 0, index: 14) }
                if attenuatesLight, var medium {
                    encoder.setBytes(&medium, length: MemoryLayout<TraceMedium>.stride, index: 15)
                }
                // path_temporal_v2 textures 0…3: attributes, scatter, tags, materialSlots.
                let textures = [unfilteredAttributes, sampledRadiance, tags, packedMaterialSlots]
                for (index, texture) in textures.enumerated() {
                    encoder.setTexture(texture, index: index)
                }
                for (index, texture) in temporal.diagnostics.enumerated() {
                    encoder.setTexture(texture, index: index + 4)
                }
            }
        }
        // Resolve filters and maps radiance, selects the glyph, and seeds glow.
        try dispatch(resolve, stage: .resolve) { encoder in
            // path_resolve_v3 textures 0…3: cells, glow, optional filtered attributes, tags.
            let textures = [grid.cells, glowA, sampledRadiance == nil ? nil : filteredAttributes, tags]
            for (index, texture) in textures.enumerated() {
                encoder.setTexture(texture, index: index)
            }
            acceleration.bindMaterials(encoder, index: 2)
            encoder.setBytes(&frameProjection, length: MemoryLayout<CameraRay>.stride, index: 3)
            encoder.setTexture(packedMaterialSlots, index: 7)
            encoder.setBytes(&uniforms, length: MemoryLayout<TraceFrameUniforms>.stride, index: 6)
            encoder.setBytes(&presentationSky, length: MemoryLayout<SkyField>.stride, index: 8)
            var presentation = TraceResolveUniforms(
                linearLight: style.linearLight ? 1 : 0,
                exposure: stage == PathTracingSettings.Pass.transport.rawValue ? input.resolveExposure : 1,
                outputTransform: outputTransform.shaderValue,
                sdrTransform: sdrTransform.shaderValue,
                hdrGain: hdr.enabled ? hdr.gain : 0,
                hdrKnee: hdrExtensionKnee)
            encoder.setBytes(&presentation, length: MemoryLayout<TraceResolveUniforms>.stride, index: 9)
            encoder.setTexture(unfilteredAttributes, index: 8)
            if let volume { encoder.setTexture(volume, index: 10) }
            if let sampledRadiance {
                encoder.setTexture(sampledRadiance, index: 4)
                encoder.setTexture(diagnostics, index: 5)
                encoder.setTexture(effects, index: 6)
                if let glyphHistory {
                    encoder.setBuffer(glyphHistory, offset: 0, index: 0)
                    acceleration.bindGeometry(encoder, index: 7)
                    var hasHistory: UInt32 = hasGlyphHistory ? 1 : 0
                    encoder.setBytes(&hasHistory, length: MemoryLayout<UInt32>.stride, index: 1)
                }
                if let margins = temporal?.glyphMotionMargins { encoder.setBuffer(margins, offset: 0, index: 10) }
                if adaptiveGlyphs {
                    var priorView = gridProjection(
                        previousPose?.camera ?? camera, cols: metrics.cols, rows: metrics.rows)
                    let offsets = instances.map { instance in
                        let old = priorByID[instance.id]?.translation ?? instance.translation
                        return SIMD4<Float>(old - instance.translation, 0)
                    }
                    encoder.setBytes(&priorView, length: MemoryLayout<simd_float4x4>.stride, index: 4)
                    offsets.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 5) }
                }
            }
        }
        // Scene overlays can edit resolved cells before the shared glow blur and compositor.
        if let overlay, volume == nil || overlay.compositesOverVolume, overlay.active() {
            guard let encoder = command.makeComputeCommandEncoder() else {
                throw PathTracingError("Could not encode the scene overlay.")
            }
            encoder.setComputePipelineState(overlay.pipeline)
            encoder.setTexture(grid.cells, index: 0)
            encoder.setTexture(filteredAttributes, index: 1)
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
                glowTextures.bind(
                    step, index: index, final: final,
                    clampFinal: final && hdr.enabled && hdr.gain <= 0, on: $0)
            }
        }
        if let temporal {
            // Keep the snapshot paired with the camera, instances and history published by this draw.
            if temporal.deformedHits != nil && previousDeformRefits != acceleration.deformRefits {
                try acceleration.snapshotDeformation(command)
                previousDeformRefits = acceleration.deformRefits
            }
            radianceHistoryParity.toggle()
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

    private func applyMaterialEdits(device: MTLDevice) {
        guard let source = input.materialEdits else { return }
        let snapshot = source.snapshot()
        guard snapshot.revision != materialRevision, snapshot.revision != materialRejection?.revision else { return }
        do {
            if try acceleration.updateMaterials(snapshot, device: device) { resetHistory() }
            materialRevision = snapshot.revision
            materialRejection = nil
        } catch {
            materialRejection = (snapshot.revision, error.localizedDescription)
        }
    }

    /// Invalidates radiance, reprojection pose, and glyph history for the next frame.
    /// The bounded temporal path keeps advancing its random sequence across resets.
    func resetHistory() {
        if temporal == nil { sampleIndex = 0 }
        invalidateTransport = true
        sampling.history = 0
        hasGlyphHistory = false
        previousPose = nil
    }

    var hasVolumeRadiance: Bool { volume != nil }

    var diagnosticTextures: [MTLTexture] {
        guard let diagnostics, let effects else { return [] }
        return [diagnostics, tags, grid.cells, filteredAttributes, effects, packedMaterialSlots, unfilteredAttributes]
            + (temporal?.diagnostics ?? [])
            + (volume.map { [$0] } ?? [])
    }

    func encodeAccelerationUpdate(_ command: MTLCommandBuffer) throws -> Bool {
        try acceleration.update(input.instances(), command: command)
    }

}

func waitForRaytrace(_ command: MTLCommandBuffer) throws {
    command.waitUntilCompleted()
    guard command.status == .completed else { throw command.error ?? PathTracingError("Metal command failed.") }
}
