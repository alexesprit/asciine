import AsciineRenderToolSupport
import Metal
import simd
import Testing

@testable import AsciineEngine

// Literal ABI fixture: production ReefGPU independently checks these offsets at setup.
private struct CameraDepthUniforms {
    var dimensions: SIMD4<UInt32>
    var camera, grid, sand, light, anemone, tip, right, up, forward, key, side, gain, depth: SIMD4<Float>
}

private struct CameraDepthDetail {
    var a, b, parameterAndBias: SIMD4<Float>
    var tag: UInt32
}

extension MetalTests {
    private func cameraDepthDraw(
        scene: String, camera: Camera, triangles: [[V3]], details: [CameraDepthDetail] = [], lights: [Float]? = nil
    ) throws -> (tags: [UInt32], depth: [Float], attributes: [SIMD4<Float>]) {
        let library = try ShaderLibrary.load(scene, device: device)
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let pass = MTLRenderPassDescriptor()
        func attachment(_ format: MTLPixelFormat) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: 8, height: 8, mipmapped: false)
            descriptor.storageMode = .private
            descriptor.usage = [.renderTarget, .shaderRead]
            return try #require(device.makeTexture(descriptor: descriptor))
        }
        let attributes = try attachment(.rgba32Float), tags = try attachment(.r32Uint),
            depth = try attachment(.depth32Float)
        pass.colorAttachments[0].texture = attributes
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[1].texture = tags
        pass.colorAttachments[1].loadAction = .clear
        pass.colorAttachments[1].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .store
        pass.depthAttachment.clearDepth = 0
        let state = MTLDepthStencilDescriptor()
        state.depthCompareFunction = .greater
        state.isDepthWriteEnabled = true
        let encoder = try #require(command.makeRenderCommandEncoder(descriptor: pass))
        encoder.setDepthStencilState(try #require(device.makeDepthStencilState(descriptor: state)))
        let mapping = MetalRasterDepth(
            range: RasterRange(far: 64), orthographic: camera.orthographic, surfaceMaximum: scene == "Reef" ? 0.5 : 1)
        var depthParameters = mapping.shaderParameters
        var uniforms = CameraDepthUniforms(
            dimensions: SIMD4(8, 8, 0, 0), camera: SIMD4(camera.pos, camera.focal),
            grid: SIMD4(camera.cx, camera.cy, camera.aspect, 0), sand: .zero, light: .zero, anemone: .zero, tip: .zero,
            right: SIMD4(camera.right, 0), up: SIMD4(camera.up, 0), forward: SIMD4(camera.fwd, 0),
            key: .zero, side: .zero, gain: SIMD4(repeating: 1), depth: depthParameters)
        #expect(MemoryLayout<CameraDepthUniforms>.stride == 224)
        #expect(MemoryLayout<CameraDepthDetail>.stride == 64)
        var projection = gridProjection(camera, cols: 8, rows: 8)
        if scene == "Reef" {
            mapping.setViewport(on: encoder, width: 8, height: 8, surface: true)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout.size(ofValue: uniforms), index: 0)
            encoder.setVertexBytes(&projection, length: MemoryLayout.size(ofValue: projection), index: 2)
        } else {
            var light = V3(0, 1, 0)
            encoder.setVertexBytes(&projection, length: MemoryLayout.size(ofValue: projection), index: 0)
            encoder.setVertexBytes(&light, length: MemoryLayout<V3>.stride, index: 3)
            encoder.setVertexBytes(&depthParameters, length: MemoryLayout.size(ofValue: depthParameters), index: 4)
        }
        let pipeline = try gridPipeline(scene == "Reef" ? "reef_surface" : "sphere", device: device, library: library)
        encoder.setRenderPipelineState(pipeline)
        for (index, points) in triangles.enumerated() {
            let bytes: MTLBuffer
            if scene == "Reef" {
                let data = points.enumerated().flatMap { corner, point in
                    [SIMD4(point, lights?[corner] ?? 1), SIMD4<Float>(0.2, 0.3, 0.4, Float((index + 1) << 8 | 2))]
                }
                bytes = try #require(device.makeBuffer(bytes: data, length: data.count * 16))
            } else {
                let data = points.map { IndexedTriangleMesh.Vertex(position: $0, normal: V3(0, 1, 0)) }
                bytes = try #require(
                    device.makeBuffer(bytes: data, length: data.count * MemoryLayout<IndexedTriangleMesh.Vertex>.stride)
                )
                var object = (SIMD4<Float>(0, 0, 0, 1), SIMD4<Float>(0.2, 0.3, 0.4, Float(index + 1)))
                encoder.setVertexBytes(&object, length: MemoryLayout.size(ofValue: object), index: 2)
            }
            encoder.setVertexBuffer(bytes, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: points.count)
        }
        if !details.isEmpty {
            mapping.setViewport(on: encoder, width: 8, height: 8, surface: false)
            encoder.setFragmentBytes(&depthParameters, length: MemoryLayout.size(ofValue: depthParameters), index: 0)
            encoder.setRenderPipelineState(try gridPipeline("reef_detail", device: device, library: library))
            let bytes = try #require(
                device.makeBuffer(bytes: details, length: details.count * MemoryLayout<CameraDepthDetail>.stride))
            encoder.setVertexBuffer(bytes, offset: 0, index: 1)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: details.count)
        }
        encoder.endEncoding()
        command.commit()
        try complete(command)
        let layers = try readOffscreen([tags, depth, attributes], queue: queue)
        return (
            layers[0].withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) },
            layers[1].withUnsafeBytes { Array($0.bindMemory(to: Float.self)).map(mapping.linearDepth) },
            layers[2].withUnsafeBytes { Array($0.bindMemory(to: SIMD4<Float>.self)) }
        )
    }

    private func depthWorld(_ screen: V3, camera: Camera) -> V3 {
        let scale = camera.orthographic ? 1 : screen.z
        return camera.pos + camera.fwd * screen.z
            + camera.right * ((screen.x - camera.cx) * scale / (camera.focal * camera.aspect))
            - camera.up * ((screen.y - camera.cy) * scale / camera.focal)
    }

    @Test(arguments: ["Reef", "Spheres"])
    func perspectiveSurfaceDepthMatchesAnalyticalOcclusion(scene: String) throws {
        let forward = norm(V3(-1, -0.2, -0.5)), right = norm(simd_cross(forward, V3(0, 1, 0)))
        let camera = Camera(
            pos: V3(4, 3, 2), right: right, up: simd_cross(right, forward), fwd: forward, focal: 4, aspect: 1)
        let projected = [
            [V3(0, 0, 4), V3(4.5, 0, 4), V3(0, 4.5, 4)],
            [V3(0, 0, 1), V3(4.5, 0, 10), V3(0, 4.5, 10)],
        ]
        let output = try cameraDepthDraw(
            scene: scene, camera: camera, triangles: projected.map { $0.map { depthWorld($0, camera: camera) } })
        #expect(output.tags[9] == 2 << 8 | 2)
        #expect(abs(output.depth[9] - 2.5) < 0.00001)
        let buffer = CellBuffer(
            cols: 8, rows: 8, depth: camera.orthographic ? .linear : .reciprocal, range: RasterRange(far: 64))
        let raster = CameraRaster(buffer: buffer, camera: camera)
        for (index, triangle) in projected.enumerated() {
            let v = triangle.map { Vtx(s: $0, lum: 1, p: .zero) }
            raster.tri(v[0], v[1], v[2], mat: 2, oid: UInt16(index + 1))
        }
        #expect(buffer.oid[9] == UInt16(output.tags[9] >> 8))
        #expect(abs(buffer.linearDepth(at: 9) - output.depth[9]) < 0.00001)
    }

    @Test func clippingPreservesAffineMaterialInterpolation() throws {
        let camera = Camera(pos: .zero, focal: 1, aspect: 1)
        let points = [V3(0, 0, 0.025), V3(8, 0, 0.075), V3(0, 8, 0.075)].map { depthWorld($0, camera: camera) }
        let lights: [Float] = [0, 0.5, 1]
        let result = try cameraDepthDraw(scene: "Reef", camera: camera, triangles: [points], lights: lights)
        let buffer = CellBuffer(
            cols: 8, rows: 8, depth: camera.orthographic ? .linear : .reciprocal, range: RasterRange(far: 64))
        let raster = CameraRaster(buffer: buffer, camera: camera)
        let vertices = zip(points, lights).map { Vtx(s: raster.project($0), lum: $1, p: .zero) }
        raster.tri(vertices[0], vertices[1], vertices[2], mat: 2, oid: 1)
        let i = 6
        // Screen barycentrics at (6.5,.5) are (.125,.8125,.0625).
        #expect(abs(result.attributes[i].w - 0.46875) < 0.000001)
        #expect(abs(buffer.lum[i] - 0.46875) < 0.000001)
    }

    @Test func eyePlaneCrossingRetainsAffineAttributesIncludingExtrapolation() throws {
        let camera = Camera(pos: .zero, focal: 1, aspect: 1)
        let points = [V3(0, 0, -1), V3(8, 0, 0.1), V3(0, 8, 0.1)].map { depthWorld($0, camera: camera) }
        let lights: [Float] = [1, 0, 0]
        let result = try cameraDepthDraw(scene: "Reef", camera: camera, triangles: [points], lights: lights)
        let buffer = CellBuffer(
            cols: 8, rows: 8, depth: camera.orthographic ? .linear : .reciprocal, range: RasterRange(far: 64))
        let raster = CameraRaster(buffer: buffer, camera: camera)
        let vertices = zip(points, lights).map { Vtx(s: raster.project($0), lum: $1, p: .zero) }
        raster.tri(vertices[0], vertices[1], vertices[2], mat: 2, oid: 1)
        // At (7.5,1.5), the original no-perspective attribute plane is 1 - (x+y)/8 = -.125.
        #expect(result.tags[15] != 0 && buffer.mat[15] != 0)
        #expect(abs(result.attributes[15].w + 0.125) < 0.000001)
        #expect(abs(buffer.lum[15] + 0.125) < 0.000001)
    }

    @Test func orthographicSurfaceDepthRemainsAffineOnMetal() throws {
        let camera = Camera(pos: .zero, focal: 1, aspect: 1, orthographic: true)
        let triangle = [V3(0, 0, 1), V3(4.5, 0, 10), V3(0, 4.5, 10)].map { depthWorld($0, camera: camera) }
        let output = try cameraDepthDraw(scene: "Spheres", camera: camera, triangles: [triangle])
        #expect(output.tags[9] != 0)
        #expect(abs(output.depth[9] - 7) < 0.00001)
    }

    @Test(arguments: ["Reef", "Spheres"])
    func surfacesClipNearFarAndRejectBehindGeometry(scene: String) throws {
        let camera = Camera(pos: .zero, focal: 1, aspect: 1)
        for z: Float in [-1, 0.049, 64.01, 80] {
            let triangle = [V3(0, 0, z), V3(8, 0, z), V3(0, 8, z)].map { depthWorld($0, camera: camera) }
            let result = try cameraDepthDraw(scene: scene, camera: camera, triangles: [triangle])
            #expect(result.tags.allSatisfy { $0 == 0 })
        }
        // These plane crossings project to integer grid coordinates (near: 6, far: 4).
        // This avoids hardware subpixel quantization of the generated clip vertices.
        for depths: [Float] in [[0.025, 0.075, 0.075], [48, 96, 48]] {
            let projected = [V3(0, 0, depths[0]), V3(8, 0, depths[1]), V3(0, 8, depths[2])]
            let result = try cameraDepthDraw(
                scene: scene, camera: camera, triangles: [projected.map { depthWorld($0, camera: camera) }])
            #expect(result.tags.contains { $0 != 0 })
            for i in result.tags.indices where result.tags[i] != 0 {
                // Original screen triangle has x/8 and y/8 barycentrics, even after clipping.
                let x = (Float(i % 8) + 0.5) / 8, y = (Float(i / 8) + 0.5) / 8
                let expected = 1 / ((1 - x - y) / depths[0] + x / depths[1] + y / depths[2])
                #expect(abs(result.depth[i] - expected) < 0.0001)
                #expect(
                    result.depth[i] >= Camera.nearDistance && result.depth[i] < 64,
                    "Depth \(result.depth[i]) at cell \(i)")
            }
        }
    }

    @Test(arguments: [SceneChoice.aquarium, .spheres])
    func sceneAdaptersAgreeUnderNonDefaultCameraPoses(choice: SceneChoice) throws {
        let renderer = try #require(SceneRenderer(device: device, pixelFormat: .bgra8Unorm))
        renderer.layout(pixels: CGSize(width: 640, height: 400), scale: 1)
        renderer.selectBackend(.gpu)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: 640, height: 400, mipmapped: false)
        descriptor.usage = .renderTarget
        let target = try #require(device.makeTexture(descriptor: descriptor))
        let queue = try #require(device.makeCommandQueue())
        let scene = try choice.make(
            cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7,
            options: SceneOptions(clock: .fixed(12 * 3600)))
        scene.advance(1.5)
        let adjustable = try #require(scene as? DevelopmentCameraScene)
        let cpu = try #require(scene.cpuBackend?.makeCPU())
        let authored = scene.cam
        for delta in [V3(0.2, 0.1, -1), V3(-0.3, -0.1, -2)] {
            let forward = norm(authored.fwd + authored.right * 0.03)
            let right = norm(simd_cross(forward, authored.up))
            adjustable.developmentCameraPose = CameraPose(
                position: authored.pos + delta, forward: forward, up: simd_cross(right, forward))
            _ = cpu.render(measure: false, profile: nil)
            try complete(drawOffscreen(renderer, scene, into: target))
            let textures = try #require(renderer.rasterTextures)
            let layers = try readOffscreen([textures.tags], queue: queue)
            let tags = layers[0].withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
            let buffer = cpu.output.buf
            var compared = 0
            for row in 1..<(scene.rows - 1) {
                for col in 1..<(scene.cols - 1) {
                    let i = row * scene.cols + col
                    guard buffer.mat[i] == 2 else { continue }
                    let tag = UInt32(buffer.oid[i]) << 8 | 2
                    // Exclude primitive silhouettes and one-cell detail strokes; those obey separate coverage rules.
                    let neighborhood = [-scene.cols, -1, 0, 1, scene.cols].map { i + $0 }
                    guard
                        neighborhood.allSatisfy({
                            buffer.mat[$0] == 2 && buffer.oid[$0] == buffer.oid[i]
                        })
                    else { continue }
                    compared += 1
                    #expect(tags[i] == tag)
                }
            }
            #expect(compared > 5)
        }
        adjustable.developmentCameraPose = nil
        try complete(drawOffscreen(renderer, scene, into: target))
        #expect(scene.cam == authored)
    }

    @Test func aquariumSurfacesAndBiasedDetailsShareDepthOrdering() throws {
        let camera = Camera(pos: .zero, focal: 1, aspect: 1)
        let triangle = [V3(0, 0, 0.06), V3(8, 0, 0.06), V3(0, 8, 0.06)].map { depthWorld($0, camera: camera) }
        let point = depthWorld(V3(2.5, 2.5, 0.055), camera: camera)
        let behind = CameraDepthDetail(
            a: SIMD4(point, 0), b: SIMD4(point, 0), parameterAndBias: SIMD4(0, 0, 0, 0.01), tag: 2 << 8 | 3)
        let front = CameraDepthDetail(
            a: SIMD4(point, 0), b: SIMD4(point, 0), parameterAndBias: SIMD4(0, 0, 0, -0.012), tag: 3 << 8 | 3)
        let lessBias = CameraDepthDetail(
            a: SIMD4(point, 0), b: SIMD4(point, 0), parameterAndBias: SIMD4(0, 0, 0, -0.008), tag: 4 << 8 | 3)
        let i = 2 * 8 + 2
        let surface = try cameraDepthDraw(scene: "Reef", camera: camera, triangles: [triangle], details: [behind])
        #expect(surface.tags[i] == 1 << 8 | 2)
        #expect(abs(surface.depth[i] - 0.06) < 0.000001)
        for details in [[front, lessBias, behind], [lessBias, behind, front]] {
            let result = try cameraDepthDraw(scene: "Reef", camera: camera, triangles: [triangle], details: details)
            #expect(result.tags[i] == 3 << 8 | 3)
            #expect(abs(result.depth[i] - 0.043) < 0.000001)
        }
    }

    @Test func longReefDetailKeepsVisibleSamples() throws {
        let camera = Camera(pos: .zero, focal: 1, aspect: 1)
        let a = V3(-5000.5, 1.5, 1), b = V3(2.5, 1.5, 1)
        let detail = CameraDepthDetail(
            a: SIMD4(depthWorld(a, camera: camera), 0), b: SIMD4(depthWorld(b, camera: camera), 0),
            parameterAndBias: .zero, tag: 1)
        let gpu = try cameraDepthDraw(scene: "Reef", camera: camera, triangles: [], details: [detail])
        let cpu = CellBuffer(cols: 8, rows: 8, depth: .reciprocal, range: ReefScene.rasterRange)
        CameraRaster(buffer: cpu, camera: camera).stroke(a, b, .one, mat: 1, oid: 0)
        let expected = [8, 9, 10]
        #expect(gpu.tags.indices.filter { gpu.tags[$0] != 0 } == expected)
        #expect(cpu.mat.indices.filter { cpu.mat[$0] != 0 } == expected)
    }

    @Test func reefDetailsUseGeometricDepthBeforeBiasAndClipping() throws {
        let camera = Camera(pos: .zero, focal: 1, aspect: 1)
        let a = depthWorld(V3(1, 1, 1), camera: camera), b = depthWorld(V3(5, 1, 9), camera: camera)
        let segment = CameraDepthDetail(
            a: SIMD4(a, 0), b: SIMD4(b, 1), parameterAndBias: SIMD4(0, 0, 0, 0.01), tag: 7 << 8 | 3)
        let output = try cameraDepthDraw(scene: "Reef", camera: camera, triangles: [], details: [segment])
        #expect(output.tags[11] == 7 << 8 | 3)
        #expect(abs(output.depth[11] - 1.81) < 0.000001)
        for (za, zb) in [(Float(0.025), Float(0.075)), (48, 96)] {
            let start = depthWorld(V3(1.25, 1.25, za), camera: camera)
            let end = depthWorld(V3(5.25, 1.25, zb), camera: camera)
            let detail = CameraDepthDetail(
                a: SIMD4(start, 0), b: SIMD4(end, 1), parameterAndBias: .zero, tag: 7 << 8 | 3)
            let result = try cameraDepthDraw(scene: "Reef", camera: camera, triangles: [], details: [detail])
            let buffer = CellBuffer(
                cols: 8, rows: 8, depth: camera.orthographic ? .linear : .reciprocal, range: RasterRange(far: 64))
            let raster = CameraRaster(buffer: buffer, camera: camera)
            let (a, b) = try #require(
                raster.segment(
                    Vtx(s: raster.project(start), lum: 0, p: .zero), Vtx(s: raster.project(end), lum: 1, p: .zero)))
            buffer.thread(a.s, b.s, mat: 3, oid: 7, lumA: a.lum, lumB: b.lum, par: .zero, bias: 0)
            #expect(buffer.mat.contains(3))
            for i in buffer.mat.indices {
                #expect((buffer.mat[i] != 0) == (result.tags[i] != 0))
                if buffer.mat[i] != 0 { #expect(abs(buffer.linearDepth(at: i) - result.depth[i]) < 0.00001) }
            }
        }
        for (z, bias, visible) in [
            (Float(0.045), Float(0.01), false), (0.05, -0.012, true), (0.055, -0.012, true),
            (63.999, 0.01, true), (64.01, -1, false),
        ] {
            let point = depthWorld(V3(2, 2, z), camera: camera)
            let detail = CameraDepthDetail(
                a: SIMD4(point, 1), b: SIMD4(point, 1), parameterAndBias: SIMD4(0, 0, 0, bias), tag: 1)
            let result = try cameraDepthDraw(scene: "Reef", camera: camera, triangles: [], details: [detail])
            #expect(result.tags.contains { $0 != 0 } == visible)
        }
    }
}
