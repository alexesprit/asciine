extension SceneChoice {
    func make(cols: Int, rows: Int, cellAspect: Float, seed: UInt64) -> RenderScene {
        switch self {
        case .aquarium: return ReefScene(cols: cols, rows: rows, cellAspect: cellAspect, seed: seed)
        case .spheres: return SphereScene(cols: cols, rows: rows, cellAspect: cellAspect)
        }
    }
}
