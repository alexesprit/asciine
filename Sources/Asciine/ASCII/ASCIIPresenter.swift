import AppKit
import CoreText
import Metal

/// RGBA8Unorm outputs from either backend. Cell alpha holds the glyph atlas index.
struct ASCIIGridTextures {
    let cells, glow: MTLTexture
}

struct ASCIICompositeStyle {
    let top, bottom: V3
    var compactGlow = false
    let glowStrength: Float
    var surfaceBacking: SIMD4<Float> = .zero
}

private struct CompositeUniforms {
    // Five aligned float4 values shared with the fragment shader.
    let cell, dimensions, gradientTop, gradientBottom, surfaceBacking: SIMD4<Float>
}

final class ASCIIPresenter {
    private let device: MTLDevice
    private let pipeline: MTLRenderPipelineState
    private(set) var atlas: MTLTexture?

    init(device: MTLDevice, pixelFormat: MTLPixelFormat) throws {
        precondition(
            MemoryLayout<CompositeUniforms>.stride == 80
                && MemoryLayout<CompositeUniforms>.offset(of: \.dimensions) == 16
                && MemoryLayout<CompositeUniforms>.offset(of: \.gradientTop) == 32
                && MemoryLayout<CompositeUniforms>.offset(of: \.gradientBottom) == 48
                && MemoryLayout<CompositeUniforms>.offset(of: \.surfaceBacking) == 64)
        self.device = device
        let lib = try ShaderLibrary.load("ASCII", device: device)
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = lib.makeFunction(name: "ascii_vertex")
        d.fragmentFunction = lib.makeFunction(name: "ascii_fragment")
        d.colorAttachments[0].pixelFormat = pixelFormat
        pipeline = try device.makeRenderPipelineState(descriptor: d)
    }

    func resizeAtlas(cw: Int, ch: Int) {
        atlas = makeAtlas(cw: cw, ch: ch)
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

    func encode(
        _ grid: ASCIIGridTextures, style: ASCIICompositeStyle, coverage: MTLTexture?,
        origin: SIMD2<Float>, cellSize: SIMD2<Int>, targetSize: CGSize,
        command: MTLCommandBuffer, pass: MTLRenderPassDescriptor, timings: GPUStageTimings?
    ) -> Bool {
        guard let atlas else { return false }
        var uniforms = CompositeUniforms(
            cell: SIMD4(origin.x, origin.y, Float(cellSize.x), Float(cellSize.y)),
            dimensions: SIMD4(
                Float(grid.cells.width), Float(grid.cells.height), Float(targetSize.width), Float(targetSize.height)),
            gradientTop: SIMD4(style.top, style.glowStrength), gradientBottom: SIMD4(style.bottom, 0),
            surfaceBacking: style.surfaceBacking)
        let compositePass: MTLRenderPassDescriptor
        if let timings, timings.atStageBoundary, let profiledPass = pass.copy() as? MTLRenderPassDescriptor {
            timings.attachRenderSamples(to: profiledPass, stage: .composite)
            compositePass = profiledPass
        } else {
            compositePass = pass
        }
        guard let enc = command.makeRenderCommandEncoder(descriptor: compositePass) else { return false }
        enc.label = "Final compositing"
        enc.setRenderPipelineState(pipeline)
        enc.setFragmentBytes(&uniforms, length: MemoryLayout<CompositeUniforms>.stride, index: 0)
        enc.setFragmentTexture(grid.cells, index: 0)
        enc.setFragmentTexture(atlas, index: 1)
        enc.setFragmentTexture(grid.glow, index: 2)
        enc.setFragmentTexture(coverage, index: 3)
        timings?.sampleRender(enc, stage: .composite, end: false)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        timings?.sampleRender(enc, stage: .composite, end: true)
        enc.endEncoding()
        return true
    }
}
