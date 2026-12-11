import Metal

#if SWIFT_PACKAGE
@testable import AsciineEngine
#endif

/// Compare resolved red rear-lamp cells on the same trip before, during and after braking.
/// Determine each phase from observed speed changes, independently of lamp shading.
package func checkBrakeLights(renderer: SceneRenderer, target: MTLTexture, queue: MTLCommandQueue) throws {
    var settings = OceanDriveGeometry.trafficSettings
    settings.lanes = [TrafficLane(entry: -2, exit: 35, lateral: 7.5, arrivalTicks: nil)]
    let leader = StreetCar(
        id: 7, lane: 0, appearance: 0, length: settings.vehicleLengths[0], desiredSpeed: 3, distance: 36, speed: 3)
    guard
        let longest = settings.vehicleLengths.indices.max(by: {
            settings.vehicleLengths[$0] < settings.vehicleLengths[$1]
        })
    else { throw offscreenFailure("No traffic appearances for the brake-light check.") }
    let follower = StreetCar(
        id: 8, lane: 0, appearance: longest, length: settings.vehicleLengths[longest], desiredSpeed: 8, distance: 10,
        speed: 8, lampGain: 1.35, headlightTint: .cool)
    let traffic = try OceanDriveTraffic(seed: 7, settings: settings, initial: [leader, follower])
    let lens = OceanDriveLens(eye: V3(-5, 1.4, 7.5), direction: V3(1, -0.03, 0), focalHeight: 3)
    let scene = try OceanDriveScene(
        cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7,
        lens: lens, traffic: traffic, clock: .fixed(0))

    func sample() throws -> SIMD2<Int> {
        var samples = SIMD2<Int>(repeating: 0)
        for (index, backend) in [RenderBackend.cpu, .gpu].enumerated() {
            renderer.selectBackend(backend)
            let command = try drawOffscreen(renderer, scene, into: target)
            command.waitUntilCompleted()
            guard command.status == .completed, let grid = renderer.gridTextures else {
                throw command.error ?? offscreenFailure("Brake-light draw failed on \(backend).")
            }
            let cells: [UInt8]
            var lampCells: [Int] = []
            if backend == .cpu, let output = renderer.cpu?.output {
                cells = output.cells
                for i in output.buf.mat.indices
                where output.buf.oid[i] == follower.owner
                    && output.buf.mat[i] == OceanDriveGeometry.Finish.neon.rawValue
                { lampCells.append(i) }
            } else if backend == .gpu, let raster = renderer.rasterTextures {
                let layers = try readOffscreen([grid.cells, raster.tags], queue: queue)
                cells = layers[0]
                let tag = follower.owner << 8 | UInt32(OceanDriveGeometry.Finish.neon.rawValue)
                layers[1].withUnsafeBytes { bytes in
                    for i in 0..<(bytes.count / 4)
                    where bytes.loadUnaligned(fromByteOffset: 4 * i, as: UInt32.self) == tag {
                        lampCells.append(i)
                    }
                }
            } else {
                throw offscreenFailure("Missing brake-light readback on \(backend).")
            }
            let reds = lampCells.compactMap { i -> UInt8? in
                let red = cells[4 * i]
                return Int(red) > 2 * Int(cells[4 * i + 1]) ? red : nil
            }
            guard let red = reds.max() else { throw offscreenFailure("No visible follower rear lamp on \(backend).") }
            samples[index] = Int(red)
        }
        return samples
    }

    var cruising: SIMD2<Int>?, braking: SIMD2<Int>?
    var speed = follower.speed
    for _ in 0..<(8 * OceanDriveTraffic.hz) {
        scene.advance(1 / Float(OceanDriveTraffic.hz))
        guard let car = scene.traffic.cars.first(where: { $0.id == follower.id }) else { break }
        let delta = car.speed - speed
        speed = car.speed
        if cruising == nil, abs(delta) < 0.0001 {
            cruising = try sample()
        } else if cruising != nil, braking == nil, delta < -0.01 {
            braking = try sample()
        } else if let cruising, let braking, abs(delta) < 0.0001, speed == follower.desiredSpeed,
            !scene.traffic.cars.contains(where: { $0.id == leader.id })
        {
            let recovered = try sample()
            for i in 0..<2 {
                guard braking[i] > cruising[i] + 1, abs(recovered[i] - cruising[i]) <= 1 else {
                    throw offscreenFailure(
                        "Rear-lamp levels (CPU, Metal): cruise \(cruising), brake \(braking), recovered \(recovered)."
                    )
                }
            }
            print("Rear-lamp red levels (CPU, Metal): cruise \(cruising), brake \(braking), recovered \(recovered).")
            return
        }
    }
    throw offscreenFailure("Follower did not cruise, brake and recover while visible.")
}
