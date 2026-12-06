import simd
import Testing

@testable import AsciineEngine

struct OceanDriveGeometryTests {

    private func street() -> OceanDriveScene {
        OceanDriveScene(cols: 192, rows: 60, cellAspect: 2, seed: 7)
    }

    @Test func seededStreetMeshIsStableAndWithinDepthRange() throws {
        let scene = street()
        let geometry = scene.geometry, repeatGeometry = OceanDriveGeometry(seed: 7),
            variant = OceanDriveGeometry(seed: 8)
        guard geometry.vertices == repeatGeometry.vertices, geometry.indices == repeatGeometry.indices,
            geometry.vertices != variant.vertices,
            geometry.vertices.map({ $0.tag >> 8 }) == variant.vertices.map({ $0.tag >> 8 }),
            geometry.indices.allSatisfy({ Int($0) < geometry.vertices.count }),
            geometry.vertices.allSatisfy({
                abs(simd_length($0.normal) - 1) < 0.001 && simd_dot($0.position - scene.cam.pos, scene.cam.fwd) < 64
            })
        else { throw VerificationFailure("Invalid or unstable boulevard mesh.") }
    }

    @Test func trafficEntersAndLeavesOutOfView() throws {
        let scene = street()
        func hidden(_ car: StreetCar) -> Bool {
            let pose = car.pose(in: scene.traffic.settings.lanes[car.lane])
            for vertex in scene.geometry.vertices[scene.mesh(for: car).vertices] {
                let point = pose.position(vertex.position)
                if simd_dot(point - scene.cam.pos, scene.cam.fwd) < 0 { continue }
                let hit = lerp(scene.cam.pos, point, scene.cam.pos.y / (scene.cam.pos.y - point.y))
                guard point.y < 0, (-18...OceanDriveGeometry.crest).contains(hit.x), (-2...15).contains(hit.z) else {
                    return false
                }
            }
            return true
        }
        var traffic = scene.traffic
        guard scene.geometry.carMeshes.count == traffic.settings.vehicleLengths.count else {
            throw VerificationFailure("Missing traffic appearance.")
        }
        for (mesh, length) in zip(scene.geometry.carMeshes, traffic.settings.vehicleLengths) {
            let x = scene.geometry.vertices[mesh.vertices].map(\.position.x)
            guard let front = x.max(), let rear = x.min(), abs(front - OceanDriveGeometry.nose) < 0.001,
                abs(front - rear - length) < 0.001
            else { throw VerificationFailure("Traffic bumpers differ from the rendered body.") }
        }
        let lanes = traffic.settings.lanes.sorted { $0.lateral < $1.lateral }
        guard lanes.count == 2, lanes[0].direction < 0, lanes[1].direction > 0 else {
            throw VerificationFailure("Ocean Drive requires right-hand traffic.")
        }
        var arrivals = 0, departures = 0
        for _ in 0..<(60 * OceanDriveTraffic.hz) {
            let previous = traffic.cars
            traffic.advance(to: traffic.tick + 1)
            for car in traffic.cars where !previous.contains(where: { $0.id == car.id }) {
                guard hidden(car) else {
                    throw VerificationFailure("Visible traffic admission.")
                }
                arrivals += 1
            }
            for car in previous where !traffic.cars.contains(where: { $0.id == car.id }) {
                guard hidden(car) else {
                    throw VerificationFailure("Visible traffic removal.")
                }
                departures += 1
            }
        }
        guard min(arrivals, departures) > 0 else { throw VerificationFailure("Missing traffic flow.") }
    }

    @Test func lampAnchorsFollowTheGradeInBothDirections() throws {
        let scene = street()
        for x in [OceanDriveGeometry.crest - 8, OceanDriveGeometry.crest + 8] {
            for direction: Float in [-1, 1] {
                let lane = TrafficLane(entry: x, exit: x + 15 * direction, lateral: 4)
                let car = StreetCar(
                    id: 1, lane: 0, appearance: 0, length: 4, desiredSpeed: 3, distance: OceanDriveGeometry.nose,
                    speed: 3)
                let pose = car.pose(in: lane)
                let angle = atan(x > OceanDriveGeometry.crest ? OceanDriveGeometry.downhillGrade : 0)
                for lamps in scene.lamps.cars {
                    guard lamps.contains(where: { $0.finish == .neon }),
                        lamps.contains(where: { $0.finish == .tailLamp })
                    else { throw VerificationFailure("Missing vehicle lamp fixtures") }
                    for lamp in lamps {
                        let p = lamp.center
                        let expected = V3(
                            x + direction * p.x * cos(angle) + p.y * sin(angle),
                            OceanDriveGeometry.roadHeight(at: x) - direction * p.x * sin(angle) + p.y * cos(angle),
                            lane.lateral + direction * p.z)
                        guard simd_distance(pose.position(p), expected) < 0.00001 else {
                            throw VerificationFailure("Graded lamp anchor drift")
                        }
                    }
                }
            }
        }
    }
}

extension OceanDriveGeometryTests {
    @Test(arguments: [false, true]) func streetTrianglesHaveFiniteAttributesAndConsistentWinding(traffic: Bool) throws {
        let mesh = OceanDriveGeometry(seed: 7, traffic: traffic)
        try #require(mesh.indices.count.isMultiple(of: 3))
        try #require(mesh.indices.allSatisfy { mesh.vertices.indices.contains(Int($0)) })
        for start in stride(from: 0, to: mesh.indices.count, by: 3) {
            let triangle = mesh.indices[start..<start + 3].map { mesh.vertices[Int($0)] }
            let a = triangle[0], b = triangle[1], c = triangle[2]
            let face = simd_cross(b.position - a.position, c.position - a.position)
            try #require(simd_dot(face, a.normal) > 0, "triangle \(start / 3), tag \(a.tag)")
            try #require(
                triangle.allSatisfy {
                    $0.tag == a.tag
                        && [simd_length($0.position), simd_length($0.pigment), simd_length($0.normal)]
                            .allSatisfy(\.isFinite)
                })
        }
        for car in mesh.carMeshes {
            try #require(mesh.indices.indices.contains(car.indices.lowerBound))
            try #require(mesh.indices.indices.contains(car.indices.upperBound - 1))
            #expect(mesh.indices[car.indices].allSatisfy { car.vertices.contains(Int($0)) })
        }
    }
}
