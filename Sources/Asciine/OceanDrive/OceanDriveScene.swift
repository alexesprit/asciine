import Metal
import simd

final class OceanDriveScene: IndependentScene, MetalRasterScene, CPURasterScene {
    let cols, rows: Int
    private let lens: OceanDriveLens
    let cam: Camera
    static let bloomThreshold: Float = 0.70
    static let trafficWarmupTicks = 45 * OceanDriveTraffic.hz
    let geometry: OceanDriveGeometry
    private(set) var traffic: OceanDriveTraffic
    private(set) var weather: OceanDriveWeather
    private let trafficEnabled: Bool
    private let followsTrafficClock: Bool
    private let seed: UInt64
    var rainMode: RainMode {
        get { weather.mode }
        set {
            guard newValue != weather.mode else { return }
            if seconds == 0 {
                weather = OceanDriveWeather(seed: seed, mode: newValue)
            } else {
                weather.mode = newValue
            }
        }
    }
    lazy var lamps = LampReflections(geometry: geometry)
    private lazy var windows = OceanDriveWindows(keys: Set(geometry.mesh.triangles.map(\.windowKey)), seed: seed)
    func windowIndex(for key: UInt32) -> Int { key == 0 ? 0 : windows.index(for: key) }
    var windowFrame: OceanDriveWindows.Frame { windows.sample(time: time, occupancy: environment.windowOccupancy) }

    private var seconds: Double = 0
    var time: Float { Float(seconds) }
    var windIntensity: Float = 1
    let debugDescription = "Ocean Drive"
    var clock: OceanDriveClock {
        didSet { updateEnvironment() }
    }
    private let now: () -> Date
    private var civilSeconds = 0.0
    private(set) var environment = OceanDriveEnvironment.midnight

    private func updateEnvironment() {
        let sample = clock.seconds(at: seconds, now: now)
        guard sample != civilSeconds else { return }
        civilSeconds = sample
        environment = OceanDriveEnvironment(seconds: sample)
    }
    var style: ASCIICompositeStyle {
        ASCIICompositeStyle(
            top: environment.skyTop, bottom: environment.skyBottom, compactGlow: true, glowStrength: 0.30,
            surfaceBacking: SIMD4(rgb(14, 16, 22), environment.backingOpacity))
    }
    var cpuBackend: CPURasterScene? { self }
    var gpuBackend: MetalRasterScene? { self }

    init(
        cols: Int, rows: Int, cellAspect: Float, seed: UInt64, lens: OceanDriveLens = OceanDriveLens(),
        traffic: OceanDriveTraffic? = nil, trafficEnabled: Bool = true, geometry: OceanDriveGeometry? = nil,
        clock: OceanDriveClock = .fixed(0), now: @escaping () -> Date = Date.init
    ) {
        self.lens = lens
        self.seed = seed
        weather = OceanDriveWeather(seed: seed)
        self.clock = clock
        self.now = now
        let initialCivilSeconds = clock.seconds(at: 0, now: now)
        civilSeconds = initialCivilSeconds
        environment = initialCivilSeconds == 0 ? .midnight : OceanDriveEnvironment(seconds: initialCivilSeconds)
        self.cols = cols
        self.rows = rows
        cam = lens.camera(cols: cols, rows: rows, aspect: cellAspect)
        let enabled = traffic != nil || trafficEnabled
        self.trafficEnabled = enabled
        followsTrafficClock = traffic == nil
        self.geometry = geometry ?? OceanDriveGeometry(seed: seed, traffic: enabled)
        self.traffic =
            traffic
            ?? OceanDriveTraffic(
                seed: seed, settings: OceanDriveGeometry.trafficSettings,
                warmupTicks: enabled ? Self.trafficWarmupTicks : 0,
                warmupArrivalRate: OceanDriveTraffic.arrivalRate(at: initialCivilSeconds))
    }

    /// A grid change needs fresh projection caches but retains the running simulation.
    init(reframing street: OceanDriveScene, cols: Int, rows: Int, cellAspect: Float) {
        self.cols = cols
        self.rows = rows
        lens = street.lens
        cam = lens.camera(cols: cols, rows: rows, aspect: cellAspect)
        seed = street.seed
        geometry = street.geometry
        weather = street.weather
        traffic = street.traffic
        trafficEnabled = street.trafficEnabled
        followsTrafficClock = street.followsTrafficClock
        seconds = street.seconds
        now = street.now
        clock = street.clock
        environment = street.environment
        civilSeconds = street.civilSeconds
        windIntensity = street.windIntensity
    }

    func configure(_ options: SceneOptions) {
        rainMode = options.rain
        clock = options.clock
    }

    func reframed(cols: Int, rows: Int, cellAspect: Float) -> IndependentScene? {
        OceanDriveScene(reframing: self, cols: cols, rows: rows, cellAspect: cellAspect)
    }

    func mesh(for car: StreetCar) -> OceanDriveGeometry.CarMesh { geometry.carMeshes[car.appearance] }

    // Weather and traffic use integer ticks derived from a Double timeline.
    // A six-hour Float rollover would needlessly replace the running street.
    var needsRestart: Bool { false }

    func advanceLive(elapsed: Double) {
        advance(
            Float(min(max(elapsed, 0), LiveStep.maximumSeconds)),
            refreshLocalClock: elapsed > LiveStep.maximumSeconds)
    }

    func advance(_ dt: Float) {
        advance(dt, refreshLocalClock: false)
    }

    private func advance(_ dt: Float, refreshLocalClock: Bool) {
        guard dt > 0 else { return }
        let previous = seconds
        seconds += Double(dt)
        weather.advance(to: Int((seconds * Double(OceanDriveWeather.hz)).rounded()))
        if clock == .cycle || (clock == .local && (refreshLocalClock || Int(previous) != Int(seconds))) {
            updateEnvironment()
        }
        guard trafficEnabled else { return }
        let hz = Double(OceanDriveTraffic.hz)
        let target = Int(seconds * hz)
        if !followsTrafficClock {
            traffic.advance(to: target)
        } else if clock == .cycle {
            traffic.advance(to: target) { tick in
                OceanDriveTraffic.arrivalRate(at: OceanDriveClock.cycle.seconds(at: Double(tick) / hz))
            }
        } else {
            let rate = OceanDriveTraffic.arrivalRate(at: civilSeconds)
            traffic.advance(to: target) { _ in rate }
        }
    }
    func makeCPU() -> CPURasterAdapter { OceanDriveCPU(scene: self) }
    func makeGPU(device: MTLDevice, library: MTLLibrary) throws -> MetalRasterAdapter {
        try OceanDriveGPU(scene: self, device: device, library: library)
    }
}
