import Metal
import simd

func checkOceanDrive(device: MTLDevice) throws {
    let size = CGSize(width: 960, height: 600)
    let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: 960, height: 600, mipmapped: false)
    desc.usage = .renderTarget
    guard let renderer = SceneRenderer(device: device, pixelFormat: desc.pixelFormat),
        let target = device.makeTexture(descriptor: desc), let queue = device.makeCommandQueue()
    else { throw snapshotError("Ocean Drive parity setup failed.") }
    renderer.layout(pixels: size, scale: 1)
    let scene = OceanDriveScene(cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7)
    try checkLampAnchors(scene)
    let geometry = scene.geometry, repeatGeometry = OceanDriveGeometry(seed: 7), variant = OceanDriveGeometry(seed: 8)
    guard geometry.vertices == repeatGeometry.vertices, geometry.indices == repeatGeometry.indices,
        geometry.vertices != variant.vertices,
        geometry.vertices.map({ $0.tag >> 8 }) == variant.vertices.map({ $0.tag >> 8 }),
        geometry.indices.allSatisfy({ Int($0) < geometry.vertices.count }),
        geometry.vertices.allSatisfy({
            abs(simd_length($0.normal) - 1) < 0.001 && simd_dot($0.position - scene.cam.pos, scene.cam.fwd) < 64
        })
    else { throw snapshotError("Invalid or unstable boulevard mesh.") }
    let camera = Camera()
    let clipped = camera.clippedToNearPlane(
        [camera.pos, camera.pos + camera.fwd + camera.up, camera.pos + camera.fwd + camera.right])
    let visible = [
        camera.pos + camera.fwd, camera.pos + camera.fwd + camera.right, camera.pos + camera.fwd + camera.up,
    ]
    guard camera.clippedToNearPlane(visible) == visible,
        camera.clippedToNearPlane(visible.map { $0 - camera.fwd * 2 }).isEmpty,
        clipped.count == 4,
        clipped.allSatisfy({ simd_dot($0 - camera.pos, camera.fwd) >= Camera.nearDistance - 0.0001 })
    else { throw snapshotError("Near-plane crossing failed.") }

    try checkOceanDriveRain(cols: scene.cols, rows: scene.rows, aspect: scene.cam.aspect)
    try checkCivilTime(scene)
    try checkTraffic(scene)
    try checkBrakeLights(renderer: renderer, target: target, queue: queue)
    try checkWindDeterminism(scene)
    for denser in [false, true] {
        renderer.layout(pixels: size, scale: 1, denser: denser)
        let moving = OceanDriveScene(cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7)
        for dt: Float in [0, 1.5, 2.5, 4] {
            moving.advance(dt)
            try compareStreet(moving, renderer: renderer, target: target, queue: queue)
        }
        for hour in [6, 12, 18, 0] {
            moving.clock = .fixed(hour * 3600)
            try compareStreet(moving, renderer: renderer, target: target, queue: queue)
        }
        moving.rainMode = .on
        for hour in [0, 12] {
            moving.clock = .fixed(hour * 3600)
            moving.advance(1)
            try compareStreet(moving, renderer: renderer, target: target, queue: queue)
        }
        let episodes = OceanDriveScene(
            cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7)
        episodes.rainMode = .dynamic
        for seconds: Float in [5, 15, 28, 35, 55, 75, 80] {
            episodes.advance(seconds - episodes.time)
            try compareStreet(episodes, renderer: renderer, target: target, queue: queue)
        }
        moving.rainMode = .off
        moving.clock = .fixed(0)
        // Change strength at fixed time to catch stale or hard-coded Metal uniforms.
        for strength: Float in [0, 0.45, 1.6] {
            moving.windIntensity = strength
            try compareStreet(moving, renderer: renderer, target: target, queue: queue)
        }
    }
}

/// Every trip must enter and leave behind the eye or the road crest.
private func checkTraffic(_ scene: OceanDriveScene) throws {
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
        throw snapshotError("Missing traffic appearance.")
    }
    for (mesh, length) in zip(scene.geometry.carMeshes, traffic.settings.vehicleLengths) {
        let x = scene.geometry.vertices[mesh.vertices].map(\.position.x)
        guard let front = x.max(), let rear = x.min(), abs(front - OceanDriveGeometry.nose) < 0.001,
            abs(front - rear - length) < 0.001
        else { throw snapshotError("Traffic bumpers differ from the rendered body.") }
    }
    let lanes = traffic.settings.lanes.sorted { $0.lateral < $1.lateral }
    guard lanes.count == 2, lanes[0].direction < 0, lanes[1].direction > 0 else {
        throw snapshotError("Ocean Drive requires right-hand traffic.")
    }
    var arrivals = 0, departures = 0
    for _ in 0..<(60 * OceanDriveTraffic.hz) {
        let previous = traffic.cars
        traffic.advance(to: traffic.tick + 1)
        for car in traffic.cars where !previous.contains(where: { $0.id == car.id }) {
            guard hidden(car) else {
                throw snapshotError("Visible traffic admission.")
            }
            arrivals += 1
        }
        for car in previous where !traffic.cars.contains(where: { $0.id == car.id }) {
            guard hidden(car) else {
                throw snapshotError("Visible traffic removal.")
            }
            departures += 1
        }
    }
    guard min(arrivals, departures) > 0 else { throw snapshotError("Missing traffic flow.") }
}

private func checkWindDeterminism(_ scene: OceanDriveScene) throws {
    let other = OceanDriveScene(cols: scene.cols * 2, rows: scene.rows * 2, cellAspect: 1, seed: 7)
    func positions(_ scene: OceanDriveScene) -> [V3] {
        var result: [V3] = []
        scene.posePalms { _, surface in result.append(surface.position) }
        return result
    }
    let rest = positions(scene)
    scene.advance(4)
    for _ in 0..<32 { other.advance(0.125) }
    guard scene.traffic.cars == other.traffic.cars else {
        throw snapshotError("Traffic depends on step size or viewport.")
    }
    let moving = positions(scene)
    guard moving == positions(other), moving != rest else { throw snapshotError("Wind depends on step or viewport.") }
    scene.windIntensity = 0
    guard positions(scene) == rest else { throw snapshotError("Calm wind changed rest geometry.") }
}

private func compareStreet(
    _ scene: OceanDriveScene, renderer: SceneRenderer, target: MTLTexture, queue: MTLCommandQueue
)
    throws
{
    let poses = scene.traffic.cars
    renderer.selectBackend(.cpu)
    let profile = CPUFrameProfile()
    let cpu = try drawOffscreen(renderer, scene, into: target, profile: profile)
    cpu.waitUntilCompleted()
    guard cpu.status == .completed, let output = renderer.cpu?.output else { throw snapshotError("CPU render failed.") }
    if scene.clock == .fixed(12 * 3600) { try checkMiddayBacking(target, queue: queue) }
    let buf = output.buf
    let vehicles = buf.oid.indices.filter { buf.oid[$0] >= OceanDriveGeometry.firstCarOwner }
    guard vehicles.count > 20,
        vehicles.contains(where: { buf.mat[$0] == OceanDriveGeometry.Finish.glass.rawValue }),
        vehicles.contains(where: {
            buf.mat[$0] == OceanDriveGeometry.Finish.neon.rawValue
                && buf.color[$0].max() > 0.9 * scene.environment.vehicleLamps
        })
    else { throw snapshotError("Missing visible car body, windows or lamps.") }
    // Lane paint sits just above the road. The front edge of the canopy
    // occludes the shop glass, with distant hotels beyond the first palm.
    for finish in [OceanDriveGeometry.Finish.paving, .paint, .glass, .window, .neon, .bark, .frond]
    where !buf.mat.contains(finish.rawValue) {
        throw snapshotError("Missing street finish \(finish).")
    }
    for id in UInt16(30)...34 {
        let crown = buf.mat.indices.filter {
            buf.oid[$0] == id && buf.mat[$0] == OceanDriveGeometry.Finish.frond.rawValue
        }
        guard crown.count >= 8, crown.contains(where: { buf.lum[$0] > 0.5 }) else {
            throw snapshotError("Missing or unlit palm crown at time \(scene.time).")
        }
    }
    guard buf.oid.contains(13), buf.oid.contains(10),
        zip(buf.oid.suffix(buf.cols), buf.mat.suffix(buf.cols)).contains(where: {
            $0.0 == 1 && $0.1 == OceanDriveGeometry.Finish.paving.rawValue
        })
    else { throw snapshotError("Missing foreground road or receding frontage.") }
    // Cast rays through the bottom-centre cells onto the two lane surfaces.
    // Paint is 14 mm above the road and must win depth there on both adapters.
    for finish in [OceanDriveGeometry.Finish.paving, .paint] {
        var samples = 0
        for i in (buf.count / 2)..<buf.count where buf.mat[i] == finish.rawValue {
            let row = Float(i / scene.cols) + 0.5
            let col = Float(i % scene.cols) + 0.5
            let ray =
                scene.cam.fwd + scene.cam.up * ((scene.cam.cy - row) / scene.cam.focal)
                + scene.cam.right * ((col - scene.cam.cx) / (scene.cam.focal * scene.cam.aspect))
            let expected = ((finish == .paint ? 0.014 : 0) - scene.cam.pos.y) / ray.y
            guard abs(expected - buf.depth[i]) < 0.025 else { throw snapshotError("Lane depth mismatch.") }
            samples += 1
        }
        guard samples > 5 else { throw snapshotError("Missing visible lane surface.") }
    }
    renderer.selectBackend(.gpu)
    let gpu = try drawOffscreen(renderer, scene, into: target, profile: CPUFrameProfile())
    gpu.waitUntilCompleted()
    guard gpu.status == .completed, let grid = renderer.gridTextures, let raster = renderer.rasterTextures else {
        throw snapshotError("GPU render failed.")
    }
    if scene.clock == .fixed(12 * 3600) { try checkMiddayBacking(target, queue: queue) }
    if scene.time == 4 {
        print(
            String(
                format: "CPU raster %.3f ms, resolve %.3f ms, glow %.3f ms",
                profile.softwareRaster * 1000, profile.resolve * 1000, profile.glow * 1000))
        let stages = renderer.gpuStages(for: gpu)
        for stage in GPUStageTimings.Stage.allCases {
            if let seconds = stages[stage] { print(String(format: "%@ %.3f ms", stage.title, seconds * 1000)) }
        }
    }
    guard scene.traffic.cars == poses else { throw snapshotError("Drawing advanced traffic.") }
    let layers = try readOffscreen([grid.cells, raster.tags, raster.depth, grid.glow, raster.attributes], queue: queue)
    try checkStreetGlow(
        output.glow, materials: buf.mat, cols: scene.cols, rows: scene.rows, night: scene.environment == .midnight)
    let gpuMaterials = buf.mat.indices.map { layers[1][$0 * 4] }
    try checkStreetGlow(
        layers[3], materials: gpuMaterials, cols: scene.cols, rows: scene.rows, night: scene.environment == .midnight)
    let vehiclesByOwner = Dictionary(uniqueKeysWithValues: poses.map { (UInt16($0.owner), $0) })
    for i in buf.mat.indices where buf.mat[i] == OceanDriveGeometry.Finish.neon.rawValue {
        guard let car = vehiclesByOwner[buf.oid[i]], buf.par[i].y < 0.3 else { continue }
        let expected = car.tailIntensity * scene.environment.vehicleLamps
        guard abs(buf.lum[i] - expected) < 0.0001 else { throw snapshotError("CPU rear lamp ignores braking.") }
    }
    for i in gpuMaterials.indices where gpuMaterials[i] == OceanDriveGeometry.Finish.neon.rawValue {
        let owner = UInt16(layers[1][4 * i + 1]) | UInt16(layers[1][4 * i + 2]) << 8
        guard let car = vehiclesByOwner[owner] else { continue }
        try layers[4].withUnsafeBytes { bytes in
            let green = bytes.loadUnaligned(fromByteOffset: 16 * i + 4, as: Float.self)
            let light = bytes.loadUnaligned(fromByteOffset: 16 * i + 12, as: Float.self)
            if green < 0.3 && abs(light - car.tailIntensity * scene.environment.vehicleLamps) > 0.0001 {
                throw snapshotError("Metal rear lamp ignores braking.")
            }
        }
    }
    var owners = 0, cells = 0, depth = 0
    var palmCells = 0, palmLightingDifferences = 0
    for i in 0..<buf.count {
        let offset = i * 4
        if layers[1][offset] != buf.mat[i]
            || (UInt16(layers[1][offset + 1]) | UInt16(layers[1][offset + 2]) << 8) != buf.oid[i]
        {
            owners += 1
        } else if buf.mat[i] != 0 {
            let gpuDepth = layers[2].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: Float.self) } * 64
            if abs(gpuDepth - buf.depth[i]) > 0.015 {
                depth += 1
            } else if buf.mat[i] == OceanDriveGeometry.Finish.frond.rawValue
                || buf.mat[i] == OceanDriveGeometry.Finish.bark.rawValue
            {
                let gpuLight = layers[4].withUnsafeBytes {
                    $0.loadUnaligned(fromByteOffset: i * 16 + 12, as: Float.self)
                }
                palmCells += 1
                if abs(gpuLight - buf.lum[i]) > 0.0001 { palmLightingDifferences += 1 }
            }
        }
        if scene.weather.hasDrops, gpuMaterials[i] == buf.mat[i],
            buf.mat[i] == 0 || buf.mat[i] == OceanDriveGeometry.Finish.paving.rawValue
        {
            let a = output.cells[offset + 3], b = layers[0][offset + 3]
            let drops: [UInt8] = [ch("|") - 32, ch("/") - 32, ch("\\") - 32]
            if drops.contains(a) || drops.contains(b) {
                guard a == b,
                    (0..<3).allSatisfy({ abs(Int(output.cells[offset + $0]) - Int(layers[0][offset + $0])) <= 1 })
                else { throw snapshotError("Rain stroke differs at matched cell \(i), time \(scene.time).") }
            }
        }
        if (0..<4).contains(where: {
            abs(Int(layers[0][offset + $0]) - Int(output.cells[offset + $0])) > ($0 == 3 ? 0 : 1)
        }) {
            cells += 1
        }
    }
    print(
        "Ocean Drive at \(scene.time)s across \(buf.count) cells: \(owners) owner, \(cells) packed cell and \(depth) depth differences."
    )
    guard palmCells > 0, palmLightingDifferences <= max(1, palmCells / 200) else {
        throw snapshotError("Palm lighting differs at \(palmLightingDifferences) of \(palmCells) matched cells.")
    }
    guard max(owners, cells, depth) <= buf.count / 200 else { throw snapshotError("Ocean Drive parity failed.") }
}

/// Only neon and lit windows can illuminate the surrounding two columns and one row.
private func checkStreetGlow(_ glow: [UInt8], materials: [UInt8], cols: Int, rows: Int, night: Bool) throws {
    var litMaterials = Set<UInt8>()
    var reachable = Set<Int>()
    for (i, material) in materials.enumerated()
    where material == OceanDriveGeometry.Finish.neon.rawValue || material == OceanDriveGeometry.Finish.window.rawValue {
        let x = i % cols, y = i / cols
        for r in max(0, y - 1)...min(rows - 1, y + 1) {
            for c in max(0, x - 2)...min(cols - 1, x + 2) { reachable.insert(r * cols + c) }
        }
        if glow[(i * 4)..<(i * 4 + 3)].contains(where: { $0 > 0 }) { litMaterials.insert(material) }
    }
    guard !night || litMaterials.count == 2,
        materials.indices.allSatisfy({ reachable.contains($0) || glow[($0 * 4)..<($0 * 4 + 3)].allSatisfy { $0 == 0 } })
    else { throw snapshotError("Street bloom is missing or extends beyond emissive surfaces.") }
}

/// At the fixed lens, the center column starts in open sky and ends on the road.
/// Sample between strokes of the paving glyph, which occupies only part of its cell.
private func checkMiddayBacking(_ target: MTLTexture, queue: MTLCommandQueue) throws {
    let bgra = try readOffscreen([target], queue: queue)[0]
    let x = target.width / 2
    func blue(_ y: Int) -> Int { Int(bgra[(y * target.width + x) * 4]) }
    let sky = blue(0)
    let paving = (target.height - 10..<target.height).map(blue).min()!
    guard sky > 60, paving < sky / 2 else {
        throw snapshotError("Midday sky and road backing lost contrast (blue channels \(sky), \(paving)).")
    }
}

private func checkLampAnchors(_ scene: OceanDriveScene) throws {
    for x in [OceanDriveGeometry.crest - 8, OceanDriveGeometry.crest + 8] {
        for direction: Float in [-1, 1] {
            let lane = TrafficLane(entry: x, exit: x + 15 * direction, lateral: 4)
            let car = StreetCar(
                id: 1, lane: 0, appearance: 0, length: 4, desiredSpeed: 3, distance: OceanDriveGeometry.nose, speed: 3)
            let pose = car.pose(in: lane)
            let angle = atan(x > OceanDriveGeometry.crest ? OceanDriveGeometry.downhillGrade : 0)
            for lamps in scene.lamps.cars {
                guard lamps.contains(where: { $0.finish == .neon }), lamps.contains(where: { $0.finish == .tailLamp })
                else { throw snapshotError("Missing vehicle lamp fixtures") }
                for lamp in lamps {
                    let p = lamp.center
                    let expected = V3(
                        x + direction * p.x * cos(angle) + p.y * sin(angle),
                        OceanDriveGeometry.roadHeight(at: x) - direction * p.x * sin(angle) + p.y * cos(angle),
                        lane.lateral + direction * p.z)
                    guard simd_distance(pose.position(p), expected) < 0.00001 else {
                        throw snapshotError("Graded lamp anchor drift")
                    }
                }
            }
        }
    }
}
