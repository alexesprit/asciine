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
            updateEnvironment(force: true)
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
    var clock: OceanDriveClock {
        didSet {
            guard clock != oldValue else { return }
            baseCelestial = OceanDriveCelestial(lunarPhase: celestial.lunarPhase)
            celestialAnchorSeconds = seconds
            cycleAnchor = nil
            updateEnvironment(force: true)
            if clock == .cycle && (clockSpeed != 1 || civilTimeFrozen) {
                cycleAnchor = (seconds, civilSeconds)
            }
        }
    }
    private let now: () -> Date
    private(set) var civilSeconds = 0.0
    private var cycleAnchor: (simulation: Double, civil: Double)?
    var civilTimeFrozen = false {
        didSet {
            guard civilTimeFrozen != oldValue else { return }
            if clock == .cycle { cycleAnchor = (seconds, civilSeconds) }
            updateEnvironment(force: true)
        }
    }
    var clockSpeed: Float = 1 {
        didSet {
            if clock == .cycle && clockSpeed != oldValue { cycleAnchor = (seconds, civilSeconds) }
        }
    }
    var solarPathOverride: OceanDriveSolarPath? {
        didSet {
            if solarPathOverride != oldValue { updateEnvironment(force: true) }
        }
    }
    private(set) var environment = OceanDriveEnvironment.midnight

    private func cycleCivilTime(at simulation: Double) -> Double {
        if civilTimeFrozen { return civilSeconds }
        if let anchor = cycleAnchor {
            let sample = anchor.civil + (simulation - anchor.simulation) * 720 * Double(max(0, clockSpeed))
            return sample.truncatingRemainder(dividingBy: 86400)
        }
        return clock.seconds(at: simulation, now: now)
    }

    private func updateEnvironment(force: Bool = false) {
        let sample: Double
        switch clock {
        case .fixed(let fixedSec):
            sample = Double(fixedSec)
        case .cycle:
            sample = cycleCivilTime(at: seconds)
        case .local:
            sample = civilTimeFrozen ? civilSeconds : clock.seconds(at: seconds, now: now)
        }
        let atmosphere = weather.atmosphere
        if !force && sample == civilSeconds && atmosphere.cloudCoverage == environment.cloudCoverage
            && atmosphere.cloudDensity == environment.cloudDensity && atmosphere.haze == environment.haze
            && atmosphere.rainIntensity == environment.rainIntensity && atmosphere.wetness == environment.wetness
            && atmosphere.ambientGloom == environment.ambientGloom
            && atmosphere.cloudDisplacement == environment.cloudDisplacement
            && Float(celestial.lunarPhase) == environment.lunarPhase
        {
            return
        }
        civilSeconds = sample
        environment = OceanDriveEnvironment(
            seconds: sample, weather: atmosphere, celestial: celestial, solarPath: solarPathOverride)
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
        clock: OceanDriveClock = .fixed(0), now: @escaping () -> Date = Date.init,
        weatherRates: WeatherRates = WeatherRates(), weatherOverride: WeatherOverride? = nil,
        celestial: OceanDriveCelestial? = nil
    ) {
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
        self.clock = clock
        self.now = now
        let initialCivilSeconds = clock.seconds(at: 0, now: now)
        civilSeconds = initialCivilSeconds
        environment = OceanDriveEnvironment(
            seconds: initialCivilSeconds, weather: weather.atmosphere, celestial: self.celestial)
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
        clock = street.clock
        environment = street.environment
        civilSeconds = street.civilSeconds
        cycleAnchor = street.cycleAnchor
        civilTimeFrozen = street.civilTimeFrozen
        clockSpeed = street.clockSpeed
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
            updateEnvironment(force: true)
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
        updateEnvironment(force: true)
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
        if !civilTimeFrozen {
            if clock == .cycle {
                civilSeconds = cycleCivilTime(at: seconds)
            } else if clock == .local && (refreshLocalClock || Int(previous) != Int(seconds)) {
                civilSeconds = clock.seconds(at: seconds, now: now)
            }
        }
        environment = OceanDriveEnvironment(
            seconds: civilSeconds, weather: weather.atmosphere, celestial: celestial, solarPath: solarPathOverride)
        guard trafficEnabled else { return }
        let hz = Double(OceanDriveTraffic.hz)
        let target = Int(seconds * hz)
        if !followsTrafficClock {
            traffic.advance(to: target)
        } else if clock == .cycle {
            traffic.advance(to: target) { tick in
                OceanDriveTraffic.arrivalRate(at: cycleCivilTime(at: Double(tick) / hz))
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
