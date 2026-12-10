import Foundation
import simd

enum UnitSphere {
    /// Unit sphere centered at the origin, with outward normals equal to the positions.
    static let mesh: IndexedTriangleMesh = {
        let slices = 24, stacks = 16
        var vertices = [IndexedTriangleMesh.Vertex(position: V3(0, 1, 0), normal: V3(0, 1, 0))]
        var indices: [UInt32] = []
        func ring(_ latitude: Int, _ longitude: Int) -> UInt32 {
            UInt32(1 + (latitude - 1) * slices + longitude % slices)
        }
        for latitude in 1..<stacks {
            let theta = Float(latitude) * .pi / Float(stacks)
            for longitude in 0..<slices {
                let phi = Float(longitude) * TAU / Float(slices)
                let p = V3(sin(theta) * cos(phi), cos(theta), sin(theta) * sin(phi))
                vertices.append(IndexedTriangleMesh.Vertex(position: p, normal: p))
            }
        }
        let bottom = UInt32(vertices.count)
        vertices.append(IndexedTriangleMesh.Vertex(position: V3(0, -1, 0), normal: V3(0, -1, 0)))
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
        return IndexedTriangleMesh(vertices: vertices, indices: indices)
    }()
}
