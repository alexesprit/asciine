import Metal
import QuartzCore

final class SpheresGPU: MetalRasterAdapter, RasterGridFrame {
    let scene: SpheresScene
    let draws: SphereDraws
    let raster: MTLRenderPipelineState
    let resolve: MTLComputePipelineState
    var scenePreparationTime: CFTimeInterval { 0 }

    init(scene: SpheresScene, device: MTLDevice, library: MTLLibrary) throws {
        self.scene = scene
        guard let draws = SphereDraws(device: device, scene: scene)
        else { throw GridSetupError() }
        self.draws = draws
        resolve = try library.computePipeline("sphere_resolve")
        raster = try gridPipeline("sphere", device: device, library: library)
    }

    func prepare(
        command _: MTLCommandBuffer, timings _: GPUStageTimings?, measureGeometry _: Bool, collectStatus _: Bool,
        cpuProfile _: CPUFrameProfile?
    ) -> RasterGridFrame? { self }

    func draw(on encoder: MTLRenderCommandEncoder) {
        encoder.setRenderPipelineState(raster)
        draws.encode(scene: scene, on: encoder)
    }

    func bindResolve(_: MTLComputeCommandEncoder) {}
}
