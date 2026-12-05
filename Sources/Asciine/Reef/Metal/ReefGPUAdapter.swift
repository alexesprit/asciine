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
    // periphery:ignore - Reserved slot in the Metal buffer layout.
    var unused: UInt32 = 0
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
}

struct GridDrawBuffers {
    // Vertex slot 1 reads 32-byte surfaces or 64-byte details, both starting at offset zero.
    // Indices cover the combined triangle mesh. The first four layout words drive the strip draw.
    let surfaces, indices, details, drawLayout: MTLBuffer
}

final class ReefGPUAdapter: SceneGPU, GridFrame {
    let scene: ReefScene
    private let surfacePipeline, detailPipeline: MTLRenderPipelineState
    private let pose, generate: MTLComputePipelineState
    let resolve: MTLComputePipelineState
    private let geometry: GPUGeometry
    private let statusCount: MTLBuffer
    private(set) var scenePreparationTime: CFTimeInterval = 0

    private var uniforms = ReefUniforms()
    var hudCounter: HUDCounter<MTLBuffer>? { (ReefScene.countLabel, statusCount) }

    func bindResolve(_ enc: MTLComputeCommandEncoder) {
        enc.setBytes(&uniforms, length: MemoryLayout<ReefUniforms>.stride, index: 0)
        enc.setBuffer(statusCount, offset: 0, index: 1)
    }

    func draw(on raster: MTLRenderCommandEncoder) {
        raster.setVertexBytes(&uniforms, length: MemoryLayout<ReefUniforms>.stride, index: 0)
        let draws = geometry.drawBuffers
        raster.setRenderPipelineState(surfacePipeline)
        raster.setVertexBuffer(draws.surfaces, offset: 0, index: 1)
        raster.drawIndexedPrimitives(
            type: .triangle, indexCount: draws.indices.length / MemoryLayout<UInt32>.stride,
            indexType: .uint32, indexBuffer: draws.indices, indexBufferOffset: 0)
        raster.setRenderPipelineState(detailPipeline)
        raster.setVertexBuffer(draws.details, offset: 0, index: 1)
        raster.drawPrimitives(type: .triangleStrip, indirectBuffer: draws.drawLayout, indirectBufferOffset: 0)
    }

    init(device: MTLDevice, scene: ReefScene, library: MTLLibrary) throws {
        self.scene = scene
        surfacePipeline = try gridPipeline("reef_surface", device: device, library: library)
        detailPipeline = try gridPipeline("reef_detail", device: device, library: library)
        guard MemoryLayout<ReefUniforms>.stride == 160,
            MemoryLayout<ReefUniforms>.offset(of: \.camera) == 16,
            MemoryLayout<ReefUniforms>.offset(of: \.forward) == 144
        else { throw SetupError.incompatibleUniformLayout }
        guard GPUGeometry.matchesShaderLayout else { throw SetupError.incompatibleGeometryLayout }

        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else { throw SetupError.missingFunction(name) }
            return try device.makeComputePipelineState(function: function)
        }
        pose = try pipeline("reef_pose")
        generate = try pipeline("reef_geometry")
        resolve = try pipeline("reef_resolve")
        guard let geometry = GPUGeometry(device: device),
            let statusCount = device.makeBuffer(length: 4, options: .storageModePrivate)
        else { throw SetupError.allocationFailed }
        self.geometry = geometry
        self.statusCount = statusCount
    }

    private enum SetupError: Error {
        case incompatibleUniformLayout, incompatibleGeometryLayout
        case missingFunction(String), allocationFailed
    }

    func prepare(
        command: MTLCommandBuffer, timings: GPUStageTimings?,
        measureGeometry: Bool, collectStatus: Bool, cpuProfile: CPUFrameProfile?
    ) -> GridFrame? {
        let start = measureGeometry ? CACurrentMediaTime() : 0
        let geometryStart = cpuProfile != nil ? threadCPUTime() : 0
        scene.updateCamera()
        let preparationStart = cpuProfile != nil ? threadCPUTime() : 0
        guard var frame = geometry.prepare(scene.world) else { return nil }
        if let cpuProfile {
            cpuProfile.geometry += preparationStart - geometryStart
            cpuProfile.preparation += threadCPUTime() - preparationStart
        }

        let uniformStart = cpuProfile != nil ? threadCPUTime() : 0
        let cam = scene.cam, palette = scene.world.palette
        func vector(_ v: V3, _ w: Float = 0) -> SIMD4<Float> { SIMD4(v.x, v.y, v.z, w) }
        uniforms = ReefUniforms(
            width: UInt32(scene.cols), height: UInt32(scene.rows), countStatus: collectStatus ? 1 : 0,
            camera: vector(cam.pos, cam.focal), grid: SIMD4(cam.cx, cam.cy, cam.aspect, scene.world.time),
            sand: vector(palette.sand, scene.world.anemone.rx), light: vector(palette.light),
            anemone: vector(palette.anemone), anemoneTip: vector(palette.anemoneTip),
            right: vector(cam.right), up: vector(cam.up), forward: vector(cam.fwd))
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
            encoder.setBytes(&frame, length: MemoryLayout<GPUGeometry.Frame>.stride, index: 1)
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
