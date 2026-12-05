import simd

extension OceanDriveScene {
    func shadeWeather(_ buf: CellBuffer) {
        if weather.wetness > 0 { shadeRoad(buf) }
        if weather.hasDrops {
            let tile = RainGeneration.tile(rows: rows, aspect: cam.aspect)
            for birth in weather.births where birth.intensity > 0 {
                RainGeneration(birth, weather: weather, right: SIMD2(cam.right.x, cam.right.z)).draw(
                    in: buf, tile: tile, seed: weather.seed)
            }
        }
    }

    private func shadeRoad(_ buf: CellBuffer) {
        let lights = lamps.project(self)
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
            }
        }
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
                for k in 0..<drop.length {
                    let y = ty * tile.y - shift.y + drop.head - k
                    guard (0..<buf.rows).contains(y) else { continue }
                    let i = y * buf.cols + x
                    guard buf.mat[i] == 0 || buf.mat[i] == OceanDriveGeometry.Finish.paving.rawValue else { continue }
                    buf.color[i] += V3(0.22, 0.27, 0.34) * (drop.light / Float(1 + k))
                    buf.glyph[i] = glyph
                }
            }
        }
    }
}
