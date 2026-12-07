enum GlyphMasks {
    private static let shade: [Int] = [
        0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5,
    ]

    static func ramp(_ style: GlyphStyle, width: Int, height: Int) -> [[UInt8]] {
        let levels = style == .blocks || style == .dots ? 4 : 8
        return (0...levels).map { level in
            let amount = Double(level) / Double(levels)
            return mask(width: width, height: height) { x, y in
                switch style {
                case .blocks:
                    return shade[Int(y * 4) * 4 + Int(x * 4)] < level * 4
                case .eighths:
                    return y >= 1 - amount
                case .dots:
                    let dx = x - 0.5, dy = (y - 0.5) * Double(height) / Double(width)
                    return dx * dx + dy * dy < 0.24 * amount
                case .lines:
                    return level != 0 && abs(y - 0.5) < amount * 0.35
                case .classic:
                    return false
                }
            }
        }
    }

    static func ink(_ mask: [UInt8]) -> Int { mask.reduce(0) { $0 + Int($1) } }

    static func nearest(to source: Int, sourceMax: Int, candidates: [Int]) -> Int {
        let peak = candidates.max() ?? 0
        return candidates.indices.min {
            abs(candidates[$0] * sourceMax - source * peak)
                < abs(candidates[$1] * sourceMax - source * peak)
        } ?? 0
    }

    private static func mask(width: Int, height: Int, contains: (Double, Double) -> Bool) -> [UInt8] {
        (0..<(width * height)).map { index in
            let x = index % width, y = index / width
            var count = 0
            for sy in 0..<4 {
                for sx in 0..<4 {
                    let u = (Double(x) + (Double(sx) + 0.5) / 4) / Double(width)
                    let v = (Double(y) + (Double(sy) + 0.5) / 4) / Double(height)
                    if contains(u, v) { count += 1 }
                }
            }
            return UInt8((count * 255 + 8) / 16)
        }
    }
}
