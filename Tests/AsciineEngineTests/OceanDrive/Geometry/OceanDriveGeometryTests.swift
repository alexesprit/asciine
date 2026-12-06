import simd
import Testing

@testable import AsciineEngine

struct OceanDriveGeometryTests {

    private func street() -> OceanDriveScene {
        OceanDriveScene(cols: 192, rows: 60, cellAspect: 2, seed: 7)
    }

    @Test(arguments: [
        "Vehicles/Coupe", "Vehicles/Wagon", "Vehicles/SUV", "Vehicles/Hatchback", "Vehicles/Liftback",
        "Vehicles/SportsCar", "Vegetation/Palm",
        "Buildings/Hotel1", "Buildings/Hotel2", "Buildings/Hotel3", "Buildings/Hotel4", "Street/Road",
        "Street/Sidewalk", "Street/LaneMarkings", "Buildings/Skyline",
    ])
    func oceanDriveMeshIsPackaged(name: String) throws {
        let kind: OceanDriveTriangleAsset.Kind =
            name == "Vegetation/Palm"
            ? .palm : (OceanDriveGeometry.vehicleAssetNames.contains(name) ? .vehicle : .street)
        let asset = try OceanDriveTriangleAsset.bundled(name, kind: kind)
        #expect(!asset.mesh.vertices.isEmpty && !asset.mesh.triangles.isEmpty)
        #expect(asset.url.path.hasSuffix("/" + name + ".json"))
        #expect(street().geometry.assetSources[name] == asset.url)
    }

    @Test func firstCoupeUsesThePackagedMesh() throws {
        let asset = try OceanDriveTriangleAsset.bundled("Vehicles/Coupe", kind: .vehicle)
        let geometry = street().geometry
        let coupe = try #require(geometry.carMeshes.first)
        let paint = rgb(238, 90, 109)
        let triangles = geometry.mesh.triangles[coupe.triangles]
        #expect(geometry.mesh.vertices[coupe.vertices].map(\.position) == asset.mesh.vertices.map(\.position))
        #expect(coupe.paint == paint)
        #expect(triangles.map(\.material) == asset.mesh.triangles.map(\.material))
        let second = try #require(geometry.carMeshes.dropFirst().first)
        #expect(second.triangles == coupe.triangles && second.vertices == coupe.vertices && second.paint != paint)
    }

    @Test func seededStreetMeshIsStableAndWithinDepthRange() throws {
        let scene = street()
        let geometry = scene.geometry.mesh, repeatGeometry = OceanDriveGeometry(seed: 7).mesh,
            variant = OceanDriveGeometry(seed: 8).mesh
        guard geometry.vertices == repeatGeometry.vertices, geometry.triangles == repeatGeometry.triangles,
            geometry.vertices != variant.vertices,
            geometry.triangles.map(\.owner) == variant.triangles.map(\.owner),
            geometry.vertices.allSatisfy({
                abs(simd_length($0.normal) - 1) < 0.001 && simd_dot($0.position - scene.cam.pos, scene.cam.fwd) < 64
            })
        else { throw VerificationFailure("Invalid or unstable boulevard mesh.") }
    }

    @Test func trafficEntersAndLeavesOutOfView() throws {
        let scene = street()
        func hidden(_ car: StreetCar) -> Bool {
            let pose = car.pose(in: scene.traffic.settings.lanes[car.lane])
            for vertex in scene.geometry.mesh.vertices[scene.mesh(for: car).vertices] {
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
            let x = scene.geometry.mesh.vertices[mesh.vertices].map(\.position.x)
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
    @Test func onlyExplicitLampMembersContributeToTheReflectionAnchor() throws {
        let points = [V3(2, 1, 0.2), V3(2, 2, 0.4), V3(2, 1, 0.6), V3(20, 30, -15)]
        let material = OceanDriveIndexedMesh.Material(finish: .neon, pigment: V3(1, 0.7, 0.4))
        let mesh = OceanDriveIndexedMesh(
            vertices: points.map { .init(position: $0, normal: V3(1, 0, 0)) },
            triangles: [
                .init(indices: SIMD3(3, 1, 0), material: material),
                .init(indices: SIMD3(2, 1, 0), material: material, lamp: .frontPositiveZ),
            ])
        let geometry = OceanDriveGeometry(
            mesh: mesh, carMeshes: [.init(vertices: 0..<4, triangles: 0..<2, radius: 40)])
        let lamps = LampReflections(geometry: geometry).cars[0]
        try #require(lamps.count == 1)
        #expect(simd_distance(lamps[0].center, V3(2, 1.5, 0.4)) < 0.000001)
    }

    @Test(arguments: [false, true]) func streetTrianglesHaveFiniteAttributesAndConsistentWinding(traffic: Bool) throws {
        let mesh = OceanDriveGeometry(seed: 7, traffic: traffic)
        let moving = Set(mesh.verticesByPalmPart.flatMap { $0 })
        #expect(Set(mesh.mesh.vertices.indices.filter { mesh.mesh.vertices[$0].deformationPart != nil }) == moving)
        for (i, triangle) in mesh.mesh.triangles.enumerated() {
            let ids = triangle.indices
            try #require((0..<3).allSatisfy { mesh.mesh.vertices.indices.contains(Int(ids[$0])) })
            let a = mesh.mesh.vertices[Int(ids.x)], b = mesh.mesh.vertices[Int(ids.y)],
                c = mesh.mesh.vertices[Int(ids.z)]
            let face = simd_cross(b.position - a.position, c.position - a.position)
            try #require(simd_dot(face, a.normal) > 0, "triangle \(i), owner \(triangle.owner)")
            try #require(
                [a, b, c].allSatisfy { [simd_length($0.position), simd_length($0.normal)].allSatisfy(\.isFinite) })
        }
        for car in mesh.carMeshes {
            try #require(mesh.mesh.triangles.indices.contains(car.triangles.lowerBound))
            try #require(mesh.mesh.triangles.indices.contains(car.triangles.upperBound - 1))
            #expect(
                mesh.mesh.triangles[car.triangles].allSatisfy { triangle in
                    (0..<3).allSatisfy { car.vertices.contains(Int(triangle.indices[$0])) }
                })
        }
    }
}
