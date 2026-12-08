import Foundation
import simd

struct ReefEnvironment: Equatable {
    let direction, sideDirection: V3
    let rasterGain: V3
    let skyTop, skyBottom: V3
    let traceKey: V3
    let fillGain: V3
    let seconds: Double

    private static let skyTopBase = V3(0.016, 0.026, 0.050)
    private static let skyBottomBase = V3(0.004, 0.006, 0.012)
    private static let traceKeyBase = V3(0.84, 0.88, 0.96)

    static func timed(seconds: Double) -> Self {
        let angle = Float(seconds.truncatingRemainder(dividingBy: 86_400) / 86_400 * 2 * Double.pi)
        let elevation = -cos(angle)
        let daylight = smooth(-0.12, 0.70, elevation)
        let twilight = 1 - smooth(0.02, 0.42, abs(elevation))
        let dawn = 0.5 + 0.5 * sin(angle)
        let warm = lerp(V3(1, 0.63, 0.40), V3(1, 0.82, 0.60), dawn)
        let tint = lerp(lerp(V3(0.56, 0.75, 1), V3(repeating: 1), daylight), warm, twilight)
        let exposure = 0.38 + 0.68 * daylight + 0.38 * twilight
        let sun = norm(V3(-0.86 * sin(angle), max(0.14, elevation), 0.42))
        let direction = norm(lerp(V3(-0.35, 0.53, 0.75), sun, max(daylight, twilight)))
        return Self(
            direction: direction, sideDirection: norm(direction + V3(-0.36, -0.16, 0.24)),
            rasterGain: tint * exposure, skyTop: skyTopBase * tint * exposure,
            skyBottom: skyBottomBase * tint * exposure,
            traceKey: traceKeyBase * tint * (0.26 + 0.78 * daylight + 0.58 * twilight),
            fillGain: tint * (0.34 + 0.56 * daylight + 0.28 * twilight), seconds: seconds)
    }
}
