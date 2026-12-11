import AppKit
import CoreText
import Metal

/// Grid-resolution RGBA8Unorm (SDR) or RGBA16Float (HDR) cells and glow. Cell alpha encodes the
/// atlas index as a byte, with zero for no glyph and the high bit selecting the
/// Classic atlas in scalar styles. Surface coverage travels separately.
struct ASCIIGridTextures {
    let cells, glow: MTLTexture
}

struct ASCIICompositeStyle {
    let top, bottom: V3
    var compactGlow = false
    let glowStrength: Float
    var surfaceBacking: SIMD4<Float> = .zero
    /// Treat cell and glow RGB as linear, decode the authored backdrop and backing
    /// from sRGB, then encode the composed result as sRGB for the unorm output.
    var linearLight = false
    /// For radiance-only background glyphs; requires an explicit surface coverage texture.
    var additiveUncoveredGlyphs = false
    /// HDR/EDR output capability. Preserves the authored composition domain and
    /// allows values above reference white. Set by the renderer
    /// as an output capability, never by a scene.
    var hdrOutput = false
    /// Trace payload intensity; zero also reproduces the SDR surface clamp.
    var hdrGain: Float = 1
    /// Raster highlight scaling before glyph blending; trace payloads are already scaled.
    var hdrRasterGain: Float = 1
}

private struct CompositeUniforms {
    // Six aligned float4 values shared with the fragment shader.
    let cell, dimensions, gradientTop, gradientBottom, surfaceBacking, hdrParams: SIMD4<Float>
}

private struct InspectionUniforms {
    // Four aligned float4 values, mirrored by InspectionUniforms in Metal.
    let grid: SIMD4<Float>
    let dimensions: SIMD4<Float>
    var options: SIMD4<Float>
    var depthMapping: SIMD4<Float> = .zero
}

final class ASCIIPresenter {
    private let device: MTLDevice
    private let library: MTLLibrary
    private var pipeline: MTLRenderPipelineState
    private(set) var atlas: MTLTexture?
    private var experimentalPipeline: MTLRenderPipelineState?
    private var experimentalAtlas: MTLTexture?
    private var glyphStyle = GlyphStyle.classic
    private var pixelFormat: MTLPixelFormat
    private var inspectionPipelines: [MTLPixelFormat: [String: Result<MTLRenderPipelineState, Error>]] = [:]

    init(device: MTLDevice, pixelFormat: MTLPixelFormat) throws {
        precondition(
            MemoryLayout<CompositeUniforms>.stride == 96
                && MemoryLayout<CompositeUniforms>.offset(of: \.dimensions) == 16
                && MemoryLayout<CompositeUniforms>.offset(of: \.gradientTop) == 32
                && MemoryLayout<CompositeUniforms>.offset(of: \.gradientBottom) == 48
                && MemoryLayout<CompositeUniforms>.offset(of: \.surfaceBacking) == 64
                && MemoryLayout<CompositeUniforms>.offset(of: \.hdrParams) == 80)
        self.device = device
        self.pixelFormat = pixelFormat
        let lib = try ShaderLibrary.load("ASCII", device: device)
        library = lib
        pipeline = try Self.makePipeline(
            device: device, library: lib, fragmentName: "ascii_fragment", pixelFormat: pixelFormat)
    }

    private static func makePipeline(
        device: MTLDevice, library: MTLLibrary, fragmentName: String, pixelFormat: MTLPixelFormat
    ) throws -> MTLRenderPipelineState {
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "ascii_vertex")
        d.fragmentFunction = library.makeFunction(name: fragmentName)
        d.colorAttachments[0].pixelFormat = pixelFormat
        return try device.makeRenderPipelineState(descriptor: d)
    }

    /// Rebuilds the composite pipelines for a new surface pixel format (used to
    /// switch the presentation surface between SDR and HDR/EDR at runtime).
    @discardableResult
    func selectSurfacePixelFormat(_ format: MTLPixelFormat) -> Bool {
        guard format != pixelFormat else { return true }
        do {
            let next = try Self.makePipeline(
                device: device, library: library, fragmentName: "ascii_fragment", pixelFormat: format)
            let scalar =
                glyphStyle != .classic
                ? try Self.makePipeline(
                    device: device, library: library, fragmentName: "scalar_fragment", pixelFormat: format) : nil
            pipeline = next
            experimentalPipeline = scalar
            pixelFormat = format
            return true
        } catch {
            NSLog("Asciine: HDR surface pipeline failed: \(error)")
            return false
        }
    }

    func resizeAtlas(cw: Int, ch: Int) {
        glyphStyle = .classic
        experimentalAtlas = nil
        experimentalPipeline = nil
        atlas = makeAtlas(cw: cw, ch: ch)
    }

    func selectGlyphStyle(_ style: GlyphStyle) -> Bool {
        guard style != glyphStyle else { return true }
        if style == .classic {
            glyphStyle = style
            experimentalAtlas = nil
            experimentalPipeline = nil
            return true
        }
        guard let atlas else { return false }
        let alternate = makeScalarAtlas(style, classic: atlas)
        guard let alternate else { return false }
        if glyphStyle == .classic {
            do {
                experimentalPipeline = try Self.makePipeline(
                    device: device, library: library, fragmentName: "scalar_fragment", pixelFormat: pixelFormat)
            } catch {
                return false
            }
        }
        glyphStyle = style
        experimentalAtlas = alternate
        return true
    }

    private func makeScalarAtlas(_ style: GlyphStyle, classic: MTLTexture) -> MTLTexture? {
        let width = classic.width, ch = classic.height, cw = width / 96
        var font = [UInt8](repeating: 0, count: width * ch)
        classic.getBytes(&font, bytesPerRow: width, from: MTLRegionMake2D(0, 0, width, ch), mipmapLevel: 0)
        let coverage = (0..<96).map { index in
            (0..<ch).reduce(0) { sum, y in
                let start = y * width + index * cw
                return font[start..<(start + cw)].reduce(sum) { $0 + Int($1) }
            }
        }
        let ramp = GlyphMasks.ramp(style, width: cw, height: ch)
        let candidates = ramp.map(GlyphMasks.ink)
        let peak = coverage.max() ?? 0
        var masks = font + font
        for (index, ink) in coverage.enumerated() {
            let mask = ramp[GlyphMasks.nearest(to: ink, sourceMax: peak, candidates: candidates)]
            for y in 0..<ch {
                let start = y * width + index * cw
                masks.replaceSubrange(start..<(start + cw), with: mask[(y * cw)..<((y + 1) * cw)])
            }
        }
        return upload(masks, width: width, height: ch * 2)
    }

    private func upload(_ mask: [UInt8], width: Int, height: Int) -> MTLTexture? {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: mask, bytesPerRow: width)
        return texture
    }

    private func makeAtlas(cw: Int, ch: Int) -> MTLTexture? {
        let n = 96
        let w = cw * n, h = ch
        guard
            let ctx = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.setShouldAntialias(true)
        ctx.setShouldSmoothFonts(false)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)

        let size = CellFont.size(forAdvance: CGFloat(cw))
        let font = CellFont.font(ofSize: size) as CTFont
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let baseline = ((CGFloat(ch) - (ascent + descent)) / 2 + descent).rounded()

        for i in 1..<95 {
            var uc: [UniChar] = [UniChar(32 + i)]
            var g: [CGGlyph] = [0]
            guard CTFontGetGlyphsForCharacters(font, &uc, &g, 1) else { continue }
            var at = [CGPoint(x: CGFloat(i * cw), y: baseline)]
            ctx.saveGState()
            ctx.clip(to: CGRect(x: i * cw, y: 0, width: cw, height: ch))
            CTFontDrawGlyphs(font, &g, &at, 1, ctx)
            ctx.restoreGState()
        }

        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: d), let data = ctx.data else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: ctx.bytesPerRow)
        return tex
    }

    /// Composites grid-sized inputs into a pixel-sized target. Origin, cell size,
    /// and target size are in pixels. Optional integer coverage marks surfaces
    /// with nonzero tags independently of glyph selection.
    func encode(
        _ grid: ASCIIGridTextures, style: ASCIICompositeStyle, coverage: MTLTexture?,
        origin: SIMD2<Float>, cellSize: SIMD2<Int>, targetSize: CGSize,
        command: MTLCommandBuffer, pass: MTLRenderPassDescriptor, timings: GPUStageTimings?
    ) -> Bool {
        guard let atlas else { return false }
        let activePipeline = experimentalPipeline ?? pipeline
        let presentationFlags =
            (style.linearLight ? 1 : 0) + (style.additiveUncoveredGlyphs ? 2 : 0)
            + (style.hdrOutput ? 4 : 0)
        var uniforms = CompositeUniforms(
            cell: SIMD4(origin.x, origin.y, Float(cellSize.x), Float(cellSize.y)),
            dimensions: SIMD4(
                Float(grid.cells.width), Float(grid.cells.height), Float(targetSize.width), Float(targetSize.height)),
            gradientTop: SIMD4(style.top, style.glowStrength),
            gradientBottom: SIMD4(style.bottom, Float(presentationFlags)),
            surfaceBacking: style.surfaceBacking,
            hdrParams: SIMD4(style.hdrGain, 0, style.hdrRasterGain, 0))
        let compositePass: MTLRenderPassDescriptor
        if let timings, timings.atStageBoundary, let profiledPass = pass.copy() as? MTLRenderPassDescriptor {
            timings.attachRenderSamples(to: profiledPass, stage: .composite)
            compositePass = profiledPass
        } else {
            compositePass = pass
        }
        guard let enc = command.makeRenderCommandEncoder(descriptor: compositePass) else { return false }
        enc.label = "Final compositing"
        enc.setRenderPipelineState(activePipeline)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<CompositeUniforms>.stride, index: 0)
        enc.setFragmentTexture(grid.cells, index: 0)
        enc.setFragmentTexture(glyphStyle.isScalar ? experimentalAtlas : atlas, index: 1)
        enc.setFragmentTexture(grid.glow, index: 2)
        enc.setFragmentTexture(coverage, index: 3)
        timings?.sampleRender(enc, stage: .composite, end: false)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        timings?.sampleRender(enc, stage: .composite, end: true)
        enc.endEncoding()
        return true
    }

    /// A false result leaves the target untouched so the same command can
    /// still encode ASCII after the producers have advanced their frame state.
    func encodeInspection(
        _ input: InspectionInput, request: InspectionRequest, linearLight: Bool, grid: GridMetrics,
        command: MTLCommandBuffer, pass: MTLRenderPassDescriptor
    ) -> Bool {
        let source = input.source
        guard pass.colorAttachments[0].texture?.pixelFormat == pixelFormat,
            source.width == grid.cols, source.height == grid.rows
        else { return false }
        let name = input.fragment
        let result: Result<MTLRenderPipelineState, Error>
        if let cached = inspectionPipelines[pixelFormat]?[name] {
            result = cached
        } else {
            result = Result {
                guard library.functionNames.contains(name) else { throw InspectionShaderUnavailable() }
                return try Self.makePipeline(
                    device: device, library: library, fragmentName: name, pixelFormat: pixelFormat)
            }
            inspectionPipelines[pixelFormat, default: [:]][name] = result
            if case .failure(let error) = result { NSLog("Asciine: Inspector pipeline failed: \(error)") }
        }
        guard case .success(let pipeline) = result else { return false }

        var uniforms = InspectionUniforms(
            grid: SIMD4(grid.originX, grid.originY, Float(grid.cellW), Float(grid.cellH)),
            dimensions: SIMD4(Float(grid.cols), Float(grid.rows), 0, 0),
            options: SIMD4(linearLight ? 1 : 0, exp2(request.exposureEV), request.depthLimit, 0))
        let tags: MTLTexture?
        switch input {
        case .rasterDepth(_, let coverage, let mapping):
            tags = coverage
            uniforms.depthMapping = mapping.shaderParameters
        case .traceGuide(_, let coverage, let normals):
            tags = coverage
            uniforms.options.w = normals ? 1 : 0
        case .packed, .coverage, .radiance:
            tags = nil
        }
        precondition(
            MemoryLayout<InspectionUniforms>.stride == 64
                && MemoryLayout<InspectionUniforms>.offset(of: \.grid) == 0
                && MemoryLayout<InspectionUniforms>.offset(of: \.dimensions) == 16
                && MemoryLayout<InspectionUniforms>.offset(of: \.options) == 32
                && MemoryLayout<InspectionUniforms>.offset(of: \.depthMapping) == 48)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.label = "Render Inspector"
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<InspectionUniforms>.stride, index: 0)
        encoder.setFragmentTexture(source, index: 0)
        if let tags { encoder.setFragmentTexture(tags, index: 1) }
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return true
    }
}

private struct InspectionShaderUnavailable: Error {}
