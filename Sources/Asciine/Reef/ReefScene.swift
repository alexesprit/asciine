import Foundation
import Metal
import simd

/// Per-view framing and rendering state.
final class ReefScene {
    let world: ReefWorld
    private let waterVariation: ReefWaterVariation
    var waterBackdrop: ReefWaterVariation.Sample {
        let sample = waterVariation.sample(at: Double(world.elapsedTicks) / ReefWorld.ticksPerSecond)
        return ReefWaterVariation.Sample(
            strength: sample.strength * diagnostics.backgroundVariation, blueBias: sample.blueBias)
    }
    var style: ASCIICompositeStyle {
        ASCIICompositeStyle(
            top: environment.skyTop * diagnostics.background, bottom: environment.skyBottom * diagnostics.background,
            glowStrength: 0.34 * diagnostics.glow)
    }
    private(set) var diagnostics = ReefRenderParameters()
    private(set) var environment: ReefEnvironment
    private(set) var environmentRevision: UInt64 = 0
    private(set) var pigmentRevision: UInt64 = 0
    private(set) var appearanceRevision: UInt64 = 0
    private(set) var civilClock: SceneClock.Progress
    private var elapsedClockTime: Double = 0
    private let now: () -> Date
    let cols: Int
    let rows: Int
    private var authoredCamera = Camera()
    static let rasterRange = RasterRange(far: 64)
    var developmentCameraPose: CameraPose?
    var cam: Camera { developmentCameraPose?.applying(to: authoredCamera) ?? authoredCamera }
    private var startedLive = false
    init(
        cols: Int, rows: Int, cellAspect: Float, seed: UInt64, clock: SceneClock = .local,
        now: @escaping () -> Date = Date.init
    ) {
        let civilClock = SceneClock.Progress(clock, now: now, fractionalLocalTime: true)
        self.civilClock = civilClock
        environment = .timed(seconds: civilClock.civilSeconds)
        waterVariation = ReefWaterVariation(seed: seed)
        self.now = now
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
        authoredCamera.aspect = cellAspect
        authoredCamera.focal = Float(self.rows) * authoredCamera.pos.z / visH
        authoredCamera.cx = Float(self.cols) / 2
        authoredCamera.cy = Float(self.rows) * horizon
        world = ReefWorld(
            width: visW, height: visH, top: authoredCamera.pos.y + horizon * visH, eye: authoredCamera.pos,
            landscape: landscape, seed: seed)
        updateCamera()
    }

    func configureDiagnostics(_ overrides: ReefRenderParameters) {
        if overrides.sandRamp != diagnostics.sandRamp { appearanceRevision += 1 }
        if overrides.directional != diagnostics.directional || overrides.sky != diagnostics.sky
            || overrides.waves != diagnostics.waves || overrides.keySide != diagnostics.keySide
        {
            environmentRevision += 1
        }
        if overrides.anemone != diagnostics.anemone || overrides.sand != diagnostics.sand
            || overrides.fishChroma != diagnostics.fishChroma
            || overrides.anemoneBody != diagnostics.anemoneBody || overrides.anemoneTip != diagnostics.anemoneTip
            || overrides.sandWarmth != diagnostics.sandWarmth
        {
            pigmentRevision += 1
        }
        diagnostics = overrides
    }

    private func updateEnvironment() {
        environment = .timed(seconds: civilClock.civilSeconds)
    }

    func configureClock(frozen: Bool, speed: Float) {
        let previous = civilClock.civilSeconds
        civilClock.setFrozen(frozen, at: elapsedClockTime, now: now)
        civilClock.setSpeed(speed, at: elapsedClockTime)
        if previous != civilClock.civilSeconds {
            environmentRevision += 1
            updateEnvironment()
        }
    }

    private func updateCamera() {
        // The eye drifts a little, enough for the layers to slide over each other.
        authoredCamera.pos.x = 0.22 * sin(world.time * 0.045)
        authoredCamera.pos.y = 0.45 + 0.03 * sin(world.time * 0.037)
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

extension ReefScene: DevelopmentCameraScene, IndependentScene, CPURasterScene, MetalRasterScene {
    var cpuBackend: CPURasterScene? { self }
    var gpuBackend: MetalRasterScene? { self }
    var time: Float { world.time }
    var debugDescription: String {
        let f = world.fish
        return String(
            format: "t=%.1f pos=(%.2f, %.2f, %.2f) yaw=%.0f° pitch=%.0f° speed=%.2f",
            time, f.pos.x, f.pos.y, f.pos.z, f.yaw * 180 / .pi, f.pitch * 180 / .pi, f.speed)
    }
    func configure(_ options: SceneOptions) { selectClock(options.clock) }

    func selectClock(_ clock: SceneClock) {
        guard clock != civilClock.mode else { return }
        civilClock.select(clock, at: elapsedClockTime, now: now)
        environmentRevision += 1
        updateEnvironment()
    }

    func advance(_ dt: Float) {
        advanceWorld(dt, elapsed: Double(max(dt, 0)))
    }

    private func advanceWorld(_ dt: Float, elapsed: Double) {
        elapsedClockTime += elapsed
        world.advance(dt)
        updateCamera()
        civilClock.sample(at: elapsedClockTime, refreshLocal: true, now: now)
        if civilClock.civilSeconds != environment.seconds { updateEnvironment() }
    }
    func advanceLive(elapsed: Double, playbackRate: Double) {
        let clockStep = startedLive ? max(elapsed, 0) : 0
        if !startedLive {
            startedLive = true
            world.scatterFish()
        }
        advanceWorld(LiveStep.simulationDelta(elapsed: elapsed, playbackRate: playbackRate), elapsed: clockStep)
    }
    func makeCPU() -> CPURasterAdapter { ReefCPU(scene: self) }
    func makeGPU(device: MTLDevice, library: MTLLibrary) throws -> MetalRasterAdapter {
        try ReefGPU(device: device, scene: self, library: library, extendedRange: false)
    }

    func makeGPU(device: MTLDevice, library: MTLLibrary, extendedRange: Bool) throws -> MetalRasterAdapter {
        try ReefGPU(device: device, scene: self, library: library, extendedRange: extendedRange)
    }
}
