import Foundation

/// Aquarium path-tracing calibration and optional diagnostic overrides.
struct ReefDiagnosticOverrides: Equatable {
    static let grounded: [String: Double] = [
        "directional": 4, "sky": 0.18, "waterPalette": 1.8, "anemoneBody": 0.7,
        "sand": 2.4, "sandWarmth": 1.6, "keySide": 0.65, "exposure": 0.8, "sandRamp": 1, "waterOptics": 1,
    ]

    let directional: Float
    let sky: Float
    let waves: Float
    let waterOptics: Bool
    let background: Float
    let backgroundVariation: Float
    let glow: Float
    let anemone: Float
    let anemoneBody: Float
    let anemoneTip: Float
    let sandRamp: Bool
    let sand: Float
    let sandWarmth: Float
    let waterPalette: Float
    let fishChroma: Float
    let keySide: Float
    let exposure: Float
    let scattering: Float

    init(_ fields: NSDictionary? = nil) {
        func multiplier(_ key: String, upTo maximum: Float = 2) -> Float {
            guard let value = (fields?[key] as? NSNumber)?.floatValue, value.isFinite else {
                return Float(Self.grounded[key] ?? 1)
            }
            return clampf(value, 0, maximum)
        }
        directional = multiplier("directional", upTo: 4)
        sky = multiplier("sky")
        waves = multiplier("waves")
        waterOptics = (fields?["waterOptics"] as? NSNumber)?.boolValue ?? (Self.grounded["waterOptics"] == 1)
        background = multiplier("background")
        backgroundVariation = multiplier("backgroundVariation", upTo: 1)
        glow = multiplier("glow")
        anemone = multiplier("anemone")
        anemoneBody = multiplier("anemoneBody")
        anemoneTip = multiplier("anemoneTip")
        sandRamp = (fields?["sandRamp"] as? NSNumber)?.boolValue ?? (Self.grounded["sandRamp"] == 1)
        sand = multiplier("sand", upTo: 4)
        sandWarmth = multiplier("sandWarmth")
        waterPalette = multiplier("waterPalette")
        fishChroma = multiplier("fishChroma")
        keySide = multiplier("keySide")
        exposure = max(0.1, multiplier("exposure"))
        scattering = multiplier("scattering")
    }
}
