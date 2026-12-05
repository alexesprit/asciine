import Metal
import QuartzCore

struct FrameTimings {
    let geometry: CFTimeInterval
    let resolve: CFTimeInterval
    let glow: CFTimeInterval
    let packing: CFTimeInterval
}

protocol SceneCPU: AnyObject {
    var output: CPUGrid { get }
    var hudCounter: HUDCounter<UInt32>? { get }
    func render(measure: Bool, profile: CPUFrameProfile?) -> (geometry: Double, resolve: Double)
}

protocol SceneGPU {
    var scenePreparationTime: CFTimeInterval { get }
    func prepare(
        command: MTLCommandBuffer, timings: GPUStageTimings?, measureGeometry: Bool, collectStatus: Bool,
        cpuProfile: CPUFrameProfile?
    ) -> GridFrame?
}

protocol RenderScene: AnyObject {
    var cols: Int { get }
    var rows: Int { get }
    var cam: Camera { get }
    var time: Float { get }
    var style: ASCIICompositeStyle { get }
    var debugDescription: String { get }
    var status: SceneStatus? { get }
    var cpuBackend: CPUScene? { get }
    var gpuBackend: GPUScene? { get }
}

extension IndependentScene {
    func configure(_: SceneOptions) {}
    func reframed(cols _: Int, rows _: Int, cellAspect _: Float) -> IndependentScene? { nil }
}

protocol IndependentScene: RenderScene {
    func configure(_ options: SceneOptions)
    /// Return a new projection of this simulation, or request fresh construction.
    func reframed(cols: Int, rows: Int, cellAspect: Float) -> IndependentScene?
    func advance(_ dt: Float)
}

protocol CPUScene {
    func makeCPU() -> SceneCPU
}

protocol GPUScene {
    var program: GridProgram { get }
    func makeGPU(device: MTLDevice, library: MTLLibrary) throws -> SceneGPU
}

final class GridProgram {
    let source: String
    init(source: String) { self.source = source }
}

extension RenderScene {
    var status: SceneStatus? { nil }
}

extension SceneCPU {
    var hudCounter: HUDCounter<UInt32>? { nil }
}
