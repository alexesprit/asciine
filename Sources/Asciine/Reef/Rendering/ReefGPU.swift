import Metal
import QuartzCore

// Layout matches Metal's ResolveUniforms. Shaders read these fields directly.
private struct ReefUniforms {
    // periphery:ignore
    var width: UInt32 = 0
    // periphery:ignore
    var height: UInt32 = 0
    // periphery:ignore
    var countStatus: UInt32 = 0
    var camera: SIMD4<Float> = .zero
    // periphery:ignore
    var grid: SIMD4<Float> = .zero
    // periphery:ignore
    var sand: SIMD4<Float> = .zero
    // periphery:ignore
    var light: SIMD4<Float> = .zero
    // periphery:ignore
    var anemone: SIMD4<Float> = .zero
    // periphery:ignore
    var anemoneTip: SIMD4<Float> = .zero
    // periphery:ignore
    var right: SIMD4<Float> = .zero
    // periphery:ignore
    var up: SIMD4<Float> = .zero
    var forward: SIMD4<Float> = .zero
    var keyDirection, sideDirection, colorGain: SIMD4<Float>
    var depth: SIMD4<Float> = .zero
}

struct GridDrawBuffers {
    // Vertex slot 1 reads 32-byte surfaces or 64-byte details, both starting at offset zero.
    // Indices cover the combined triangle mesh. The first four layout words drive the strip draw.
    let surfaces, indices, details, drawLayout: MTLBuffer
}

final class ReefGPU: MetalRasterAdapter, RasterGridFrame {
    let scene: ReefScene
    private let surfacePipeline, detailPipeline: MTLRenderPipelineState
    private let pose, generate: MTLComputePipelineState
    let resolve: MTLComputePipelineState
    let rasterDepth = MetalRasterDepth(range: ReefScene.rasterRange, surfaceMaximum: 0.5)
    private let geometry: ReefGPUFrameGeometry
    private let statusCount: MTLBuffer
    private let clamStrokes: MTLBuffer
    private let baseSurfaces, baseIndices: MTLBuffer

    // Matches the scene shader's Surface layout.
    private struct BaseSurface {
        // periphery:ignore - Read by the Metal surface vertex shader.
        let positionAndLight: SIMD4<Float>
        // periphery:ignore - Read by the Metal surface vertex shader.
        let parameterAndTag: SIMD4<Float>
    }
    private(set) var scenePreparationTime: CFTimeInterval = 0

    // Metal reads this as the Reef detail vertex shader's Detail struct.
    private struct ClamStroke {
        let a, b, colorAndBias: SIMD4<Float>
        let tag: UInt32 = UInt32(Mat.direct)
    }

    private var uniforms = ReefUniforms(keyDirection: .zero, sideDirection: .zero, colorGain: .zero)
    var hudCounter: HUDCounter<MTLBuffer>? { (ReefScene.countLabel, statusCount) }

    func bindResolve(_ enc: MTLComputeCommandEncoder) {
        enc.setBytes(&uniforms, length: MemoryLayout<ReefUniforms>.stride, index: 0)
        enc.setBuffer(statusCount, offset: 0, index: 1)
    }

    func draw(on raster: MTLRenderCommandEncoder) {
        raster.setVertexBytes(&uniforms, length: MemoryLayout<ReefUniforms>.stride, index: 0)
        let draws = geometry.drawBuffers
        rasterDepth.setViewport(on: raster, width: scene.cols, height: scene.rows, surface: true)
        raster.setRenderPipelineState(surfacePipeline)
        var projection = gridProjection(scene.cam, cols: scene.cols, rows: scene.rows)
        raster.setVertexBytes(&projection, length: MemoryLayout.size(ofValue: projection), index: 2)
        raster.setVertexBuffer(draws.surfaces, offset: 0, index: 1)
        raster.drawTriangles(indices: draws.indices, range: 0..<(draws.indices.length / MemoryLayout<UInt32>.stride))
        raster.setVertexBuffer(baseSurfaces, offset: 0, index: 1)
        raster.drawTriangles(indices: baseIndices, range: 0..<(baseIndices.length / MemoryLayout<UInt32>.stride))
        rasterDepth.setViewport(on: raster, width: scene.cols, height: scene.rows, surface: false)
        raster.setRenderPipelineState(detailPipeline)
        var depth = rasterDepth.shaderParameters
        raster.setFragmentBytes(&depth, length: MemoryLayout.size(ofValue: depth), index: 0)
        raster.setVertexBuffer(draws.details, offset: 0, index: 1)
        raster.drawPrimitives(type: .triangleStrip, indirectBuffer: draws.drawLayout, indirectBufferOffset: 0)
        raster.setVertexBuffer(clamStrokes, offset: 0, index: 1)
        raster.drawPrimitives(
            type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: ReefClamShape.strokeCount)
    }

    init(device: MTLDevice, scene: ReefScene, library: MTLLibrary, extendedRange: Bool) throws {
        self.scene = scene
        surfacePipeline = try gridPipeline("reef_surface", device: device, library: library)
        detailPipeline = try gridPipeline("reef_detail", device: device, library: library)
        guard MemoryLayout<ReefUniforms>.stride == 224,
            MemoryLayout<ReefUniforms>.offset(of: \.camera) == 16,
            MemoryLayout<ReefUniforms>.offset(of: \.forward) == 144,
            MemoryLayout<ReefUniforms>.offset(of: \.colorGain) == 192,
            MemoryLayout<ReefUniforms>.offset(of: \.depth) == 208
        else { throw SetupError.incompatibleUniformLayout }
        guard ReefGPUFrameGeometry.matchesShaderLayout, MemoryLayout<ClamStroke>.stride == 64,
            MemoryLayout<ClamStroke>.offset(of: \.a) == 0,
            MemoryLayout<ClamStroke>.offset(of: \.b) == 16,
            MemoryLayout<ClamStroke>.offset(of: \.colorAndBias) == 32,
            MemoryLayout<ClamStroke>.offset(of: \.tag) == 48
        else { throw SetupError.incompatibleGeometryLayout }

        pose = try library.computePipeline("reef_pose")
        generate = try library.computePipeline("reef_geometry")
        resolve = try library.computePipeline("reef_resolve", extendedRange: extendedRange)
        guard let geometry = ReefGPUFrameGeometry(device: device),
            let statusCount = device.makeBuffer(length: 4, options: .storageModePrivate),
            let clamStrokes = device.makeBuffer(
                length: ReefClamShape.strokeCount * MemoryLayout<ClamStroke>.stride,
                options: [.storageModeShared, .cpuCacheModeWriteCombined])
        else { throw SetupError.allocationFailed }
        let anemone = scene.world.anemone
        let base = anemone.base
        let vertexCount = base.vertices.count + anemone.crevice.count
        let indices = base.indices + anemone.crevice.indices.map { UInt32(base.vertices.count + $0) }
        guard
            let baseSurfaces = device.makeBuffer(
                length: vertexCount * MemoryLayout<BaseSurface>.stride,
                options: [.storageModeShared, .cpuCacheModeWriteCombined]),
            let baseIndices = indices.withUnsafeBytes({ bytes in
                device.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
            })
        else { throw SetupError.allocationFailed }
        self.baseSurfaces = baseSurfaces
        self.baseIndices = baseIndices
        self.geometry = geometry
        self.statusCount = statusCount
        self.clamStrokes = clamStrokes
    }

    private enum SetupError: Error {
        case incompatibleUniformLayout, incompatibleGeometryLayout
        case allocationFailed
    }

    func prepare(
        command: MTLCommandBuffer, timings: GPUStageTimings?,
        measureGeometry: Bool, collectStatus: Bool, cpuProfile: CPUFrameProfile?
    ) -> RasterGridFrame? {
        let start = measureGeometry ? CACurrentMediaTime() : 0
        let geometryStart = cpuProfile != nil ? threadCPUTime() : 0
        let preparationStart = cpuProfile != nil ? threadCPUTime() : 0
        guard var frame = geometry.prepare(scene.world) else { return nil }
        if let cpuProfile {
            cpuProfile.geometry += preparationStart - geometryStart
            cpuProfile.preparation += threadCPUTime() - preparationStart
        }

        let uniformStart = cpuProfile != nil ? threadCPUTime() : 0
        let cam = scene.cam, palette = scene.world.palette, environment = scene.environment
        func vector(_ v: V3, _ w: Float = 0) -> SIMD4<Float> { SIMD4(v.x, v.y, v.z, w) }
        let strokes = clamStrokes.contents().bindMemory(to: ClamStroke.self, capacity: ReefClamShape.strokeCount)
        let anemone = scene.world.anemone
        let base = anemone.base
        let surfaces = baseSurfaces.contents().bindMemory(
            to: BaseSurface.self, capacity: base.vertices.count + anemone.crevice.count)
        for (i, vertex) in base.vertices.enumerated() {
            let light = AnemoneBase.light(
                normal: vertex.normal, direction: environment.sideDirection, depth: cam.project(vertex.position).z)
            surfaces[i] = BaseSurface(
                positionAndLight: vector(vertex.position, light), parameterAndTag: SIMD4(0, 0, 0, Float((99 << 8) | 3)))
        }
        let rockTag = Float((UInt32(AnemoneCrevice.owner) << 8) | UInt32(Mat.crevice))
        let rockTint = vector(palette.crevice, rockTag)
        for (i, vertex) in anemone.crevice.enumerated() {
            let light = AnemoneCrevice.light(
                normal: vertex.normal, direction: environment.sideDirection, depth: cam.project(vertex.position).z)
            surfaces[base.vertices.count + i] = BaseSurface(
                positionAndLight: vector(vertex.position, light), parameterAndTag: rockTint)
        }
        var stroke = 0
        ReefClamShape.draw(scene.world.clam) { a, b, color in
            strokes[stroke] = ClamStroke(a: vector(a), b: vector(b), colorAndBias: vector(color))
            stroke += 1
        }
        uniforms = ReefUniforms(
            width: UInt32(scene.cols), height: UInt32(scene.rows), countStatus: collectStatus ? 1 : 0,
            camera: vector(cam.pos, cam.focal), grid: SIMD4(cam.cx, cam.cy, cam.aspect, scene.world.time),
            sand: vector(palette.sand, scene.world.anemone.rx), light: vector(palette.light),
            anemone: vector(palette.anemone), anemoneTip: vector(palette.anemoneTip),
            right: vector(cam.right), up: vector(cam.up), forward: vector(cam.fwd),
            keyDirection: vector(environment.direction), sideDirection: vector(environment.sideDirection),
            colorGain: vector(environment.rasterGain), depth: rasterDepth.shaderParameters)
        if let cpuProfile { cpuProfile.preparation += threadCPUTime() - uniformStart }
        scenePreparationTime = measureGeometry ? CACurrentMediaTime() - start : 0

        func dispatchGeometry(
            _ stage: GPUStageTimings.Stage, _ pipeline: MTLComputePipelineState,
            work: Int, bind: (MTLComputeCommandEncoder) -> Void
        ) -> Bool {
            let encoder =
                timings?.atStageBoundary == true
                ? timings?.makeEncoder(command, stage: stage, start: true, end: true)
                : command.makeComputeCommandEncoder()
            guard let encoder else { return false }
            encoder.label = stage.title
            encoder.setComputePipelineState(pipeline)
            encoder.setBytes(&uniforms, length: MemoryLayout<ReefUniforms>.stride, index: 0)
            encoder.setBytes(&frame, length: MemoryLayout<ReefGPUFrameGeometry.Frame>.stride, index: 1)
            bind(encoder)
            let width = pipeline.threadExecutionWidth
            timings?.sampleCompute(encoder, stage: stage, end: false)
            encoder.dispatchThreadgroups(
                MTLSize(width: (work + width - 1) / width, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: width, height: 1, depth: 1))
            timings?.sampleCompute(encoder, stage: stage, end: true)
            encoder.endEncoding()
            return true
        }
        guard
            dispatchGeometry(
                .geometry, pose, work: geometry.poseCount,
                bind: { encoder in
                    geometry.bindPose(encoder)
                    encoder.setBuffer(statusCount, offset: 0, index: 4)
                }),
            dispatchGeometry(
                .lighting, generate, work: geometry.workCount,
                bind: geometry.bindGeometry)
        else { return nil }

        return self
    }
}
