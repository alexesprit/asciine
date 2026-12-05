struct SceneOptions {
    let rain: RainMode
    let clock: BoulevardClock
    let trafficEnabled: Bool

    init(rain: RainMode = .off, clock: BoulevardClock = .fixed(0), environment: [String: String] = [:]) {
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
        case .spheres: return SphereWorld(layout: layout)
        }
    }

    func make(cols: Int, rows: Int, cellAspect: Float, seed: UInt64, options: SceneOptions = SceneOptions())
        -> IndependentScene
    {
        switch self {
        case .oceanDrive:
            let scene = BoulevardScene(
                cols: cols, rows: rows, cellAspect: cellAspect, seed: seed, trafficEnabled: options.trafficEnabled)
            scene.configure(options)
            return scene
        case .aquarium: return ReefScene(cols: cols, rows: rows, cellAspect: cellAspect, seed: seed)
        case .spheres: return IndependentSpheres(cols: cols, rows: rows, cellAspect: cellAspect)
        }
    }
}
