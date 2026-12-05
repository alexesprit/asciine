import Foundation
import simd

/// Object space geometry stays fixed. Both backends can draw each sphere by
/// scaling and translating the same indexed unit sphere.
struct SphereMesh {
    struct Vertex {
        let position, normal: V3
    }
    let vertices: [Vertex]
    let indices: [UInt32]

    static let ground = SphereMesh(
        vertices: [V3(-9, 0, 3), V3(9, 0, 3), V3(9, 0, -10), V3(-9, 0, -10)].map {
            Vertex(position: $0, normal: V3(0, 1, 0))
        },
        indices: [0, 1, 2, 0, 2, 3])

    static let sphere: SphereMesh = {
        let slices = 24, stacks = 16
        var vertices = [Vertex(position: V3(0, 1, 0), normal: V3(0, 1, 0))]
        var indices: [UInt32] = []
        func ring(_ latitude: Int, _ longitude: Int) -> UInt32 {
            UInt32(1 + (latitude - 1) * slices + longitude % slices)
        }
        for latitude in 1..<stacks {
            let theta = Float(latitude) * .pi / Float(stacks)
            for longitude in 0..<slices {
                let phi = Float(longitude) * TAU / Float(slices)
                let p = V3(sin(theta) * cos(phi), cos(theta), sin(theta) * sin(phi))
                vertices.append(Vertex(position: p, normal: p))
            }
        }
        let bottom = UInt32(vertices.count)
        vertices.append(Vertex(position: V3(0, -1, 0), normal: V3(0, -1, 0)))
        for longitude in 0..<slices {
            let next = longitude + 1
            indices += [0, ring(1, next), ring(1, longitude)]
            for latitude in 1..<(stacks - 1) {
                let a = ring(latitude, longitude), b = ring(latitude, next)
                let c = ring(latitude + 1, longitude), d = ring(latitude + 1, next)
                indices += [a, b, c, b, d, c]
            }
            indices += [bottom, ring(stacks - 1, longitude), ring(stacks - 1, next)]
        }
        return SphereMesh(vertices: vertices, indices: indices)
    }()
}
