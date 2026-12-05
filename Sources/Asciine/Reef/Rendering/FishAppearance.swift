import Foundation
import simd

extension Fish {
    static let orange = rgb(255, 126, 26)
    static let deep = rgb(230, 72, 20)
    static let face = rgb(255, 172, 62)
    static let white = rgb(250, 248, 240)
    static let dark = rgb(104, 80, 148)
    static let rimTint = rgb(208, 224, 255)
    static let eyeTint = rgb(255, 236, 170)
    static let ramp: [UInt8] = Array("-=+#@&%8BQ$".utf8)
    static let oid: UInt16 = 1

    static let eyeAt = V3(0.5 - 0.09, 0.055, 0)
    static let eyeR: Float = 0.044
    static let pupilTint = rgb(74, 64, 124)

    /// Colour of the skin at a point of the unbent body. `mark` is 1 on the
    /// iris, 2 on the pupil, 3 on the dark edge of a bar and 4 on the mouth.
    static func skin(_ lp: V3) -> (color: V3, mark: Int) {
        let s = 0.5 - lp.x
        let h = max(halfHeight(s), 1e-3)
        let v = clampf(lp.y / h, -1, 1)

        let ex = lp.x - eyeAt.x, ey = lp.y - eyeAt.y
        let ed = (ex * ex + ey * ey).squareRoot()
        if ed < eyeR * 0.5 { return (pupilTint, 2) }
        if ed < eyeR { return (eyeTint, 1) }

        // the mouth: a slit round the tip of the snout, corners turned down
        if s < 0.036 && abs(lp.y - (-0.010 - 0.35 * s)) < 0.010 { return (dark, 4) }

        // three white bars, each edged in dark
        let d1 = abs(s - (0.222 - 0.030 * v)) - 0.046
        let d2 = abs(s - (0.535 - 0.045 * (1 - v * v))) - (0.058 + 0.012 * v)
        let d3 = abs(s - 0.885) - 0.030
        let d = min(d1, min(d2, d3))
        if d < 0 { return (white, 0) }
        if d < 0.011 { return (dark, 3) }

        var c = lerp(deep, orange, smooth(-1.4, 0.2, v))
        c = lerp(c, face, smooth(0.17, 0.02, s) * 0.8)
        return (c, 0)
    }

    static func finColor(_ q: Float) -> V3 {
        if q < 0.5 { return lerp(deep, orange, q * 2) }
        if q < 0.62 { return lerp(orange, dark, (q - 0.5) / 0.12) }
        if q < 0.84 { return dark }
        return rimTint
    }
}
