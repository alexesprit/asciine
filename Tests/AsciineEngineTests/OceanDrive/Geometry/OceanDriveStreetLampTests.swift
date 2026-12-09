import simd
import Testing

@testable import AsciineEngine

struct OceanDriveStreetLampTests {
    private func asset() throws -> OceanDriveIndexedMesh {
        try OceanDriveGeometry.checkedAsset(OceanDriveStreetLamp.assetPath).mesh
    }

    private func lensCenter(_ mesh: OceanDriveIndexedMesh) -> V3 {
        let corners = mesh.triangles.filter { $0.lamp == .canopy }.flatMap { triangle in
            (0..<3).map { mesh.vertices[Int(triangle.indices[$0])].position }
        }
        return corners.reduce(.zero, +) / Float(corners.count)
    }

    private func geometricNormal(_ mesh: OceanDriveIndexedMesh, face: Int) -> V3 {
        let indices = mesh.triangles[face].indices
        let a = mesh.vertices[Int(indices.x)].position
        let b = mesh.vertices[Int(indices.y)].position
        let c = mesh.vertices[Int(indices.z)].position
        return norm(simd_cross(b - a, c - a))
    }

    @Test func defaultPlacementPreservesAuthoredShape() throws {
        let source = try asset()
        let lamp = OceanDriveStreetLamp()
        let placed = lamp.placedMesh(source)
        for (vertex, original) in zip(placed.vertices, source.vertices) {
            #expect(simd_distance(vertex.position, lamp.base + original.position) < 0.00001)
            #expect(simd_distance(vertex.normal, original.normal) < 0.00001)
        }
        #expect(placed.triangles.map(\.indices) == source.triangles.map(\.indices))
        #expect(placed.triangles.map(\.material) == source.triangles.map(\.material))
        #expect(placed.triangles.map(\.lamp) == source.triangles.map(\.lamp))
    }

    @Test(arguments: [Float(0), 90, 180])
    func yawRotatesEveryVertexAndNormalAboutBase(yaw: Float) throws {
        let source = try asset()
        // Non-default articulation/scales must commute with whole-fixture yaw.
        let lamp = OceanDriveStreetLamp(
            base: V3(4, 0.3, 6), height: 4.7, size: OceanDriveStreetLamp.authoredSize * SIMD2(1.4, 0.7),
            tilt: 32)
        var turned = lamp
        turned.yaw = yaw
        let reference = lamp.placedMesh(source), placed = turned.placedMesh(source)
        // Independent axis permutations, without the implementation's quaternion construction.
        func rotate(_ value: V3) -> V3 {
            switch yaw {
            case 90: return V3(value.z, value.y, -value.x)
            case 180: return V3(-value.x, value.y, -value.z)
            default: return value
            }
        }
        for (vertex, original) in zip(placed.vertices, reference.vertices) {
            #expect(simd_distance(vertex.position, lamp.base + rotate(original.position - lamp.base)) < 0.00001)
            #expect(simd_distance(vertex.normal, rotate(original.normal)) < 0.00001)
        }
        for face in placed.triangles.indices {
            #expect(
                simd_distance(geometricNormal(placed, face: face), rotate(geometricNormal(reference, face: face)))
                    < 0.0001)
        }
        #expect(placed.triangles.map(\.indices) == source.triangles.map(\.indices))
    }

    @Test(arguments: [Float(0), 180])
    func emitterCentersAndNormalsFaceTheRoad(yaw: Float) throws {
        let source = try asset()
        let lamp = OceanDriveStreetLamp(base: V3(10, 0.18, yaw == 0 ? 2 : 9.5), yaw: yaw)
        let mesh = lamp.placedMesh(source)
        let sign: Float = yaw == 0 ? 1 : -1
        // Independent rigid-transform reference from the investigation.
        let expectedCenter = lamp.base + V3(0, 3.411967, sign * 0.768712)
        let expectedNormal = V3(0, -0.978148, sign * 0.207912)
        #expect(simd_distance(lensCenter(mesh), expectedCenter) < 0.00001)
        #expect(lensCenter(mesh).z > 2 && lensCenter(mesh).z < 9.5)
        for face in mesh.triangles.indices where mesh.triangles[face].lamp == .canopy {
            #expect(simd_distance(geometricNormal(mesh, face: face), expectedNormal) < 0.00001)
            for corner in 0..<3 {
                let normal = mesh.vertices[Int(mesh.triangles[face].indices[corner])].normal
                #expect(simd_distance(normal, expectedNormal) < 0.00001)
            }
        }
    }

    @Test func heightSizeAndTiltRemainIndependent() throws {
        let source = try asset()
        let original = OceanDriveStreetLamp(base: .zero)
        let reference = original.placedMesh(source)
        let headVertices = Set(
            source.triangles.filter { $0.material.finish == .paint || $0.lamp == .canopy }
                .flatMap { [Int($0.indices.x), Int($0.indices.y), Int($0.indices.z)] })
        for variation in 0..<3 {
            var lamp = original
            if variation == 0 { lamp.height += 1.2 }
            if variation == 1 { lamp.size *= SIMD2(1.6, 0.7) }
            if variation == 2 { lamp.tilt = 38 }
            let mesh = lamp.placedMesh(source)
            let radians = lamp.tilt * .pi / 180
            let center = V3(0, lamp.height - 0.09 * cos(radians), 0.75 + 0.09 * sin(radians))
            #expect(simd_distance(lensCenter(mesh), center) < 0.00001)
            for index in source.vertices.indices where !headVertices.contains(index) {
                let scale = lamp.height / original.height
                let position = source.vertices[index].position * V3(1, scale, 1)
                let normal = norm(source.vertices[index].normal * V3(1, 1 / scale, 1))
                #expect(simd_distance(mesh.vertices[index].position, position) < 0.00001)
                #expect(simd_distance(mesh.vertices[index].normal, normal) < 0.00001)
            }
            func lensArea(_ mesh: OceanDriveIndexedMesh) -> Float {
                mesh.triangles.filter { $0.lamp == .canopy }.reduce(0) { area, triangle in
                    let p = (0..<3).map { mesh.vertices[Int(triangle.indices[$0])].position }
                    return area + 0.5 * simd_length(simd_cross(p[1] - p[0], p[2] - p[0]))
                }
            }
            let areaScale: Float = variation == 1 ? 1.6 * 0.7 : 1
            #expect(abs(lensArea(mesh) / lensArea(reference) - areaScale) < 0.00001)
            for face in mesh.triangles.indices where mesh.triangles[face].lamp == .canopy {
                let normal = V3(0, -cos(radians), sin(radians))
                #expect(simd_distance(geometricNormal(mesh, face: face), normal) < 0.00001)
                for corner in 0..<3 {
                    #expect(
                        simd_distance(mesh.vertices[Int(mesh.triangles[face].indices[corner])].normal, normal) < 0.00001
                    )
                }
            }
        }
    }
}
