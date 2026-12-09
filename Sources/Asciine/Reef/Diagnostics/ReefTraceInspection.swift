import Foundation

/// Capture-only Aquarium optical and material controls.
struct ReefTraceInspection {
    static let keys = [
        "absorptionRed", "absorptionGreen", "absorptionBlue", "scattering", "exposure",
        "fishChroma", "anemone", "anemoneBody", "anemoneTip", "sand", "sandWarmth",
        "coral", "clam", "fill", "keySide",
    ]
    let absorption: V3
    let exposure: Float?
    let scattering: Float?
    let keySide: Float?
    let fill: Float
    let pigments: ReefTracePigments

    init(_ fields: NSDictionary = [:]) {
        func number(_ key: String) -> Float? { (fields[key] as? NSNumber)?.floatValue }
        func multiplier(_ key: String) -> Float { number(key) ?? 1 }

        absorption =
            ReefSunlit.absorption
            * V3(multiplier("absorptionRed"), multiplier("absorptionGreen"), multiplier("absorptionBlue"))
        exposure = number("exposure")
        scattering = number("scattering")
        keySide = number("keySide")
        fill = multiplier("fill")
        pigments = ReefTracePigments(
            anemone: multiplier("anemone"), anemoneBody: multiplier("anemoneBody"),
            anemoneTip: multiplier("anemoneTip"),
            sandScale: multiplier("sand"), sandWarmth: multiplier("sandWarmth"), fishChroma: multiplier("fishChroma"),
            coral: multiplier("coral"), clam: multiplier("clam"))
    }
}
