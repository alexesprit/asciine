import Metal
import QuartzCore

final class SpheresGPU: MetalRasterAdapter, RasterGridFrame {
    let scene: SpheresScene
    let draws: SphereDraws
    let raster: MTLRenderPipelineState
    var rasterDepth: MetalRasterDepth {
        MetalRasterDepth(range: SpheresScene.rasterRange, orthographic: scene.cam.orthographic)
    }
    let resolve: MTLComputePipelineState
    var scenePreparationTime: CFTimeInterval { 0 }

    init(scene: SpheresScene, device: MTLDevice, library: MTLLibrary, extendedRange: Bool) throws {
        self.scene = scene
        guard let draws = SphereDraws(device: device)
        else { throw GridSetupError() }
        self.draws = draws
        resolve = try library.computePipeline("sphere_resolve", extendedRange: extendedRange)
        raster = try gridPipeline("sphere", device: device, library: library)
    }

    func prepare(
        command _: MTLCommandBuffer, timings _: GPUStageTimings?, measureGeometry _: Bool, collectStatus _: Bool,
        cpuProfile _: CPUFrameProfile?
    ) -> RasterGridFrame? { self }

    func draw(on encoder: MTLRenderCommandEncoder) {
        encoder.setRenderPipelineState(raster)
        draws.encode(scene: scene, depth: rasterDepth, on: encoder)
    }

    func bindResolve(_: MTLComputeCommandEncoder) {}
}
