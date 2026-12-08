import Foundation

/// Sunlit Reef's path-traced lighting and sRGB water backdrop.
enum ReefSunlit {
    private struct Gradient {
        let top, bottom: V3

        func blended(with other: Self, by fraction: Float) -> Self {
            Self(top: lerp(top, other.top, fraction), bottom: lerp(bottom, other.bottom, fraction))
        }
    }

    private struct Phase {
        let skyLow, skyHigh, key: V3
        let reference, blue, clear, quiet: Gradient
    }

    private static let phases = [
        // Midnight
        Phase(
            skyLow: V3(0.18, 0.28, 0.42), skyHigh: V3(0.3, 0.47, 0.73), key: V3(0.26, 0.36, 0.63),
            reference: Gradient(top: V3(0.031, 0.083, 0.13), bottom: V3(0.005, 0.022, 0.048)),
            blue: Gradient(top: V3(0.02418, 0.05976, 0.1261), bottom: V3(0.0035, 0.01298, 0.03936)),
            clear: Gradient(top: V3(0.02356, 0.07636, 0.1222), bottom: V3(0.00325, 0.01012, 0.02832)),
            quiet: Gradient(top: V3(0.0248, 0.06308, 0.0988), bottom: V3(0.00405, 0.01672, 0.03648))),
        // Dawn
        Phase(
            skyLow: V3(0.37, 0.46, 0.52), skyHigh: V3(0.62, 0.72, 0.83), key: V3(0.86, 0.7, 0.52),
            reference: Gradient(top: V3(0.045, 0.145, 0.185), bottom: V3(0.008, 0.041, 0.065)),
            blue: Gradient(top: V3(0.0351, 0.1044, 0.17945), bottom: V3(0.0056, 0.02419, 0.0533)),
            clear: Gradient(top: V3(0.0342, 0.1334, 0.1739), bottom: V3(0.0052, 0.01886, 0.03835)),
            quiet: Gradient(top: V3(0.036, 0.1102, 0.1406), bottom: V3(0.00648, 0.03116, 0.0494))),
        // Noon
        Phase(
            skyLow: V3(0.5, 0.62, 0.65), skyHigh: V3(0.88, 1.01, 1.05), key: V3(1.28, 1.21, 1.04),
            reference: Gradient(top: V3(0.051, 0.181, 0.224), bottom: V3(0.008, 0.061, 0.082)),
            blue: Gradient(top: V3(0.03978, 0.13032, 0.21728), bottom: V3(0.0056, 0.03599, 0.06724)),
            clear: Gradient(top: V3(0.03876, 0.16652, 0.21056), bottom: V3(0.0052, 0.02806, 0.04838)),
            quiet: Gradient(top: V3(0.0408, 0.13756, 0.17024), bottom: V3(0.00648, 0.04636, 0.06232))),
        // Dusk
        Phase(
            skyLow: V3(0.31, 0.34, 0.41), skyHigh: V3(0.58, 0.52, 0.51), key: V3(1.09, 0.7, 0.39),
            reference: Gradient(top: V3(0.043, 0.104, 0.156), bottom: V3(0.012, 0.03, 0.057)),
            blue: Gradient(top: V3(0.03354, 0.07488, 0.15132), bottom: V3(0.0084, 0.0177, 0.04674)),
            clear: Gradient(top: V3(0.03268, 0.09568, 0.14664), bottom: V3(0.0078, 0.0138, 0.03363)),
            quiet: Gradient(top: V3(0.0344, 0.07904, 0.11856), bottom: V3(0.00972, 0.0228, 0.04332))),
    ]

    private static let waterScale: Float = 0.37
    private static let scatteringShare: Float = 0.82
    static let absorption = waterScale * (V3(0.085, 0.036, 0.016) + V3(repeating: 0.085 * (1 - scatteringShare)))
    static let scattering: Float = waterScale * 0.085 * scatteringShare

    static func light(for environment: ReefEnvironment, diagnostics: ReefDiagnosticOverrides)
        -> (direction: V3, low: V3, high: V3, key: V3)
    {
        let (before, after, fraction) = phaseBlend(at: environment.seconds)
        let elevation = Float(-cos(environment.seconds * 2 * Double.pi / 86_400))
        let moon = norm(V3(-0.68, 0.55, 0.62))
        let direction = norm(lerp(moon, environment.direction, smooth(-0.65, -0.12, elevation)))
        return (
            direction,
            lerp(before.skyLow, after.skyLow, fraction) * 1.1 * 1.05 * diagnostics.sky,
            lerp(before.skyHigh, after.skyHigh, fraction) * 1.1 * diagnostics.sky,
            lerp(before.key, after.key, fraction) * 1.35 * diagnostics.directional
        )
    }

    static func style(
        environment: ReefEnvironment, water: ReefWaterVariation.Sample,
        diagnostics: ReefDiagnosticOverrides = ReefDiagnosticOverrides()
    ) -> ASCIICompositeStyle {
        let (before, after, fraction) = phaseBlend(at: environment.seconds)
        func gradient(_ field: KeyPath<Phase, Gradient>) -> Gradient {
            before[keyPath: field].blended(with: after[keyPath: field], by: fraction)
        }
        let shallows = gradient(\.quiet).blended(with: gradient(\.clear), by: water.blueBias)
        let varied = shallows.blended(with: gradient(\.blue), by: water.blueBias * water.blueBias)
        let stops = gradient(\.reference).blended(with: varied, by: water.strength)
        let tropical = clampf(diagnostics.waterPalette - 1, 0, 1)
        return ASCIICompositeStyle(
            top: stops.top * lerp(V3(repeating: 1), V3(1.8, 4.5, 3.6), tropical) * diagnostics.background,
            bottom: stops.bottom * lerp(V3(repeating: 1), V3(2.2, 3.2, 2.8), tropical) * diagnostics.background,
            glowStrength: 0.19 * diagnostics.glow, linearLight: true,
            additiveUncoveredGlyphs: tropical > 0)
    }

    private static func phaseBlend(at seconds: Double) -> (Phase, Phase, Float) {
        let phase = seconds / 21_600
        let knot = Int(floor(phase))
        let index = (knot % 4 + 4) % 4
        let t = Float(phase - Double(knot))
        return (phases[index], phases[(index + 1) % 4], smooth(0, 1, t))
    }
}
