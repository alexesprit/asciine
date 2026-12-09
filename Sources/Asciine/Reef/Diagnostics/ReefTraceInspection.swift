import Foundation

/// Capture-only Aquarium optical and material controls.
enum ReefTraceInspection {
    static let keys = [
        "absorptionRed", "absorptionGreen", "absorptionBlue", "scattering", "exposure",
        "fishChroma", "anemone", "anemoneBody", "anemoneTip", "sand", "sandWarmth",
        "coral", "clam", "fill", "keySide",
    ]
    static func decode(_ fields: NSDictionary) -> ReefTraceOptions {
        func number(_ key: String) -> Float? { (fields[key] as? NSNumber)?.floatValue }
        func multiplier(_ key: String) -> Float { number(key) ?? 1 }

        return ReefTraceOptions(
            showsTransportBackdrop: false,
            absorption: ReefSunlit.absorption
                * V3(multiplier("absorptionRed"), multiplier("absorptionGreen"), multiplier("absorptionBlue")),
            exposure: number("exposure"), scattering: number("scattering"), keySide: number("keySide"),
            fill: multiplier("fill"),
            pigments: ReefTracePigments(
                anemone: multiplier("anemone"), anemoneBody: multiplier("anemoneBody"),
                anemoneTip: multiplier("anemoneTip"),
                sandScale: multiplier("sand"), sandWarmth: multiplier("sandWarmth"),
                fishChroma: multiplier("fishChroma"),
                coral: multiplier("coral"), clam: multiplier("clam")))
    }
}
