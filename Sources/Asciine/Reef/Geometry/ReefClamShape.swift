import simd

enum ReefClamShape {
    private struct Stroke {
        let a, b, color: V3
    }

    static func lipPoint(_ angle: Float) -> V3 {
        let scallop = cos(angle * 16)
        let reach = sin(angle)
        return V3(0.46 * cos(angle), 0.020 * scallop * reach, (0.52 + 0.023 * scallop) * reach)
    }

    static func upperAngle(_ clam: ReefClam) -> Float { 0.90 * clam.opening }

    static func mantleReveal(_ clam: ReefClam) -> Float { smooth(0.06, 0.45, clam.opening) }

    private static func shell(upper: Bool) -> [Stroke] {
        let pale = upper ? rgb(188, 150, 123) : rgb(151, 118, 99)
        let shadow = upper ? rgb(93, 65, 70) : rgb(69, 51, 61)
        let segments = 32
        let lip = (0...segments).map { lipPoint(Float($0) * .pi / Float(segments)) }
        var strokes = zip(lip, lip.dropFirst()).map { Stroke(a: $0, b: $1, color: pale) }
        for i in stride(from: 2, to: segments, by: 2) {
            let edge = lip[i]
            let start = V3(edge.x * 0.56, 0, 0)
            let ridge = lerp(start, edge, 0.61) + V3(0, (upper ? 0.10 : -0.08) * edge.z / 0.52, 0)
            let color = i.isMultiple(of: 4) ? pale * 0.82 : shadow
            strokes.append(Stroke(a: start, b: ridge, color: shadow))
            strokes.append(Stroke(a: ridge, b: edge, color: color))
        }
        return strokes
    }

    private static let upper = shell(upper: true)
    private static let lower = shell(upper: false)
    private static let mantle: [Stroke] = {
        (0..<24).map { i in
            func edge(_ k: Int) -> V3 {
                let angle = Float(k) * .pi / 24
                return V3(0.42 * cos(angle), 0.045 + 0.023 * cos(angle * 16) * sin(angle), 0.46 * sin(angle))
            }
            let tint = i.isMultiple(of: 3) ? rgb(87, 216, 206) : rgb(44, 121, 151)
            return Stroke(a: edge(i), b: edge(i + 1), color: tint)
        }
    }()

    static let strokeCount = lower.count + upper.count + mantle.count

    static func draw(_ clam: ReefClam, stroke: (V3, V3, V3) -> Void) {
        let angle = upperAngle(clam)
        let s = sin(angle), c = cos(angle)
        func pose(_ p: V3) -> V3 { clam.hinge + V3(p.x, p.y * c + p.z * s, p.z * c - p.y * s) }
        for line in lower { stroke(clam.hinge + line.a, clam.hinge + line.b, line.color) }
        for line in upper { stroke(pose(line.a), pose(line.b), line.color) }
        let reveal = mantleReveal(clam)
        for line in mantle {
            // Sink the mantle behind the closing lips.
            let offset = clam.hinge + V3(0, -0.07 * (1 - reveal), 0)
            stroke(offset + line.a, offset + line.b, line.color * reveal)
        }
    }
}
