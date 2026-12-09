import Foundation
import simd

/// Low, faceted rock surfaces around the anemone's buried foot.
enum AnemoneCrevice {
    static let tintMultiplier = V3(0.89, 0.90, 0.75)
    static let owner: UInt16 = 98

    static func vertices(rx: Float) -> [AnemoneBase.Vertex] {
        let scale = rx / 1.1
        // Keep the back slopes clear of the low, forward-facing roots.
        let left = rock(
            at: V3(-0.57 * scale, 0, 0.79), radii: SIMD2(0.61 * scale, 0.24), height: 0.08, phase: 0.23,
            crownOffset: V3(0.16 * scale, 0, -0.04))
        let right = rock(
            at: V3(0.53 * scale, 0, 0.88), radii: SIMD2(0.46 * scale, 0.24), height: 0.084, phase: 1.08,
            crownOffset: V3(-0.15 * scale, 0, -0.095))
        return left + right
    }

    private static func rock(at center: V3, radii: SIMD2<Float>, height: Float, phase: Float, crownOffset: V3)
        -> [AnemoneBase.Vertex]
    {
        let sides = 9
        var foot: [V3] = [], shoulder: [V3] = []
        for i in 0..<sides {
            let a = TAU * Float(i) / Float(sides) + phase
            let edge = 1 + 0.22 * sin(3 * a + phase) + 0.09 * cos(5 * a)
            let offset = V3(radii.x * cos(a), 0, radii.y * sin(a)) * edge
            foot.append(center + offset + V3(0, -0.035, 0))
            shoulder.append(
                center + crownOffset * 0.4 + offset * (0.66 + 0.12 * cos(2 * a))
                    + V3(0, height * (0.57 + 0.22 * cos(a + 0.6) + 0.15 * sin(3 * a)), 0))
        }
        let cap = center + crownOffset + V3(0, height, 0)
        var vertices: [AnemoneBase.Vertex] = []
        func face(_ a: V3, _ b: V3, _ c: V3) {
            let normal = norm(simd_cross(b - a, c - a))
            for point in [a, b, c] { vertices.append(AnemoneBase.Vertex(position: point, normal: normal)) }
        }
        for i in 0..<sides {
            let j = (i + 1) % sides
            face(foot[i], shoulder[i], foot[j])
            face(foot[j], shoulder[i], shoulder[j])
            face(shoulder[i], cap, shoulder[j])
        }
        return vertices
    }
}
