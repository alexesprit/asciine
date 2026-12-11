import AsciineRenderToolSupport
import Foundation
import Metal
import Testing

@testable import AsciineEngine

extension MetalTests {
    @Test func inspectorReplicatesAsymmetricCellsInBothTargetFormats() throws {
        let grid = GridMetrics(
            cols: 3, rows: 2, cellW: 3, cellH: 6, originX: -1, originY: 1,
            targetSize: CGSize(width: 6, height: 8))
        let payload: [Float16] = [
            0.25, 0.5, 0.125, 0, 0.25, 0.5, 0.125, 1, 0, 2, 1, 0.3,
            1, 0, 0, 0.6, 0, 0, 1, 0.7, 1, 1, 0, 0,
        ]
        let source = try inspectorTexture(.rgba16Float, 3, 2, pixels: payload)
        for format: MTLPixelFormat in [.bgra8Unorm, .rgba16Float] {
            for linearLight in [false, true] {
                let image = try inspectorImage(.packed(source), grid, format: format, linearLight: linearLight)
                let first = linearLight ? V3(0.5371, 0.7354, 0.3886) : V3(0.25, 0.5, 0.125)
                for y in 0..<8 {
                    for x in 0..<6 {
                        let expected: V3
                        switch (x, y) {
                        case (_, 0): expected = V3(repeating: 0.12)
                        case (0...4, 1...6): expected = first
                        case (5, 1...6): expected = V3(0, 1, 1)
                        case (0...1, 7): expected = V3(1, 0, 0)
                        case (2...4, 7): expected = V3(0, 0, 1)
                        default: expected = V3(1, 1, 0)
                        }
                        expectInspectorPixel(image[y * 6 + x], expected)
                    }
                }
            }
        }
    }

    @Test func inspectorInterpretsFullWidthTagsSeparatelyFromPackedGlyphs() throws {
        let grid = inspectorRow(4)
        let tags = try inspectorTexture(.r32Uint, 4, 1, pixels: [UInt32(0), 0xAB00_0000, 0x0001_0000, 1])
        let cells = try inspectorTexture(
            .rgba8Unorm, 4, 1, pixels: [UInt8(0), 0, 0, 0, 0, 0, 0, 0, 0, 19, 39, 0, 0, 27, 81, 0])
        let coverage = try inspectorImage(.coverage(tags), grid)
        let rgb = try inspectorImage(.packed(cells), grid)
        for x in 0..<8 {
            expectInspectorPixel(coverage[x], V3(repeating: x < 2 ? 0 : 1))
        }
        expectInspectorPixel(rgb[2], .zero)
        expectInspectorPixel(rgb[4], V3(0, 19.0 / 255, 39.0 / 255))
    }

    @Test func inspectorDecodesPerspectiveOrthographicAndBiasedDetailDepth() throws {
        let grid = inspectorRow(6)
        let queue = try #require(device.makeCommandQueue())
        let depths: [Float] = [0.375, 0.375, 0.9375, 0.75, Float(0.75).nextUp, 0]
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: 6, height: 1, mipmapped: false)
        descriptor.storageMode = .private
        descriptor.usage = .shaderRead
        let depth = try #require(device.makeTexture(descriptor: descriptor))
        let staging = try #require(device.makeBuffer(length: 256, options: .storageModeShared))
        depths.withUnsafeBytes { bytes in
            staging.contents().copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
        }
        let command = try #require(queue.makeCommandBuffer())
        let blit = try #require(command.makeBlitCommandEncoder())
        blit.copy(
            from: staging, sourceOffset: 0, sourceBytesPerRow: 256, sourceBytesPerImage: 256,
            sourceSize: MTLSize(width: 6, height: 1, depth: 1), to: depth,
            destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        blit.endEncoding()
        command.commit()
        try complete(command)
        let tags = try inspectorTexture(.r32Uint, 6, 1, pixels: [UInt32(0), 0x10000, 0xF000_0000, 1, 1, 1])
        for orthographic in [false, true] {
            let mapping = MetalRasterDepth(
                range: RasterRange(near: 2, far: 10), orthographic: orthographic, surfaceMaximum: 0.75)
            let image = try inspectorImage(
                .rasterDepth(depth, tags: tags, mapping: mapping), grid, request: InspectionRequest(depthLimit: 10))
            expectInspectorPixel(image[0], V3(0.24, 0.08, 0.24))
            // Midpoint in the reserved surface range is 6 for linear depth
            // and 10/3 for reciprocal depth. Detail at 0.9375 is 0.5 units.
            let expected: [Float] = [orthographic ? 0.4 : 2.0 / 3, 0.95, 0.8, 0.8, 0]
            for (index, value) in expected.enumerated() {
                expectInspectorPixel(image[(index + 1) * 2], V3(repeating: value))
            }
        }
    }

    @Test func inspectorDisplaysTraceGuideAndBothRadiancePlanes() throws {
        let grid = inspectorRow(5)
        let tags = try inspectorTexture(.r32Uint, 5, 1, pixels: [UInt32(0x0100_0000), 0, 2, 3, 4])
        let guide = try inspectorTexture(
            .rgba32Float, 5, 1,
            pixels: [
                Float(-0.6), 0, 0.8, 2.5, 0, 0, 1, 2.5, 0, 0, 1, 0,
                0, 0, 1, .infinity, .nan, 0, 0, 2.5,
            ])
        let invalid = V3(0.24, 0.08, 0.24)
        for normals in [true, false] {
            let image = try inspectorImage(
                .traceGuide(guide, tags: tags, normals: normals), grid, request: InspectionRequest(depthLimit: 5))
            expectInspectorPixel(image[0], normals ? V3(0.2, 0.5, 0.9) : V3(repeating: 0.5))
            expectInspectorPixel(image[2], invalid)
            expectInspectorPixel(image[4], invalid)
            expectInspectorPixel(image[6], invalid)
            expectInspectorPixel(image[8], normals ? invalid : V3(repeating: 0.5))
        }

        for (view, packed, expected) in [
            (InspectionView.preSpatialRadiance, [Float(0.25), 0.5, 1, 2], V3(0.3886, 0.5371, 0.7354)),
            (.postSpatialRadiance, [Float(0.5), 0.25, 0.125, 4], V3(0.7354, 0.5371, 0.3886)),
        ] {
            let texture = try inspectorTexture(
                .rgba32Float, 3, 1, pixels: packed + [0.5, 0.25, 1, 0, 0, 0, 0, 0])
            let image = try inspectorImage(
                .radiance(texture), inspectorRow(3), request: InspectionRequest(view: view, exposureEV: -1))
            expectInspectorPixel(image[0], expected)
            expectInspectorPixel(image[2], .zero)
            expectInspectorPixel(image[4], .zero)
        }
    }

    @Test func inspectorRejectsIncompatiblePresentationBeforeEncoding() throws {
        let presenter = try ASCIIPresenter(device: device, pixelFormat: .bgra8Unorm)
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let grid = inspectorRow(3)
        let source = try inspectorTexture(.rgba8Unorm, 2, 1, pixels: [UInt8](repeating: 0, count: 8))
        let target = try inspectorTarget(.bgra8Unorm, 6, 4)
        let pass = inspectorPass(target)
        #expect(
            !presenter.encodeInspection(
                .packed(source), request: InspectionRequest(view: .packedRGB), linearLight: false,
                grid: grid, command: command, pass: pass))
        let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
        encoder.endEncoding()
        command.commit()
        try complete(command)
    }

    private func inspectorRow(_ cols: Int) -> GridMetrics {
        GridMetrics(pixels: CGSize(width: cols * 2, height: 4), cellWidth: 2)
    }

    private func inspectorTexture<T>(
        _ format: MTLPixelFormat, _ width: Int, _ height: Int, pixels: [T]
    ) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = .shaderRead
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        pixels.withUnsafeBytes {
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0,
                withBytes: $0.baseAddress!, bytesPerRow: $0.count / height)
        }
        return texture
    }

    private func inspectorTarget(_ format: MTLPixelFormat, _ width: Int, _ height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = .renderTarget
        return try #require(device.makeTexture(descriptor: descriptor))
    }

    private func inspectorPass(_ target: MTLTexture) -> MTLRenderPassDescriptor {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        return pass
    }

    private func inspectorImage(
        _ input: InspectionInput, _ grid: GridMetrics, format: MTLPixelFormat = .rgba16Float,
        linearLight: Bool = false, request: InspectionRequest = InspectionRequest()
    ) throws -> [SIMD4<Float>] {
        let presenter = try ASCIIPresenter(device: device, pixelFormat: format)
        let queue = try #require(device.makeCommandQueue())
        let target = try inspectorTarget(format, Int(grid.targetSize.width), Int(grid.targetSize.height))
        let command = try #require(queue.makeCommandBuffer())
        try #require(
            presenter.encodeInspection(
                input, request: request, linearLight: linearLight, grid: grid, command: command,
                pass: inspectorPass(target)))
        command.commit()
        try complete(command)
        let pixels = try readOffscreen([target], queue: queue)[0]
        if format == .bgra8Unorm {
            return stride(from: 0, to: pixels.count, by: 4).map { i in
                SIMD4(Float(pixels[i + 2]), Float(pixels[i + 1]), Float(pixels[i]), Float(pixels[i + 3])) / 255
            }
        }
        return pixels.withUnsafeBytes {
            $0.bindMemory(to: SIMD4<Float16>.self).map { SIMD4<Float>($0) }
        }
    }

    private func expectInspectorPixel(_ actual: SIMD4<Float>, _ expected: V3, source: SourceLocation = #_sourceLocation)
    {
        for channel in 0..<3 {
            #expect(abs(actual[channel] - expected[channel]) < 0.0021, sourceLocation: source)
        }
        #expect(actual.w == 1, sourceLocation: source)
    }
}

extension MetalTests {
    @Test(arguments: [SceneChoice.spheres, .oceanDrive, .aquarium])
    func inspectionSwitchesPreserveTheOrdinaryRenderSchedule(_ choice: SceneChoice) throws {
        let configuration: RenderConfiguration
        let schedule: [InspectionView]
        switch choice {
        case .spheres:
            configuration = RenderConfiguration(backend: .cpu)
            schedule = [.ascii, .packedRGB, .blurredGlow, .surfaceCoverage, .ascii]
        case .oceanDrive:
            configuration = RenderConfiguration(backend: .gpu)
            schedule = [.ascii, .surfaceCoverage, .forwardDepth, .packedRGB, .blurredGlow, .shadingNormals, .ascii]
        case .aquarium:
            configuration = RenderConfiguration(technique: .pathTracing, backend: .gpu)
            schedule = [
                .ascii, .packedRGB, .surfaceCoverage, .forwardDepth, .shadingNormals,
                .blurredGlow, .preSpatialRadiance, .postSpatialRadiance, .ascii, .ascii,
            ]
        }
        let control = try inspectorScene(choice, configuration: configuration)
        let inspected = try inspectorScene(choice, configuration: configuration)
        let queue = try #require(device.makeCommandQueue())
        let target = try inspectorTarget(.bgra8Unorm, 317, 181)
        var ordinaryTracer: PathTracer?
        var inspectedTracer: PathTracer?
        var seenRadiance: [[UInt8]] = []
        var asciiComposition: Double?
        var unexpectedComposition: [InspectionView] = []

        for (index, view) in schedule.enumerated() {
            if index > 0 {
                control.scene.advance(1.0 / 60)
                inspected.scene.advance(1.0 / 60)
            }
            let regular = try inspectorDraw(control, into: target)
            #expect(control.renderer.completedInspection(for: regular) == nil)
            let original = try readInspectionFrame(control.renderer, target: target, queue: queue)

            let command = try inspectorDraw(inspected, into: target, view: view)
            let status = try #require(inspected.renderer.completedInspection(for: command))
            let observed = try readInspectionFrame(inspected.renderer, target: target, queue: queue)
            let composition = inspected.renderer.gpuStages(for: command)[.composite]
            #expect(original.producers == observed.producers, "Upstream output at frame \(index)")
            let unsupported =
                (choice == .spheres && view == .surfaceCoverage) || (choice == .oceanDrive && view == .shadingNormals)
            if unsupported || view == .ascii {
                #expect(status.effective == .ascii && observed.presentation == original.presentation)
                #expect((status.failure != nil) == unsupported)
                if view == .ascii, let composition { asciiComposition = composition }
            } else {
                #expect(status.effective == view && status.failure == nil)
                #expect(observed.presentation != original.presentation)
                if composition != nil { unexpectedComposition.append(view) }
            }
            if view == .packedRGB || view == .blurredGlow {
                try checkSelectedPackedPlane(
                    view, frame: observed, grid: inspected.renderer.metrics, linear: status.linearLight)
            }
            if choice == .aquarium {
                #expect(status.linearLight)
                let traceA = try #require(control.renderer.pathTracer)
                let traceB = try #require(inspected.renderer.pathTracer)
                ordinaryTracer = ordinaryTracer ?? traceA
                inspectedTracer = inspectedTracer ?? traceB
                #expect(ordinaryTracer === traceA && inspectedTracer === traceB)
                let pre = try #require(traceB.preSpatialSurfaceRadiance)
                let post = try #require(traceB.postSpatialSurfaceRadiance)
                #expect(pre !== post)
                seenRadiance.append(observed.producers[3])
                if view.showsExposure {
                    #expect(status.traceSampling == "4 spp · Bounded temporal accumulation")
                    try checkSelectedRadiance(
                        view, metrics: inspected.renderer.metrics, pre: observed.producers[3],
                        post: observed.producers[4], presentation: observed.presentation)
                }
            }
        }
        if choice == .aquarium {
            let first = try #require(seenRadiance.first)
            #expect(first.contains { $0 != 0 })
            #expect(seenRadiance.dropFirst().contains { $0 != first })
        }
        for view in unexpectedComposition {
            Issue.record("\(view.title) recorded ordinary ASCII composition")
        }
        let supportsRenderCounters =
            device.supportsCounterSampling(.atDrawBoundary) || device.supportsCounterSampling(.atStageBoundary)
        let hasTimestampCounters =
            device.counterSets?.contains { $0.name == MTLCommonCounterSet.timestamp.rawValue }
            == true
        if supportsRenderCounters && hasTimestampCounters {
            try #require(asciiComposition != nil, "Render timestamp counters are available, but ASCII had no timing.")
            print("\(choice.rawValue): composition timing verified with a neighboring ASCII frame.")
        } else {
            print("\(choice.rawValue): composition timing unverified (render timestamp counters unsupported).")
        }
    }

    @Test func inspectorReportsAbsentTraceGuidesAndFilteredOutputWithoutRebuilding() throws {
        let configuration = RenderConfiguration(technique: .pathTracing, backend: .gpu)
        let fixture = try inspectorScene(.spheres, configuration: configuration)
        let settings = PathTracingSettings(denoise: .off, sampling: RaytraceSampling(samples: 8))
        fixture.renderer.selectPathTracingSettings(settings)
        let target = try inspectorTarget(.bgra8Unorm, 317, 181)
        let queue = try #require(device.makeCommandQueue())
        var tracer: PathTracer?
        for view: InspectionView in [.forwardDepth, .shadingNormals, .postSpatialRadiance, .preSpatialRadiance] {
            let command = try inspectorDraw(fixture, into: target, view: view)
            let frame = try #require(fixture.renderer.completedInspection(for: command))
            let current = try #require(fixture.renderer.pathTracer)
            tracer = tracer ?? current
            #expect(tracer === current && current.shadingNormalDepthGuide == nil)
            #expect(current.postSpatialSurfaceRadiance == nil && current.preSpatialSurfaceRadiance != nil)
            if view == .preSpatialRadiance {
                #expect(frame.effective == view && frame.failure == nil)
                #expect(frame.traceSampling == "8 spp · Temporal accumulation off")
                let pixels = try readOffscreen([target], queue: queue)[0]
                #expect(stride(from: 0, to: pixels.count, by: 4).contains { pixels[$0] > 0 })
            } else {
                #expect(frame.effective == .ascii && frame.failure != nil)
            }
        }

        fixture.renderer.selectConfiguration(configuration, sceneSupportsPathTracing: false)
        let fallback = try inspectorDraw(fixture, into: target, view: .preSpatialRadiance)
        let frame = try #require(fixture.renderer.completedInspection(for: fallback))
        #expect(fixture.renderer.selection.fallbackReason == .scene)
        #expect(frame.effective == .ascii && frame.failure == "This view requires path tracing.")
        #expect(frame.sources.unavailableReason(for: .forwardDepth) == nil)
    }

    @Test func inspectorSwitchesKeepBoundedHistoryAdvancing() throws {
        let configuration = RenderConfiguration(technique: .pathTracing, backend: .gpu)
        let fixture = try inspectorScene(.spheres, configuration: configuration)
        fixture.renderer.selectPathTracingSettings(PathTracingSettings(diagnostics: true, temporal: .bounded))
        let queue = try #require(device.makeCommandQueue())
        let target = try inspectorTarget(.bgra8Unorm, 317, 181)
        var firstTracer: PathTracer?
        for (index, view) in [InspectionView.ascii, .preSpatialRadiance, .postSpatialRadiance, .ascii].enumerated() {
            let command = try inspectorDraw(fixture, into: target, view: view)
            let frame = try #require(fixture.renderer.completedInspection(for: command))
            #expect(frame.effective == view)
            let tracer = try #require(fixture.renderer.pathTracer)
            firstTracer = firstTracer ?? tracer
            #expect(tracer === firstTracer)
            // The existing offline temporal-stats export stores history age in X.
            let stats = try #require(tracer.diagnosticTextures.dropFirst(9).first)
            let data = try readOffscreen([stats], queue: queue)[0]
            let ages = data.withUnsafeBytes { $0.bindMemory(to: SIMD4<Float>.self).map(\.x) }
            #expect(ages.max() == Float(index + 1))
            #expect(ages.filter { $0 == Float(index + 1) }.count > 10)
        }
    }

    @Test func inspectorTracksHDRAndGlyphTransitionsOnOneRenderer() throws {
        let fixture = try inspectorScene(.spheres, configuration: RenderConfiguration(backend: .cpu))
        let queue = try #require(device.makeCommandQueue())
        let sdr = try inspectorTarget(.bgra8Unorm, 317, 181)
        let hdr = try inspectorTarget(.rgba16Float, 317, 181)
        for (target, style) in [(sdr, GlyphStyle.classic), (hdr, .blocks), (sdr, .blocks)] {
            let extendedRange = target === hdr
            try #require(fixture.renderer.selectHDRPresentation(HDRPresentation(enabled: extendedRange, gain: 1)))
            try #require(fixture.renderer.selectGlyphStyle(style) == nil)
            let command = try inspectorDraw(fixture, into: target, view: .packedRGB)
            let frame = try #require(fixture.renderer.completedInspection(for: command))
            #expect(frame.effective == .packedRGB && frame.extendedRange == extendedRange)
            #expect(frame.explanation.contains("clipped to SDR") == extendedRange)
            if extendedRange {
                let image = try readOffscreen([target], queue: queue)[0]
                let pixels = image.withUnsafeBytes { Array($0.bindMemory(to: SIMD4<Float16>.self)) }
                #expect(pixels.allSatisfy { max($0.x, $0.y, $0.z) <= 1 && $0.w == 1 })
                #expect(pixels.contains { $0.x != $0.y })
            }
            let ascii = try inspectorDraw(fixture, into: target, view: .ascii)
            #expect(fixture.renderer.completedInspection(for: ascii)?.effective == .ascii)
        }
    }

    private func checkSelectedPackedPlane(
        _ view: InspectionView, frame: (presentation: [UInt8], producers: [[UInt8]]),
        grid: GridMetrics, linear: Bool
    ) throws {
        let packed = frame.producers[0], glow = frame.producers[1]
        func rgb(_ bytes: [UInt8], _ i: Int) -> V3 {
            V3(Float(bytes[i]), Float(bytes[i + 1]), Float(bytes[i + 2])) / 255
        }
        func difference(_ i: Int) -> Float {
            let delta = rgb(packed, i) - rgb(glow, i)
            return abs(delta.x) + abs(delta.y) + abs(delta.z)
        }
        let offset = try #require(stride(from: 0, to: packed.count, by: 4).max { difference($0) < difference($1) })
        try #require(difference(offset) > 0.02)
        let source = rgb(view == .packedRGB ? packed : glow, offset)
        let expected = linear ? V3(sRGB(source.x), sRGB(source.y), sRGB(source.z)) : source
        expectInspectorPixel(renderedCell(offset / 4, grid: grid, pixels: frame.presentation), expected)
    }

    private func inspectorScene(
        _ choice: SceneChoice, configuration: RenderConfiguration
    ) throws -> (renderer: SceneRenderer, scene: IndependentScene) {
        let renderer = try #require(SceneRenderer(device: device, pixelFormat: .bgra8Unorm))
        renderer.layout(pixels: CGSize(width: 317, height: 181), scale: 1)
        renderer.hud.showStatus = true
        let scene = try choice.make(
            cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7,
            options: SceneOptions(rain: .on, clock: .fixed(43_200)))
        scene.advance(7.25)
        renderer.selectConfiguration(configuration, sceneSupportsPathTracing: scene.pathTracing != nil)
        try #require(renderer.selection.effective == configuration)
        return (renderer, scene)
    }

    private func checkSelectedRadiance(
        _ view: InspectionView, metrics: GridMetrics, pre: [UInt8], post: [UInt8], presentation: [UInt8]
    ) throws {
        func display(_ bytes: [UInt8]) -> [V3] {
            bytes.withUnsafeBytes {
                $0.bindMemory(to: SIMD4<Float>.self).map { packed in
                    let channels = V3(packed.x, packed.y, packed.z) * packed.w
                    let scale = 1 + max(channels.x, channels.y, channels.z)
                    let display = channels / scale
                    return V3(sRGB(display.x), sRGB(display.y), sRGB(display.z))
                }
            }
        }
        let before = display(pre), after = display(post)
        func difference(_ index: Int) -> Float {
            let delta = before[index] - after[index]
            return abs(delta.x) + abs(delta.y) + abs(delta.z)
        }
        let cell = try #require(before.indices.max { difference($0) < difference($1) })
        try #require(difference(cell) > 0.01, "Fixture must distinguish the two radiance planes")
        expectInspectorPixel(
            renderedCell(cell, grid: metrics, pixels: presentation),
            view == .preSpatialRadiance ? before[cell] : after[cell])
    }

    private func sRGB(_ value: Float) -> Float {
        let linear = Double(value)
        return Float(linear > 0.0031308 ? 1.055 * pow(linear, 1 / 2.4) - 0.055 : 12.92 * linear)
    }

    private func renderedCell(_ cell: Int, grid metrics: GridMetrics, pixels: [UInt8]) -> SIMD4<Float> {
        let x = max(0, Int(metrics.originX) + (cell % metrics.cols) * metrics.cellW + metrics.cellW / 2)
        let y = max(0, Int(metrics.originY) + (cell / metrics.cols) * metrics.cellH + metrics.cellH / 2)
        let offset =
            (min(y, Int(metrics.targetSize.height) - 1) * Int(metrics.targetSize.width)
                + min(x, Int(metrics.targetSize.width) - 1)) * 4
        return SIMD4(
            Float(pixels[offset + 2]), Float(pixels[offset + 1]), Float(pixels[offset]), Float(pixels[offset + 3]))
            / 255
    }

    private func inspectorDraw(
        _ fixture: (renderer: SceneRenderer, scene: IndependentScene), into target: MTLTexture,
        view: InspectionView? = nil
    ) throws -> MTLCommandBuffer {
        if fixture.renderer.backend == .cpu { fixture.renderer.renderCPU(fixture.scene) }
        let command = try #require(
            fixture.renderer.draw(
                scene: fixture.scene, pass: inspectorPass(target), present: nil, profileStages: true,
                inspection: view.map { InspectionRequest(view: $0) }))
        try complete(command)
        return command
    }

    private func readInspectionFrame(_ renderer: SceneRenderer, target: MTLTexture, queue: MTLCommandQueue) throws
        -> (presentation: [UInt8], producers: [[UInt8]])
    {
        let grid = try #require(renderer.pathTracer?.grid ?? renderer.gridTextures)
        var textures = [target, grid.cells, grid.glow]
        if let tracer = renderer.pathTracer {
            textures.append(tracer.coverage)
            textures.append(try #require(tracer.preSpatialSurfaceRadiance))
            textures.append(try #require(tracer.postSpatialSurfaceRadiance))
        } else if let raster = renderer.rasterTextures {
            textures.append(contentsOf: [raster.tags, raster.depth])
        }
        let outputs = try readOffscreen(textures, queue: queue)
        return (outputs[0], Array(outputs.dropFirst()))
    }
}
