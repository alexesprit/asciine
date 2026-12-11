import simd
import Testing

@testable import AsciineEngine

struct OceanDriveGeometryTests {

    private func street() throws -> OceanDriveScene {
        try OceanDriveScene(cols: 192, rows: 60, cellAspect: 2, seed: 7, clock: .fixed(0))
    }

    @Test(arguments: [
        "Vehicles/Coupe", "Vehicles/Wagon", "Vehicles/SUV", "Vehicles/Hatchback", "Vehicles/Liftback",
        "Vehicles/SportsCar", "Vegetation/Palm",
        "Buildings/Hotel1", "Buildings/Hotel2", "Buildings/Hotel3", "Buildings/Hotel4",
        "Buildings/DecoTower", "Buildings/CornerCafe",
        "Street/Road", "Street/Sidewalk", "Street/LaneMarkings", "Street/Promenade", "Street/StreetLamp",
        "Buildings/Skyline",
    ])
    func oceanDriveMeshIsPackaged(name: String) throws {
        let kind: OceanDriveTriangleAsset.Kind =
            name == "Vegetation/Palm"
            ? .palm : (OceanDriveGeometry.vehicleAssetNames.contains(name) ? .vehicle : .street)
        let asset = try OceanDriveTriangleAsset.bundled(name, kind: kind)
        #expect(!asset.mesh.vertices.isEmpty && !asset.mesh.triangles.isEmpty)
        #expect(asset.url.path.hasSuffix("/" + name + ".json"))
        let scene = try street()
        #expect(scene.geometry.assetSources[name] == asset.url)
    }

    @Test func firstCoupeUsesThePackagedMesh() throws {
        let asset = try OceanDriveTriangleAsset.bundled("Vehicles/Coupe", kind: .vehicle)
        let geometry = try street().geometry
        let coupe = try #require(geometry.carMeshes.first)
        let paint = rgb(238, 90, 109)
        let triangles = geometry.mesh.triangles[coupe.triangles]
        #expect(geometry.mesh.vertices[coupe.vertices].map(\.position) == asset.mesh.vertices.map(\.position))
        #expect(coupe.paint == paint)
        #expect(triangles.map(\.material) == asset.mesh.triangles.map(\.material))
        let second = try #require(geometry.carMeshes.dropFirst().first)
        #expect(second.triangles == coupe.triangles && second.vertices == coupe.vertices && second.paint != paint)
    }

    @Test func modularSlotsCoverExtendedStreetAndPreserveCoreHotels() {
        let slots = OceanDriveGeometry.modularSlots()
        #expect(slots.map(\.x) == [-26, -16, -6, 4, 14, 24, 34, 44, 54])
        #expect(slots[2].module.assetPath == "Buildings/Hotel1" && slots[2].owner == 10)
        #expect(slots[5].module.assetPath == "Buildings/Hotel4" && slots[5].owner == 13)
        #expect(slots.allSatisfy { $0.owner < OceanDriveGeometry.firstCarOwner })
        #expect(Set(slots.map(\.owner)).count == slots.count)
    }

    @Test func palmRowsAndStreetLampsFollowCheckerboardLayout() throws {
        let geometry = try OceanDriveGeometry(seed: 7, traffic: false)
        let stations: [Float] = [-21.5, -12.5, -3.5, 5.5, 14.5, 23.5, 32.5, 41.5, 50.5, 59.5]
        for z: Float in [1.90, 13] {
            let row = geometry.palms.filter { $0.crown.z == z }
            #expect(row.count == stations.count)
            for (palm, x) in zip(row, stations) {
                #expect(abs(palm.crown.x - x - 0.48) < 0.001)
            }
        }

        let asset = try OceanDriveGeometry.checkedAsset(OceanDriveStreetLamp.assetPath)
        #expect(asset.mesh.triangles.count == 90)
        let fixtures = geometry.streetLampMeshes
        let lamps = fixtures.map(\.lamp)
        #expect(lamps.filter { $0.base.z == 2 }.map(\.base.x) == [-8, 10, 28, 46])
        #expect(lamps.filter { $0.base.z == 9.50 }.map(\.base.x) == [-17, 1, 19, 37, 55])
        #expect(lamps.allSatisfy { $0.base.y == 0.18 && $0.yaw == ($0.base.z == 9.50 ? 180 : 0) })
        for (index, fixture) in fixtures.enumerated() {
            let triangles = geometry.mesh.triangles[fixture.triangles]
            #expect(triangles.count == asset.mesh.triangles.count)
            #expect(triangles.map(\.material) == asset.mesh.triangles.map(\.material))
            #expect(triangles.map(\.lamp) == asset.mesh.triangles.map(\.lamp))
            #expect(triangles.allSatisfy { $0.owner == 72 + UInt32(index) })
            #expect(geometry.mesh.vertices[fixture.vertices].count == asset.mesh.vertices.count)
        }
    }

    @Test func repeatedHotelSpillFollowsItsPlacement() throws {
        let geometry = try OceanDriveGeometry(seed: 7)
        let original = try #require(geometry.facadeSpills[11])
        let repeated = try #require(geometry.facadeSpills[18])
        #expect(repeated.anchor - original.anchor == SIMD2<Float>(50, 0))
        func shade(_ spill: OceanDriveGeometry.FacadeSpill, owner: UInt32) -> SIMD4<Float> {
            OceanDriveSurface(
                normal: V3(0, 0, 1), midpoint: V3(spill.anchor.x, 3, spill.anchor.y - 0.5), pigment: .zero,
                tag: owner << 8 | UInt32(OceanDriveGeometry.Finish.stucco.rawValue), facadeSpill: spill
            ).attributes
        }
        let lit = shade(original, owner: 11)
        #expect(lit == shade(repeated, owner: 18))
        #expect(lit.y > 0)
    }

    @Test func skylineWindowsShareTheirPlacedTowerOwner() throws {
        let mesh = try OceanDriveGeometry(seed: 7).mesh
        let bodies = mesh.triangles.filter { $0.material.towerNumber != nil }
        let ownerGroups = Dictionary(grouping: bodies, by: \.owner)
        #expect(ownerGroups.count == 24)
        for (owner, faces) in ownerGroups {
            #expect(owner < OceanDriveGeometry.firstCarOwner)
            #expect(Set(faces.compactMap(\.material.towerNumber)).count == 1)
            let panes = mesh.triangles.filter { $0.owner == owner && $0.material.finish == .window }
            #expect(!panes.isEmpty)
            #expect(panes.allSatisfy { $0.windowKey & OceanDriveWindows.skylineFlag != 0 })
        }
    }

    @Test func windowOccupancyDropsLateAtNightAndTurnsOffSeededWindows() {
        let evening = OceanDriveEnvironment(seconds: 22 * 3600)
        let lateNight = OceanDriveEnvironment(seconds: 3.75 * 3600)
        #expect(evening.windowOccupancy > 0.9 && lateNight.windowOccupancy < 0.3)
        let tag = UInt32(10 << 8) | UInt32(OceanDriveGeometry.Finish.window.rawValue)
        let switchedKey = (0..<100).map { OceanDriveWindows.key(index: $0) }.first {
            OceanDriveWindows.isLit(key: $0, seed: 7, time: 0, occupancy: evening.windowOccupancy)
                && !OceanDriveWindows.isLit(key: $0, seed: 7, time: 0, occupancy: lateNight.windowOccupancy)
        }
        let key = switchedKey ?? 0
        #expect(key != 0)
        let glass = V3(0.19, 0.24, 0.36)
        let lit = OceanDriveSurface(
            normal: V3(0, 0, 1), midpoint: .zero, pigment: glass, tag: tag,
            roomLit: OceanDriveWindows.isLit(key: key, seed: 7, time: 0, occupancy: evening.windowOccupancy),
            environment: evening)
        let off = OceanDriveSurface(
            normal: V3(0, 0, 1), midpoint: .zero, pigment: glass, tag: tag,
            roomLit: OceanDriveWindows.isLit(key: key, seed: 7, time: 0, occupancy: lateNight.windowOccupancy),
            environment: lateNight)
        #expect(UInt8(truncatingIfNeeded: lit.tag) == OceanDriveGeometry.Finish.window.rawValue)
        #expect(V3(lit.attributes.x, lit.attributes.y, lit.attributes.z) == rgb(252, 180, 116))
        #expect(UInt8(truncatingIfNeeded: off.tag) == OceanDriveGeometry.Finish.glass.rawValue)
        let expectedGlassTint = lateNight.rasterLight(normal: V3(0, 0, 1), twoSided: false).tint
        #expect(V3(off.attributes.x, off.attributes.y, off.attributes.z) == glass * expectedGlassTint)
    }

    @Test func seededStreetMeshIsStableAndWithinDepthRange() throws {
        let scene = try street()
        let geometry = scene.geometry.mesh, repeatGeometry = try OceanDriveGeometry(seed: 7).mesh,
            variant = try OceanDriveGeometry(seed: 8).mesh
        guard geometry.vertices == repeatGeometry.vertices, geometry.triangles == repeatGeometry.triangles,
            geometry.vertices != variant.vertices,
            geometry.triangles.map(\.owner) == variant.triangles.map(\.owner),
            geometry.triangles.map(\.windowKey) == variant.triangles.map(\.windowKey),
            geometry.vertices.allSatisfy({
                abs(simd_length($0.normal) - 1) < 0.001 && simd_dot($0.position - scene.cam.pos, scene.cam.fwd) < 64
            })
        else { throw VerificationFailure("Invalid or unstable boulevard mesh.") }
    }

    @Test func trafficEntersAndLeavesOutOfView() throws {
        let standard = try street()
        let wide = try OceanDriveScene(cols: 440, rows: 50, cellAspect: 2, seed: 7, clock: .fixed(0))
        for scene in [standard, wide] {
            let mesh = scene.geometry.mesh
            let pavement = mesh.triangles.filter { $0.material.finish == .paving }.map { triangle in
                (0..<3).map { mesh.vertices[Int(triangle.indices[$0])].position }
            }
            func covers(_ corners: [V3], ray: V3) -> Bool {
                let a = corners[0], b = corners[1], c = corners[2]
                let normal = simd_cross(b - a, c - a)
                let t = simd_dot(normal, a - scene.cam.pos) / simd_dot(normal, ray)
                guard t > 0 && t < 1 else { return false }
                let p = scene.cam.pos + t * ray
                return simd_dot(normal, simd_cross(b - a, p - a)) >= 0
                    && simd_dot(normal, simd_cross(c - b, p - b)) >= 0
                    && simd_dot(normal, simd_cross(a - c, p - c)) >= 0
            }
            func hidden(_ car: StreetCar) -> Bool {
                let pose = car.pose(in: scene.traffic.settings.lanes[car.lane])
                for vertex in mesh.vertices[scene.mesh(for: car).vertices] {
                    let ray = pose.position(vertex.position) - scene.cam.pos
                    if simd_dot(ray, scene.cam.fwd) >= Camera.nearDistance
                        && !pavement.contains(where: { covers($0, ray: ray) })
                    {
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
    }

    @Test func lampAnchorsFollowTheGradeInBothDirections() throws {
        let scene = try street()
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
        let mesh = try OceanDriveGeometry(seed: 7, traffic: traffic)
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
