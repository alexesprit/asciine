import Metal
import QuartzCore

struct FrameTimings {
    let geometry: CFTimeInterval
    let resolve: CFTimeInterval
    let glow: CFTimeInterval
    let packing: CFTimeInterval
}

protocol CPURasterAdapter: AnyObject {
    var output: CPUGrid { get }
    var hudCounter: HUDCounter<UInt32>? { get }
    func render(measure: Bool, profile: CPUFrameProfile?) -> (geometry: Double, resolve: Double)
}

protocol MetalRasterAdapter {
    var scenePreparationTime: CFTimeInterval { get }
    func prepare(
        command: MTLCommandBuffer, timings: GPUStageTimings?, measureGeometry: Bool, collectStatus: Bool,
        cpuProfile: CPUFrameProfile?
    ) -> RasterGridFrame?
}

protocol RenderScene: AnyObject {
    var cols: Int { get }
    var rows: Int { get }
    var cam: Camera { get }
    var time: Float { get }
    var style: ASCIICompositeStyle { get }
    var debugDescription: String { get }
    var status: SceneStatus? { get }
    var cpuBackend: CPURasterScene? { get }
    var gpuBackend: MetalRasterScene? { get }
    var pathTracing: PathTracingScene? { get }
}

enum LiveStep {
    // At 60 Hz a stalled stateful simulation resumes with at most six ticks.
    static let maximumTicks = 6
    static let maximumSeconds = Double(maximumTicks) / 60
}

extension IndependentScene {
    func advanceLive(elapsed: Double) { advance(Float(min(max(elapsed, 0), LiveStep.maximumSeconds))) }

    // Retain the established rollover for worlds accumulating Float simulation time.
    var needsRestart: Bool { time > 6 * 3600 }

    func configure(_: SceneOptions) {}
    func reframed(cols _: Int, rows _: Int, cellAspect _: Float) -> IndependentScene? { nil }
}

protocol IndependentScene: RenderScene {
    var needsRestart: Bool { get }
    func advanceLive(elapsed: Double)
    func configure(_ options: SceneOptions)
    /// Return a new projection of this simulation, or request fresh construction.
    func reframed(cols: Int, rows: Int, cellAspect: Float) -> IndependentScene?
    func advance(_ dt: Float)
}

protocol CPURasterScene {
    func makeCPU() -> CPURasterAdapter
}

protocol MetalRasterScene {
    var program: GridProgram { get }
    func makeGPU(device: MTLDevice, library: MTLLibrary) throws -> MetalRasterAdapter
}

protocol PathTracingScene {
    func makeTraceInput(device: MTLDevice) throws -> TraceScene
}

final class GridProgram {
    let libraryName: String
    init(libraryName: String) {
        if #available(macOS 15, *) {
            self.libraryName = libraryName
        } else {
            self.libraryName = libraryName + "-legacy"
        }
    }
}

extension RenderScene {
    var status: SceneStatus? { nil }
    var pathTracing: PathTracingScene? { nil }
}

extension CPURasterAdapter {
    var hudCounter: HUDCounter<UInt32>? { nil }
}
