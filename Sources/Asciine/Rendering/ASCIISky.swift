import simd

/// CPU mirror of `resolveSkyCell` in `ASCIISky.h`.
/// Translates physical `SkyField` samples into per-cell ASCII glyphs and colors,
/// leaving clear sky and flat overcast median cells empty for the backdrop gradient.
enum ASCIISky {
    // Ocean Drive supplies the production sky. Its rain and splash glyphs reserve
    // slash, backslash, vertical bar and apostrophe.
    private static let celestialRamp = Array(".:-=+*#@".utf8)
    private static let cloudRamp = Array(".,-~:=+*".utf8)

    static func resolve(sky: SkyField, origin: V3, direction: V3) -> (glyph: UInt8, color: V3)? {
        guard sky.isEnabled else { return nil }

        let cloud = sky.cloudSample(origin: origin, direction: direction)
        let coverage = sky.cloudShape.x
        let density = sky.cloudShape.y
        let deck = smooth(0.42, 0.84, coverage)

        let scatteredStrength = clamp01(cloud.alpha * 1.18)
        let absDev = abs(cloud.fbm - 0.50)
        let overcastStrength = smooth(0.06, 0.25, absDev) * (0.35 + 0.65 * density) * cloud.horizonFade * 0.62
        let cloudProminence = lerp(scatteredStrength, overcastStrength, deck)

        var cloudCol = V3.zero
        if cloudProminence > 0.001 || cloud.alpha > 0.001 {
            let scatteredCol = sky.cloudShadeColor(direction: direction, shape: cloud.shape)
            let overcastShade = 1 - smooth(0.42, 0.54, cloud.fbm)
            let lit = V3(sky.cloudLitColor.x, sky.cloudLitColor.y, sky.cloudLitColor.z)
            let shadow = V3(sky.cloudShadowColor.x, sky.cloudShadowColor.y, sky.cloudShadowColor.z)
            var overcastCol = lerp(shadow, lit, overcastShade)
            if sky.cloudLitColor.w > 0 {
                let sunDir = V3(sky.disk0DirAndCos.x, sky.disk0DirAndCos.y, sky.disk0DirAndCos.z)
                let sunAlign = max(0, simd_dot(direction, sunDir))
                let silver = pow(sunAlign, 6) * sky.cloudLitColor.w * 0.5 * overcastShade
                overcastCol += lit * silver
            }
            cloudCol = lerp(scatteredCol, overcastCol, deck)
        }

        let skyClear = 1 - cloud.alpha
        let solar = sky.solarSample(direction: direction)
        let sunPeak = solar.color.max()
        let sunBody = solar.disc * skyClear
        let sunHalo = max(0, solar.halo * skyClear - 0.13) * 1.15
        let sunStrength = sunPeak > 0.001 ? clamp01((sunBody + sunHalo) * min(1, sunPeak)) : 0

        let lunar = sky.lunarSample(direction: direction)
        let moonPeak = lunar.color.max()
        let moonBody = lunar.body * skyClear
        let moonHalo = max(0, lunar.halo * skyClear - 0.105) * 1.35
        let moonStrength = moonPeak > 0.001 ? clamp01((moonBody + moonHalo) * min(1, moonPeak)) : 0

        let useSun = sunStrength >= moonStrength
        let diskStrength = useSun ? sunStrength : moonStrength
        let diskBody = useSun ? sunBody : moonBody
        let diskCol = useSun ? solar.color : lunar.color

        if diskStrength > 0.055 && (diskBody > 0.08 || diskStrength >= cloudProminence * 0.65) {
            let t = clamp01((diskStrength - 0.055) / 0.865)
            let idx = min(Int(t * 8), 7)
            let haloFade: Float = diskBody > 0.08 ? 1 : (0.42 + 0.58 * t)
            var col = diskCol * haloFade
            if cloud.alpha > 0.01 {
                col = lerp(col, cloudCol, cloud.alpha * 0.55)
            }
            return (celestialRamp[idx], col)
        }

        if cloudProminence > 0.10 {
            let t = clamp01((cloudProminence - 0.10) / 0.80)
            let idx = min(Int(t * 8), 7)
            return (cloudRamp[idx], cloudCol)
        }

        return nil
    }
}
