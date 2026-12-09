/// Shared CPU/Metal raster resolve atmosphere parameters (64 bytes, matches `OceanDriveRasterAtmosphere` in `OceanDrive.metal`).
struct OceanDriveRasterAtmosphere {
    let sunDirAndWeight: SIMD4<Float>
    let moonDirAndWeight: SIMD4<Float>
    let hazeColorAndDensity: SIMD4<Float>
    let hazeMaxAndEmissionKeep: SIMD4<Float>

    init(_ env: OceanDriveEnvironment) {
        let sunShare = env.sunRasterStrength * 0.72
        let moonShare = env.moonRasterStrength * 0.72
        let denom = max(0.001, env.ambient + sunShare + moonShare)
        sunDirAndWeight = SIMD4(env.sunDirection, sunShare / denom)
        moonDirAndWeight = SIMD4(env.moonDirection, moonShare / denom)
        hazeColorAndDensity = SIMD4(env.hazeColor, env.hazeDensity)
        hazeMaxAndEmissionKeep = SIMD4(env.hazeMaxOpacity, env.hazeEmissionKeep, 0, 0)
    }
}
