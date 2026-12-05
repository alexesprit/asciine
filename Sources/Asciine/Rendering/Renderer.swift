import Metal
import QuartzCore

final class SceneRenderer {
    var hud = RenderHUD()
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let presenter: ASCIIPresenter

    private var cellTex: MTLTexture?
    private var glowTex: MTLTexture?
    private var cpuCoverage: MTLTexture?
    private(set) var cpu: SceneCPU?
    private(set) weak var cpuScene: RenderScene?
    private weak var gpuScene: RenderScene?
    private var compiledProgram: GridProgram?
    private var gpu: (adapter: SceneGPU, grid: GPURenderer)?
    private var gpuLibrary: MTLLibrary?
    private var gpuSetupFailed = false
    private var stageTimings: GPUStageTimings?
    private var attemptedStageTimings = false
    private var lastCommand: MTLCommandBuffer?
    private var sampledStages = false
    private var overlayCountBuffer: MTLBuffer?
    private var overlayCountLabel: String?

    var gpuScenePreparationTime: CFTimeInterval { gpu?.adapter.scenePreparationTime ?? 0 }

    private(set) var backend: RenderBackend = .cpu

    var gridTextures: ASCIIGridTextures? {
        if backend == .gpu, let gpu { return ASCIIGridTextures(cells: gpu.grid.cells, glow: gpu.grid.glow) }
        if backend == .cpu, let cellTex, let glowTex { return ASCIIGridTextures(cells: cellTex, glow: glowTex) }
        return nil
    }

    var rasterTextures: (attributes: MTLTexture, tags: MTLTexture, depth: MTLTexture)? {
        guard backend == .gpu, let gpu else { return nil }
        return (gpu.grid.attributes, gpu.grid.tags, gpu.grid.depth)
    }

    func selectBackend(_ requested: RenderBackend) {
        guard requested != backend else { return }
        if requested == .gpu { cpu = nil }
        backend = requested
        gpuSetupFailed = false
    }

    func gpuStages(for command: MTLCommandBuffer) -> [GPUStageTimings.Stage: Double] {
        guard sampledStages, command === lastCommand, command.status == .completed else { return [:] }
        return stageTimings?.results() ?? [:]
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
    func layout(pixels: CGSize, scale: CGFloat, denser: Bool = false) -> Bool {
        guard Self.supports(pixels: pixels) else { return false }
        let s = max(scale, 1)
        let wPt = pixels.width / s, hPt = pixels.height / s
        // at least ~110 columns and ~60 rows, whichever asks for smaller cells
        let cwPt = min(wPt / 110, hPt / 60 / 2)
        let normalWidth = max(Int((cwPt * s).rounded()), 4)
        let cw = denser ? (normalWidth + 1) / 2 : normalWidth
        if pixels == targetSize && cw == cellW && presenter.atlas != nil { return false }
        targetSize = pixels
        let ch = cw * 2
        let changed = cw != cellW || presenter.atlas == nil
        cellW = cw
        cellH = ch
        cols = Int((pixels.width / CGFloat(cw)).rounded(.up))
        rows = Int((pixels.height / CGFloat(ch)).rounded(.up))
        originX = Float((pixels.width - CGFloat(cols * cw)) / 2).rounded()
        originY = Float((pixels.height - CGFloat(rows * ch)) / 2).rounded()
        if changed { presenter.resizeAtlas(cw: cw, ch: ch) }

        cpu = nil
        cellTex = nil
        glowTex = nil
        cpuCoverage = nil
        gpu = nil
        gpuSetupFailed = false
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
                        let options = MTLCompileOptions()
                        // Swift's material thresholds and byte truncation depend on Float rounding.
                        if #available(macOS 15.0, *) {
                            options.mathMode = .safe
                        } else {
                            options.fastMathEnabled = false
                        }
                        gpuLibrary = try device.makeLibrary(source: adapter.program.source, options: options)
                        compiledProgram = adapter.program
                    }
                    if let library = gpuLibrary {
                        gpu = try (
                            adapter.makeGPU(device: device, library: library),
                            GPURenderer(device: device, width: cols, height: rows, library: library)
                        )
                    }
                } catch {
                    gpuSetupFailed = true
                    NSLog("Asciine: GPU setup failed: \(error)")
                }
            }
        } else if cellTex == nil || glowTex == nil {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba8Unorm, width: cols,
                height: rows, mipmapped: false)
            desc.usage = .shaderRead
            cellTex = device.makeTexture(descriptor: desc)
            glowTex = device.makeTexture(descriptor: desc)
        }
        return gridTextures != nil
    }

    func discardScene() { cpu = nil; gpu = nil; gpuScene = nil; cpuScene = nil }

    @discardableResult
    func renderCPU(_ scene: RenderScene, measure: Bool = false, profile: CPUFrameProfile? = nil) -> FrameTimings? {
        if cpu == nil || cpuScene !== scene { cpu = scene.cpuBackend?.makeCPU(); cpuScene = scene }
        guard let cpu else { return nil }
        let timing = cpu.render(measure: measure, profile: profile)
        let layout = hud.layout(for: scene, counter: cpu.hudCounter)
        let start = measure ? CACurrentMediaTime() : 0
        let glow = cpu.output.pack(compactGlow: scene.style.compactGlow, measure: measure, profile: profile)
        layout.writeLines(formatCount: String.init) { cpu.output.drawHUD($0, row: $1 + 2) }
        return measure
            ? FrameTimings(
                geometry: timing.geometry, resolve: timing.resolve,
                glow: glow, packing: CACurrentMediaTime() - start - glow) : nil
    }

    /// Encode one frame of `scene` into `pass`; the scene must have been
    /// built for this renderer's grid.
    func draw(
        scene: RenderScene, pass: MTLRenderPassDescriptor, present drawable: MTLDrawable?,
        profileStages: Bool = false, measureGeometry: Bool = false,
        cpuProfile: CPUFrameProfile? = nil, collectOverlayStatus: Bool = false
    ) -> MTLCommandBuffer? {
        guard presenter.atlas != nil, scene.cols == cols, scene.rows == rows, prepareGrid(scene),
            let grid = gridTextures, let cmd = queue.makeCommandBuffer()
        else { return nil }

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
        let style = scene.style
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
                    cpuProfile: cpuProfile)
            else { return nil }
            if collectOverlayStatus, let counter = frame.hudCounter {
                copyOverlayCounter(counter, command: cmd)
            }
        } else {
            let uploadStart = cpuProfile != nil ? threadCPUTime() : 0
            guard let cpu, cpuScene === scene else { return nil }
            let region = MTLRegionMake2D(0, 0, cols, rows)
            if style.surfaceBacking.w > 0 {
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
            cpu.output.cells.withUnsafeBytes {
                grid.cells.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: cols * 4)
            }
            cpu.output.glow.withUnsafeBytes {
                grid.glow.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: cols * 4)
            }
            if let cpuProfile { cpuProfile.preparation += threadCPUTime() - uploadStart }
        }

        guard
            presenter.encode(
                grid, style: style, coverage: coverage,
                origin: SIMD2(originX, originY), cellSize: SIMD2(cellW, cellH), targetSize: targetSize,
                command: cmd, pass: pass, timings: timings)
        else { return nil }
        if let drawable = drawable { cmd.present(drawable) }
        cmd.commit()
        lastCommand = cmd
        sampledStages = timings != nil
        return cmd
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
