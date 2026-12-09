/// Authored Aquarium lighting, material, and presentation values.
struct ReefRenderParameters: Equatable {
    var directional: Float = 4
    var sky: Float = 0.18
    var waves: Float = 1
    var waterOptics: Bool = true
    var background: Float = 1
    var backgroundVariation: Float = 1
    var glow: Float = 1
    var anemone: Float = 1
    var anemoneBody: Float = 0.7
    var anemoneTip: Float = 1
    var sandRamp: Bool = true
    var sand: Float = 2.4
    var sandWarmth: Float = 1.6
    var waterPalette: Float = 1.8
    var fishChroma: Float = 1
    var keySide: Float = 0.65
    var exposure: Float = 0.8
    var scattering: Float = 1
}
