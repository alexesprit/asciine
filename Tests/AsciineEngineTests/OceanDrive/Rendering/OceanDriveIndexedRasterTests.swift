import simd
import Testing

@testable import AsciineEngine

struct OceanDriveIndexedRasterTests {
    private let lens = OceanDriveLens(eye: .zero, direction: V3(0, 0, -1), focalHeight: 0.125)

    @Test(arguments: [false, true])
    func sharedCornersSelectPrimitiveMaterialsAndInterpolateLighting(reordered: Bool) throws {
        let positions = [V3(-3, 3, -1), V3(-3, -3, -1), V3(3, 3, -1), V3(3, -3, -1)]
        let up = V3(0, 1, 0), down = -up
        let normals = [up, down, down, down]
        let order = reordered ? [3, 1, 0, 2] : [0, 1, 2, 3]
        let indices = order.indices.map { UInt32(order.firstIndex(of: $0)!) }
        let mesh = OceanDriveIndexedMesh(
            vertices: order.map { .init(position: positions[$0], normal: normals[$0]) },
            triangles: [
                .init(
                    indices: SIMD3(indices[0], indices[1], indices[2]), material: .init(finish: .paving, pigment: .one),
                    owner: 4),
                .init(
                    indices: SIMD3(indices[2], indices[1], indices[3]), material: .init(finish: .paint, pigment: .one),
                    owner: 5),
            ])
        let scene = try OceanDriveScene(
            cols: 8, rows: 8, cellAspect: 1, seed: 7, lens: lens, trafficEnabled: false,
            geometry: OceanDriveGeometry(mesh: mesh), clock: .fixed(0))
        let raster = scene.makeCPU()
        _ = raster.render(measure: false, profile: nil)
        let grid = raster.output.buf
        let first = 2 * 8 + 2, second = 5 * 8 + 5
        let light = scene.environment
        let upLight = light.rasterLight(normal: up, twoSided: false).intensity
        let downLight = light.rasterLight(normal: down, twoSided: false).intensity
        let expected = 0.5 * upLight + 0.5 * downLight
        #expect(abs(grid.lum[first] - expected) < 0.00001)
        #expect(grid.oid[first] == 4 && grid.mat[first] == OceanDriveGeometry.Finish.paving.rawValue)
        #expect(grid.oid[second] == 5 && grid.mat[second] == OceanDriveGeometry.Finish.paint.rawValue)
    }

    @Test func cachedStreetRelightsAndReprojectsLikeAFreshAdapter() throws {
        let scene = try OceanDriveScene(
            cols: 96, rows: 54, cellAspect: 2, seed: 7, trafficEnabled: false, clock: .fixed(0))
        let cached = scene.makeCPU()
        _ = cached.render(measure: false, profile: nil)
        let original = cached.output.buf.oid
        let originalLight = cached.output.buf.lum
        let originalCamera = scene.cam

        scene.clock = .fixed(12 * 3600)
        _ = cached.render(measure: false, profile: nil)
        #expect(cached.output.buf.oid == original)
        #expect(cached.output.buf.lum != originalLight)

        var pose = CameraPose(originalCamera)
        pose.position += originalCamera.right * 2
        scene.developmentCameraPose = pose
        _ = cached.render(measure: false, profile: nil)
        #expect(cached.output.buf.oid != original)
        let fresh = scene.makeCPU()
        _ = fresh.render(measure: false, profile: nil)
        #expect(cached.output.buf.oid == fresh.output.buf.oid)
        #expect(cached.output.buf.depth == fresh.output.buf.depth)

        scene.developmentCameraPose = nil
        _ = cached.render(measure: false, profile: nil)
        #expect(scene.cam == originalCamera)
        #expect(cached.output.buf.oid == original)
    }

    @Test func vehicleBeamsBrightenDryRoadCellsAtNight() throws {
        let traffic = OceanDriveTraffic(
            seed: 7, settings: OceanDriveGeometry.trafficSettings, warmupTicks: 30 * OceanDriveTraffic.hz)
        let scene = try OceanDriveScene(
            cols: 256, rows: 112, cellAspect: 2, seed: 7, traffic: traffic, clock: .fixed(0))
        scene.rainMode = .off
        scene.advance(11)
        let raster = scene.makeCPU()
        func brightRoadStrokes(at hour: Int) -> Int {
            scene.clock = .fixed(hour * 3600)
            _ = raster.render(measure: false, profile: nil)
            let grid = raster.output.buf
            return grid.mat.indices.count { i in
                grid.mat[i] == OceanDriveGeometry.Finish.paving.rawValue && grid.glyph[i] != ch(".")
                    && grid.color[i].max() > (grid.par[i] * grid.lum[i]).max()
            }
        }
        #expect(brightRoadStrokes(at: 0) > 0)
        #expect(brightRoadStrokes(at: 12) == 0)
    }

    @Test func standaloneTriangleClipsAfterVehicleTransform() throws {
        // The lane's pose translates the mesh by (1, 0, 1). After that, the
        // apex projects to (4, 0) but lies before the near plane. The clipped
        // triangle begins at row 4 with the other two corners at row 6.
        let positions = [V3(0, 0.1, -0.025), V3(-0.4, -0.2, -0.1), V3(0.4, -0.2, -0.1)]
        let mesh = OceanDriveIndexedMesh(
            vertices: positions.map { .init(position: $0 - V3(1, 0, 1), normal: V3(0, 1, 0)) },
            triangles: [.init(indices: SIMD3(0, 1, 2), material: .init(finish: .paving, pigment: .one))])
        var settings = OceanDriveGeometry.trafficSettings
        settings.lanes = [TrafficLane(entry: 1, exit: 38, lateral: 1, arrivalTicks: nil)]
        let car = StreetCar(
            id: 1, lane: 0, appearance: 0, length: 4, desiredSpeed: 3, distance: OceanDriveGeometry.nose, speed: 3)
        let traffic = try OceanDriveTraffic(seed: 7, settings: settings, initial: [car])
        let geometry = OceanDriveGeometry(
            mesh: mesh, carMeshes: [.init(vertices: 0..<3, triangles: 0..<1, radius: 2)])
        let scene = try OceanDriveScene(
            cols: 8, rows: 8, cellAspect: 1, seed: 7, lens: lens, traffic: traffic, geometry: geometry, clock: .fixed(0)
        )
        let raster = scene.makeCPU()
        _ = raster.render(measure: false, profile: nil)
        let grid = raster.output.buf
        #expect(grid.oid[2 * 8 + 3] == 0)
        #expect(grid.oid[5 * 8 + 3] == car.owner)
        #expect(abs(grid.linearDepth(at: 5 * 8 + 3) - 0.08) < 0.000001)
    }
}
