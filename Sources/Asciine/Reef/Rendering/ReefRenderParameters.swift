/// Authored Aquarium lighting, material, and presentation values.
enum ReefCalibration {
    static let sky = 0.18
    static let waterPalette = 1.8
    static let anemoneBody = 0.7
    static let sand = 2.4
    static let sandWarmth = 1.6
    static let keySide = 0.65
    static let exposure = 0.8
}

struct ReefRenderParameters: Equatable {
    var directional: Float = 4
    var sky: Float = Float(ReefCalibration.sky)
    var waves: Float = 1
    var waterOptics: Bool = true
    var background: Float = 1
    var backgroundVariation: Float = 1
    var glow: Float = 1
    var anemone: Float = 1
    var anemoneBody: Float = Float(ReefCalibration.anemoneBody)
    var anemoneTip: Float = 1
    var sandRamp: Bool = true
    var sand: Float = Float(ReefCalibration.sand)
    var sandWarmth: Float = Float(ReefCalibration.sandWarmth)
    var waterPalette: Float = Float(ReefCalibration.waterPalette)
    var fishChroma: Float = 1
    var keySide: Float = Float(ReefCalibration.keySide)
    var exposure: Float = Float(ReefCalibration.exposure)
    var scattering: Float = 1
}
