import simd
import Testing

@testable import AsciineEngine

struct SpheresGeometryTests {
    @Test func sphereHasTwoFacesPerEdgeAndOutwardWinding() throws {
        let mesh = UnitSphere.mesh
        try #require(mesh.indices.count.isMultiple(of: 3))
        try #require(mesh.indices.allSatisfy { mesh.vertices.indices.contains(Int($0)) })
        #expect(
            mesh.vertices.allSatisfy {
                abs(simd_length($0.position) - 1) < 0.000001 && $0.position == $0.normal
            })
        var edges: [SIMD2<UInt32>: Int] = [:]
        for start in stride(from: 0, to: mesh.indices.count, by: 3) {
            let ids = Array(mesh.indices[start..<start + 3])
            let points = ids.map { mesh.vertices[Int($0)].position }
            let face = simd_cross(points[1] - points[0], points[2] - points[0])
            try #require(simd_dot(face, points[0]) > 0)
            for (a, b) in zip(ids, [ids[1], ids[2], ids[0]]) {
                edges[SIMD2(min(a, b), max(a, b)), default: 0] += 1
            }
        }
        #expect(edges.values.allSatisfy { $0 == 2 })
        #expect(mesh.vertices.count - edges.count + mesh.indices.count / 3 == 2)
    }

    @Test func groundIsFlatWithUpwardWinding() {
        let mesh = SpheresScene.groundMesh
        #expect(mesh.vertices.allSatisfy { $0.position.y == 0 && $0.normal == V3(0, 1, 0) })
        for i in [0, 3] {
            let p = mesh.indices[i..<i + 3].map { mesh.vertices[Int($0)].position }
            #expect(simd_cross(p[1] - p[0], p[2] - p[0]).y > 0)
        }
    }
}
