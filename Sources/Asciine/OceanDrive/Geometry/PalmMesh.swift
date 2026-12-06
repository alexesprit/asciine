import Foundation
import simd

enum PalmMesh {
    private struct Rest {
        let base, hinge, crown: V3

        init(x: Float, height: Float, z: Float, ground: Float) {
            base = V3(x, ground, z)
            crown = V3(x + 0.48, height, z)
            hinge = lerp(base, crown, 0.49)
        }

        func trunk(upper: Bool) -> [[V3]] {
            let radius = lerp(0.16, 0.09, 0.49)
            let lo = upper ? hinge : base, hi = upper ? crown : hinge
            let bottom: Float = upper ? radius : 0.16, top: Float = upper ? 0.09 : radius
            return (0..<6).map { i in
                let angle = Float(i) * TAU / 6
                let a = V3(cos(angle), 0, sin(angle))
                let b = V3(cos(angle + TAU / 6), 0, sin(angle + TAU / 6))
                return [lo + b * bottom, lo + a * bottom, hi + a * top, hi + b * top]
            }
        }

        func frond(_ index: Int, direction: V3) -> [[V3]] {
            let width = V3(-direction.z, 0, direction.x) * 0.22 + V3(0, 0.12, 0)
            let rise = Float(index % 3) * 0.34
            func point(_ t: Float) -> V3 {
                crown + direction * (2.5 * t) + V3(0, (3.6 + rise) * t - (4.4 - rise) * t * t, 0)
            }
            return (0..<5).map { step in
                let a = Float(step) / 5, b = a + 0.2
                let start = width * (0.12 + sin(.pi * a)), end = width * (0.12 + sin(.pi * b))
                return [point(a) - start, point(b) - end, point(b) + end, point(a) + start]
            }
        }
    }

    private static let bark = rgb(153, 115, 96), leaf = rgb(84, 166, 131)

    static func append(
        x: Float, z: Float, ground: Float, height: Float, phase: Float, firstPart: Int,
        quad: (V3, V3, V3, V3, V3, OceanDriveGeometry.Finish, Int?) -> Void
    ) -> PalmRig {
        let rest = Rest(x: x, height: height, z: z, ground: ground)
        func draw(_ faces: [[V3]], finish: OceanDriveGeometry.Finish, part: Int? = nil) {
            let pigment = finish == .bark ? bark : leaf
            for points in faces {
                quad(points[0], points[1], points[2], points[3], pigment, finish, part)
            }
        }
        draw(rest.trunk(upper: false), finish: .bark)
        draw(rest.trunk(upper: true), finish: .bark, part: firstPart)
        var rig = PalmRig(phase: phase, crown: rest.crown, hinge: rest.hinge, upperTrunk: firstPart)
        for i in 0..<9 {
            let angle = phase + Float(i) * TAU / 9
            let direction = V3(cos(angle), 0, sin(angle))
            let part = firstPart + 1 + i
            draw(rest.frond(i, direction: direction), finish: .frond, part: part)
            rig.fronds.append(.init(part: part, axis: V3(-direction.z, 0, direction.x), phase: angle))
        }
        return rig
    }
}
