import Metal
import simd

final class OceanDriveScene: DevelopmentCameraScene, IndependentScene, MetalRasterScene, CPURasterScene {
    let cols, rows: Int
    private let lens: OceanDriveLens
    private let authoredCamera: Camera
    static let rasterRange = RasterRange()
    var developmentCameraPose: CameraPose?
    var cam: Camera { developmentCameraPose?.applying(to: authoredCamera) ?? authoredCamera }
    static let bloomThreshold: Float = 0.70
    static let trafficWarmupTicks = 45 * OceanDriveTraffic.hz
    let geometry: OceanDriveGeometry
    private(set) var traffic: OceanDriveTraffic
    private(set) var weather: OceanDriveWeather
    private var baseCelestial: OceanDriveCelestial
    private var celestialAnchorSeconds: Double = 0
    private var lunarPhaseOverride: Double?
    private var moonAngleOverride: Float?
    private(set) var lunarOverrideRevision = 0
    private(set) var celestial: OceanDriveCelestial
    private let trafficEnabled: Bool
    private let followsTrafficClock: Bool
    private let seed: UInt64
    var rainMode: RainMode {
        get { weather.mode }
        set {
            guard newValue != weather.mode else { return }
            if seconds == 0 {
                weather = OceanDriveWeather(
                    seed: seed, mode: newValue, rates: weatherRates, override: weather.override)
            } else {
                weather.mode = newValue
            }
            updateEnvironment()
        }
    }
    private var weatherRates: WeatherRates
    lazy var lamps = LampReflections(geometry: geometry)
    private lazy var windows = OceanDriveWindows(keys: Set(geometry.mesh.triangles.map(\.windowKey)), seed: seed)
    func windowIndex(for key: UInt32) -> Int { key == 0 ? 0 : windows.index(for: key) }
    var windowFrame: OceanDriveWindows.Frame { windows.sample(time: time, occupancy: environment.windowOccupancy) }

    private var seconds: Double = 0
    var time: Float { Float(seconds) }
    var windIntensity: Float = 1
    var debugDescription: String { "Ocean Drive (\(environment.diagnosticSummary))" }
    private let now: () -> Date
    private(set) var civilClock: SceneClock.Progress
    var civilSeconds: Double { civilClock.civilSeconds }

    var clock: SceneClock {
        get { civilClock.mode }
        set {
            guard newValue != clock else { return }
            baseCelestial = OceanDriveCelestial(lunarPhase: celestial.lunarPhase)
            celestialAnchorSeconds = seconds
            civilClock.select(newValue, at: seconds, now: now)
            updateEnvironment(refreshClock: false)
        }
    }

    var civilTimeFrozen: Bool {
        get { civilClock.frozen }
        set {
            guard newValue != civilClock.frozen else { return }
            civilClock.setFrozen(newValue, at: seconds, now: now)
            updateEnvironment(refreshClock: false)
        }
    }

    var clockSpeed: Float {
        get { civilClock.speed }
        set { civilClock.setSpeed(newValue, at: seconds) }
    }

    var solarPathOverride: OceanDriveSolarPath? {
        didSet {
            if solarPathOverride != oldValue { updateEnvironment() }
        }
    }
    private(set) var environment = OceanDriveEnvironment.midnight

    private func updateEnvironment(refreshClock: Bool = true) {
        if refreshClock { civilClock.sample(at: seconds, refreshLocal: true, now: now) }
        environment = OceanDriveEnvironment(
            seconds: civilSeconds, weather: weather.atmosphere, celestial: celestial, solarPath: solarPathOverride)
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
        clock: SceneClock = .local, now: @escaping () -> Date = Date.init,
        weatherRates: WeatherRates = WeatherRates(), weatherOverride: WeatherOverride? = nil,
        celestial: OceanDriveCelestial? = nil
    ) throws {
        self.lens = lens
        self.seed = seed
        self.weatherRates = weatherRates
        weather = OceanDriveWeather(seed: seed, rates: weatherRates, override: weatherOverride)
        let initialCelestial = celestial ?? OceanDriveCelestial.seeded(seed)
        lunarPhaseOverride = celestial?.lunarPhase
        moonAngleOverride = celestial?.moonHourAngle
        baseCelestial = OceanDriveCelestial(lunarPhase: initialCelestial.lunarPhase)
        celestialAnchorSeconds = 0
        self.celestial = initialCelestial
        self.now = now
        civilClock = SceneClock.Progress(clock, now: now)
        let initialCivilSeconds = civilClock.civilSeconds
        environment = OceanDriveEnvironment(
            seconds: initialCivilSeconds, weather: weather.atmosphere, celestial: self.celestial)
        self.cols = cols
        self.rows = rows
        authoredCamera = lens.camera(cols: cols, rows: rows, aspect: cellAspect)
        let enabled = traffic != nil || trafficEnabled
        self.trafficEnabled = enabled
        followsTrafficClock = traffic == nil
        self.geometry = try geometry ?? OceanDriveGeometry(seed: seed, traffic: enabled)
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
        authoredCamera = lens.camera(cols: cols, rows: rows, aspect: cellAspect)
        seed = street.seed
        geometry = street.geometry
        weatherRates = street.weatherRates
        weather = street.weather
        baseCelestial = street.baseCelestial
        celestialAnchorSeconds = street.celestialAnchorSeconds
        lunarPhaseOverride = street.lunarPhaseOverride
        moonAngleOverride = street.moonAngleOverride
        lunarOverrideRevision = street.lunarOverrideRevision
        celestial = street.celestial
        traffic = street.traffic
        trafficEnabled = street.trafficEnabled
        followsTrafficClock = street.followsTrafficClock
        seconds = street.seconds
        now = street.now
        civilClock = street.civilClock
        environment = street.environment
        solarPathOverride = street.solarPathOverride
        windIntensity = street.windIntensity
    }

    func configure(_ options: SceneOptions) {
        configureEnvironment(options)
        configureMoon(phase: options.celestial?.lunarPhase, angle: options.celestial?.moonHourAngle)
    }

    func configureEnvironment(_ options: SceneOptions) {
        rainMode = options.rain
        if clock != options.clock { clock = options.clock }
        if weatherRates.atmosphereScale != options.weatherSpeed {
            weatherRates.atmosphereScale = options.weatherSpeed
            weather.rates.atmosphereScale = options.weatherSpeed
        }
        if weather.override != options.weatherOverride {
            weather.override = options.weatherOverride
            updateEnvironment()
        }
    }

    func configureMoon(phase: Double?, angle: Float?) {
        guard phase != lunarPhaseOverride || angle != moonAngleOverride else { return }
        if phase != lunarPhaseOverride {
            baseCelestial = OceanDriveCelestial(lunarPhase: phase ?? celestial.lunarPhase)
            celestialAnchorSeconds = seconds
        }
        lunarPhaseOverride = phase
        moonAngleOverride = angle
        lunarOverrideRevision &+= 1
        updateCelestial()
        updateEnvironment()
    }

    private func updateCelestial() {
        let natural = baseCelestial.at(simulationSeconds: seconds - celestialAnchorSeconds, cycleMode: clock == .cycle)
        celestial = OceanDriveCelestial(
            lunarPhase: lunarPhaseOverride ?? natural.lunarPhase, moonHourAngle: moonAngleOverride)
    }

    func reframed(cols: Int, rows: Int, cellAspect: Float) -> IndependentScene? {
        OceanDriveScene(reframing: self, cols: cols, rows: rows, cellAspect: cellAspect)
    }

    func mesh(for car: StreetCar) -> OceanDriveGeometry.CarMesh { geometry.carMeshes[car.appearance] }

    // Weather and traffic use integer ticks derived from a Double timeline.
    // A six-hour Float rollover would needlessly replace the running street.
    var needsRestart: Bool { false }

    func advanceLive(elapsed: Double, playbackRate: Double) {
        advance(
            LiveStep.simulationDelta(elapsed: elapsed, playbackRate: playbackRate),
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
        updateCelestial()
        civilClock.sample(at: seconds, refreshLocal: refreshLocalClock || Int(previous) != Int(seconds), now: now)
        updateEnvironment(refreshClock: false)
        guard trafficEnabled else { return }
        let hz = Double(OceanDriveTraffic.hz)
        let target = Int(seconds * hz)
        if !followsTrafficClock {
            traffic.advance(to: target)
        } else if clock == .cycle {
            traffic.advance(to: target) { tick in
                OceanDriveTraffic.arrivalRate(at: civilClock.cycleSeconds(at: Double(tick) / hz))
            }
        } else {
            let rate = OceanDriveTraffic.arrivalRate(at: civilSeconds)
            traffic.advance(to: target) { _ in rate }
        }
    }
    func makeCPU() -> CPURasterAdapter { OceanDriveCPU(scene: self) }
    func makeGPU(device: MTLDevice, library: MTLLibrary) throws -> MetalRasterAdapter {
        try OceanDriveGPU(scene: self, device: device, library: library, extendedRange: false)
    }

    func makeGPU(device: MTLDevice, library: MTLLibrary, extendedRange: Bool) throws -> MetalRasterAdapter {
        try OceanDriveGPU(scene: self, device: device, library: library, extendedRange: extendedRange)
    }
}
