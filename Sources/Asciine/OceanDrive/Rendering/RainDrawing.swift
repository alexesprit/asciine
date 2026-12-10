import simd

// CPU resolve counterparts to the rain and wet-road branches in oceanDrive_resolve.
// The trace overlay uses the same rain inputs and shadow-tested headlight irradiance.
extension OceanDriveScene {
    func shadeRoadSurface(_ buf: CellBuffer, headlights: ArraySlice<TraceSpotLight>) {
        let splashes = weather.intensity > 0 && !headlights.isEmpty
        if weather.wetness > 0 || splashes { shadeRoad(buf, headlights: splashes ? headlights : []) }
    }

    func drawRainDrops(_ buf: CellBuffer) {
        if weather.hasDrops {
            let tile = RainGeneration.tile(rows: rows, aspect: cam.aspect)
            for birth in weather.births where birth.intensity > 0 {
                RainGeneration(birth, weather: weather, right: SIMD2(cam.right.x, cam.right.z)).draw(
                    in: buf, tile: tile, seed: weather.seed)
            }
        }
    }

    private func shadeRoad(_ buf: CellBuffer, headlights: ArraySlice<TraceSpotLight>) {
        let lights = weather.wetness > 0 ? lamps.project(self) : []
        let road = RasterRoadLighting(scene: self, lightCount: headlights.count)
        let splashChance = 0.42 * sqrt(weather.intensity) * 256
        for i in 0..<buf.count {
            let x = i % cols, y = i / cols
            if buf.mat[i] == OceanDriveGeometry.Finish.paving.rawValue {
                var reflected = V3.zero
                // A fixed, aperiodic row pattern keeps the wet asphalt still as the lights pass.
                let ripple = Float((UInt32(y) &* 0x85EB_CA6B ^ UInt32(y * y) &* 0x27D4_EB2D) >> 24) / 255
                for light in lights {
                    let strength = light.strength(x: Float(x) + 0.5, y: Float(y) + 0.5, ripple: ripple)
                    reflected += V3(light.color.x, light.color.y, light.color.z) * strength
                }
                let grain = Float((x * 13 ^ y * 83 ^ x * y) & 7) / 7
                buf.color[i] =
                    buf.color[i] * (1 - 0.34 * weather.wetness) + reflected * (weather.wetness * (0.22 + grain * 0.67))
                if reflected.max() * weather.wetness > 0.13 { buf.glyph[i] = grain > 0.55 ? ch("=") : ch("-") }
                if !headlights.isEmpty {
                    let age = splashAge(x: x, y: y, chance: splashChance)
                    if age < 5 {
                        let beam = road.reflectedLight(
                            x: x, y: y, depth: buf.linearDepth(at: i), albedo: V3(repeating: 1), lamps: headlights)
                        if beam.max() > 0.035 {
                            buf.color[i] += beam * (1.55 - Float(age) * 0.23)
                            buf.glyph[i] = (age < 2 ? ch(":") : ch("'")) | explicitGlyphBit
                        }
                    }
                }
            }
        }
    }

    private func splashAge(x: Int, y: Int, chance: Float) -> UInt32 {
        var h = UInt32(x) &* 0x9E37_79B9 ^ UInt32(y) &* 0x85EB_CA6B ^ weather.seed
        let phase = UInt32(truncatingIfNeeded: weather.tick) &+ ((h >> 16) % 12)
        let age = phase % 12
        if age >= 5 { return age }
        h ^= (phase / 12) &* 0xC2B2_AE35
        h ^= h >> 16
        h = h &* 0x7FEB_352D
        h ^= h >> 15
        return Float(h & 255) + 0.5 < chance ? age : 12
    }
}

extension RainGeneration {
    func draw(in buf: CellBuffer, tile: SIMD2<Int>, seed: UInt32) {
        let shift = offset(tile: tile)
        let glyph = sample.z < -0.012 ? ch("/") : (sample.z > 0.012 ? ch("\\") : ch("|"))
        for ty in 0...((buf.rows - 1 + shift.y) / tile.y) {
            for tx in 0...((buf.cols - 1 + shift.x) / tile.x) {
                guard let drop = drop(tileX: tx, tileY: ty, tile: tile, seed: seed) else { continue }
                let x = tx * tile.x - shift.x + drop.x
                guard (0..<buf.cols).contains(x) else { continue }
                let color = drop.foreground ? V3(0.76, 0.88, 1.0) : V3(0.22, 0.27, 0.34)
                for k in 0..<drop.length {
                    let y = ty * tile.y - shift.y + drop.head - k
                    guard (0..<buf.rows).contains(y) else { continue }
                    let i = y * buf.cols + x
                    switch OceanDriveGeometry.Finish(rawValue: buf.mat[i]) {
                    case .neon, .window: continue
                    case nil, .paving: break
                    default: if !drop.foreground { continue }
                    }
                    buf.color[i] += color * (drop.light / Float(1 + k))
                    buf.glyph[i] = glyph | explicitGlyphBit
                }
            }
        }
    }
}
