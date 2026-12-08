import Metal
import simd

/// Per-view framing and rendering state.
final class ReefScene {
    let world: ReefWorld
    let style = ASCIICompositeStyle(
        top: V3(0.016, 0.026, 0.050), bottom: V3(0.004, 0.006, 0.012), glowStrength: 0.34)
    let cols: Int
    let rows: Int
    private(set) var cam = Camera()
    private var startedLive = false
    init(cols: Int, rows: Int, cellAspect: Float, seed: UInt64) {
        self.cols = cols
        self.rows = rows

        // Fit the view: a landscape screen shows more water to the sides,
        // a portrait one more water above.
        let gridAspect = Float(self.cols) / (Float(self.rows) * cellAspect)
        let visW, visH: Float
        let landscape = gridAspect >= 2.5 / 2.35
        if landscape {
            visH = 2.35
            visW = visH * gridAspect
        } else {
            visW = 2.5
            visH = visW / gridAspect
        }
        let horizon: Float = landscape ? 0.69 : 0.74
        cam.aspect = cellAspect
        cam.focal = Float(self.rows) * cam.pos.z / visH
        cam.cx = Float(self.cols) / 2
        cam.cy = Float(self.rows) * horizon
        world = ReefWorld(
            width: visW, height: visH, top: cam.pos.y + horizon * visH, eye: cam.pos,
            landscape: landscape, seed: seed)
        updateCamera()
    }

    private func updateCamera() {
        // The eye drifts a little, enough for the layers to slide over each other.
        cam.pos.x = 0.22 * sin(world.time * 0.045)
        cam.pos.y = 0.45 + 0.03 * sin(world.time * 0.037)
    }

    static let countLabel = "chars"

    var status: SceneStatus? {
        SceneStatus(
            fields: [
                .init(label: "tail", value: world.fish.hz, precision: 1, unit: " Hz"),
                .init(label: "speed", value: world.fish.speed, precision: 2, unit: ""),
            ])
    }

}

extension ReefScene: IndependentScene, CPURasterScene, MetalRasterScene {
    var cpuBackend: CPURasterScene? { self }
    var gpuBackend: MetalRasterScene? { self }
    var time: Float { world.time }
    var debugDescription: String {
        let f = world.fish
        return String(
            format: "t=%.1f pos=(%.2f, %.2f, %.2f) yaw=%.0f° pitch=%.0f° speed=%.2f",
            time, f.pos.x, f.pos.y, f.pos.z, f.yaw * 180 / .pi, f.pitch * 180 / .pi, f.speed)
    }
    func advance(_ dt: Float) {
        world.advance(dt)
        updateCamera()
    }
    func advanceLive(elapsed: Double, playbackRate: Double) {
        if !startedLive {
            startedLive = true
            world.scatterFish()
        }
        advance(LiveStep.simulationDelta(elapsed: elapsed, playbackRate: playbackRate))
    }
    func makeCPU() -> CPURasterAdapter { ReefCPU(scene: self) }
    func makeGPU(device: MTLDevice, library: MTLLibrary) throws -> MetalRasterAdapter {
        try ReefGPU(device: device, scene: self, library: library)
    }
}
