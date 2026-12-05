struct SceneOptions {
    var rain: RainMode = .off
    var clock: BoulevardClock = .fixed(0)
    var trafficEnabled = true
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
