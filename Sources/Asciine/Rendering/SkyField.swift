import simd

/// Scene-agnostic procedural sky dome, virtual horizontal cloud layer, and up to two celestial disks.
/// Layout matches `SkyField` in `SkyField.h` (176 bytes, 11 aligned SIMD4<Float> vectors).
struct SkyField: Equatable {
    static let disabled = Self(
        skyLow: .zero, skyHigh: SIMD4(0, 0, 0, 1), horizonTint: .zero,
        cloudLayout: .zero, cloudShape: .zero, cloudLitColor: .zero, cloudShadowColor: .zero,
        disk0DirAndCos: SIMD4(0, 1, 0, 1), disk0ColorAndGlow: .zero,
        disk1DirAndCos: SIMD4(0, 1, 0, 1), disk1ColorAndPhase: SIMD4(0, 0, 0, -1))

    var skyLow: SIMD4<Float>
    var skyHigh: SIMD4<Float>
    var horizonTint: SIMD4<Float>
    var cloudLayout: SIMD4<Float>
    var cloudShape: SIMD4<Float>
    var cloudLitColor: SIMD4<Float>
    var cloudShadowColor: SIMD4<Float>
    var disk0DirAndCos: SIMD4<Float>
    var disk0ColorAndGlow: SIMD4<Float>
    var disk1DirAndCos: SIMD4<Float>
    var disk1ColorAndPhase: SIMD4<Float>

    var isEnabled: Bool { skyLow.w > 0.5 }
    var cloudCoverage: Float { cloudShape.x }
    var cloudDensity: Float { cloudShape.y }
    var cloudShadowStrength: Float { cloudShape.w }

    func hasSignificantChange(from previous: SkyField) -> Bool {
        if isEnabled != previous.isEnabled { return true }
        guard isEnabled else { return false }
        let lowA = V3(skyLow.x, skyLow.y, skyLow.z), lowB = V3(previous.skyLow.x, previous.skyLow.y, previous.skyLow.z)
        let highA = V3(skyHigh.x, skyHigh.y, skyHigh.z)
        let highB = V3(previous.skyHigh.x, previous.skyHigh.y, previous.skyHigh.z)
        // Exclude continuous cloudOffset drift so bounded temporal history survives moving clouds.
        return simd_length(lowA - lowB) > 0.12
            || simd_length(highA - highB) > 0.12
            || abs(cloudCoverage - previous.cloudCoverage) > 0.15
            || abs(cloudDensity - previous.cloudDensity) > 0.15
            || abs(cloudShadowStrength - previous.cloudShadowStrength) > 0.15
    }

    struct CloudSample {
        let alpha, shape, fbm, horizonFade: Float
    }

    struct SolarSample {
        let disc, halo: Float
        let color: V3
    }

    struct LunarSample {
        let body, halo: Float
        let color: V3
    }

    /// CPU mirror of `skyCloudSample` in `SkyField.h`, using `vnoise` in `RandomAndNoise.swift`.
    func cloudSample(origin: V3, direction: V3) -> CloudSample {
        let coverage = cloudShape.x
        let density = cloudShape.y
        let height = cloudLayout.x - origin.y
        guard coverage > 0.001, density > 0.001, height > 0, direction.y > 0.005 else {
            return CloudSample(alpha: 0, shape: 0, fbm: 0.5, horizonFade: 0)
        }
        let t = min(height / max(direction.y, 0.005), 2400)
        let worldX = origin.x + direction.x * t + cloudLayout.z
        let worldZ = origin.z + direction.z * t + cloudLayout.w
        let ux = worldX * cloudLayout.y
        let uz = worldZ * cloudLayout.y
        let warp = vnoise(ux * 0.55 + 5.2, uz * 0.55 - 3.8) - 0.5
        let wx = ux + warp * 0.45
        let wz = uz - warp * 0.35
        let n0 = vnoise(wx, wz)
        let n1 = vnoise(wx * 1.653 - wz * 1.246 + 13.7, wx * 1.246 + wz * 1.653 - 7.3)
        let n2 = vnoise(wx * 1.364 - wz * 3.962 - 29.1, wx * 3.962 + wz * 1.364 + 19.4)
        let fbm = 0.56 * n0 + 0.29 * n1 + 0.15 * n2
        let threshold = lerp(0.84, 0.14, coverage)
        let softness = lerp(0.16, 0.32, coverage)
        let shape = smooth(threshold - softness, threshold + softness, fbm)
        let horizonFade = smooth(0.015, max(0.04, cloudShape.z), direction.y)
        let alpha = clamp01(shape * (0.28 + 0.72 * density) * horizonFade)
        return CloudSample(alpha: alpha, shape: shape, fbm: fbm, horizonFade: horizonFade)
    }

    /// CPU mirror of `skyCloudDensity` in `SkyField.h`.
    func cloudDensity(origin: V3, direction: V3) -> Float {
        cloudSample(origin: origin, direction: direction).alpha
    }

    /// CPU mirror of `skyCloudShadeColor` in `SkyField.h`.
    func cloudShadeColor(direction: V3, shape: Float) -> V3 {
        let density = cloudShape.y
        let shade = clamp01(0.24 + 0.76 * (1 - shape * (0.45 + 0.45 * density)))
        let lit = V3(cloudLitColor.x, cloudLitColor.y, cloudLitColor.z)
        let shadow = V3(cloudShadowColor.x, cloudShadowColor.y, cloudShadowColor.z)
        var col = lerp(shadow, lit, shade)
        if cloudLitColor.w > 0 {
            let sunDir = V3(disk0DirAndCos.x, disk0DirAndCos.y, disk0DirAndCos.z)
            let sunAlign = max(0, simd_dot(direction, sunDir))
            let silver = pow(sunAlign, 6) * cloudLitColor.w * (1 - 0.5 * shape)
            col += lit * silver
        }
        return col
    }

    /// CPU mirror of `skyCloudTransmittance` in `SkyField.h`.
    func cloudTransmittance(point: V3, lightDirection: V3) -> Float {
        let strength = cloudShape.w
        guard isEnabled, strength > 0.001 else { return 1 }
        return 1 - clamp01(cloudDensity(origin: point, direction: lightDirection) * strength)
    }

    /// CPU mirror of `skySolarSample` in `SkyField.h`.
    func solarSample(direction: V3) -> SolarSample {
        let horizonClip = smooth(-0.02, 0.03, direction.y)
        let color = V3(disk0ColorAndGlow.x, disk0ColorAndGlow.y, disk0ColorAndGlow.z)
        guard horizonClip > 0, disk0ColorAndGlow.w > 0, color.max() > 0 else {
            return SolarSample(disc: 0, halo: 0, color: .zero)
        }
        let d0 = V3(disk0DirAndCos.x, disk0DirAndCos.y, disk0DirAndCos.z)
        let cosAngle = simd_dot(direction, d0)
        guard cosAngle > 0 else { return SolarSample(disc: 0, halo: 0, color: .zero) }
        let sinR = sqrt(max(1e-6, 1 - disk0DirAndCos.w * disk0DirAndCos.w))
        let perp = direction - d0 * cosAngle
        let r = simd_length(perp) / sinR
        let disc = (1 - smooth(0.68, 1.08, r)) * horizonClip
        let halo = exp(-r * r * 0.22) * disk0ColorAndGlow.w * horizonClip
        return SolarSample(disc: disc, halo: halo, color: color)
    }

    /// CPU mirror of `skyLunarSample` in `SkyField.h`.
    func lunarSample(direction: V3) -> LunarSample {
        let horizonClip = smooth(-0.02, 0.03, direction.y)
        let color = V3(disk1ColorAndPhase.x, disk1ColorAndPhase.y, disk1ColorAndPhase.z)
        guard horizonClip > 0, disk1ColorAndPhase.w >= 0, color.max() > 0 else {
            return LunarSample(body: 0, halo: 0, color: .zero)
        }
        let d1 = V3(disk1DirAndCos.x, disk1DirAndCos.y, disk1DirAndCos.z)
        let cosAngle = simd_dot(direction, d1)
        guard cosAngle > 0 else { return LunarSample(body: 0, halo: 0, color: .zero) }
        let sinR = sqrt(max(1e-6, 1 - disk1DirAndCos.w * disk1DirAndCos.w))
        let upRef = abs(d1.y) < 0.99 ? V3(0, 1, 0) : V3(1, 0, 0)
        let tangent = simd_normalize(simd_cross(upRef, d1))
        let bitangent = simd_cross(d1, tangent)
        let perp = direction - d1 * cosAngle
        let lx = simd_dot(perp, tangent) / sinR
        let ly = simd_dot(perp, bitangent) / sinR
        let r2 = lx * lx + ly * ly
        let phi = disk1ColorAndPhase.w * 6.28318530718
        let litFraction = 0.5 * (1 - cos(phi))
        let litGate = smooth(0.005, 0.04, litFraction)
        var body: Float = 0
        if r2 < 1.15 && litGate > 0 {
            let edge = 1 - smooth(0.80, 1.05, sqrt(r2))
            let z = sqrt(max(0, 1 - min(r2, 1)))
            let sphereN = V3(lx, ly, z)
            let phaseL = simd_normalize(V3(sin(phi), 0.10 * sin(phi), -cos(phi)))
            let phaseLit = smooth(-0.06, 0.18, simd_dot(sphereN, phaseL)) * litGate
            let mare = 0.86 + 0.14 * vnoise(lx * 2.6 + 4.1, ly * 2.6 - 2.3)
            let earthshine = 0.008 * smooth(0.02, 0.15, litFraction)
            body = (earthshine + (1 - earthshine) * phaseLit) * mare * edge * horizonClip
        }
        let halo = exp(-r2 * 0.28) * 0.24 * litFraction * horizonClip
        return LunarSample(body: body, halo: halo, color: color)
    }
}
