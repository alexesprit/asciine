struct SceneOptions {
    let rain: RainMode
    var clock: SceneClock
    let trafficEnabled: Bool
    let weatherOverride: WeatherOverride?
    let weatherSpeed: Float
    let celestial: OceanDriveCelestial?

    init(
        rain: RainMode = .off, clock: SceneClock = .local, environment: [String: String] = [:],
        weatherOverride: WeatherOverride? = nil, weatherSpeed: Float = 1, celestial: OceanDriveCelestial? = nil
    ) {
        self.rain = rain
        self.clock = clock
        trafficEnabled = environment["ASCIINE_OCEAN_NO_TRAFFIC"] != "1"
        self.weatherOverride = weatherOverride
        self.weatherSpeed = weatherSpeed
        self.celestial = celestial
    }
}

extension SceneChoice {
    var supportsTimeOfDay: Bool { self == .aquarium || self == .oceanDrive }

    var supportsSpanning: Bool { self == .spheres }

    func makeWorld(layout: DisplayLayout) -> SharedWorld? {
        switch self {
        case .aquarium, .oceanDrive: return nil
        case .spheres: return SpheresWorld(layout: layout)
        }
    }

    func make(cols: Int, rows: Int, cellAspect: Float, seed: UInt64, options: SceneOptions = SceneOptions())
        throws -> IndependentScene
    {
        switch self {
        case .oceanDrive:
            let rates = WeatherRates(atmosphereScale: options.weatherSpeed)
            let scene = try OceanDriveScene(
                cols: cols, rows: rows, cellAspect: cellAspect, seed: seed, trafficEnabled: options.trafficEnabled,
                clock: options.clock, weatherRates: rates, weatherOverride: options.weatherOverride,
                celestial: options.celestial)
            scene.rainMode = options.rain
            return scene
        case .aquarium:
            return ReefScene(
                cols: cols, rows: rows, cellAspect: cellAspect, seed: seed, clock: options.clock)
        case .spheres: return SpheresIndependentScene(cols: cols, rows: rows, cellAspect: cellAspect)
        }
    }
}
