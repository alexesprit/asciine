extension SceneChoice {
    var supportsSpanning: Bool { self == .spheres }

    func makeWorld(layout: DisplayLayout) -> SharedWorld? {
        switch self {
        case .aquarium, .oceanDrive: return nil
        case .spheres: return SphereWorld(layout: layout)
        }
    }

    func make(cols: Int, rows: Int, cellAspect: Float, seed: UInt64) -> IndependentScene {
        switch self {
        case .oceanDrive: return BoulevardScene(cols: cols, rows: rows, cellAspect: cellAspect, seed: seed)
        case .aquarium: return ReefScene(cols: cols, rows: rows, cellAspect: cellAspect, seed: seed)
        case .spheres: return IndependentSpheres(cols: cols, rows: rows, cellAspect: cellAspect)
        }
    }
}
