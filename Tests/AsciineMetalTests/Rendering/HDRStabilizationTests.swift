import AsciineRenderToolSupport
import Foundation
import Metal
import Testing

@testable import AsciineEngine

extension MetalTests {
    @Test func cpuHDRUploadPreservesRGBGlyphsGlowAndHUD() throws {
        let renderer = try #require(SceneRenderer(device: device, pixelFormat: .bgra8Unorm))
        renderer.layout(pixels: CGSize(width: 643, height: 403), scale: 1)
        renderer.selectBackend(.cpu)
        let scene = HDRCPUFixture(cols: renderer.cols, rows: renderer.rows)
        #expect(scene.output.hdrCells.isEmpty && scene.output.hdrGlow.isEmpty)
        #expect(renderer.selectHDRPresentation(HDRPresentation(enabled: true, gain: 1, headroom: 16)))
        let queue = try #require(device.makeCommandQueue())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float, width: 643, height: 403, mipmapped: false)
        descriptor.usage = .renderTarget
        let target = try #require(device.makeTexture(descriptor: descriptor))
        for style in [GlyphStyle.classic, .blocks] {
            _ = renderer.selectGlyphStyle(style)
            try complete(drawOffscreen(renderer, scene, into: target))
            let grid = try #require(renderer.gridTextures)
            let bytes = try readOffscreen([grid.cells, grid.glow, target], queue: queue)
            let cells = halfValues(bytes[0]), glow = halfValues(bytes[1]), composite = halfValues(bytes[2])
            for index in [0, 1, scene.cols - 1, scene.cols, scene.cols * scene.rows - 1] {
                let expected = scene.output.buf.color[index]
                for channel in 0..<3 {
                    #expect(abs(cells[index * 4 + channel] - expected[channel]) < 0.002)
                    #expect(abs(glow[index * 4 + channel] - Float(scene.output.hdrGlow[index * 4 + channel])) < 0.002)
                }
                let glyph = Int((cells[index * 4 + 3] * 255).rounded())
                let expectedGlyph = Int(scene.output.cells[index * 4 + 3])
                #expect(glyph == expectedGlyph)
            }
            let hud = (2 * scene.cols + 4) * 4
            #expect(abs(cells[hud] - Float(scene.output.cells[hud]) / 255) < 0.001)
            #expect(Int((cells[hud + 3] * 255).rounded()) == Int(scene.output.cells[hud + 3]))
            #expect(composite.enumerated().contains { $0.offset % 4 == 0 && $0.element > 1 })
        }
    }

    @Test func compositorSelectsOffsetCellsAndLiteralAtlasPixels() throws {
        let presenter = try ASCIIPresenter(device: device, pixelFormat: .rgba16Float)
        presenter.resizeAtlas(cw: 4, ch: 4)
        let atlas = try #require(presenter.atlas)
        // Atlas texels are read without filtering. Opposite ramps distinguish the
        // neighboring glyphs as well as the local pixel within each glyph.
        for (glyph, row) in [(1, [UInt8(0), 64, 128, 255]), (2, [UInt8(255), 128, 64, 0])] {
            atlas.replace(
                region: MTLRegionMake2D(glyph * 4, 0, 4, 4), mipmapLevel: 0,
                withBytes: Array(repeating: row, count: 4).flatMap { $0 }, bytesPerRow: 4)
        }
        func texture(_ width: Int, _ height: Int) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
            descriptor.usage = [.shaderRead, .renderTarget]
            return try #require(device.makeTexture(descriptor: descriptor))
        }
        let cells = try texture(2, 2), glow = try texture(2, 2), target = try texture(11, 7)
        let values: [Float16] = [
            2, 0.25, 0.5, Float16(1.0 / 255), 0, 1, 0, Float16(2.0 / 255),
            0, 0, 1, Float16(1.0 / 255), 1, 1, 0, Float16(2.0 / 255),
        ]
        values.withUnsafeBytes {
            cells.replace(
                region: MTLRegionMake2D(0, 0, 2, 2), mipmapLevel: 0,
                withBytes: $0.baseAddress!, bytesPerRow: 16)
        }
        let zeros = [UInt8](repeating: 0, count: 32)
        glow.replace(region: MTLRegionMake2D(0, 0, 2, 2), mipmapLevel: 0, withBytes: zeros, bytesPerRow: 16)
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        try #require(
            presenter.encode(
                ASCIIGridTextures(cells: cells, glow: glow),
                style: ASCIICompositeStyle(top: .zero, bottom: .zero, glowStrength: 0, hdrOutput: true), coverage: nil,
                origin: SIMD2(1, -1), cellSize: SIMD2(4, 4), targetSize: CGSize(width: 11, height: 7),
                command: command, pass: pass, timings: nil))
        command.commit()
        try complete(command)
        let pixels = halfValues(try readOffscreen([target], queue: queue)[0])
        // Pixel centers are (x+0.5,y+0.5). The grid spans x=[1,9),
        // y=[-1,7): its first row is clipped and its second starts at y=3.
        // Display-space blending over black is simply RGB * (atlas byte / 255).
        let red = V3(2, 0.25, 0.5)
        let samples: [(Int, Int, V3)] = [
            (0, 0, .zero), (1, 0, .zero), (2, 0, red * (64.0 / 255)),
            (3, 0, red * (128.0 / 255)), (4, 0, red), (5, 0, V3(0, 1, 0)),
            (6, 0, V3(0, 128.0 / 255, 0)), (8, 0, .zero), (9, 0, .zero),
            (4, 2, red), (4, 3, V3(0, 0, 1)), (5, 3, V3(1, 1, 0)), (4, 6, V3(0, 0, 1)),
        ]
        for (x, y, expected) in samples {
            for channel in 0..<3 {
                #expect(
                    abs(pixels[(y * 11 + x) * 4 + channel] - expected[channel]) < 0.002,
                    "compositor pixel (\(x),\(y)) channel \(channel)")
            }
            #expect(pixels[(y * 11 + x) * 4 + 3] == 1)
        }
    }

    @Test func hdrPackingHasIndependentGlowGlyphAndHUDValues() {
        let grid = CPUGrid(cols: 7, rows: 5)
        grid.buf.color[17] = V3(30, 7.5, 1.875)
        grid.buf.glyph[17] = 193  // Explicit Classic 'A': 65 | 128.
        _ = grid.pack(compactGlow: true, measure: false, profile: nil, preserveExplicitGlyphs: true, hdr: true)
        // A single full-ink source at (3,2). A five-column by three-row
        // normalized box spreads it over exactly 15 cells, away from the edges.
        // Expected values come from the source energy / 15, not producer arrays.
        for row in 0..<5 {
            for col in 0..<7 {
                let index = (row * 7 + col) * 4
                let expected: [Float16] =
                    (1...3).contains(row) && (1...5).contains(col)
                    ? [2, 0.5, 0.125, 1] : [0, 0, 0, 1]
                #expect(Array(grid.hdrGlow[index..<(index + 4)]) == expected)
            }
        }
        #expect(Array(grid.hdrCells[68..<71]) == [30, 7.5, 1.875])
        #expect(abs(Float(grid.hdrCells[71]) - 161.0 / 255) < 0.0005)
        grid.drawHUD("A", row: 0, styled: true)
        // HUD tint is byte-quantized display RGB; alpha is an atlas byte,
        // including the explicit-Classic bit, normalized rather than opacity.
        let expectedHUD: [Float] = [127.0 / 255, 140.0 / 255, 160.0 / 255, 161.0 / 255]
        for channel in 0..<4 {
            #expect(abs(Float(grid.hdrCells[16 + channel]) - expectedHUD[channel]) < 0.0005)
        }
    }

    @Test func rasterGainScalesOnlyExtendedValuesBeforeGlyphBlending() throws {
        let presenter = try ASCIIPresenter(device: device, pixelFormat: .rgba16Float)
        presenter.resizeAtlas(cw: 4, ch: 8)
        let atlas = try #require(presenter.atlas)
        let mask = [UInt8](repeating: 128, count: 32)
        atlas.replace(region: MTLRegionMake2D(32 * 4, 0, 4, 8), mipmapLevel: 0, withBytes: mask, bytesPerRow: 4)
        func texture(_ w: Int, _ h: Int) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
            d.usage = [.shaderRead, .renderTarget]
            return try #require(device.makeTexture(descriptor: d))
        }
        let cells = try texture(1, 1), glow = try texture(1, 1), target = try texture(4, 8)
        let values: [Float16] = [2, 0.25, 0.5, Float16(32.0 / 255)]
        values.withUnsafeBytes {
            cells.replace(
                region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8)
        }
        let queue = try #require(device.makeCommandQueue())
        var outputs: [[Float]] = []
        for gain: Float in [0, 0.5, 1, 2] {
            let command = try #require(queue.makeCommandBuffer())
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            let style = ASCIICompositeStyle(
                top: .zero, bottom: .zero, glowStrength: 0,
                hdrOutput: true, hdrGain: gain, hdrRasterGain: gain)
            #expect(
                presenter.encode(
                    ASCIIGridTextures(cells: cells, glow: glow), style: style, coverage: nil,
                    origin: .zero, cellSize: SIMD2(4, 8), targetSize: CGSize(width: 4, height: 8),
                    command: command, pass: pass, timings: nil))
            command.commit()
            try complete(command)
            outputs.append(halfValues(try readOffscreen([target], queue: queue)[0]))
            let rgb = try #require(outputs.last)
            let alpha: Float = 128.0 / 255
            #expect(abs(rgb[0] - (1 + gain) * alpha) < 0.002)
            #expect(abs(rgb[1] - 0.25 * alpha) < 0.001)
            #expect(abs(rgb[2] - 0.5 * alpha) < 0.001)
        }
        #expect(outputs[3][0] > 1)
    }

    @Test func uncoveredScatteringUsesSDRGlyphsAndUnclampedGlowSeeds() throws {
        let library = try ShaderLibrary.load("PathTrace", device: device)
        let constants = MTLFunctionConstantValues()
        var off = false, on = true
        for index in [1, 2, 3, 4, 6, 7, 8, 9, 11, 12, 13, 14, 15, 16, 17, 19] {
            constants.setConstantValue(&off, type: .bool, index: index)
        }
        for index in [18, gridHDRCellsFunctionConstant] {
            constants.setConstantValue(&on, type: .bool, index: index)
        }
        var mode: UInt32 = 4, deforming = UInt32.max
        constants.setConstantValue(&mode, type: .uint, index: 0)
        constants.setConstantValue(&deforming, type: .uint, index: 10)
        let pipeline = try device.makeComputePipelineState(
            function: library.makeFunction(name: "path_resolve_v3", constantValues: constants))
        func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: 4, height: 1, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            return try #require(device.makeTexture(descriptor: d))
        }
        let cells = try texture(.rgba16Float), glow = try texture(.rgba32Float)
        let volume = try texture(.rgba32Float), tags = try texture(.r32Uint)
        let slots = try texture(.r32Uint), raw = try texture(.rgba32Float)
        let intensities: [Float] = [0.76, 0.78, 2, 0]
        let radiance: [Float] = intensities.flatMap { [$0, $0, $0, 0] }
        radiance.withUnsafeBytes {
            volume.replace(
                region: MTLRegionMake2D(0, 0, 4, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 64)
        }
        let zeroTags = [UInt32](repeating: 0, count: 4)
        zeroTags.withUnsafeBytes {
            tags.replace(
                region: MTLRegionMake2D(0, 0, 4, 1), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 16)
        }
        let queue = try #require(device.makeCommandQueue())
        let dummy = try #require(device.makeBuffer(length: 256, options: .storageModeShared))
        let inputs = try readOffscreen([tags, volume], queue: queue)
        #expect(inputs[0].allSatisfy { $0 == 0 })
        #expect(inputs[1].withUnsafeBytes { $0.loadUnaligned(as: Float.self) } == 0.76)
        for gain: Float in [0, 1, 4] {
            let command = try #require(queue.makeCommandBuffer())
            let encoder = try #require(command.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            for (index, texture) in [(0, cells), (1, glow), (3, tags), (7, slots), (8, raw), (10, volume)] {
                encoder.setTexture(texture, index: index)
            }
            encoder.setBuffer(dummy, offset: 0, index: 2)
            var camera = CameraRay(Camera())
            var lighting = TraceFrameUniforms(
                TraceLighting(direction: V3(0, 1, 0)), lightCount: 0, lightBins: 0, bloomThreshold: 0)
            var sky = SkyField.disabled
            var presentation = TraceResolveUniforms(
                linearLight: 0, exposure: 1, outputTransform: 2, sdrTransform: 0, hdrGain: gain,
                hdrKnee: hdrExtensionKnee)
            encoder.setBytes(&camera, length: MemoryLayout<CameraRay>.stride, index: 3)
            encoder.setBytes(&lighting, length: MemoryLayout<TraceFrameUniforms>.stride, index: 6)
            encoder.setBytes(&sky, length: MemoryLayout<SkyField>.stride, index: 8)
            encoder.setBytes(&presentation, length: MemoryLayout<TraceResolveUniforms>.stride, index: 9)
            encoder.dispatchThreads(
                MTLSize(width: 4, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 4, height: 1, depth: 1))
            encoder.endEncoding()
            command.commit()
            try complete(command)
            let bytes = try readOffscreen([cells, glow], queue: queue)
            let colors = halfValues(bytes[0])
            print("SCATTER gain=\(gain) cells=\(colors)")
            let ramp = Array(".:-=+*#%@".utf8)
            for i in 0..<3 {
                let expected = Float(min(intensities[i], 1)) + gain * max(0, intensities[i] - hdrExtensionKnee)
                #expect(abs(colors[i * 4] - expected) < 0.004)
                let glyph = ramp[Int(sqrt(min(intensities[i], 1)) * 8)] - 32
                #expect(Int((colors[i * 4 + 3] * 255).rounded()) == Int(glyph))
                let seed = bytes[1].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i * 16, as: Float.self) }
                #expect(abs(seed - intensities[i]) < 0.0001)
            }
        }
    }

    @Test func hdrSceneBackendAndGlyphTransitionsPreserveSDR() throws {
        let renderer = try #require(SceneRenderer(device: device, pixelFormat: .bgra8Unorm))
        renderer.layout(pixels: CGSize(width: 323, height: 195), scale: 1)
        renderer.hud.showStatus = false
        let scenes: [RenderScene] = [
            ReefScene(
                cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7, clock: .fixed(12)),
            SpheresIndependentScene(cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect),
            OceanDriveScene(
                cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7, clock: .fixed(0)),
        ]
        let queue = try #require(device.makeCommandQueue())
        func render(_ scene: RenderScene, _ hdr: HDRPresentation) throws -> [UInt8] {
            #expect(renderer.selectHDRPresentation(hdr))
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: hdr.surfacePixelFormat, width: 323, height: 195, mipmapped: false)
            d.usage = .renderTarget
            let target = try #require(device.makeTexture(descriptor: d))
            try complete(drawOffscreen(renderer, scene, into: target))
            try #require(
                renderer.technique == renderer.selection.requested.technique,
                "HDR matrix must execute the requested technique: \(renderer.selection)")
            if renderer.selection.requested.technique == .pathTracing {
                try #require(renderer.pathTracer != nil, "HDR matrix must submit a real path tracer")
                #expect(renderer.traceSetupFailure == nil)
            }
            return try readOffscreen([target], queue: queue)[0]
        }
        for scene in scenes {
            for configuration in [
                RenderConfiguration(backend: .cpu), RenderConfiguration(backend: .gpu),
                RenderConfiguration(technique: .pathTracing, backend: .gpu),
            ] {
                renderer.selectConfiguration(configuration, sceneSupportsPathTracing: scene.pathTracing != nil)
                try #require(
                    renderer.selection.effective == configuration,
                    "Required HDR integration configuration unavailable: \(renderer.selection)")
                for style in GlyphStyle.allCases {
                    #expect(renderer.selectGlyphStyle(style) == nil)
                    renderer.discardScene()
                    let before = try render(scene, .off)
                    let zero = halfValues(try render(scene, HDRPresentation(enabled: true, gain: 0, headroom: 16)))
                    let positive = halfValues(try render(scene, HDRPresentation(enabled: true, gain: 1, headroom: 16)))
                    // Force a fresh tracer for a deterministic SDR comparison.
                    _ = try render(scene, .off)
                    renderer.discardScene()
                    let after = try render(scene, .off)
                    #expect(before == after)
                    var delta: Float = 0, maximum: Float = 0, overTolerance = 0, peak: Float = 0
                    for pixel in 0..<(323 * 195) {
                        for channel in 0..<3 {
                            let difference = abs(
                                zero[pixel * 4 + channel] - Float(before[pixel * 4 + 2 - channel]) / 255)
                            delta += difference
                            maximum = max(maximum, difference)
                            if difference > 1.0 / 255 { overTolerance += 1 }
                            peak = max(peak, positive[pixel * 4 + channel])
                        }
                    }
                    let mean = delta / Float(323 * 195 * 3)
                    print(
                        "HDR MATRIX \(type(of: scene)) \(configuration) \(style) zeroMean=\(mean) zeroMax=\(maximum) over1code=\(overTolerance) positivePeak=\(peak)"
                    )
                    #expect(mean < 1.0 / 255)
                    #expect(positive.allSatisfy { $0.isFinite })
                }
            }
        }
    }

    @Test func presenterRejectsUnsupportedFormatAndCanRetry() throws {
        let presenter = try ASCIIPresenter(device: device, pixelFormat: .bgra8Unorm)
        presenter.resizeAtlas(cw: 4, ch: 8)
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        d.usage = .shaderRead
        let cells = try #require(device.makeTexture(descriptor: d))
        cells.replace(
            region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8](repeating: 0, count: 4),
            bytesPerRow: 4)
        let queue = try #require(device.makeCommandQueue())
        for style in [GlyphStyle.classic, .blocks] {
            #expect(presenter.selectGlyphStyle(style))
            for format in [MTLPixelFormat.rgba16Float, .bgra8Unorm] {
                #expect(presenter.selectSurfacePixelFormat(format))
                #expect(!presenter.selectSurfacePixelFormat(.rgba32Uint))
                #expect(!presenter.selectSurfacePixelFormat(.rgba32Uint))
                let targetDescriptor = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: format, width: 4, height: 8, mipmapped: false)
                targetDescriptor.usage = .renderTarget
                let target = try #require(device.makeTexture(descriptor: targetDescriptor))
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = target
                pass.colorAttachments[0].loadAction = .clear
                pass.colorAttachments[0].storeAction = .store
                let command = try #require(queue.makeCommandBuffer())
                #expect(
                    presenter.encode(
                        ASCIIGridTextures(cells: cells, glow: cells),
                        style: ASCIICompositeStyle(top: .zero, bottom: .zero, glowStrength: 0), coverage: nil,
                        origin: .zero, cellSize: SIMD2(4, 8), targetSize: CGSize(width: 4, height: 8),
                        command: command, pass: pass, timings: nil))
                command.commit()
                try complete(command)
            }
        }
    }
}

private func halfValues(_ bytes: [UInt8]) -> [Float] {
    bytes.withUnsafeBytes { raw in
        (0..<(bytes.count / 2)).map { Float(raw.loadUnaligned(fromByteOffset: $0 * 2, as: Float16.self)) }
    }
}

private final class HDRCPUFixture: RenderScene, CPURasterScene, CPURasterAdapter {
    let cols: Int
    let rows: Int
    let output: CPUGrid
    let cam = Camera()
    let time: Float = 0
    let style = ASCIICompositeStyle(top: .zero, bottom: .zero, glowStrength: 0)
    let debugDescription = "HDR upload fixture"
    var cpuBackend: CPURasterScene? { self }
    var gpuBackend: MetalRasterScene? { nil }
    var hudCounter: HUDCounter<UInt32>? { ("HDR", 17) }

    init(cols: Int, rows: Int) {
        self.cols = cols
        self.rows = rows
        output = CPUGrid(cols: cols, rows: rows)
    }

    func makeCPU() -> CPURasterAdapter { self }
    func render(measure _: Bool, profile _: CPUFrameProfile?) -> (geometry: Double, resolve: Double) {
        for i in 0..<(cols * rows) {
            output.buf.color[i] = V3(2 + Float(i % 3) / 4, 0.25, Float(i % 7) / 8)
            output.buf.glyph[i] = UInt8(65 + i % 26) | explicitGlyphBit
        }
        return (0, 0)
    }
}
