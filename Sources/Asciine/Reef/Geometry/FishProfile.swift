import simd

extension Fish {
    // half height of the body along its length (0 = nose, 1 = root of the tail)
    private static let profS: [Float] = [0, 0.02, 0.06, 0.12, 0.20, 0.30, 0.42, 0.55, 0.68, 0.80, 0.90, 1.0]
    private static let profH: [Float] = [
        0, 0.074, 0.124, 0.168, 0.206, 0.236, 0.248, 0.236, 0.194, 0.132, 0.086, 0.070,
    ]

    static func halfHeight(_ s: Float) -> Float {
        if s <= 0 { return 0 }
        if s >= 1 { return profH[profH.count - 1] }
        var i = 1
        while profS[i] < s { i += 1 }
        let t = (s - profS[i - 1]) / (profS[i] - profS[i - 1])
        return lerp(profH[i - 1], profH[i], t)
    }

    /// A plump head that thins out towards the tail.
    static func halfWidth(_ s: Float) -> Float { halfHeight(s) * (0.68 - 0.38 * min(s, 1)) }

}
