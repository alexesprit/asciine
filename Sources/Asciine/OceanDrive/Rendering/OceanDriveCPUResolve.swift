import simd

private let roadGlyphRamp = Array(".:-=+*#%@".utf8)

/// Resolves the winning CPU raster cells. The Metal counterpart is oceanDrive_resolve
/// in Shaders/OceanDrive.metal. Both use decoded forward depth for pavement and haze.
func resolveOceanDriveCPU(scene: OceanDriveScene, buffer buf: CellBuffer) {
    let (lamps, headlightCount) = scene.vehicleSpotLights()
    let road = RasterRoadLighting(scene: scene, lightCount: lamps.count)
    let env = scene.environment
    let sky = env.skyField(cloudShadowStrength: env.cloudShadowStrength)
    let atmo = OceanDriveRasterAtmosphere(env)
    let applyCloudShadow = sky.cloudShadowStrength > 0.001
    let sunDir = V3(atmo.sunDirAndWeight.x, atmo.sunDirAndWeight.y, atmo.sunDirAndWeight.z)
    let moonDir = V3(atmo.moonDirAndWeight.x, atmo.moonDirAndWeight.y, atmo.moonDirAndWeight.z)
    let sunWeight = atmo.sunDirAndWeight.w
    let moonWeight = atmo.moonDirAndWeight.w
    let skyOrigin = road.origin
    for i in 0..<buf.count {
        if buf.mat[i] == 0 {
            let x = i % scene.cols, y = i / scene.cols
            if let cell = ASCIISky.resolve(sky: sky, origin: skyOrigin, direction: road.rayDirection(x: x, y: y)) {
                buf.glyph[i] = cell.glyph
                buf.color[i] = cell.color
            }
            continue
        }
        OceanDriveRasterInterpolation.restoreAttributes(in: buf, at: i)
        let depth = buf.linearDepth(at: i)
        let finish = OceanDriveGeometry.Finish(rawValue: buf.mat[i])
        let emissive = finish == .window || finish == .neon
        var light = buf.lum[i]
        if applyCloudShadow && !emissive {
            let (point, _) = road.worldPointAndDistance(x: i % scene.cols, y: i / scene.cols, depth: depth)
            let sunT = sunWeight > 0.001 ? sky.cloudTransmittance(point: point, lightDirection: sunDir) : 1
            let moonT = moonWeight > 0.001 ? sky.cloudTransmittance(point: point, lightDirection: moonDir) : 1
            let shadow = 1 - (1 - sunT) * sunWeight - (1 - moonT) * moonWeight
            light *= shadow
        }
        buf.color[i] = buf.par[i] * light
        switch finish {
        case .paving:
            buf.glyph[i] = ch(".")
            if !lamps.isEmpty {
                let reflected = road.reflectedLight(
                    x: i % scene.cols, y: i / scene.cols, depth: depth, albedo: buf.par[i], lamps: lamps[...]
                )
                buf.color[i] += reflected
                buf.glyph[i] = roadGlyphRamp[Int(clamp01(reflected.max() / 0.85) * 7)]
            }
        case .paint: buf.glyph[i] = ch("=")
        case .glass: buf.glyph[i] = ch(":")
        case .window: buf.glyph[i] = ch("#")
        case .neon: buf.glyph[i] = ch("@")
        default: buf.glyph[i] = roadGlyphRamp[Int(clamp01(light) * 8)]
        }
    }
    scene.shadeRoadSurface(buf, headlights: lamps.prefix(headlightCount))
    let hazeDensity = atmo.hazeColorAndDensity.w
    let hazeMax = atmo.hazeMaxAndEmissionKeep.x
    if hazeDensity > 0 && hazeMax > 0 {
        let hazeColor = V3(atmo.hazeColorAndDensity.x, atmo.hazeColorAndDensity.y, atmo.hazeColorAndDensity.z)
        let emissionKeep = atmo.hazeMaxAndEmissionKeep.y
        for i in 0..<buf.count where buf.mat[i] != 0 {
            let (_, dist) = road.worldPointAndDistance(
                x: i % scene.cols, y: i / scene.cols, depth: buf.linearDepth(at: i))
            let haze = hazeMax * (1 - exp(-hazeDensity * dist))
            let finish = OceanDriveGeometry.Finish(rawValue: buf.mat[i])
            let emissive = finish == .window || finish == .neon
            let transmit = lerp(1 - haze, 1, emissive ? emissionKeep : 0)
            buf.color[i] = buf.color[i] * transmit + hazeColor * haze
        }
    }
    scene.drawRainDrops(buf)
}
