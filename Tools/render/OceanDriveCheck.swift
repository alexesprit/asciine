import AsciineRenderToolSupport
import Metal
import simd
@testable import AsciineEngine

func checkOceanDrive(device: MTLDevice) throws {
    let size = CGSize(width: 960, height: 600)
    let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: 960, height: 600, mipmapped: false)
    desc.usage = .renderTarget
    guard let renderer = SceneRenderer(device: device, pixelFormat: desc.pixelFormat),
        let target = device.makeTexture(descriptor: desc), let queue = device.makeCommandQueue()
    else { throw snapshotError("Ocean Drive parity setup failed.") }
    renderer.layout(pixels: size, scale: 1)
    try checkBrakeLights(renderer: renderer, target: target, queue: queue)
    func streetWithVisibleTraffic() -> OceanDriveScene {
        // The sampled frames exercise vehicle materials and lamps at every lighting setting.
        let traffic = OceanDriveTraffic(
            seed: 7, settings: OceanDriveGeometry.trafficSettings, warmupTicks: 40 * OceanDriveTraffic.hz)
        return OceanDriveScene(
            cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7, traffic: traffic,
            clock: .fixed(0))
    }
    for cellScale in [CellScale.normal, .denser] {
        renderer.layout(pixels: size, scale: 1, cellScale: cellScale)
        let moving = streetWithVisibleTraffic()
        let missing = moving.geometry.missingBundledAssets(traffic: true)
        guard missing.isEmpty else { throw snapshotError("Required assets failed: \(missing.joined(separator: ", "))") }
        for dt: Float in [0, 1.5, 2.5, 4] {
            moving.advance(dt)
            try compareStreet(moving, renderer: renderer, target: target, queue: queue)
        }
        for hour in [6, 12, 18, 0] {
            moving.clock = .fixed(hour * 3600)
            try compareStreet(moving, renderer: renderer, target: target, queue: queue)
        }
        moving.rainMode = .on
        moving.advance(0.1)
        guard moving.weather.intensity > 0, moving.weather.wetness == 0, !moving.weather.hasDrops else {
            throw snapshotError("Expected splash conditions before the first rain generation.")
        }
        try compareStreet(moving, renderer: renderer, target: target, queue: queue)
        for hour in [0, 12] {
            moving.clock = .fixed(hour * 3600)
            moving.advance(1)
            try compareStreet(moving, renderer: renderer, target: target, queue: queue, requireVisibleVehicle: false)
        }
        let episodes = OceanDriveScene(
            cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7, clock: .fixed(0))
        episodes.rainMode = .dynamic
        for seconds: Float in [5, 15, 28, 35, 55, 75, 80] {
            episodes.advance(seconds - episodes.time)
            try compareStreet(episodes, renderer: renderer, target: target, queue: queue, requireVisibleVehicle: false)
        }
        moving.rainMode = .off
        moving.clock = .fixed(0)
        // Change strength at fixed time to catch stale or hard-coded Metal uniforms.
        for strength: Float in [0, 0.45, 1.6] {
            moving.windIntensity = strength
            try compareStreet(moving, renderer: renderer, target: target, queue: queue, requireVisibleVehicle: false)
        }
    }
}

private func compareStreet(
    _ scene: OceanDriveScene, renderer: SceneRenderer, target: MTLTexture, queue: MTLCommandQueue,
    requireVisibleVehicle: Bool = true
)
    throws
{
    let poses = scene.traffic.cars
    let vehiclesByOwner = Dictionary(uniqueKeysWithValues: poses.map { (UInt16($0.owner), $0) })
    renderer.selectBackend(.cpu)
    let profile = CPUFrameProfile()
    let cpu = try drawOffscreen(renderer, scene, into: target, profile: profile)
    cpu.waitUntilCompleted()
    guard cpu.status == .completed, let output = renderer.cpu?.output else { throw snapshotError("CPU render failed.") }
    if scene.clock == .fixed(12 * 3600) { try checkMiddayBacking(target, queue: queue) }
    let buf = output.buf
    let vehicles = buf.oid.indices.filter { buf.oid[$0] >= OceanDriveGeometry.firstCarOwner }
    if requireVisibleVehicle {
        guard vehicles.count > 20,
            vehicles.contains(where: { buf.mat[$0] == OceanDriveGeometry.Finish.glass.rawValue }),
            vehicles.contains(where: {
                guard let car = vehiclesByOwner[buf.oid[$0]] else { return false }
                let mat = buf.mat[$0]
                let isLamp =
                    mat == OceanDriveGeometry.Finish.neon.rawValue
                    || mat == OceanDriveGeometry.Finish.tailLamp.rawValue
                let gain = min(car.lampGain, car.tailIntensity)
                return isLamp && buf.color[$0].max() > 0.9 * scene.environment.vehicleLamps * gain
            })
        else { throw snapshotError("Missing visible car body, windows or lamps.") }
    }
    // Lane paint sits just above the road. The front edge of the canopy
    // occludes the shop glass, with distant hotels beyond the first palm.
    for finish in [OceanDriveGeometry.Finish.paving, .paint, .glass, .window, .neon, .bark, .frond]
    where !buf.mat.contains(finish.rawValue) {
        throw snapshotError("Missing street finish \(finish).")
    }
    let fronds = buf.mat.indices.filter { buf.mat[$0] == OceanDriveGeometry.Finish.frond.rawValue }
    let crowns = Dictionary(grouping: fronds, by: { buf.oid[$0] })
    let ambientLuma = simd_dot(scene.environment.ambientColor, V3(0.2126, 0.7152, 0.0722))
    let minExpected = max(0.10, ambientLuma * 0.95)
    let litCrowns = crowns.values.filter { $0.count >= 8 && $0.contains { buf.lum[$0] >= minExpected } }
    guard litCrowns.count >= 5 else {
        throw snapshotError("Expected five lit palm crowns at time \(scene.time), found \(litCrowns.count).")
    }
    guard buf.oid.contains(13), buf.oid.contains(10),
        zip(buf.oid.dropFirst(buf.count / 2), buf.mat.dropFirst(buf.count / 2)).contains(where: {
            $0.0 == 1 && $0.1 == OceanDriveGeometry.Finish.paving.rawValue
        })
    else { throw snapshotError("Missing foreground road or receding frontage.") }
    // Cast rays through the bottom-centre cells onto the two lane surfaces.
    // Paint is 14 mm above the road and must win depth there on both adapters.
    for finish in [OceanDriveGeometry.Finish.paving, .paint] {
        var samples = 0
        let owner: UInt16 = finish == .paint ? 3 : 1
        for i in (buf.count / 2)..<buf.count where buf.mat[i] == finish.rawValue && buf.oid[i] == owner {
            let row = Float(i / scene.cols) + 0.5
            let col = Float(i % scene.cols) + 0.5
            let ray =
                scene.cam.fwd + scene.cam.up * ((scene.cam.cy - row) / scene.cam.focal)
                + scene.cam.right * ((col - scene.cam.cx) / (scene.cam.focal * scene.cam.aspect))
            let expected = ((finish == .paint ? 0.014 : 0) - scene.cam.pos.y) / ray.y
            guard abs(expected - buf.linearDepth(at: i)) < 0.025 else { throw snapshotError("Lane depth mismatch.") }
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
    // Validate both backends before owner matching, rain gates, or allowed mismatch counts.
    for i in 0..<buf.count {
        let raw = layers[2].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i * 4, as: Float.self) }
        let light = layers[4].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: i * 16 + 12, as: Float.self) }
        try validateRasterSample(
            material: buf.mat[i], rawDepth: buf.depth[i], depth: buf.linearDepth(at: i), lighting: buf.lum[i])
        try validateRasterSample(
            material: layers[1][i * 4], rawDepth: raw, depth: raster.mapping.linearDepth(raw), lighting: light)
    }
    try checkStreetGlow(
        output.glow, materials: buf.mat, cols: scene.cols, rows: scene.rows, night: scene.environment == .midnight)
    let gpuMaterials = buf.mat.indices.map { layers[1][$0 * 4] }
    try checkStreetGlow(
        layers[3], materials: gpuMaterials, cols: scene.cols, rows: scene.rows, night: scene.environment == .midnight)
    for i in buf.mat.indices where buf.mat[i] == OceanDriveGeometry.Finish.neon.rawValue {
        guard let car = vehiclesByOwner[buf.oid[i]] else { continue }
        if buf.par[i].y < 0.3 {
            let expected = car.tailIntensity * scene.environment.vehicleLamps
            guard abs(buf.lum[i] - expected) < 0.0001 else { throw snapshotError("CPU rear lamp ignores braking.") }
        } else if let tint = car.headlightTint, simd_length(buf.par[i] - tint.pigment) > 0.0001 {
            throw snapshotError("CPU headlight ignores car tint.")
        }
    }
    for i in gpuMaterials.indices where gpuMaterials[i] == OceanDriveGeometry.Finish.neon.rawValue {
        let owner = UInt16(layers[1][4 * i + 1]) | UInt16(layers[1][4 * i + 2]) << 8
        guard let car = vehiclesByOwner[owner] else { continue }
        try layers[4].withUnsafeBytes { bytes in
            let attributes = bytes.loadUnaligned(fromByteOffset: 16 * i, as: SIMD4<Float>.self)
            if attributes.y < 0.3 && abs(attributes.w - car.tailIntensity * scene.environment.vehicleLamps) > 0.0001 {
                throw snapshotError("Metal rear lamp ignores braking.")
            }
            let pigment = V3(attributes.x, attributes.y, attributes.z)
            if attributes.y >= 0.3, let tint = car.headlightTint, simd_length(pigment - tint.pigment) > 0.0001 {
                throw snapshotError("Metal headlight ignores car tint.")
            }
        }
    }
    var owners = 0, cells = 0, depth = 0
    var palmCells = 0, palmLightingDifferences = 0
    for i in 0..<buf.count {
        let offset = i * 4
        let gpuOwner = UInt16(layers[1][offset + 1]) | UInt16(layers[1][offset + 2]) << 8
        let sameSurface = gpuMaterials[i] == buf.mat[i] && gpuOwner == buf.oid[i]
        var depthDelta: Float = 0
        if !sameSurface {
            owners += 1
        } else if buf.mat[i] != 0 {
            let gpuDepth = layers[2].withUnsafeBytes {
                raster.mapping.linearDepth($0.loadUnaligned(fromByteOffset: offset, as: Float.self))
            }
            depthDelta = try parityDelta(gpuDepth, buf.linearDepth(at: i))
            if depthDelta > 0.015 {
                depth += 1
            } else if buf.mat[i] == OceanDriveGeometry.Finish.frond.rawValue
                || buf.mat[i] == OceanDriveGeometry.Finish.bark.rawValue
            {
                let gpuLight = layers[4].withUnsafeBytes {
                    $0.loadUnaligned(fromByteOffset: i * 16 + 12, as: Float.self)
                }
                palmCells += 1
                if try parityDelta(gpuLight, buf.lum[i]) > 0.0001 { palmLightingDifferences += 1 }
            }
        }
        // Rain composites with the depth-winning surface, and one owner can contain overlapping surfaces.
        if (scene.weather.hasDrops || scene.weather.intensity > 0), sameSurface, depthDelta <= 0.015 {
            let a = output.cells[offset + 3], b = layers[0][offset + 3]
            let drops: [UInt8] = [ch("|") - 32, ch("/") - 32, ch("\\") - 32, ch("'") - 32]
            if drops.contains(a) || drops.contains(b) {
                // Small hit-depth differences can select an adjacent face or shift headlight falloff.
                let compareColor = depthDelta <= 0.001
                let sameColor = (0..<3).allSatisfy {
                    abs(Int(output.cells[offset + $0]) - Int(layers[0][offset + $0])) <= 2
                }
                guard a == b, !compareColor || sameColor else {
                    let cpuCell = output.cells[offset..<(offset + 4)]
                    let metalCell = layers[0][offset..<(offset + 4)]
                    throw snapshotError(
                        "Rain differs at cell \(i), time \(scene.time), finish \(buf.mat[i]): CPU \(cpuCell), Metal \(metalCell)."
                    )
                }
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
