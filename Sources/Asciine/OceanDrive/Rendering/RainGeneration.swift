import simd

/// One staggered generation in a camera-facing rain curtain. The GPU reconstructs these same
/// tile-local trajectories in resolve. Motion units are tile widths/heights, independent of density.
struct RainGeneration {
    // x = speed-scaled age, y = birth intensity, z = integrated lateral drift, w = birth slot.
    let sample: SIMD4<Float>

    init(_ birth: OceanDriveWeather.Birth, weather: OceanDriveWeather, right: SIMD2<Float>) {
        let delta = SIMD2<Float>(weather.displacement - birth.displacement)
        let shift = simd_dot(delta, right) * 0.052
        let seconds = Float(weather.tick - birth.tick) / Float(OceanDriveWeather.hz)
        sample = SIMD4(
            seconds * Float(OceanDriveWeather.fallSpeedMultiplier), birth.intensity, shift,
            Float(birth.tick / OceanDriveWeather.birthTicks))
    }

    static func tile(rows: Int, aspect: Float) -> SIMD2<Int> {
        let height = max(8, Int((Float(rows) * 0.22).rounded()))
        return SIMD2(max(4, Int((Float(height) * aspect * 0.40).rounded())), height)
    }

    var slot: UInt32 { UInt32(truncatingIfNeeded: Int(sample.w)) }

    func offset(tile: SIMD2<Int>) -> SIMD2<Int> {
        SIMD2(Int(slot &* 11 % UInt32(tile.x)), Int(slot &* 7 % UInt32(tile.y)))
    }

    struct Drop {
        let x, head, length: Int
        let light: Float
        let foreground: Bool
    }

    func drop(tileX: Int, tileY: Int, tile: SIMD2<Int>, seed: UInt32) -> Drop? {
        var h = (UInt32(tileX) &* 0x9E37_79B9) ^ (UInt32(tileY) &* 0x85EB_CA6B) ^ (slot &* 0xC2B2_AE35) ^ seed
        h ^= h >> 16
        h = h &* 0x7FEB_352D
        h ^= h >> 15
        let coverage = sample.y * (2 - sample.y)
        guard Float(h & 255) + 0.5 < coverage * 256 else { return nil }
        let size = Float((h >> 8) & 63) / 63 * (0.44 + 0.56 * sample.y)
        let age = sample.x - Float((h >> 14) & 31) / 128
        let life = (0.72 + Float((h >> 19) & 31) / 64) / 1.8
        guard age > 0, age < life else { return nil }
        let light = (0.50 + 0.29 * size + Float(h >> 28) / 80) * min(1, min(age, life - age) * 18)
        let x = 0.20 + Float((h >> 24) & 255) / 255 * 0.60 + sample.z
        let travel = age * (0.33 + 0.29 * size) * 1.8
        let y = 0.12 + Float((h >> 13) & 15) / 128 + travel
        let foreground = (h >> 8) & 1 == 0
        let tail = foreground ? 1 + Int((h >> 10) & 1) : Int(size * size * 0.17 * Float(tile.y))
        return Drop(
            x: Int(x * Float(tile.x)), head: Int(y * Float(tile.y)),
            length: 1 + min(tail, Int(travel * Float(tile.y))),
            light: light, foreground: foreground)
    }

}
