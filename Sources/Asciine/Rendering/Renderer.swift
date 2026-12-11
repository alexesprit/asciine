import Metal
import QuartzCore

final class SceneRenderer {
    var hud = RenderHUD()
    private(set) var glyphStyle = GlyphStyle.classic
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let presenter: ASCIIPresenter

    private var cellTex: MTLTexture?
    private var glowTex: MTLTexture?
    private var cpuCoverage: MTLTexture?
    private(set) var cpu: CPURasterAdapter?
    private(set) weak var cpuScene: RenderScene?
    private weak var gpuScene: RenderScene?
    private var compiledProgram: GridProgram?
    private var gpu: (adapter: MetalRasterAdapter, grid: MetalRasterizer)?
    private var gpuLibrary: MTLLibrary?
    private var gpuSetupFailed = false
    private(set) var pathTracer: PathTracer?
    private(set) var pathTracingSelection = PathTracingSettings.saverPreset.resolvingTemporal()

    func selectPathTracingSettings(_ requested: PathTracingSettings) {
        let next = requested.resolvingTemporal()
        let changed = pathTracingSelection.effective != next.effective
        pathTracingSelection = next
        guard changed else { return }
        if let previous = lastCommand, previous.status.rawValue < MTLCommandBufferStatus.completed.rawValue {
            previous.waitUntilCompleted()
        }
        discardPathTracing()
    }

    private weak var tracedScene: RenderScene?
    private(set) var traceSetupFailure: String?
    private var sceneSupportsPathTracing = false
    private var stageTimings: GPUStageTimings?
    private var attemptedStageTimings = false
    private var lastCommand: MTLCommandBuffer?
    private var inspectionFrame: InspectionFrame?
    private var sampledStages = false
    private var overlayCountBuffer: MTLBuffer?
    private var overlayCountLabel: String?

    var gpuScenePreparationTime: CFTimeInterval {
        pathTracer?.updateCPU ?? gpu?.adapter.scenePreparationTime ?? 0
    }

    private(set) var selection = RenderSelection(
        requested: RenderConfiguration(backend: .cpu), fallbackReason: nil)
    var backend: RenderBackend { selection.effective.backend }
    var technique: RenderTechnique { selection.effective.technique }

    var gridTextures: ASCIIGridTextures? {
        if backend == .gpu, let gpu { return ASCIIGridTextures(cells: gpu.grid.cells, glow: gpu.grid.glow) }
        if backend == .cpu, let cellTex, let glowTex { return ASCIIGridTextures(cells: cellTex, glow: glowTex) }
        return nil
    }

    var rasterTextures: (attributes: MTLTexture, tags: MTLTexture, depth: MTLTexture, mapping: MetalRasterDepth)? {
        guard backend == .gpu, let gpu, let mapping = gpu.grid.depthMapping else { return nil }
        return (gpu.grid.attributes, gpu.grid.tags, gpu.grid.depth, mapping)
    }

    private(set) var presentationHDR = HDRPresentation.off

    /// Switches the extended-range output capability at runtime without
    /// recreating the view. Rebuilds the composite pipelines and grid/backend
    /// resources when the format changes. Gain edits reach raster composition
    /// and trace resolve without recreating transport history. A failed pipeline
    /// transition retains the previous effective presentation and resources.
    @discardableResult
    func selectHDRPresentation(_ hdr: HDRPresentation) -> Bool {
        guard hdr != presentationHDR else { return true }
        guard presenter.selectSurfacePixelFormat(hdr.surfacePixelFormat) else { return false }
        let previous = presentationHDR
        presentationHDR = hdr
        if hdr.gridPixelFormat != previous.gridPixelFormat {
            cpu = nil
            cellTex = nil
            glowTex = nil
            cpuCoverage = nil
            gpu = nil
            gpuScene = nil
            gpuSetupFailed = false
            discardPathTracing()
        }
        return true
    }

    func selectGlyphStyle(_ requested: GlyphStyle) -> String? {
        guard presenter.selectGlyphStyle(requested) else {
            _ = presenter.selectGlyphStyle(.classic)
            glyphStyle = .classic
            return "Could not allocate the requested glyph resources."
        }
        glyphStyle = requested
        return nil
    }

    func selectBackend(_ requested: RenderBackend) {
        selectConfiguration(RenderConfiguration(backend: requested), sceneSupportsPathTracing: false)
    }

    func selectConfiguration(_ requested: RenderConfiguration, sceneSupportsPathTracing: Bool) {
        guard requested != selection.requested || self.sceneSupportsPathTracing != sceneSupportsPathTracing
        else { return }
        let previous = selection.effective
        self.sceneSupportsPathTracing = sceneSupportsPathTracing
        selection = requested.resolve(sceneSupportsPathTracing: sceneSupportsPathTracing, device: device)
        guard previous != selection.effective else { return }
        if backend == .gpu { cpu = nil }
        if technique == .pathTracing {
            cpuScene = nil
            cellTex = nil
            glowTex = nil
            cpuCoverage = nil
            gpu = nil
            gpuScene = nil
            gpuLibrary = nil
            compiledProgram = nil
        }
        discardPathTracing()
        gpuSetupFailed = false
    }

    func discardPathTracing() {
        pathTracer = nil
        tracedScene = nil
        traceSetupFailure = nil
    }

    func gpuStages(for command: MTLCommandBuffer) -> [GPUStageTimings.Stage: Double] {
        guard sampledStages, command === lastCommand, command.status == .completed else { return [:] }
        return stageTimings?.results() ?? [:]
    }

    func completedInspection(for command: MTLCommandBuffer) -> InspectionFrame? {
        guard command === lastCommand, command.status == .completed else { return nil }
        return inspectionFrame
    }

    func overlayStatusCounter(for command: MTLCommandBuffer) -> HUDCounter<UInt32>? {
        guard command === lastCommand, command.status == .completed else { return nil }
        if backend == .cpu { return cpu?.hudCounter }
        guard let overlayCountLabel, let overlayCountBuffer else { return nil }
        return (overlayCountLabel, overlayCountBuffer.contents().load(as: UInt32.self))
    }

    var metrics: GridMetrics {
        GridMetrics(
            cols: cols, rows: rows, cellW: cellW, cellH: cellH, originX: originX, originY: originY,
            targetSize: targetSize)
    }

    private(set) var cellW = 0
    private(set) var cellH = 0
    private(set) var cols = 0
    private(set) var rows = 0
    private(set) var targetSize = CGSize.zero
    private(set) var originX: Float = 0
    private(set) var originY: Float = 0

    var cellAspect: Float { cellW > 0 ? Float(cellH) / Float(cellW) : 2 }

    init?(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        self.device = device
        guard let q = device.makeCommandQueue() else { return nil }
        queue = q
        do {
            presenter = try ASCIIPresenter(device: device, pixelFormat: pixelFormat)
        } catch {
            NSLog("Asciine: shader setup failed: \(error)")
            return nil
        }
    }

    static func supports(pixels: CGSize) -> Bool { pixels.width >= 16 && pixels.height >= 16 }

    /// Choose a cell size for a target of the given size in pixels and build
    /// the atlas for it. Returns false if nothing changed.
    @discardableResult
    func layout(pixels: CGSize, scale: CGFloat, cellScale: CellScale = .normal) -> Bool {
        guard Self.supports(pixels: pixels) else { return false }
        return layout(
            GridMetrics(
                pixels: pixels, cellWidth: GridMetrics.cellWidth(pixels: pixels, scale: scale, cellScale: cellScale)))
    }

    @discardableResult
    func layout(_ grid: GridMetrics) -> Bool {
        let cw = grid.cellW
        if grid.targetSize == targetSize && cw == cellW && presenter.atlas != nil { return false }
        targetSize = grid.targetSize
        let changed = cw != cellW || presenter.atlas == nil
        cellW = cw
        cellH = grid.cellH
        cols = grid.cols
        rows = grid.rows
        originX = grid.originX
        originY = grid.originY
        if changed { presenter.resizeAtlas(cw: cw, ch: cellH) }

        cpu = nil
        cellTex = nil
        glowTex = nil
        cpuCoverage = nil
        gpu = nil
        gpuSetupFailed = false
        discardPathTracing()
        return true
    }

    private func prepareGrid(_ scene: RenderScene) -> Bool {
        if backend == .gpu {
            if gpuScene !== scene {
                gpuScene = scene
                gpu = nil
                gpuSetupFailed = false
            }
            if gpu == nil && !gpuSetupFailed {
                do {
                    guard let adapter = scene.gpuBackend else { throw GridSetupError() }
                    if compiledProgram !== adapter.program {
                        gpuLibrary = try ShaderLibrary.load(adapter.program.libraryName, device: device)
                        compiledProgram = adapter.program
                    }
                    if let library = gpuLibrary {
                        gpu = try (
                            adapter.makeGPU(device: device, library: library, extendedRange: presentationHDR.enabled),
                            MetalRasterizer(
                                device: device, width: cols, height: rows, library: library,
                                cellsFormat: presentationHDR.gridPixelFormat)
                        )
                    }
                } catch {
                    gpuSetupFailed = true
                    NSLog("Asciine: GPU setup failed: \(error)")
                }
            }
        } else if cellTex == nil || glowTex == nil {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: presentationHDR.gridPixelFormat, width: cols,
                height: rows, mipmapped: false)
            desc.usage = .shaderRead
            cellTex = device.makeTexture(descriptor: desc)
            glowTex = device.makeTexture(descriptor: desc)
        }
        return gridTextures != nil
    }

    func discardScene() {
        cpu = nil
        gpu = nil
        gpuScene = nil
        cpuScene = nil
        discardPathTracing()
    }

    private func effectiveStyle(for scene: RenderScene) -> ASCIICompositeStyle {
        applyingHDR(to: scene.style)
    }

    /// Applies the HDR/EDR output capability to a scene-provided composite style
    /// without letting a scene author HDR policy: keeps the scene's authored
    /// composite mode (display-space or linear-light) so blending matches SDR,
    /// and injects the output-mode flag and gain. SDR styles are unchanged.
    private func applyingHDR(to style: ASCIICompositeStyle, raster: Bool = true) -> ASCIICompositeStyle {
        guard presentationHDR.enabled else { return style }
        var updated = style
        updated.hdrOutput = true
        updated.hdrGain = presentationHDR.gain
        updated.hdrRasterGain = raster ? presentationHDR.gain : 1
        return updated
    }

    /// Rasterize, resolve and pack the CPU grid before `draw` uploads it.
    @discardableResult
    func renderCPU(_ scene: RenderScene, measure: Bool = false, profile: CPUFrameProfile? = nil) -> FrameTimings? {
        if cpu == nil || cpuScene !== scene { cpu = scene.cpuBackend?.makeCPU(); cpuScene = scene }
        guard let cpu else { return nil }
        let timing = cpu.render(measure: measure, profile: profile)
        let layout = hud.layout(for: scene, counter: cpu.hudCounter)
        let start = measure ? CACurrentMediaTime() : 0
        let glow = cpu.output.pack(
            compactGlow: scene.style.compactGlow, measure: measure, profile: profile,
            preserveExplicitGlyphs: glyphStyle.isScalar, hdr: presentationHDR.enabled,
            clampHDRGlow: presentationHDR.enabled && presentationHDR.gain <= 0)
        layout.writeLines(formatCount: String.init) {
            cpu.output.drawHUD($0, row: $1 + 2, styled: glyphStyle.isScalar)
        }
        return measure
            ? FrameTimings(
                geometry: timing.geometry, resolve: timing.resolve,
                glow: glow, packing: CACurrentMediaTime() - start - glow) : nil
    }

    /// Encode one frame of a scene built for this grid. CPU callers prepare
    /// the cell data with `renderCPU`. GPU preparation runs in this call.
    func draw(
        scene: RenderScene, pass: MTLRenderPassDescriptor, present drawable: MTLDrawable?,
        profileStages: Bool = false, measureGeometry: Bool = false,
        cpuProfile: CPUFrameProfile? = nil, collectOverlayStatus: Bool = false,
        inspection: InspectionRequest? = nil
    ) -> MTLCommandBuffer? {
        if technique == .pathTracing {
            return drawPathTracing(
                scene: scene, pass: pass, present: drawable, profileStages: profileStages, cpuProfile: cpuProfile,
                inspection: inspection)
        }
        guard presenter.atlas != nil, scene.cols == cols, scene.rows == rows, prepareGrid(scene),
            let grid = gridTextures,
            let (cmd, timings) = makeFrame(profileStages: profileStages, cpuProfile: cpuProfile)
        else { return nil }

        let style = effectiveStyle(for: scene)
        var coverage: MTLTexture?
        if backend == .gpu, let gpu {
            coverage = gpu.grid.tags
            guard
                let frame = gpu.adapter.prepare(
                    command: cmd, timings: timings, measureGeometry: measureGeometry,
                    collectStatus: collectOverlayStatus || hud.showsStatus(for: scene), cpuProfile: cpuProfile)
            else { return nil }
            let layout = hud.layout(for: scene, counter: frame.hudCounter)
            guard
                gpu.grid.encode(
                    frame, layout: layout, compactGlow: style.compactGlow, command: cmd, timings: timings,
                    cpuProfile: cpuProfile, preserveExplicitGlyphs: glyphStyle.isScalar,
                    clampHDRGlow: presentationHDR.enabled && presentationHDR.gain <= 0)
            else { return nil }
            if collectOverlayStatus, let counter = frame.hudCounter {
                copyOverlayCounter(counter, command: cmd)
            }
        } else {
            let uploadStart = cpuProfile != nil ? threadCPUTime() : 0
            guard let cpu, cpuScene === scene else { return nil }
            let region = MTLRegionMake2D(0, 0, cols, rows)
            if style.surfaceBacking.w > 0 || style.additiveUncoveredGlyphs {
                if cpuCoverage == nil {
                    let desc = MTLTextureDescriptor.texture2DDescriptor(
                        pixelFormat: .r8Uint, width: cols, height: rows, mipmapped: false)
                    desc.usage = .shaderRead
                    cpuCoverage = device.makeTexture(descriptor: desc)
                }
                guard let cpuCoverage else { return nil }
                cpu.output.buf.mat.withUnsafeBytes {
                    cpuCoverage.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: cols)
                }
                coverage = cpuCoverage
            }
            if presentationHDR.enabled {
                cpu.output.hdrCells.withUnsafeBytes {
                    grid.cells.replace(
                        region: region, mipmapLevel: 0, withBytes: $0.baseAddress!,
                        bytesPerRow: cols * 4 * MemoryLayout<Float16>.stride)
                }
                cpu.output.hdrGlow.withUnsafeBytes {
                    grid.glow.replace(
                        region: region, mipmapLevel: 0, withBytes: $0.baseAddress!,
                        bytesPerRow: cols * 4 * MemoryLayout<Float16>.stride)
                }
            } else {
                cpu.output.cells.withUnsafeBytes {
                    grid.cells.replace(
                        region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: cols * 4)
                }
                cpu.output.glow.withUnsafeBytes {
                    grid.glow.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: cols * 4)
                }
            }
            if let cpuProfile { cpuProfile.preparation += threadCPUTime() - uploadStart }
        }

        return finish(
            grid, style: style, coverage: coverage, command: cmd, pass: pass,
            drawable: drawable, timings: timings,
            inspection: inspection.map {
                resolveInspection($0, grid: grid, style: style, raster: backend == .gpu ? gpu?.grid : nil)
            })
    }

    private func drawPathTracing(
        scene: RenderScene, pass: MTLRenderPassDescriptor, present drawable: MTLDrawable?,
        profileStages: Bool, cpuProfile: CPUFrameProfile?, inspection: InspectionRequest?
    ) -> MTLCommandBuffer? {
        guard scene.cols == cols, scene.rows == rows, let adapter = scene.pathTracing else { return nil }
        if let previous = lastCommand, previous.status == .error {
            NSLog("Asciine: Prior Metal command failed: %@", previous.error?.localizedDescription ?? "Unknown error")
            lastCommand = nil
            discardPathTracing()
        }
        if tracedScene !== scene {
            discardPathTracing()
            tracedScene = scene
        }
        guard traceSetupFailure == nil else { return nil }
        if pathTracer == nil {
            do {
                pathTracer = try makePathTracer(
                    input: adapter.makeTraceInput(device: device), settings: pathTracingSelection.effective)
            } catch {
                traceSetupFailure = error.localizedDescription
                NSLog("Asciine: Path tracing setup failed: %@", error.localizedDescription)
            }
        }
        guard let pathTracer else { return nil }
        do {
            return try drawTrace(
                pathTracer, camera: scene.cam, style: scene.style, pass: pass, present: drawable,
                profileStages: profileStages, cpuProfile: cpuProfile, inspection: inspection)
        } catch {
            discardPathTracing()
            NSLog("Asciine: Path tracing frame failed: %@", error.localizedDescription)
            return nil
        }
    }

    func makePathTracer(input: TraceScene, settings: PathTracingSettings) throws -> PathTracer {
        try PathTracer(
            device: device, queue: queue, input: input, metrics: metrics, settings: settings,
            hdr: presentationHDR)
    }

    func drawTrace(
        _ tracer: PathTracer, camera: Camera, style fallbackStyle: @autoclosure () -> ASCIICompositeStyle,
        pass: MTLRenderPassDescriptor,
        present drawable: MTLDrawable?, profileStages: Bool = false, cpuProfile: CPUFrameProfile? = nil,
        samples: UInt32? = nil, inspection: InspectionRequest? = nil
    ) throws -> MTLCommandBuffer {
        guard presenter.atlas != nil,
            let (cmd, timings) = makeFrame(profileStages: profileStages, cpuProfile: cpuProfile)
        else { throw PathTracingError("Could not begin a path tracing frame.") }
        // A previous command can fail while makeFrame waits for it.
        if let previous = lastCommand, previous.status == .error {
            lastCommand = nil
            throw previous.error ?? PathTracingError("Prior Metal path tracing command failed.")
        }
        let style = applyingHDR(to: tracer.compositeStyle ?? fallbackStyle(), raster: false)
        try tracer.encode(
            camera: camera, style: style, command: cmd, timings: timings, samples: samples,
            preserveExplicitGlyphs: glyphStyle.isScalar, hdr: presentationHDR)
        guard
            let frame = finish(
                tracer.grid, style: style,
                coverage: style.surfaceBacking.w > 0 || style.additiveUncoveredGlyphs ? tracer.coverage : nil,
                command: cmd, pass: pass, drawable: drawable, timings: timings,
                inspection: inspection.map {
                    resolveInspection($0, grid: tracer.grid, style: style, tracer: tracer, samples: samples)
                })
        else { throw PathTracingError("Could not encode the ASCII presentation.") }
        return frame
    }

    private func makeFrame(profileStages: Bool, cpuProfile: CPUFrameProfile?) -> (MTLCommandBuffer, GPUStageTimings?)? {
        guard let cmd = queue.makeCommandBuffer() else { return nil }

        // Each view already waits before handing its IOSurface to Core Animation.
        // Keep the reusable CPU-writable inputs safe for offscreen callers as well.
        if let previous = lastCommand, previous.status.rawValue < MTLCommandBufferStatus.completed.rawValue {
            let wallStart = cpuProfile != nil ? CACurrentMediaTime() : 0
            let cpuStart = cpuProfile != nil ? threadCPUTime() : 0
            previous.waitUntilCompleted()
            if let cpuProfile {
                cpuProfile.previousWaitCPU += threadCPUTime() - cpuStart
                cpuProfile.previousWait += CACurrentMediaTime() - wallStart
            }
        }
        sampledStages = false
        overlayCountLabel = nil
        if profileStages && !attemptedStageTimings {
            stageTimings = GPUStageTimings(device: device)
            attemptedStageTimings = true
        }
        let timings = profileStages ? stageTimings : nil
        timings?.begin()
        return (cmd, timings)
    }

    private func finish(
        _ grid: ASCIIGridTextures, style: ASCIICompositeStyle, coverage: MTLTexture?,
        command cmd: MTLCommandBuffer,
        pass: MTLRenderPassDescriptor, drawable: MTLDrawable?, timings: GPUStageTimings?,
        inspection: (frame: InspectionFrame, input: InspectionInput?)?
    ) -> MTLCommandBuffer? {
        var frame = inspection?.frame
        if let inspection, let input = inspection.input {
            if presenter.encodeInspection(
                input, request: inspection.frame.request, linearLight: style.linearLight, grid: metrics,
                command: cmd, pass: pass)
            {
                frame?.effective = inspection.frame.request.view
            } else {
                frame?.failure = "Could not prepare diagnostic presentation."
            }
        }
        let showsInspection = frame.map { $0.effective != .ascii } ?? false
        guard
            showsInspection
                || presenter.encode(
                    grid, style: style, coverage: coverage,
                    origin: SIMD2(originX, originY), cellSize: SIMD2(cellW, cellH), targetSize: targetSize,
                    command: cmd, pass: pass, timings: timings)
        else { return nil }
        if let drawable = drawable { cmd.present(drawable) }
        cmd.commit()
        lastCommand = cmd
        inspectionFrame = frame
        sampledStages = timings != nil
        return cmd
    }

    /// Called after the ordinary producers finish encoding. Read only the
    /// current raster mapping or the tracer that encoded this command.
    private func resolveInspection(
        _ request: InspectionRequest, grid: ASCIIGridTextures, style: ASCIICompositeStyle,
        raster: MetalRasterizer? = nil, tracer: PathTracer? = nil, samples: UInt32? = nil
    ) -> (InspectionFrame, InspectionInput?) {
        let sources: InspectionFrame.Sources
        if let tracer {
            sources = .trace(
                hasGuide: tracer.shadingNormalDepthGuide != nil,
                hasTransport: tracer.preSpatialSurfaceRadiance != nil,
                hasFilteredRadiance: tracer.postSpatialSurfaceRadiance != nil)
        } else if let raster {
            sources = .raster(hasDepth: raster.depthMapping != nil)
        } else {
            sources = .cpu
        }
        var frame = InspectionFrame(
            request: request, sources: sources, linearLight: style.linearLight, extendedRange: style.hdrOutput)
        let input: InspectionInput?
        switch request.view {
        case .ascii: input = nil
        case .packedRGB: input = .packed(grid.cells)
        case .blurredGlow: input = .packed(grid.glow)
        case .surfaceCoverage: input = (tracer?.coverage ?? raster?.tags).map(InspectionInput.coverage)
        case .forwardDepth, .shadingNormals:
            if let tracer, let guide = tracer.shadingNormalDepthGuide {
                input = .traceGuide(guide, tags: tracer.coverage, normals: request.view == .shadingNormals)
            } else if request.view == .forwardDepth, let raster, let mapping = raster.depthMapping {
                input = .rasterDepth(raster.depth, tags: raster.tags, mapping: mapping)
            } else {
                input = nil
            }
        case .preSpatialRadiance, .postSpatialRadiance:
            let attributes =
                request.view == .preSpatialRadiance
                ? tracer?.preSpatialSurfaceRadiance : tracer?.postSpatialSurfaceRadiance
            input = attributes.map(InspectionInput.radiance)
            frame.traceSampling = tracer?.surfaceRadianceSampling(samples: samples)
        }
        if input == nil { frame.failure = sources.unavailableReason(for: request.view) }
        return (frame, input)
    }

    // Read after the host's existing wait for the IOSurface, without a second submission.
    private func copyOverlayCounter(_ counter: HUDCounter<MTLBuffer>, command: MTLCommandBuffer) {
        let length = MemoryLayout<UInt32>.size
        if overlayCountBuffer == nil {
            overlayCountBuffer = device.makeBuffer(length: length, options: .storageModeShared)
        }
        guard let overlayCountBuffer, let blit = command.makeBlitCommandEncoder() else { return }
        blit.copy(from: counter.value, sourceOffset: 0, to: overlayCountBuffer, destinationOffset: 0, size: length)
        blit.endEncoding()
        overlayCountLabel = counter.label
    }
}
