import AsciineRenderToolSupport
import Metal
import simd
import Testing

@testable import AsciineEngine

extension MetalTests {
    @Test func streetRasterClipsAgainstItsNativeNearPlane() throws {
        // Screen positions (4, 0), (0, 6), and (8, 6) with focal length four.
        let crossing = [V3(0, 0.025, -0.025), V3(-0.1, -0.05, -0.1), V3(0.1, -0.05, -0.1)]
        let hidden = [V3(0, 0.025, -0.025), V3(-0.025, -0.0125, -0.025), V3(0.025, -0.0125, -0.025)]
        let mesh = OceanDriveIndexedMesh(
            vertices: (crossing + hidden).map { .init(position: $0, normal: V3(0, 1, 0)) },
            triangles: [
                .init(indices: SIMD3(0, 1, 2), material: .init(finish: .paving, pigment: .one), owner: 0x1234),
                .init(indices: SIMD3(3, 4, 5), material: .init(finish: .paving, pigment: .one), owner: 0x2345),
            ])
        let scene = try indexedStreet(mesh, focalHeight: 0.5)
        let layers = try streetLayers(scene)
        let tags = words(layers[0])
        // Homogeneous clipping intersects the triangle at y = 4.
        #expect(tags[2 * 8 + 3] == 0)
        #expect(tags[5 * 8 + 3] == 0x123402)
        #expect(!tags.contains(0x234502))
        let attachment = Float(bitPattern: words(layers[1])[5 * 8 + 3])
        // Keep the original oracle and tolerance in its view-depth-over-64 units.
        let depth = MetalRasterDepth(range: OceanDriveScene.rasterRange).linearDepth(attachment) / 64
        let expected = Float(1 / (64 * (40 - 30 * (5.5 / 6))))
        #expect(depth.isFinite && abs(depth - expected) < 0.0000001, "depth \(depth), expected \(expected)")
    }

    @Test func clippedStreetInterpolatesSmoothLightAndReconstructsWorldPosition() throws {
        let positions = [V3(0, 0.025, -0.025), V3(-0.1, -0.05, -0.1), V3(0.1, -0.05, -0.1)]
        let normals = [V3(0, 1, 0), V3(0, -1, 0), V3(0, -1, 0)]
        let mesh = OceanDriveIndexedMesh(
            vertices: zip(positions, normals).map { .init(position: $0, normal: $1) },
            triangles: [.init(indices: SIMD3(0, 1, 2), material: .init(finish: .paving, pigment: .one), owner: 4)])
        let scene = try indexedStreet(mesh, focalHeight: 0.5)
        let cpu = scene.makeCPU()
        _ = cpu.render(measure: false, profile: nil)
        let cell = 5 * 8 + 3
        let layers = try streetLayers(scene)
        #expect(words(layers[0])[cell] == 0x402)
        let gpuLight = Float(bitPattern: words(layers[2])[cell * 4 + 3])
        let top = scene.environment.rasterLight(normal: normals[0], twoSided: false).intensity
        let bottom = scene.environment.rasterLight(normal: normals[1], twoSided: false).intensity
        // At (3.5,5.5), the perspective weights are 4/15, 5/12, 19/60.
        let expected = (4 * top + 11 * bottom) / 15
        #expect(abs(gpuLight - expected) < 0.00001)
        #expect(abs(cpu.output.buf.lum[cell] - expected) < 0.00001)
        let attachment = Float(bitPattern: words(layers[1])[cell])
        let depth = MetalRasterDepth(range: OceanDriveScene.rasterRange).linearDepth(attachment)
        let point = RasterRoadLighting(scene: scene, lightCount: 0).worldPointAndDistance(x: 3, y: 5, depth: depth)
            .point
        #expect(simd_length(point - V3(-0.01, -0.03, -0.08)) < 0.000001)
    }

    @Test(arguments: [Float(1), 64, 120, 256])
    func streetResolvesCentimetreSeparationAtDistance(depth: Float) throws {
        let near = depth - 0.014
        let positions = [depth, near].flatMap { z in [V3(-z, z, -z), V3(z, z, -z), V3(-z, -z, -z)] }
        let mesh = OceanDriveIndexedMesh(
            vertices: positions.map { .init(position: $0, normal: V3(0, 0, 1)) },
            triangles: [
                .init(indices: SIMD3(0, 1, 2), material: .init(finish: .paving, pigment: .one), owner: 1),
                .init(indices: SIMD3(3, 4, 5), material: .init(finish: .paint, pigment: .one), owner: 2),
            ])
        let scene = try indexedStreet(mesh, focalHeight: 0.5)
        let layers = try streetLayers(scene)
        #expect(words(layers[0])[9] == 0x208)
        let attachment = Float(bitPattern: words(layers[1])[9])
        let reconstructed = MetalRasterDepth(range: OceanDriveScene.rasterRange).linearDepth(attachment)
        #expect(abs(reconstructed - near) < 0.0001)
        let cpu = scene.makeCPU()
        _ = cpu.render(measure: false, profile: nil)
        #expect(cpu.output.buf.oid[9] == 2)
        #expect(abs(cpu.output.buf.linearDepth(at: 9) - near) < 0.0001)
    }

    @Test func streetRasterUsesReorderedSharedVerticesAndPerPrimitiveMaterials() throws {
        // Corners occupy (7, 7), (1, 7), (1, 1), and (7, 1) in this vertex order.
        let positions = [V3(3, -3, -1), V3(-3, -3, -1), V3(-3, 3, -1), V3(3, 3, -1)]
        let normals = [V3(0, -1, 0), V3(0, -1, 0), V3(0, 1, 0), V3(0, -1, 0)]
        let mesh = OceanDriveIndexedMesh(
            vertices: zip(positions, normals).map { .init(position: $0, normal: $1) },
            triangles: [
                .init(indices: SIMD3(2, 1, 3), material: .init(finish: .paint, pigment: V3(1, 0, 0)), owner: 5),
                .init(indices: SIMD3(3, 1, 0), material: .init(finish: .paving, pigment: V3(0, 1, 0)), owner: 6),
            ])
        let scene = try indexedStreet(mesh, focalHeight: 0.125)
        let layers = try streetLayers(scene)
        let tags = words(layers[0])
        let attrs = words(layers[2]).map { Float(bitPattern: $0) }
        let first = 2 * 8 + 2, second = 5 * 8 + 5
        #expect(tags[first] == 0x508 && tags[second] == 0x602)
        #expect(attrs[first * 4] > 0 && attrs[second * 4 + 1] > 0)
        let upLight = scene.environment.rasterLight(normal: V3(0, 1, 0), twoSided: false).intensity
        let downLight = scene.environment.rasterLight(normal: V3(0, -1, 0), twoSided: false).intensity
        let expected = 0.5 * upLight + 0.5 * downLight
        #expect(abs(attrs[first * 4 + 3] - expected) < 0.00001)

        let cpu = scene.makeCPU()
        _ = cpu.render(measure: false, profile: nil)
        for i in [first, second] {
            #expect(tags[i] == UInt32(cpu.output.buf.oid[i]) << 8 | UInt32(cpu.output.buf.mat[i]))
            #expect(abs(attrs[i * 4 + 3] - cpu.output.buf.lum[i]) < 0.00001)
        }
    }

    @Test func vehicleHeadlightGroupKeepsDecorativeNeonUntinted() throws {
        // Both triangles share corners and an authored material. Only the first is a headlight.
        let positions = [V3(3, -3, -1), V3(-3, -3, -1), V3(-3, 3, -1), V3(3, 3, -1)]
        let pigment = V3(0, 1, 0.5)
        let material = OceanDriveIndexedMesh.Material(finish: .neon, pigment: pigment)
        let mesh = OceanDriveIndexedMesh(
            vertices: positions.map { .init(position: $0 - V3(1, 0, 1), normal: V3(0, 0, 1)) },
            triangles: [
                .init(indices: SIMD3(2, 1, 3), material: material, lamp: .frontPositiveZ),
                .init(indices: SIMD3(3, 1, 0), material: material),
            ])
        var settings = OceanDriveGeometry.trafficSettings
        settings.lanes = [TrafficLane(entry: 1, exit: 38, lateral: 1, arrivalTicks: nil)]
        let car = StreetCar(
            id: 1, lane: 0, appearance: 0, length: 4, desiredSpeed: 3, distance: OceanDriveGeometry.nose,
            speed: 3, lampGain: 1.35, headlightTint: .cool)
        let traffic = try OceanDriveTraffic(seed: 7, settings: settings, initial: [car])
        let lens = OceanDriveLens(eye: .zero, direction: V3(0, 0, -1), focalHeight: 0.125)
        let geometry = OceanDriveGeometry(mesh: mesh, carMeshes: [.init(vertices: 0..<4, triangles: 0..<2, radius: 8)])
        let scene = try OceanDriveScene(
            cols: 8, rows: 8, cellAspect: 1, seed: 7, lens: lens, traffic: traffic, geometry: geometry, clock: .fixed(0)
        )

        let layers = try streetLayers(scene)
        let tags = words(layers[0])
        let attrs = words(layers[2]).map { Float(bitPattern: $0) }
        let cpu = scene.makeCPU()
        _ = cpu.render(measure: false, profile: nil)
        let tag = car.owner << 8 | UInt32(OceanDriveGeometry.Finish.neon.rawValue)
        let cool = StreetCar.HeadlightTint.cool.pigment
        for (cell, expected) in [(2 * 8 + 2, SIMD4(cool, car.lampGain)), (5 * 8 + 5, SIMD4(pigment, 1))] {
            #expect(tags[cell] == tag && cpu.output.buf.oid[cell] == car.owner)
            let gpu = SIMD4(attrs[cell * 4], attrs[cell * 4 + 1], attrs[cell * 4 + 2], attrs[cell * 4 + 3])
            #expect(simd_length(gpu - expected) < 0.00001)
            #expect(simd_length(SIMD4(cpu.output.buf.par[cell], cpu.output.buf.lum[cell]) - expected) < 0.00001)
        }

        let trace = try scene.makeTraceInput(device: device)
        let instance = try #require(trace.instances().first { $0.id == car.id })
        let lenses = trace.meshes[instance.mesh].faces.map { trace.materials[Int($0.material + instance.materialBase)] }
        #expect(lenses.map(\.pigment) == [cool, pigment])
        #expect(lenses.map { $0.emission?.instanceGain } == [.primary, nil])
    }

    @Test func rasterSpotlightReadsLastRecordAcrossInlineUploadBoundary() throws {
        // Synthetic lamp groups bypass the shipped traffic's 64-record ceiling.
        // They are degenerate geometry, so only their analytic road beams affect the cells.
        func cells(count: Int, active: Bool) throws -> [UInt8] {
            var settings = OceanDriveGeometry.trafficSettings
            settings.lanes = [TrafficLane(entry: 0, exit: 38, lateral: 0, arrivalTicks: nil)]
            let car = StreetCar(
                id: 1, lane: 0, appearance: 0, length: 4, desiredSpeed: 3, distance: OceanDriveGeometry.nose, speed: 3)
            let traffic = try OceanDriveTraffic(seed: 7, settings: settings, initial: [car])
            var mesh = OceanDriveIndexedMesh()
            mesh.appendQuad(
                V3(-1, 0, 4), V3(12, 0, 4), V3(12, 0, -4), V3(-1, 0, -4),
                material: .init(finish: .paving, pigment: V3(repeating: 0.5)), owner: 1)
            let lensVertex = UInt32(mesh.vertices.count)
            mesh.vertices.append(.init(position: V3(0, 1.4, 0), normal: V3(1, 0, 0)))
            let triangles = mesh.triangles.count
            for index in 0..<count {
                mesh.triangles.append(
                    .init(
                        indices: SIMD3(repeating: lensVertex),
                        material: .init(finish: .neon, pigment: active && index == count - 1 ? V3(0, 1, 0) : .zero),
                        owner: UInt32(index + 1), lamp: .frontPositiveZ))
            }
            let carMesh = OceanDriveGeometry.CarMesh(
                vertices: Int(lensVertex)..<mesh.vertices.count, triangles: triangles..<mesh.triangles.count, radius: 2)
            let lens = OceanDriveLens(eye: V3(4, 4, 6), direction: V3(0, -0.55, -1), focalHeight: 0.7)
            let scene = try OceanDriveScene(
                cols: 40, rows: 28, cellAspect: 1, seed: 7, lens: lens, traffic: traffic,
                geometry: OceanDriveGeometry(mesh: mesh, carMeshes: [carMesh]), clock: .fixed(0))
            try #require(scene.vehicleSpotLights().lights.count == count)
            return try streetLayers(scene, includeCells: true)[3]
        }

        let darkness = try cells(count: 85, active: false)
        let inline = try cells(count: 85, active: true)
        let buffered = try cells(count: 86, active: true)
        #expect(inline != darkness)
        #expect(buffered == inline)
    }

    private func indexedStreet(_ mesh: OceanDriveIndexedMesh, focalHeight: Float) throws -> OceanDriveScene {
        let lens = OceanDriveLens(eye: .zero, direction: V3(0, 0, -1), focalHeight: focalHeight)
        return try OceanDriveScene(
            cols: 8, rows: 8, cellAspect: 1, seed: 7, lens: lens, trafficEnabled: false,
            geometry: OceanDriveGeometry(mesh: mesh), clock: .fixed(0))
    }

    private func streetLayers(_ scene: OceanDriveScene, includeCells: Bool = false) throws -> [[UInt8]] {
        let library = try ShaderLibrary.load(scene.program.libraryName, device: device)
        let adapter = try scene.makeGPU(device: device, library: library)
        let grid = try MetalRasterizer(device: device, width: scene.cols, height: scene.rows, library: library)
        let queue = try #require(device.makeCommandQueue())
        let command = try #require(queue.makeCommandBuffer())
        let frame = try #require(
            adapter.prepare(
                command: command, timings: nil, measureGeometry: false, collectStatus: false, cpuProfile: nil))
        try #require(
            grid.encode(
                frame, layout: HUDLayout(), compactGlow: true, command: command, timings: nil,
                cpuProfile: nil))
        command.commit()
        try complete(command)
        var textures = [grid.tags, grid.depth, grid.attributes]
        if includeCells { textures.append(grid.cells) }
        return try readOffscreen(textures, queue: queue)
    }
}
