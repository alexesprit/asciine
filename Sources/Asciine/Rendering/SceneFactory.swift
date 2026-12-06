struct SceneOptions {
    let rain: RainMode
    let clock: OceanDriveClock
    let trafficEnabled: Bool

    init(rain: RainMode = .off, clock: OceanDriveClock = .fixed(0), environment: [String: String] = [:]) {
        self.rain = rain
        self.clock = clock
        trafficEnabled = environment["ASCIINE_OCEAN_NO_TRAFFIC"] != "1"
    }
}

extension SceneChoice {
    var supportsSpanning: Bool { self == .spheres }

    func makeWorld(layout: DisplayLayout) -> SharedWorld? {
        switch self {
        case .aquarium, .oceanDrive: return nil
        case .spheres: return SpheresWorld(layout: layout)
        }
    }

    func make(cols: Int, rows: Int, cellAspect: Float, seed: UInt64, options: SceneOptions = SceneOptions())
        -> IndependentScene
    {
        switch self {
        case .oceanDrive:
            let scene = OceanDriveScene(
                cols: cols, rows: rows, cellAspect: cellAspect, seed: seed, trafficEnabled: options.trafficEnabled,
                clock: options.clock)
            scene.rainMode = options.rain
            return scene
        case .aquarium: return ReefScene(cols: cols, rows: rows, cellAspect: cellAspect, seed: seed)
        case .spheres: return SpheresIndependentScene(cols: cols, rows: rows, cellAspect: cellAspect)
        }
    }
}
