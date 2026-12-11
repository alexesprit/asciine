import AsciineRenderToolSupport
import Foundation
import Metal
import Testing

@testable import AsciineEngine

@MainActor
@Suite(
    .serialized,
    .enabled(
        if: ProcessInfo.processInfo.environment["ASCIINE_RUN_METAL"] == "1", "Run make test-metal to enable this suite")
)
struct MetalTests {
    let device: MTLDevice

    init() throws {
        device = try #require(MTLCreateSystemDefaultDevice(), "A real Metal device is required")
    }

    @Test func namedProductionLibrariesExportTheRequiredPipelines() throws {
        print("Metal device: \(device.name), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        let ascii = try ShaderLibrary.load("ASCII", device: device)
        #expect(ascii.makeFunction(name: "ascii_vertex")?.functionType == .vertex)
        #expect(ascii.makeFunction(name: "ascii_fragment")?.functionType == .fragment)
        _ = try ASCIIPresenter(device: device, pixelFormat: .bgra8Unorm)
        let scenes = [
            ("Spheres", ["sphere"], ["sphere_resolve"]),
            (
                "Reef", ["reef_surface", "reef_detail"],
                ["reef_resolve", "reef_pose", "reef_geometry"]
            ),
            ("OceanDrive", ["oceanDrive_v2"], ["oceanDrive_resolve"]),
        ]
        for (scene, raster, compute) in scenes {
            for variant in [scene, scene + "-legacy"] {
                let library = try ShaderLibrary.load(variant, device: device)
                for name in raster {
                    _ = try gridPipeline(name, device: device, library: library)
                }
                for name in ["grid_hud", "grid_blur"] + compute {
                    _ = try library.computePipeline(name)
                }
            }
        }
        let trace = try ShaderLibrary.load("PathTrace", device: device)
        #expect(!trace.functionNames.contains("grid_hud"))
        _ = try trace.computePipeline("grid_blur")
        #expect(MemoryLayout<IndexedTriangleMesh.Vertex>.stride == 32)
        #expect(MemoryLayout<IndexedTriangleMesh.Vertex>.alignment == 16)
        #expect(MemoryLayout<IndexedTriangleMesh.Vertex>.offset(of: \.normal) == 16)
        #expect(MemoryLayout<VehiclePose>.stride == 64)
        #expect(MemoryLayout<VehiclePose>.alignment == 16)
        #expect(MemoryLayout<VehiclePose>.offset(of: \.rotation) == 16)
    }

    @Test func linearLightCompositesGlyphCoverageBeforeEncodingSRGB() throws {
        let width = 4, height = 8
        let presenter = try ASCIIPresenter(device: device, pixelFormat: .bgra8Unorm)
        presenter.resizeAtlas(cw: width, ch: height)
        let atlas = try #require(presenter.atlas)
        let glyph = 32  // '@' in the atlas.
        let row: [UInt8] = [0, 128, 255, 64]
        let mask = Array(repeating: row, count: height).flatMap { $0 }
        atlas.replace(
            region: MTLRegionMake2D(glyph * width, 0, width, height), mipmapLevel: 0, withBytes: mask,
            bytesPerRow: width)

        func texture(_ format: MTLPixelFormat, width: Int, height: Int, usage: MTLTextureUsage) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            descriptor.usage = usage
            return try #require(device.makeTexture(descriptor: descriptor))
        }
        let cells = try texture(.rgba8Unorm, width: 1, height: 1, usage: .shaderRead)
        let glow = try texture(.rgba8Unorm, width: 1, height: 1, usage: .shaderRead)
        let target = try texture(.bgra8Unorm, width: width, height: height, usage: .renderTarget)
        let coverage = try texture(.r32Uint, width: 1, height: 1, usage: .shaderRead)
        let queue = try #require(device.makeCommandQueue())
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store

        func draw(_ style: ASCIICompositeStyle, glyphIndex: UInt8, halo: UInt8, tag: UInt32? = nil) throws -> [UInt8] {
            let region = MTLRegionMake2D(0, 0, 1, 1)
            cells.replace(region: region, mipmapLevel: 0, withBytes: [64, 64, 64, glyphIndex], bytesPerRow: 4)
            glow.replace(region: region, mipmapLevel: 0, withBytes: [halo, halo, halo, 0], bytesPerRow: 4)
            if var tag {
                coverage.replace(region: region, mipmapLevel: 0, withBytes: &tag, bytesPerRow: 4)
            }
            let command = try #require(queue.makeCommandBuffer())
            try #require(
                presenter.encode(
                    ASCIIGridTextures(cells: cells, glow: glow), style: style, coverage: tag == nil ? nil : coverage,
                    origin: .zero, cellSize: SIMD2(width, height), targetSize: CGSize(width: width, height: height),
                    command: command, pass: pass, timings: nil))
            command.commit()
            try complete(command)
            return try #require(readOffscreen([target], queue: queue).first)
        }

        var style = ASCIICompositeStyle(top: .zero, bottom: .zero, glowStrength: 0.5, linearLight: true)
        let classic = try draw(style, glyphIndex: UInt8(glyph), halo: 8)
        for (x, alpha) in row.enumerated() {
            let weight = Double(alpha) / 255
            let linear = ((1 - weight) * 4 + weight * 64) / 255
            let expected = Int(((1.055 * pow(linear, 1 / 2.4) - 0.055) * 255).rounded())
            #expect(abs(Int(classic[x * 4]) - expected) <= 1)
        }
        #expect(presenter.selectGlyphStyle(.dots))
        let explicit = try draw(style, glyphIndex: UInt8(glyph) | 128, halo: 8)
        #expect(explicit == classic)

        style = ASCIICompositeStyle(top: V3(0.13, 0.20, 0.27), bottom: V3(0.01, 0.04, 0.08), glowStrength: 0)
        let background = try draw(style, glyphIndex: 0, halo: 0)
        style.linearLight = true
        let roundTrip = try draw(style, glyphIndex: 0, halo: 0)
        #expect(zip(background, roundTrip).allSatisfy { abs(Int($0) - Int($1)) <= 1 })

        style = ASCIICompositeStyle(
            top: V3(repeating: 0.4), bottom: V3(repeating: 0.4), glowStrength: 0.5, linearLight: true)
        let mixed = try draw(style, glyphIndex: UInt8(glyph) | 128, halo: 8, tag: 0)
        style.additiveUncoveredGlyphs = true
        #expect(try draw(style, glyphIndex: UInt8(glyph) | 128, halo: 8, tag: 1) == mixed)
        #expect(try draw(style, glyphIndex: UInt8(glyph) | 128, halo: 8) == mixed)
        let added = try draw(style, glyphIndex: UInt8(glyph) | 128, halo: 8, tag: 0)
        for (x, alpha) in row.enumerated() {
            let vx = (Double(x) + 0.5) / Double(width) - 0.5
            let vy = 0.5 / Double(height) - 0.42
            let backgroundSRGB = 0.4 * (1 - 0.55 * (vx * vx + vy * vy))
            let backgroundLinear = pow((backgroundSRGB + 0.055) / 1.055, 2.4)
            let weight = Double(alpha) / 255
            let linear = backgroundLinear + (64.0 / 255) * weight + (4.0 / 255) * (1 - weight)
            let expected = Int(((1.055 * pow(linear, 1 / 2.4) - 0.055) * 255).rounded())
            #expect(abs(Int(added[x * 4]) - expected) <= 1)
        }
        #expect(presenter.selectGlyphStyle(.classic))
        #expect(try draw(style, glyphIndex: UInt8(glyph), halo: 8, tag: 0) == added)

    }

    @Test func hdrCompositeExtendsHighlightsAboveReferenceWhite() throws {
        let width = 2, height = 4
        let presenter = try ASCIIPresenter(device: device, pixelFormat: .bgra8Unorm)
        presenter.resizeAtlas(cw: width, ch: height)
        let atlas = try #require(presenter.atlas)
        let glyph = 32  // '@'
        let row: [UInt8] = [0, 255, 128, 64]
        let mask = Array(repeating: row, count: height).flatMap { $0 }
        atlas.replace(
            region: MTLRegionMake2D(glyph * width, 0, width, height), mipmapLevel: 0, withBytes: mask,
            bytesPerRow: width)

        func texture(_ format: MTLPixelFormat, usage: MTLTextureUsage, w: Int = 1, h: Int = 1) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: w, height: h, mipmapped: false)
            descriptor.usage = usage
            return try #require(device.makeTexture(descriptor: descriptor))
        }
        let queue = try #require(device.makeCommandQueue())
        // A highlight cell carrying extended linear radiance (R > 1) in half-float.
        let highlight: [Float16] = [2.0, 0.5, 0.25, Float16(Float(glyph) / 255.0)]
        let cells = try texture(.rgba16Float, usage: .shaderRead)
        let glow = try texture(.rgba16Float, usage: .shaderRead)

        func draw(to target: MTLTexture, style: ASCIICompositeStyle) throws -> [UInt8] {
            let region = MTLRegionMake2D(0, 0, 1, 1)
            highlight.withUnsafeBytes {
                cells.replace(region: region, mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: 8)
            }
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = target
            pass.colorAttachments[0].loadAction = .clear
            pass.colorAttachments[0].storeAction = .store
            let command = try #require(queue.makeCommandBuffer())
            try #require(
                presenter.encode(
                    ASCIIGridTextures(cells: cells, glow: glow), style: style, coverage: nil,
                    origin: .zero, cellSize: SIMD2(width, height), targetSize: CGSize(width: width, height: height),
                    command: command, pass: pass, timings: nil))
            command.commit()
            try complete(command)
            return try #require(readOffscreen([target], queue: queue).first)
        }

        // The glyph is fully inked at x = 1, sampled at the mask's 255 column.
        let pixelX = 1, pixelY = height / 2

        // SDR surface clamps the highlight to reference white (encodes to 255).
        let sdrTarget = try texture(.bgra8Unorm, usage: .renderTarget, w: width, h: height)
        presenter.selectSurfacePixelFormat(.bgra8Unorm)
        let sdrStyle = ASCIICompositeStyle(top: .zero, bottom: .zero, glowStrength: 0, linearLight: true)
        let sdr = try draw(to: sdrTarget, style: sdrStyle)
        let sdrRow = width * 4
        let sdrR = pixelY * sdrRow + pixelX * 4 + 2  // BGRA: R at offset 2.
        #expect(Int(sdr[sdrR]) >= 254)

        // The half-float surface carries the highlight above 1.0.
        let hdrTarget = try texture(.rgba16Float, usage: .renderTarget, w: width, h: height)
        presenter.selectSurfacePixelFormat(.rgba16Float)
        let hdrStyle = ASCIICompositeStyle(
            top: .zero, bottom: .zero, glowStrength: 0, linearLight: true,
            hdrOutput: true, hdrGain: 1)
        let bytes = try draw(to: hdrTarget, style: hdrStyle)
        var floats = [Float16](repeating: 0, count: bytes.count / 2)
        bytes.withUnsafeBytes { raw in
            for i in floats.indices { floats[i] = raw.loadUnaligned(fromByteOffset: i * 2, as: Float16.self) }
        }
        let hdrRowFloats = width * 4
        let base = pixelY * hdrRowFloats + pixelX * 4  // R is channel 0 in RGBA16F.
        let r16 = floats[base]
        #expect(Double(r16) > 1.0)
        // The dim channel is unchanged by HDR mapping: sRGB-encoded 0.5 linear ≈ 0.735.
        let g16 = floats[base + 1]
        #expect(abs(Double(g16) - 0.735) < 0.05)
    }

    @Test func hdrPresentationTogglesGridAndSurfaceFormatsAndPreservesSDR() throws {
        let width = 320, height = 192
        let renderer = try #require(SceneRenderer(device: device, pixelFormat: .bgra8Unorm))
        renderer.layout(pixels: CGSize(width: width, height: height), scale: 1)
        let scene = SpheresIndependentScene(cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect)
        renderer.selectBackend(.gpu)

        func image() throws -> [UInt8] {
            let target = try #require(
                device.makeTexture(
                    descriptor: {
                        let d = MTLTextureDescriptor.texture2DDescriptor(
                            pixelFormat: renderer.presentationHDR.surfacePixelFormat, width: width, height: height,
                            mipmapped: false)
                        d.usage = .renderTarget
                        return d
                    }()))
            try complete(drawOffscreen(renderer, scene, into: target))
            let queue = try #require(device.makeCommandQueue())
            return try #require(readOffscreen([target], queue: queue).first)
        }

        let sdrImage = try image()
        #expect(renderer.gridTextures?.cells.pixelFormat == .rgba8Unorm)

        // Enable HDR directly for the offscreen test and verify the half-float grid.
        renderer.selectHDRPresentation(HDRPresentation(enabled: true, gain: 1))
        _ = try image()
        #expect(renderer.gridTextures?.cells.pixelFormat == .rgba16Float)

        // Back to SDR restores the 8-bit grid and re-renders byte-identically.
        renderer.selectHDRPresentation(.off)
        #expect(try image() == sdrImage)
        #expect(renderer.gridTextures?.cells.pixelFormat == .rgba8Unorm)
    }

    @Test func hdrBrighteningDiagnostic() throws {
        let width = 643, height = 403
        let renderer = try #require(SceneRenderer(device: device, pixelFormat: .bgra8Unorm))
        renderer.layout(pixels: CGSize(width: width, height: height), scale: 1)
        renderer.selectBackend(.gpu)
        renderer.hud.showStatus = false
        let queue = try #require(device.makeCommandQueue())
        func makeTarget(_ format: MTLPixelFormat) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            d.usage = .renderTarget
            return try #require(device.makeTexture(descriptor: d))
        }
        func linear(_ v: Float) -> Float { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func lumaLinear(_ r: Float, _ g: Float, _ b: Float) -> Float {
            0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }

        // Deterministic night Ocean Drive, fixed seed/clock, wet + traffic.
        func street() throws -> OceanDriveScene {
            let s = try OceanDriveScene(
                cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect,
                seed: 7, clock: .fixed(0))
            s.rainMode = .on
            s.advance(240)
            return s
        }

        // Per-pixel display-space RGB codes (extended in HDR modes).
        func renderRGB(_ mode: HDRPresentation, _ scene: RenderScene) throws -> [Float] {
            renderer.selectHDRPresentation(mode)
            let target = try makeTarget(mode.enabled ? .rgba16Float : .bgra8Unorm)
            try complete(drawOffscreen(renderer, scene, into: target))
            let bytes = try readOffscreen([target], queue: queue)[0]
            let n = width * height
            var rgb = [Float](repeating: 0, count: n * 3)
            if mode.enabled {
                bytes.withUnsafeBytes { raw in
                    var f = [Float16](repeating: 0, count: bytes.count / 2)
                    for i in f.indices { f[i] = raw.loadUnaligned(fromByteOffset: i * 2, as: Float16.self) }
                    for p in 0..<n {
                        rgb[p * 3] = Float(f[p * 4])
                        rgb[p * 3 + 1] = Float(f[p * 4 + 1])
                        rgb[p * 3 + 2] = Float(f[p * 4 + 2])
                    }
                }
            } else {
                for p in 0..<n {
                    rgb[p * 3] = Float(bytes[p * 4 + 2]) / 255.0  // R
                    rgb[p * 3 + 1] = Float(bytes[p * 4 + 1]) / 255.0  // G
                    rgb[p * 3 + 2] = Float(bytes[p * 4]) / 255.0  // B
                }
            }
            return rgb
        }

        // Phase 1: GPU raster — per-material (tag) mean decoded-linear luma in each mode.
        let scene = try street()
        let sdrRGB = try renderRGB(.off, scene)
        let hdr0RGB = try renderRGB(HDRPresentation(enabled: true, gain: 0), scene)
        let hdr1RGB = try renderRGB(HDRPresentation(enabled: true, gain: 1), scene)
        let tags = words(try readOffscreen([renderer.rasterTextures!.tags], queue: queue)[0])
        // Mirror ASCII.metal: fragment positions are output-pixel centers;
        // tags are cell-resolution and exclude pixels outside the grid.
        let pixelTags: [UInt32?] = (0..<width * height).map { pixel in
            let x = Int(floor((Float(pixel % width) + 0.5 - renderer.originX) / Float(renderer.cellW)))
            let y = Int(floor((Float(pixel / width) + 0.5 - renderer.originY) / Float(renderer.cellH)))
            guard x >= 0, y >= 0, x < renderer.cols, y < renderer.rows else { return nil }
            return tags[y * renderer.cols + x] & 255
        }
        #expect(tags.count == renderer.cols * renderer.rows)
        func classMeanCode(_ finish: UInt32, _ rgb: [Float]) -> Float? {
            var sum: Float = 0, count = 0
            for (p, tag) in pixelTags.enumerated() where tag == finish {
                sum += rgb[p * 3]
                count += 1
            }
            return count > 0 ? sum / Float(count) : nil
        }
        func classMeanLuma(_ finish: UInt32, _ rgb: [Float]) -> Float? {
            var sum: Float = 0, count = 0
            for (p, tag) in pixelTags.enumerated() where tag == finish {
                sum += lumaLinear(rgb[p * 3], rgb[p * 3 + 1], rgb[p * 3 + 2])
                count += 1
            }
            return count > 0 ? sum / Float(count) : nil
        }
        print("RASTER: mean decoded-linear luma by material (SDR | HDR0 | HDR1 | HDR0/SDR | HDR1/SDR)")
        let materials: [(String, UInt32)] = [
            ("paving", 2), ("stucco", 3), ("glass", 4), ("window", 5),
            ("neon", 6), ("bark", 7), ("paint", 8), ("frond", 9), ("sky", 0),
        ]
        for (name, finish) in materials {
            guard let s = classMeanLuma(finish, sdrRGB),
                let a = classMeanLuma(finish, hdr0RGB), let b = classMeanLuma(finish, hdr1RGB),
                let sc = classMeanCode(finish, sdrRGB), let ac = classMeanCode(finish, hdr0RGB)
            else { continue }
            print(
                String(
                    format: "  %-7@  %.6f | %.6f | %.6f | %.6fx | %.6fx",
                    name, s, a, b, a / s, b / s))
            // Zero-gain HDR differs only by storage quantization.
            #expect(abs(ac / sc - 1.0) < 0.01, "HDR0/SDR code ratio for \(name): \(ac / sc)")
        }

        // Phase 2: path tracing — final-image R-code stats per mode.
        renderer.selectConfiguration(
            RenderConfiguration(technique: .pathTracing, backend: .gpu), sceneSupportsPathTracing: true)
        let traceScene = try street()
        let sdrImg = try renderRGB(.off, traceScene)
        let hdr0Img = try renderRGB(HDRPresentation(enabled: true, gain: 0), traceScene)
        let hdr1Img = try renderRGB(HDRPresentation(enabled: true, gain: 1), traceScene)
        func sortedR(_ rgb: [Float]) -> [Float] { (0..<width * height).map { rgb[$0 * 3] }.sorted() }
        func stats(_ label: String, _ r: [Float]) {
            let n = r.count
            func p(_ q: Double) -> Float { r[Int(Double(n - 1) * q)] }
            print(
                String(
                    format: "TRACE %@  R code: mean %.4f p10 %.4f p50 %.4f p95 %.4f p99 %.4f max %.4f",
                    label, r.reduce(0, +) / Float(n), p(0.1), p(0.5), p(0.95), p(0.99), r.last ?? 0))
        }
        let sdrR = sortedR(sdrImg), hdr0R = sortedR(hdr0Img), hdr1R = sortedR(hdr1Img)
        stats("SDR", sdrR)
        stats("HDR0", hdr0R)
        stats("HDR1", hdr1R)
        // Isolate the systematic divergence: which pixels differ between SDR and
        // HDR0, and how bright is the local cell content (glyph/halo)?
        var diffCount = 0, diffMeanSDR: Float = 0, diffMeanHDR: Float = 0
        for p in 0..<width * height where abs(sdrImg[p * 3] - hdr0Img[p * 3]) > 0.02 {
            diffCount += 1
            diffMeanSDR += sdrImg[p * 3]
            diffMeanHDR += hdr0Img[p * 3]
        }
        if diffCount > 0 {
            print(
                String(
                    format: "TRACE SDR-vs-HDR0 diff pixels: %d (%.2f%%), mean local SDR %.4f HDR0 %.4f",
                    diffCount, 100 * Float(diffCount) / Float(width * height), diffMeanSDR / Float(diffCount),
                    diffMeanHDR / Float(diffCount)))
        }
        // Same-mode reproducibility: two fresh tracer builds with the same seed
        // must be near-identical; this bounds first-frame variance for the
        // cross-mode comparisons below.
        let sdrR2 = sortedR(try renderRGB(.off, traceScene))
        let hdr0R2 = sortedR(try renderRGB(HDRPresentation(enabled: true, gain: 0), traceScene))
        stats("SDR#2", sdrR2)
        stats("HDR0#2", hdr0R2)
        func rp(_ r: [Float], _ q: Double) -> Float { r[Int(Double(r.count - 1) * q)] }
        // Zero-gain HDR reproduces the SDR tracer composite (remaining deltas are
        // float16-vs-uchar surface quantization, <1% on mean and p95).
        #expect(abs(rp(hdr0R, 0.95) / rp(sdrR, 0.95) - 1.0) < 0.015, "HDR0 p95 drift")
        #expect(abs(hdr0R.reduce(0, +) / Float(hdr0R.count) / (sdrR.reduce(0, +) / Float(sdrR.count)) - 1.0) < 0.015)
        // Positive gain extends bright highlights without lifting shadows/midtones.
        #expect(abs(rp(hdr1R, 0.1) / rp(hdr0R, 0.1) - 1.0) < 0.02, "HDR1 shadow lift")
        #expect(abs(rp(hdr1R, 0.5) / rp(hdr0R, 0.5) - 1.0) < 0.02, "HDR1 midtone lift")
        #expect((hdr1R.last ?? 0) > (hdr0R.last ?? 0), "HDR1 must extend highlights")
    }

    @Test func nonzeroIndexRangeReadsAsymmetricConstantsAndKeepsNearerSurface() throws {
        let library = try ShaderLibrary.load(SpheresScene.shaders.libraryName, device: device)
        let frame = try IndexedSphereFixture(device: device, library: library)
        let grid = try MetalRasterizer(device: device, width: 8, height: 8, library: library)
        let queue = try #require(device.makeCommandQueue())
        func render() throws -> [[UInt8]] {
            let command = try #require(queue.makeCommandBuffer())
            try #require(
                grid.encode(
                    frame, layout: HUDLayout(), compactGlow: true, command: command, timings: nil,
                    cpuProfile: nil))
            command.commit()
            try complete(command)
            return try readOffscreen([grid.tags, grid.depth, grid.attributes, grid.cells, grid.glow], queue: queue)
        }
        let layers = try render()
        let interior = 4 * 8 + 3
        let outside = 7
        let tag = layers[0].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4 * interior, as: UInt32.self) }
        let depth = layers[1].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4 * interior, as: Float.self) }
        let channels = layers[2].withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: 16 * interior, as: SIMD4<Float>.self)
        }
        #expect(tag == (211 << 8) | 2)
        #expect(depth.isFinite && abs(frame.rasterDepth.linearDepth(depth) / 64 - 4.0 / 64.0) < 0.000001)
        #expect(channels == SIMD4(0.25, 0.5, 0.75, 1))
        #expect(Array(layers[3][4 * interior..<4 * interior + 4]) == [63, 127, 191, 32])
        #expect(Array(layers[3][4 * outside..<4 * outside + 4]) == [0, 0, 0, 0])
        #expect(layers[4][4 * interior] > 0 && layers[4][4 * interior + 3] == 255)

        // Uncovered attributes are undefined, but resolve must ignore them after clearing tags.
        frame.visible = false
        let cleared = try render()
        #expect(cleared[0].allSatisfy { $0 == 0 })
        #expect(cleared[3].allSatisfy { $0 == 0 })
        #expect(cleared[4].enumerated().allSatisfy { $0.offset % 4 == 3 ? $0.element == 255 : $0.element == 0 })
    }

    @Test(arguments: SceneChoice.allCases)
    func scalarSwitchKeepsRasterResourcesAndPreservesClassic(choice: SceneChoice) throws {
        let (renderer, target, queue) = try offscreen(width: 640, height: 480)
        renderer.selectBackend(.gpu)
        let scene = try choice.make(
            cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7)
        func image() throws -> [UInt8] {
            try complete(drawOffscreen(renderer, scene, into: target))
            return try #require(readOffscreen([target], queue: queue).first)
        }
        let original = try image()
        let grid = try #require(renderer.gridTextures?.cells)
        #expect(renderer.selectGlyphStyle(.dots) == nil)
        let dots = try image()
        #expect(dots != original)
        #expect(renderer.gridTextures?.cells === grid)
        #expect(renderer.selectGlyphStyle(.classic) == nil)
        #expect(try image() == original)
        #expect(renderer.gridTextures?.cells === grid)
    }

    @Test func reefScalarGlyphsKeepTheWinningEyeAndFinStrokes() throws {
        let (renderer, target, queue) = try offscreen(width: 240, height: 144)
        renderer.selectBackend(.gpu)
        renderer.hud.showStatus = false
        let scene = try SceneChoice.aquarium.make(
            cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7)
        scene.advance(2)
        func layers() throws -> [[UInt8]] {
            try complete(drawOffscreen(renderer, scene, into: target))
            let grid = try #require(renderer.gridTextures)
            let raster = try #require(renderer.rasterTextures)
            return try readOffscreen([grid.cells, grid.glow, raster.tags, raster.depth], queue: queue)
        }
        let classic = try layers()
        #expect(renderer.selectGlyphStyle(.dots) == nil)
        let styled = try layers()
        #expect(Array(classic.dropFirst()) == Array(styled.dropFirst()))
        let cells = styled[0]
        let tags = words(classic[2])
        var markedEye = 0, markedStroke = 0, unmarkedStroke = 0
        for i in tags.indices {
            let offset = i * 4 + 3
            #expect(cells[offset] & ~explicitGlyphBit == classic[0][offset])
            #expect(cells[(offset - 3)..<offset] == classic[0][(offset - 3)..<offset])
            let glyph = UInt8(tags[i] >> 24)
            let explicit = cells[offset] & explicitGlyphBit != 0
            if explicit {
                #expect(tags[i] & 255 == 1)
                if glyph == ch("@") {
                    markedEye += 1
                } else {
                    #expect(Array("-|/\\".utf8).contains(glyph))
                    markedStroke += 1
                }
            } else if tags[i] & 255 == 1 && Array("-|/\\".utf8).contains(glyph) {
                unmarkedStroke += 1
            }
        }
        #expect(markedEye == 1)
        #expect(markedStroke > 0)
        #expect(unmarkedStroke > 0)
    }

    @Test func hudRemainsVisibleWithoutBloom() throws {
        try checkHUDCounters(device: device)
    }

    @Test func brakeLampsRespondToTrafficDecelerationAndRecover() throws {
        let (renderer, target, queue) = try offscreen(width: 960, height: 600)
        try checkBrakeLights(renderer: renderer, target: target, queue: queue)
    }

    private func offscreen(width: Int, height: Int) throws -> (SceneRenderer, MTLTexture, MTLCommandQueue) {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        desc.usage = .renderTarget
        let renderer = try #require(SceneRenderer(device: device, pixelFormat: desc.pixelFormat))
        renderer.layout(pixels: CGSize(width: width, height: height), scale: 1)
        return (renderer, try #require(device.makeTexture(descriptor: desc)), try #require(device.makeCommandQueue()))
    }

    func complete(_ command: MTLCommandBuffer) throws {
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        try #require(command.status == .completed)
    }
}

private final class IndexedSphereFixture: RasterGridFrame {
    let resolve: MTLComputePipelineState
    let pipeline: MTLRenderPipelineState
    let mesh: IndexedBuffers
    var visible = true
    let rasterDepth = MetalRasterDepth(range: SpheresScene.rasterRange, orthographic: true)

    init(device: MTLDevice, library: MTLLibrary) throws {
        resolve = try library.computePipeline("sphere_resolve")
        pipeline = try gridPipeline("sphere", device: device, library: library)
        let positions = [
            V3(20, -2, 0), V3(24, -2, 0), V3(20, 2, 0),
            V3(-2, -2, 0), V3(2, -2, 0), V3(-2, 2, 0),
        ]
        let vertices = positions.map { IndexedTriangleMesh.Vertex(position: $0, normal: V3(0, 1, 0)) }
        mesh = try #require(IndexedBuffers(device: device, vertices: vertices, indices: [0, 1, 2, 3, 4, 5]))
    }

    func draw(on encoder: MTLRenderCommandEncoder) {
        guard visible else { return }
        let camera = Camera(pos: .zero, focal: 1, aspect: 1, cx: 4, cy: 4, orthographic: true)
        var projection = gridProjection(camera, cols: 8, rows: 8)
        var light = V3(0, 1, 0)
        encoder.setRenderPipelineState(pipeline)
        var depth = rasterDepth.shaderParameters
        encoder.setVertexBytes(&depth, length: MemoryLayout.size(ofValue: depth), index: 4)
        encoder.setVertexBytes(&projection, length: MemoryLayout.size(ofValue: projection), index: 0)
        encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 1)
        encoder.setVertexBytes(&light, length: MemoryLayout<V3>.stride, index: 3)
        var object = (SIMD4<Float>(0.5, 0.25, -4, 2), SIMD4<Float>(0.25, 0.5, 0.75, 211))
        encoder.setVertexBytes(&object, length: MemoryLayout.size(ofValue: object), index: 2)
        mesh.draw(3..<6, on: encoder)
        object = (SIMD4<Float>(0.5, 0.25, -8, 2), SIMD4<Float>(0.75, 0.25, 0.5, 119))
        encoder.setVertexBytes(&object, length: MemoryLayout.size(ofValue: object), index: 2)
        mesh.draw(3..<6, on: encoder)
    }

    func bindResolve(_: MTLComputeCommandEncoder) {}
}

extension MetalTests {
    @Test func blurUsesClampedEdgesAndTheSuppliedRadius() throws {
        let library = try ShaderLibrary.load(SpheresScene.shaders.libraryName, device: device)
        let blur = try library.computePipeline("grid_blur")
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float, width: 5, height: 1, mipmapped: false)
        desc.storageMode = device.hasUnifiedMemory ? .shared : .managed
        desc.usage = .shaderRead
        let source = try #require(device.makeTexture(descriptor: desc))
        let impulse: [SIMD4<Float>] = [SIMD4(1, 0.5, 0, 1), .zero, .zero, .zero, .zero]
        impulse.withUnsafeBytes { bytes in
            source.replace(
                region: MTLRegionMake2D(0, 0, 5, 1), mipmapLevel: 0, withBytes: bytes.baseAddress!,
                bytesPerRow: bytes.count)
        }
        desc.storageMode = .private
        desc.usage = .shaderWrite
        let dest = try #require(device.makeTexture(descriptor: desc))
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let encoder = try #require(command.makeComputeCommandEncoder())
        var step = SIMD2<Int32>(2, 0)
        encoder.setBytes(&step, length: MemoryLayout.size(ofValue: step), index: 0)
        var clamp: UInt32 = 0
        encoder.setBytes(&clamp, length: MemoryLayout<UInt32>.size, index: 2)
        encoder.setTexture(source, index: 0)
        encoder.setTexture(dest, index: 1)
        encoder.setComputePipelineState(blur)
        encoder.dispatchThreadgroups(
            MTLSize(width: 1, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 5, height: 1, depth: 1))
        encoder.endEncoding()
        command.commit()
        try complete(command)
        let bytes = try readOffscreen([dest], queue: queue)[0]
        let expected = [
            SIMD4<Float>(0.6, 0.3, 0, 1), SIMD4(0.4, 0.2, 0, 1),
            SIMD4(0.2, 0.1, 0, 1), SIMD4(0, 0, 0, 1), SIMD4(0, 0, 0, 1),
        ]
        for (i, value) in expected.enumerated() {
            let actual = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i * 16, as: SIMD4<Float>.self) }
            try #require(actual.x.isFinite && actual.y.isFinite && actual.z.isFinite && actual.w.isFinite)
            #expect(abs(actual.x - value.x) < 0.000001 && abs(actual.y - value.y) < 0.000001)
            #expect(actual.z == value.z && actual.w == value.w)
        }
    }

    @Test func reefGPUUpdatesFishPoseWithoutChangingWorldState() throws {
        let (renderer, target, queue) = try offscreen(width: 480, height: 320)
        let scene = ReefScene(
            cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7, clock: .fixed(43_200))
        scene.advance(2)
        let position = scene.world.fish.pos
        let camera = scene.cam
        let projected = camera.project(position)
        func pose() throws -> (cells: [Int], depth: [Float]) {
            renderer.selectBackend(.gpu)
            try complete(drawOffscreen(renderer, scene, into: target))
            let raster = try #require(renderer.rasterTextures)
            let layers = try readOffscreen([raster.tags, raster.depth], queue: queue)
            let tags = words(layers[0])
            let cells = tags.indices.filter { tags[$0] & 0xffff == 258 }
            try #require(cells.count > 5)
            try #require(cells.contains { abs(Float($0 % scene.cols) - projected.x) < 2 })
            let depths = words(layers[1]).map { raster.mapping.linearDepth(Float(bitPattern: $0)) }
            for i in cells {
                try #require(depths[i].isFinite && abs(depths[i] - projected.z) < 1.3)
            }
            return (cells, cells.map { depths[$0] })
        }

        let initial = try pose()
        scene.world.fish.phase += .pi / 2
        let final = try pose()
        #expect(initial.cells != final.cells || initial.depth != final.depth)
        let phase = scene.world.fish.phase
        renderer.selectBackend(.cpu)
        try complete(drawOffscreen(renderer, scene, into: target))
        let replay = try pose()
        #expect(replay.cells == final.cells && replay.depth == final.depth)
        #expect(scene.world.fish.pos == position && scene.world.fish.phase == phase && scene.cam == camera)
    }

    @Test func flyCameraClipsSpheresGroundAtTheEyeAndRestoresAuthoredView() throws {
        let (renderer, target, queue) = try offscreen(width: 480, height: 320)
        renderer.selectBackend(.gpu)
        let scene = SpheresIndependentScene(
            cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect)
        func tags() throws -> [UInt32] {
            try complete(drawOffscreen(renderer, scene, into: target))
            let raster = try #require(renderer.rasterTextures)
            return words(try readOffscreen([raster.tags], queue: queue)[0])
        }
        let authored = try tags()
        scene.developmentCameraPose = CameraPose(position: V3(-5, 1, 0), forward: V3(0, 0, -1), up: V3(0, 1, 0))
        let crossing = try tags()
        let ground = crossing.indices.filter { crossing[$0] >> 8 == 1 }
        #expect(!ground.isEmpty)
        #expect(ground.allSatisfy { Float($0 / scene.cols) + 0.5 >= scene.cam.cy })
        scene.developmentCameraPose = CameraPose(position: V3(0, 1, 20), forward: V3(0, 0, 1), up: V3(0, 1, 0))
        #expect(try tags().allSatisfy { $0 == 0 })
        scene.developmentCameraPose = nil
        #expect(try tags() == authored)
    }

    @Test func oceanPalmsBendWhileRigidAttachmentsStayFixedAndRainRespectsCoverage() throws {
        let (renderer, target, queue) = try offscreen(width: 640, height: 400)
        func street(rain: RainMode) throws -> OceanDriveScene {
            let scene = try OceanDriveScene(
                cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect,
                seed: 7, trafficEnabled: false, clock: .fixed(0))
            scene.rainMode = rain
            scene.advance(4)
            scene.windIntensity = 0
            return scene
        }
        func sample(_ scene: OceanDriveScene) throws -> (tags: [UInt32], cells: [UInt8], depth: [UInt32]) {
            renderer.selectBackend(.gpu)
            try complete(drawOffscreen(renderer, scene, into: target))
            let raster = try #require(renderer.rasterTextures)
            let grid = try #require(renderer.gridTextures)
            let layers = try readOffscreen([raster.tags, grid.cells, raster.depth], queue: queue)
            return (words(layers[0]), layers[1], words(layers[2]))
        }
        let dry = try street(rain: .off)
        let still = try sample(dry)
        dry.windIntensity = 2
        let windy = try sample(dry)
        let palmChanges = still.tags.indices.filter { i in
            still.tags[i] != windy.tags[i]
                && [still.tags[i], windy.tags[i]].contains {
                    UInt8(truncatingIfNeeded: $0) == OceanDriveGeometry.Finish.frond.rawValue
                }
        }
        #expect(!palmChanges.isEmpty)
        let roadTag = UInt32(1 << 8) | UInt32(OceanDriveGeometry.Finish.paving.rawValue)
        let pavement = still.tags.indices.filter { still.tags[$0] == roadTag }
        // A foreground palm can cover the road as it bends. Check the depth wherever the road remains visible.
        let visiblePavement = pavement.filter { windy.tags[$0] == roadTag }
        try #require(!visiblePavement.isEmpty)
        #expect(visiblePavement.allSatisfy { windy.depth[$0] == still.depth[$0] })
        #expect(
            pavement.allSatisfy {
                let finish = OceanDriveGeometry.Finish(rawValue: UInt8(truncatingIfNeeded: windy.tags[$0]))
                return windy.tags[$0] == roadTag || finish == .frond || finish == .bark
            })

        let wet = try street(rain: .on)
        let rain = try sample(wet)
        #expect(rain.tags == still.tags)
        let streaks = rain.tags.indices.filter { [UInt8(15), 60, 92].contains(rain.cells[$0 * 4 + 3]) }
        try #require(!streaks.isEmpty)
        let finishes = streaks.map { rain.tags[$0] & 255 }
        #expect(finishes.allSatisfy { $0 != 5 && $0 != 6 })
        #expect(finishes.contains { $0 != 0 && $0 != 2 })
        #expect(renderer.selectGlyphStyle(.blocks) == nil)
        let styledRain = try sample(wet)
        var expected = rain.cells
        for index in streaks { expected[index * 4 + 3] |= explicitGlyphBit }
        #expect(styledRain.cells == expected)
        #expect(styledRain.tags == rain.tags)
        #expect(try sample(dry).cells == windy.cells)
    }

    @Test func alternateSceneDensityAndBackendReplacesGridAndKeepsWorldRevision() throws {
        let width = 320, height = 192
        let (renderer, target, queue) = try offscreen(width: width, height: height)
        let front = SpheresIndependentScene(cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect)
        front.advance(3)
        let centers = (0..<3).map(front.center(at:))
        renderer.selectBackend(.gpu)
        try complete(drawOffscreen(renderer, front, into: target))
        let grid = try #require(renderer.gridTextures)
        let image = try readOffscreen([target], queue: queue)[0]
        #expect(image.enumerated().allSatisfy { $0.offset % 4 != 3 || $0.element == 255 })
        #expect(Set(image.enumerated().filter { $0.offset % 4 == 0 }.map(\.element)).count > 16)
        let size = CGSize(width: width, height: height)
        #expect(!renderer.layout(pixels: size, scale: 1))
        try complete(drawOffscreen(renderer, front, into: target))
        #expect(renderer.gridTextures?.cells === grid.cells)

        renderer.layout(pixels: size, scale: 1, cellScale: .denser)
        let reef = ReefScene(
            cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7, clock: .fixed(43_200))
        try complete(drawOffscreen(renderer, reef, into: target))
        let dense = try #require(renderer.gridTextures)
        #expect(dense.cells.width == grid.cells.width * 2 && dense.cells !== grid.cells)
        renderer.selectBackend(.cpu)
        try complete(drawOffscreen(renderer, reef, into: target))
        #expect(renderer.rasterTextures == nil)
        renderer.layout(pixels: size, scale: 1)
        try complete(drawOffscreen(renderer, front, into: target))
        #expect((0..<3).map(front.center(at:)) == centers)
    }

    func words(_ bytes: [UInt8]) -> [UInt32] {
        bytes.withUnsafeBytes { raw in
            stride(from: 0, to: raw.count, by: 4).map { raw.loadUnaligned(fromByteOffset: $0, as: UInt32.self) }
        }
    }
}
