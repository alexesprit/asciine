import Foundation

enum ReefDiagnosticPayload {
    static var defaults: NSDictionary {
        let authored = ReefRenderParameters()
        // Use the Float's shortest decimal spelling so AppKit receives the authored slider value.
        func sliderValue(_ value: Float) -> Double { Double(String(value)) ?? Double(value) }
        return [
            "directional": sliderValue(authored.directional), "sky": sliderValue(authored.sky),
            "waterPalette": sliderValue(authored.waterPalette), "anemoneBody": sliderValue(authored.anemoneBody),
            "sand": sliderValue(authored.sand), "sandWarmth": sliderValue(authored.sandWarmth),
            "keySide": sliderValue(authored.keySide), "exposure": sliderValue(authored.exposure),
            "sandRamp": authored.sandRamp ? 1.0 : 0.0, "waterOptics": authored.waterOptics ? 1.0 : 0.0,
        ]
    }

    static func decode(_ fields: NSDictionary?) -> ReefRenderParameters {
        var values = ReefRenderParameters()
        func multiplier(_ key: String, default defaultValue: Float, upTo maximum: Float = 2) -> Float {
            guard let value = (fields?[key] as? NSNumber)?.floatValue, value.isFinite else { return defaultValue }
            return clampf(value, 0, maximum)
        }
        values.directional = multiplier("directional", default: values.directional, upTo: 4)
        values.sky = multiplier("sky", default: values.sky)
        values.waves = multiplier("waves", default: values.waves)
        values.waterOptics = (fields?["waterOptics"] as? NSNumber)?.boolValue ?? values.waterOptics
        values.background = multiplier("background", default: values.background)
        values.backgroundVariation = multiplier("backgroundVariation", default: values.backgroundVariation, upTo: 1)
        values.glow = multiplier("glow", default: values.glow)
        values.anemone = multiplier("anemone", default: values.anemone)
        values.anemoneBody = multiplier("anemoneBody", default: values.anemoneBody)
        values.anemoneTip = multiplier("anemoneTip", default: values.anemoneTip)
        values.sandRamp = (fields?["sandRamp"] as? NSNumber)?.boolValue ?? values.sandRamp
        values.sand = multiplier("sand", default: values.sand, upTo: 4)
        values.sandWarmth = multiplier("sandWarmth", default: values.sandWarmth)
        values.waterPalette = multiplier("waterPalette", default: values.waterPalette)
        values.fishChroma = multiplier("fishChroma", default: values.fishChroma)
        values.keySide = multiplier("keySide", default: values.keySide)
        values.exposure = max(0.1, multiplier("exposure", default: values.exposure))
        values.scattering = multiplier("scattering", default: values.scattering)
        return values
    }
}

extension ReefScene {
    func applyDevelopmentDiagnostics(_ values: ReefRenderParameters, invalidateTrace: () -> Void) {
        if values.exposure != diagnostics.exposure || values.scattering != diagnostics.scattering
            || values.waterOptics != diagnostics.waterOptics
        {
            invalidateTrace()
        }
        configureDiagnostics(values)
    }

    func diagnosticSummary(renderedTechnique: String?) -> String {
        if renderedTechnique == RenderTechnique.pathTracing.rawValue {
            let light = ReefSunlit.light(for: environment, diagnostics: diagnostics)
            let key = light.key
            let sky = light.high
            return String(
                format: "Aquarium • RGB radiance\nKey %.2f / %.2f / %.2f\nZenith %.2f / %.2f / %.2f",
                key.x, key.y, key.z, sky.x, sky.y, sky.z)
        }
        let gain = environment.rasterGain
        return String(format: "Raster tint gain %.2f / %.2f / %.2f", gain.x, gain.y, gain.z)
    }
}

extension ReefScene: DevelopmentClockScene {
    func selectDiagnosticClock(_ clock: SceneClock, unfreezing: Bool, speed: Float) {
        if unfreezing { configureClock(frozen: false, speed: speed) }
        selectClock(clock)
    }
}
