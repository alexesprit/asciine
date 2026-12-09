import Foundation
import simd

/// A buried foot, flared column and shallow oral disc in one surface.
struct AnemoneBase {
    struct Vertex {
        let position, normal: V3
    }

    static let rootInset: Float = 0.025
    private static let sides = 24
    private static let rim = 4
    private static let profile: [SIMD2<Float>] = [
        SIMD2(0.53, -0.04), SIMD2(0.58, 0.048), SIMD2(0.72, 0.123), SIMD2(0.87, 0.178),
        SIMD2(0.93, 0.220), SIMD2(0.81, 0.282), SIMD2(0.35, 0.289), SIMD2(0, 0.282),
    ]
    // Radial fractions on the disc triangles used by the seeded root distribution.
    private static let discRadii: [Float] = [1, 0.66, 0.29, 0]
    private static let discShift: Float = 0.105

    let vertices: [Vertex]
    let indices: [UInt32]

    init(rx: Float, rz: Float) {
        let sides = Self.sides
        let rings = Self.profile.count - 1
        var positions: [V3] = []
        for ring in 0..<rings {
            let p = Self.profile[ring]
            for side in 0..<sides {
                let angle = Float(side) * TAU / Float(sides)
                let fold = 0.65 * sin(3 * angle + 0.4) + 0.35 * sin(5 * angle - 0.8)
                let rimWeight = smooth(0.12, 0.35, p.y)
                let radialWave = 0.048 * cos(2 * angle + 0.8) + 0.030 * sin(7 * angle)
                let spread = p.x * (1 + 0.09 * fold + rimWeight * radialWave)
                let foldWeight = smooth(0.04, 0.22, p.y)
                let lateralFold = 0.10 * sin(2 * angle + 0.6) + 0.034 * cos(4 * angle - 0.7)
                let verticalFold = 0.080 * sin(2 * angle + 2) + 0.031 * cos(3 * angle - 0.8) - 0.038 * sin(angle)
                let radius = spread + lateralFold * p.x * foldWeight
                let y = p.y + 0.009 * p.x * fold + verticalFold * p.x * foldWeight
                positions.append(
                    V3(rx * radius * cos(angle) + Self.discShift * foldWeight, y, rz * radius * sin(angle)))
            }
        }
        let center = positions.count
        positions.append(V3(Self.discShift, Self.profile[rings].y, 0))
        let foot = positions.count
        positions.append(V3(0, Self.profile[0].y, 0))

        var vertices: [Vertex] = []
        var indices: [UInt32] = []
        for ring in 0..<rings {
            for side in 0..<sides {
                let a = ring * sides + side
                let b = ring * sides + (side + 1) % sides
                let left = ring * sides + (side + sides - 1) % sides
                let below = ring > 0 ? a - sides : a
                let above = ring + 1 < rings ? a + sides : center
                let sideNormal = norm(simd_cross(positions[above] - positions[below], positions[b] - positions[left]))
                let normal = ring == 0 ? norm(sideNormal + V3(0, -0.75, 0)) : sideNormal
                vertices.append(Vertex(position: positions[a], normal: normal))
                if ring == 0 { indices += [UInt32(a), UInt32(b), UInt32(foot)] }
                indices += [UInt32(a), UInt32(above), UInt32(b)]
                if ring + 1 < rings {
                    indices += [UInt32(b), UInt32(above), UInt32(b + sides)]
                }
            }
        }
        vertices += [
            Vertex(position: positions[center], normal: V3(0, 1, 0)),
            Vertex(position: positions[foot], normal: V3(0, -1, 0)),
        ]
        self.vertices = vertices
        self.indices = indices
    }

    /// Interpolate the same triangles rendered across the oral disc.
    func discPoint(radius: Float, angle: Float) -> V3 {
        let sides = Self.sides
        let sector = (angle / TAU) * Float(sides)
        let start = Int(sector.rounded(.down))
        let side = (start % sides + sides) % sides
        let next = (side + 1) % sides
        let fraction = sector - Float(start)
        let disc = Self.discRadii
        let band = (0..<(disc.count - 1)).last { disc[$0] >= radius } ?? 0
        let ring = Self.rim + band
        let outer = disc[band], inner = disc[band + 1]
        let inward = (outer - radius) / (outer - inner)
        let a = vertices[ring * sides + side].position
        let b = vertices[ring * sides + next].position
        if inner == 0 { return lerp(lerp(a, b, fraction), vertices[vertices.count - 2].position, inward) }
        let c = vertices[(ring + 1) * sides + side].position
        let d = vertices[(ring + 1) * sides + next].position
        if fraction + inward <= 1 { return a + (b - a) * fraction + (c - a) * inward }
        return d + (c - d) * (1 - fraction) + (b - d) * (1 - inward)
    }
}
