import AppKit
import CoreText
import Metal

private let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float ox, oy;      // top-left corner of the grid, pixels
        float cw, ch;      // cell size, pixels
        float gw, gh;      // grid size, cells
        float rw, rh;      // target size, pixels
        float4 gradientTop, gradientBottom, surfaceBacking;
    };

    struct VOut { float4 pos [[position]]; };

    vertex VOut ascii_vertex(uint vid [[vertex_id]]) {
        float2 p = float2(float((vid << 1) & 2), float(vid & 2));
        VOut o;
        o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
        return o;
    }

    fragment float4 ascii_fragment(VOut in [[stage_in]],
                                  constant Uniforms &u [[buffer(0)]],
                                  texture2d<float> cells [[texture(0)]],
                                  texture2d<float> atlas [[texture(1)]],
                                  texture2d<float> glow [[texture(2)]],
                                  texture2d<uint, access::read> coverage [[texture(3)]]) {
        constexpr sampler lin(filter::linear, address::clamp_to_edge);
        float2 frag = in.pos.xy;
        float2 uv = frag / float2(u.rw, u.rh);

        // deep water: a little lighter where the light comes in
        float3 col = mix(u.gradientTop.rgb, u.gradientBottom.rgb, smoothstep(0.0, 0.9, uv.y));
        float2 v = uv - float2(0.5, 0.42);
        col *= 1.0 - 0.55 * dot(v, v);

        float2 px = frag - float2(u.ox, u.oy);
        float2 cf = px / float2(u.cw, u.ch);
        float3 halo = glow.sample(lin, cf / float2(u.gw, u.gh)).rgb;
        int2 ci = int2(floor(cf));
        bool inGrid = all(ci >= int2(0)) && all(ci < int2(u.gw, u.gh));
        if (u.surfaceBacking.a > 0 && inGrid && coverage.read(uint2(ci)).r != 0) {
            col = mix(col, u.surfaceBacking.rgb, u.surfaceBacking.a);
        }
        col += halo * u.gradientTop.w;

        if (inGrid) {
            float4 c = cells.read(uint2(ci));
            int gi = int(c.a * 255.0 + 0.5);
            if (gi > 0) {
                int2 lp = int2(floor(px)) - ci * int2(int(u.cw), int(u.ch));
                float a = atlas.read(uint2(gi * int(u.cw) + lp.x, lp.y)).r;
                col = mix(col, c.rgb, a);
            }
        }
        return float4(col, 1.0);
    }
    """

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
        let lib = try device.makeLibrary(source: shaderSource, options: nil)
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

        // size the font so that one advance is exactly one cell
        let probe = NSFont.monospacedSystemFont(ofSize: 100, weight: .medium) as CTFont
        var zero: [UniChar] = [48]
        var pg: [CGGlyph] = [0]
        CTFontGetGlyphsForCharacters(probe, &zero, &pg, 1)
        var adv = CGSize.zero
        CTFontGetAdvancesForGlyphs(probe, .horizontal, &pg, &adv, 1)
        let ratio = adv.width > 1 ? adv.width / 100 : 0.6
        let size = CGFloat(cw) / ratio
        let font = NSFont.monospacedSystemFont(ofSize: size, weight: .medium) as CTFont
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
