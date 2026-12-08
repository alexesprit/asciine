import Foundation

/// Deterministic backdrop variation along Reef simulation time.
struct ReefWaterVariation {
    struct Sample: Equatable {
        let strength, blueBias: Float
    }

    private let salt: Int

    init(seed: UInt64) {
        // hash01 consumes the low 32 bits. Fold in the upper half of the scene seed.
        salt = Int(UInt32(truncatingIfNeeded: seed ^ (seed >> 32)) ^ 0xE1C9_4F68)
    }

    func sample(at seconds: Double) -> Sample {
        Sample(
            strength: lerp(0.15, 0.95, noise(seconds, spacing: 61, salt: salt)),
            blueBias: noise(seconds, spacing: 97, salt: salt &+ 0x2D53_A7B0))
    }

    private func noise(_ seconds: Double, spacing: Double, salt: Int) -> Float {
        let t = seconds / spacing
        let knot = Int(floor(t))
        let fraction = Float(t - Double(knot))
        return lerp(hash01(knot, salt), hash01(knot + 1, salt), smooth(0, 1, fraction))
    }
}
