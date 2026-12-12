import Metal
import Foundation
import simd

class SpheresScene {
    static let groundColor = rgb(104, 111, 126)
    static let light = norm(V3(-0.55, 0.8, 0.45))
    let cols, rows: Int
    private let authoredCamera: Camera
    static let rasterRange = RasterRange(far: 64)
    var developmentCameraPose: CameraPose?
    var cam: Camera { developmentCameraPose?.applying(to: authoredCamera) ?? authoredCamera }
    private let world: SpheresWorld?
    var time: Float { world.map { Float($0.tick) / 60 } ?? 0 }

    init(cols: Int, rows: Int, cellAspect: Float, world: SpheresWorld? = nil, projection: V3? = nil) {
        self.world = world
        self.cols = cols
        self.rows = rows
        let position = V3(0, 2.5, 6.5)
        let forward = norm(V3(0, 0.8, 0) - position)
        authoredCamera = Camera(
            pos: position, right: V3(1, 0, 0), up: simd_cross(V3(1, 0, 0), forward), fwd: forward,
            focal: projection?.z ?? min(Float(rows) * 1.45, Float(cols) / cellAspect), aspect: cellAspect,
            cx: projection?.x ?? (Float(cols) * 0.5), cy: projection?.y ?? (Float(rows) * 0.5),
            orthographic: world != nil)
    }

    func center(at index: Int) -> V3 {
        if let world { return world.centers[index] }
        let ball = SphereBall.defaults[index]
        return ball.center + V3(0.22 * sin(0.27 * time + ball.center.x), 0, 0)
    }
}

final class SpheresIndependentScene: SpheresScene, DevelopmentCameraScene, IndependentScene {
    var materialEdits: SpheresMaterialEdits?
    var lightingEdits: SpheresLightingEdits?
    private var localTime: Float = 0
    override var time: Float { localTime }
    func advanceLive(elapsed: Double, playbackRate: Double) { advance(Float(elapsed * playbackRate)) }
    func advance(_ dt: Float) { localTime += dt }
}

extension SpheresScene: RenderScene, CPURasterScene, MetalRasterScene {
    var cpuBackend: CPURasterScene? { self }
    var gpuBackend: MetalRasterScene? { self }
    var style: ASCIICompositeStyle {
        ASCIICompositeStyle(top: V3(0.025, 0.025, 0.032), bottom: V3(0.008, 0.008, 0.012), glowStrength: 0.22)
    }
    var debugDescription: String { String(format: "t=%.1f, three spheres", time) }
    func makeCPU() -> CPURasterAdapter { SpheresCPU(scene: self) }
    func makeGPU(device: MTLDevice, library: MTLLibrary) throws -> MetalRasterAdapter {
        try SpheresGPU(scene: self, device: device, library: library, extendedRange: false)
    }

    func makeGPU(device: MTLDevice, library: MTLLibrary, extendedRange: Bool) throws -> MetalRasterAdapter {
        try SpheresGPU(scene: self, device: device, library: library, extendedRange: extendedRange)
    }
}
