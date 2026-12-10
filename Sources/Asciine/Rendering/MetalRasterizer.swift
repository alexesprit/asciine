import Metal
import QuartzCore

struct GridSetupError: Error {}

// Each scene selects its own functions. All grid draws share these attachments.
func gridPipeline(_ name: String, device: MTLDevice, library: MTLLibrary) throws -> MTLRenderPipelineState {
    let raster = MTLRenderPipelineDescriptor()
    raster.colorAttachments[0].pixelFormat = .rgba32Float
    raster.colorAttachments[1].pixelFormat = .r32Uint
    raster.depthAttachmentPixelFormat = .depth32Float

    guard let vertex = library.makeFunction(name: name + "_vertex"),
        let fragment = library.makeFunction(name: name + "_fragment")
    else { throw GridSetupError() }
    raster.vertexFunction = vertex
    raster.fragmentFunction = fragment
    raster.label = name
    return try device.makeRenderPipelineState(descriptor: raster)
}

protocol RasterGridFrame {
    var resolve: MTLComputePipelineState { get }
    var rasterDepth: MetalRasterDepth { get }
    func draw(on raster: MTLRenderCommandEncoder)
    /// Binds scene-specific resolve inputs. `MetalRasterizer` binds output cells
    /// and glow seed at textures 0 and 1, then input attributes, tags, and depth at 2–4.
    func bindResolve(_ encoder: MTLComputeCommandEncoder)
    var hudCounter: HUDCounter<MTLBuffer>? { get }
}

extension RasterGridFrame {
    var hudCounter: HUDCounter<MTLBuffer>? { nil }
}

/// Owns one grid’s attachments and reusable resolve, glow, and HUD storage.
/// Tag zero means uncovered, where attributes are undefined. The depth attachment
/// clears to zero and uses a greater-than test for reversed depth.
final class MetalRasterizer {
    private let hud: MTLComputePipelineState
    private let staging: MTLBuffer
    private let blur: MTLComputePipelineState
    private let depthState: MTLDepthStencilState
    private let rasterPass = MTLRenderPassDescriptor()
    let attributes, tags, depth: MTLTexture
    private(set) var depthMapping: MetalRasterDepth?
    private let glowA, glowB: MTLTexture
    let cells, glow: MTLTexture

    init(device: MTLDevice, width: Int, height: Int, library: MTLLibrary, cellsFormat: MTLPixelFormat = .rgba8Unorm)
        throws
    {
        hud = try library.computePipeline("grid_hud")
        guard
            let staging = device.makeBuffer(
                length: width * height,
                options: [.storageModeShared, .cpuCacheModeWriteCombined])
        else { throw SetupError() }
        self.staging = staging
        blur = try library.computePipeline("grid_blur", extendedRange: cellsFormat == .rgba16Float)

        let depthDesc = MTLDepthStencilDescriptor()
        depthDesc.depthCompareFunction = .greater
        depthDesc.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: depthDesc) else { throw SetupError() }
        self.depthState = depthState

        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: cellsFormat, width: width,
            height: height, mipmapped: false)
        desc.storageMode = .private
        desc.usage = [.shaderRead, .shaderWrite]
        guard let cells = device.makeTexture(descriptor: desc), let glow = device.makeTexture(descriptor: desc)
        else { throw SetupError() }
        desc.pixelFormat = .rgba32Float
        guard let a = device.makeTexture(descriptor: desc), let b = device.makeTexture(descriptor: desc)
        else { throw SetupError() }
        self.cells = cells
        self.glow = glow
        glowA = a
        glowB = b
        desc.usage = [.renderTarget, .shaderRead]
        guard let attributes = device.makeTexture(descriptor: desc) else { throw SetupError() }
        desc.pixelFormat = .r32Uint
        guard let tags = device.makeTexture(descriptor: desc) else { throw SetupError() }
        desc.pixelFormat = .depth32Float
        guard let depth = device.makeTexture(descriptor: desc) else { throw SetupError() }
        self.attributes = attributes
        self.tags = tags
        self.depth = depth

        rasterPass.colorAttachments[0].texture = attributes
        rasterPass.colorAttachments[0].loadAction = .dontCare
        rasterPass.colorAttachments[0].storeAction = .store
        rasterPass.colorAttachments[1].texture = tags
        rasterPass.colorAttachments[1].loadAction = .clear
        rasterPass.colorAttachments[1].clearColor = MTLClearColor()
        rasterPass.colorAttachments[1].storeAction = .store
        rasterPass.depthAttachment.texture = depth
        rasterPass.depthAttachment.loadAction = .clear
        rasterPass.depthAttachment.clearDepth = 0
        rasterPass.depthAttachment.storeAction = .store
    }

    private struct SetupError: Error {}

    func encode(
        _ frame: RasterGridFrame, layout: HUDLayout<MTLBuffer>, compactGlow: Bool, command: MTLCommandBuffer,
        timings: GPUStageTimings?, cpuProfile: CPUFrameProfile?, preserveExplicitGlyphs: Bool = false,
        clampHDRGlow: Bool = false
    ) -> Bool {
        rasterPass.sampleBufferAttachments[0]?.sampleBuffer = nil
        timings?.attachRenderSamples(to: rasterPass, stage: .raster)
        guard let raster = command.makeRenderCommandEncoder(descriptor: rasterPass) else { return false }
        raster.label = "ASCII grid rasterization"
        raster.setDepthStencilState(depthState)
        timings?.sampleRender(raster, stage: .raster, end: false)
        depthMapping = frame.rasterDepth
        frame.draw(on: raster)
        timings?.sampleRender(raster, stage: .raster, end: true)
        raster.endEncoding()

        let sharedEncoder = timings?.atStageBoundary == true ? nil : command.makeComputeCommandEncoder()
        guard sharedEncoder != nil || timings?.atStageBoundary == true else { return false }
        defer { sharedEncoder?.endEncoding() }
        sharedEncoder?.label = "ASCII resolve and glow"
        func dispatch(
            _ stage: GPUStageTimings.Stage, pipeline: MTLComputePipelineState,
            width: Int, height: Int, start: Bool = true, end: Bool = true,
            bind: (MTLComputeCommandEncoder) -> Void
        ) -> Bool {
            guard let enc = sharedEncoder ?? timings?.makeEncoder(command, stage: stage, start: start, end: end)
            else { return false }
            enc.setComputePipelineState(pipeline)
            bind(enc)
            let w = pipeline.threadExecutionWidth
            let h = min(4, pipeline.maxTotalThreadsPerThreadgroup / w)
            if start { timings?.sampleCompute(enc, stage: stage, end: false) }
            enc.dispatchThreadgroups(
                MTLSize(width: (width + w - 1) / w, height: (height + h - 1) / h, depth: 1),
                threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
            if end { timings?.sampleCompute(enc, stage: stage, end: true) }
            if sharedEncoder == nil { enc.endEncoding() }
            return true
        }

        var atlasFlag = preserveExplicitGlyphs ? UInt32(explicitGlyphBit) : 0
        guard
            dispatch(
                .resolve, pipeline: frame.resolve, width: cells.width, height: cells.height,
                bind: { enc in
                    frame.bindResolve(enc)
                    enc.setBytes(&atlasFlag, length: MemoryLayout<UInt32>.stride, index: 7)
                    enc.setTexture(cells, index: 0)
                    enc.setTexture(glowA, index: 1)
                    enc.setTexture(attributes, index: 2)
                    enc.setTexture(tags, index: 3)
                    enc.setTexture(depth, index: 4)
                })
        else { return false }

        let glowTextures = MetalGridGlow(seed: glowA, scratch: glowB, output: glow)
        let glowSteps = MetalGridGlow.steps(compact: compactGlow)
        for (index, step) in glowSteps.enumerated() {
            let final = index == glowSteps.count - 1
            guard
                dispatch(
                    .postProcessing, pipeline: blur, width: cells.width, height: cells.height,
                    start: index == 0, end: final && layout.height == 0,
                    bind: {
                        glowTextures.bind(step, index: index, final: final, clampFinal: final && clampHDRGlow, on: $0)
                    })
            else { return false }
        }
        // HUD glyphs are written after the scene glow.
        if layout.height > 0 {
            let start = cpuProfile != nil ? threadCPUTime() : 0
            let width = cells.width - 5
            var dimensions = SIMD4<UInt32>(0, UInt32(layout.height), atlasFlag, 0)
            let text = staging.contents().assumingMemoryBound(to: UInt8.self)
            memset(text, 255, width * layout.height)
            layout.writeLines(formatCount: { _ in "" }) { line, row in
                let bytes = line.utf8.prefix(width)
                for (x, byte) in bytes.enumerated() { text[row * width + x] = byte }
                if row == 0 && layout.counter != nil { dimensions.x = UInt32(bytes.count) }
            }
            if let cpuProfile { cpuProfile.preparation += threadCPUTime() - start }
            guard
                dispatch(
                    .postProcessing, pipeline: hud, width: width, height: layout.height,
                    start: false,
                    bind: { enc in
                        enc.setBytes(&dimensions, length: MemoryLayout.size(ofValue: dimensions), index: 0)
                        enc.setBuffer(staging, offset: 0, index: 1)
                        if let counter = layout.counter {
                            enc.setBuffer(counter.value, offset: 0, index: 2)
                        } else {
                            var zero: UInt32 = 0
                            enc.setBytes(&zero, length: 4, index: 2)
                        }
                        enc.setTexture(cells, index: 0)
                    })
            else { return false }
        }

        return true
    }
}
