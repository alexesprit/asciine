import AsciineRenderToolSupport
import Foundation
import Metal
@testable import AsciineEngine

func compareBackends(device: MTLDevice) throws {
    func failure(_ message: String) -> NSError {
        NSError(domain: "AsciineParity", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
    guard let queue = device.makeCommandQueue()
    else { throw failure("Could not initialize the comparison renderers.") }

    struct Pair {
        let seed: UInt64
        let cpu, gpu: SceneRenderer
        let cpuScene, gpuScene: ReefScene
        let targetCPU, targetGPU: MTLTexture
    }
    let seeds: [UInt64] = [2_770_075_649, 2_770_075_650, 2_770_075_651]
    var frames = 0
    var totalCells = 0
    var glyphDifferences = 0, coverageDifferences = 0, ownerDifferences = 0
    var hudDigitDifferences = 0, rimNeighborDifferences = 0
    var coverageByMaterial = Array(repeating: 0, count: Int(Mat.crevice) + 1)
    var exactOwnerGlyphDifferences = Array(repeating: 0, count: Int(Mat.crevice) + 1)
    var channelDeltas = [0, 0, 0], channelCounts = [0, 0, 0]
    var maxima = [0, 0, 0]
    var maxDepthDelta: Float = 0, maxLightingDelta: Float = 0
    var depthOutliers = 0, lightOutliers = 0
    var worstGlyphRate = 0.0, worstCoverageRate = 0.0
    let timestamps = device.counterSets?.contains { $0.name == MTLCommonCounterSet.timestamp.rawValue } == true
    let renderCounters =
        timestamps
        && (device.supportsCounterSampling(.atStageBoundary) || device.supportsCounterSampling(.atDrawBoundary))
    let computeCounters =
        timestamps
        && (device.supportsCounterSampling(.atStageBoundary) || device.supportsCounterSampling(.atDispatchBoundary))
    var stageSamples: [RenderBackend: [GPUStageTimings.Stage: [Double]]] = [:]
    var verifiedProfiles = 0
    let viewports: [(Int, Int, CellScale)] = [(1200, 800, .normal), (801, 1279, .denser), (122, 91, .normal)]
    for (width, height, cellScale) in viewports {
        let size = CGSize(width: width, height: height)
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm, width: width,
            height: height, mipmapped: false)
        desc.usage = .renderTarget
        desc.storageMode = .private
        let pairs = try seeds.map { seed in
            guard let cpu = SceneRenderer(device: device, pixelFormat: .bgra8Unorm),
                let gpu = SceneRenderer(device: device, pixelFormat: .bgra8Unorm),
                let targetCPU = device.makeTexture(descriptor: desc),
                let targetGPU = device.makeTexture(descriptor: desc)
            else { throw failure("Could not allocate comparison renderers and targets.") }
            gpu.selectBackend(.gpu)
            cpu.layout(pixels: size, scale: 1, cellScale: cellScale)
            gpu.layout(pixels: size, scale: 1, cellScale: cellScale)
            let scenes = (0..<2).map { _ in
                ReefScene(cols: cpu.cols, rows: cpu.rows, cellAspect: cpu.cellAspect, seed: seed, clock: .fixed(43_200))
            }
            return Pair(
                seed: seed, cpu: cpu, gpu: gpu, cpuScene: scenes[0], gpuScene: scenes[1],
                targetCPU: targetCPU, targetGPU: targetGPU)
        }

        var tick = 0
        for targetTick in [0, 45, 240, 435, 900, 1800] {
            let profile = targetTick == 240
            // Submit the three independent GPU renderers before waiting on any of them.
            let commands = try pairs.map { pair in
                for scene in [pair.cpuScene, pair.gpuScene] {
                    for _ in tick..<targetTick { scene.advance(1 / 30) }
                    let eye = V3(0.22 * sin(scene.time * 0.045), 0.45 + 0.03 * sin(scene.time * 0.037), 5.6)
                    guard scene.cam.pos == eye else { throw failure("Stale Reef camera before drawing") }
                }
                for renderer in [pair.cpu, pair.gpu] {
                    renderer.hud.showStatus = targetTick != 45
                    renderer.hud.performance = profile || targetTick == 45 ? ["Stats 12.3 ms", "GPU 0.00 ms"] : []
                }
                let cpuProfile = profile ? CPUFrameProfile() : nil
                let gpuProfile = profile ? CPUFrameProfile() : nil
                return (
                    try drawOffscreen(pair.cpu, pair.cpuScene, into: pair.targetCPU, profile: cpuProfile),
                    try drawOffscreen(pair.gpu, pair.gpuScene, into: pair.targetGPU, profile: gpuProfile),
                    cpuProfile, gpuProfile
                )
            }
            tick = targetTick
            for (pair, (cpuCommand, gpuCommand, cpuProfile, gpuProfile)) in zip(pairs, commands) {
                for command in [cpuCommand, gpuCommand] {
                    command.waitUntilCompleted()
                    guard command.status == .completed else { throw command.error ?? failure("Frame failed.") }
                }
                if let cpuProfile, let gpuProfile {
                    guard cpuProfile.geometry > 0, cpuProfile.preparation > 0, cpuProfile.softwareRaster > 0,
                        cpuProfile.resolve > 0, cpuProfile.glow > 0,
                        gpuProfile.geometry == 0, gpuProfile.preparation > 0, gpuProfile.softwareRaster == 0,
                        gpuProfile.resolve == 0, gpuProfile.glow == 0
                    else {
                        throw failure("Unexpected CPU profiler stages for CPU or GPU.")
                    }
                    for (renderer, command) in [(pair.cpu, cpuCommand), (pair.gpu, gpuCommand)] {
                        let stages = renderer.gpuStages(for: command)
                        var expected: Set<GPUStageTimings.Stage> = renderCounters ? [.composite] : []
                        if renderer.backend == .gpu {
                            if renderCounters { expected.insert(.raster) }
                            if computeCounters {
                                expected.formUnion([.geometry, .lighting, .resolve, .postProcessing])
                            }
                        }
                        guard Set(stages.keys) == expected else {
                            throw failure(
                                "\(renderer.backend.title) GPU stages \(Array(stages.keys)) did not match \(expected).")
                        }
                        let total = command.gpuEndTime - command.gpuStartTime
                        for (stage, time) in stages {
                            guard time.isFinite, time > 0, total <= 0 || time <= total * 1.1 else {
                                throw failure("Invalid duration for \(stage.title) on \(renderer.backend.title).")
                            }
                            stageSamples[renderer.backend, default: [:]][stage, default: []].append(time)
                        }
                    }
                    verifiedProfiles += 1
                } else if !pair.cpu.gpuStages(for: cpuCommand).isEmpty || !pair.gpu.gpuStages(for: gpuCommand).isEmpty {
                    throw failure("An unprofiled frame reported stale GPU counters.")
                }
                guard pair.gpu.cpu == nil else {
                    throw failure("GPU allocated the CPU software rasterizer.")
                }
                guard let c = pair.cpu.gridTextures, let h = pair.gpu.gridTextures,
                    let raster = pair.gpu.rasterTextures
                else {
                    throw failure("No grid textures.")
                }
                let images = try readOffscreen(
                    [
                        c.cells, h.cells, c.glow, h.glow, pair.targetCPU, pair.targetGPU,
                        raster.tags, raster.depth, raster.attributes,
                    ], queue: queue)
                guard images[6].contains(where: { $0 != 0 }) else {
                    throw failure("GPU hardware raster pass produced no material tags.")
                }
                if profile {
                    let unprofiledCPU = try drawOffscreen(pair.cpu, pair.cpuScene, into: pair.targetCPU)
                    let unprofiledGPU = try drawOffscreen(pair.gpu, pair.gpuScene, into: pair.targetGPU)
                    for command in [unprofiledCPU, unprofiledGPU] {
                        command.waitUntilCompleted()
                        guard command.status == .completed else {
                            throw command.error ?? failure("Repeat frame failed.")
                        }
                    }
                    let repeated = try readOffscreen(
                        [
                            c.cells, h.cells, c.glow, h.glow, pair.targetCPU, pair.targetGPU,
                            raster.tags, raster.depth,
                        ], queue: queue)
                    guard repeated.elementsEqual(images.prefix(repeated.count), by: ==) else {
                        throw failure("Enabling the profiler changed rendered output.")
                    }
                }
                let cpu = pair.cpu.cpu!.output.buf
                func word(_ layer: Int, _ offset: Int) -> UInt32 {
                    images[layer].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }
                }
                let hasHUD = cpu.rows > 24 && cpu.cols > 60 && pair.cpu.hud.showStatus
                let counter = pair.cpu.cpu!.hudCounter!
                let countStart = 4 + (pair.cpuScene.status!.text + "   " + counter.label + " ").utf8.count
                let countEnd = countStart + String(counter.value).count
                func ownerChanged(_ cell: Int) -> Bool {
                    let tag = word(6, cell * 4)
                    return UInt8(truncatingIfNeeded: tag) != cpu.mat[cell]
                        || UInt16(truncatingIfNeeded: tag >> 8) != cpu.oid[cell]
                }
                var glyphs = 0, coverage = 0, owners = 0
                for cell in 0..<cpu.count {
                    let tag = word(6, cell * 4)
                    let material = UInt8(truncatingIfNeeded: tag)
                    guard material <= Mat.crevice else { throw failure("Invalid GPU raster material \(material).") }
                    let rawDepth = Float(bitPattern: word(7, cell * 4))
                    let lighting = Float(bitPattern: word(8, cell * 16 + 12))
                    try validateRasterSample(
                        material: material, rawDepth: rawDepth, depth: raster.mapping.linearDepth(rawDepth),
                        lighting: lighting)
                    try validateRasterSample(
                        material: cpu.mat[cell], rawDepth: cpu.depth[cell], depth: cpu.linearDepth(at: cell),
                        lighting: cpu.lum[cell])
                    let sameOwner = material == cpu.mat[cell] && UInt16(truncatingIfNeeded: tag >> 8) == cpu.oid[cell]
                    if !sameOwner { owners += 1 }
                    if (material == Mat.empty) != (cpu.mat[cell] == Mat.empty) {
                        coverage += 1
                        coverageByMaterial[Int(max(material, cpu.mat[cell]))] += 1
                    }
                    if images[0][cell * 4 + 3] != images[1][cell * 4 + 3] {
                        glyphs += 1
                        let x = cell % cpu.cols, y = cell / cpu.cols
                        if hasHUD, y == 2, x >= countStart, x < countEnd {
                            hudDigitDifferences += 1
                        } else if sameOwner {
                            exactOwnerGlyphDifferences[Int(material)] += 1
                            if material == Mat.arm || material == Mat.body {
                                let nearbyChange = (-3...3).contains { dy in
                                    (-1...1).contains { dx in
                                        let col = x + dx, row = y + dy
                                        return col >= 0 && col < cpu.cols && row >= 0 && row < cpu.rows
                                            && ownerChanged(row * cpu.cols + col)
                                    }
                                }
                                if nearbyChange { rimNeighborDifferences += 1 }
                            }
                        }
                    }
                    if sameOwner, material != Mat.empty {
                        let z = raster.mapping.linearDepth(Float(bitPattern: word(7, cell * 4)))
                        guard z.isFinite else { throw failure("Non-finite depth in a covered cell.") }
                        let depthDelta = try parityDelta(z, cpu.linearDepth(at: cell))
                        maxDepthDelta = max(maxDepthDelta, depthDelta)
                        if depthDelta > 0.01 { depthOutliers += 1 }
                        if material != Mat.direct {
                            let light = Float(bitPattern: word(8, cell * 16 + 12))
                            guard light.isFinite else { throw failure("Non-finite lighting in a shaded cell.") }
                            let lightDelta = try parityDelta(light, cpu.lum[cell])
                            maxLightingDelta = max(maxLightingDelta, lightDelta)
                            if lightDelta > 0.01 { lightOutliers += 1 }
                        }
                    }
                }
                // Metal uses a shared-edge ownership rule and subpixel coverage. The CPU includes
                // edge ties with a barycentric epsilon. A changed owner can also change nearby rims.
                guard glyphs <= max(4, cpu.count / 400), coverage <= max(3, cpu.count / 2000),
                    owners <= max(4, cpu.count / 1000)
                else {
                    throw failure(
                        "Seed \(pair.seed) tick \(tick) \(cpu.cols)x\(cpu.rows): "
                            + "excess glyph (\(glyphs)), coverage (\(coverage)), or owner (\(owners)) changes.")
                }
                worstGlyphRate = max(worstGlyphRate, Double(glyphs) / Double(cpu.count))
                worstCoverageRate = max(worstCoverageRate, Double(coverage) / Double(cpu.count))
                totalCells += cpu.count
                glyphDifferences += glyphs
                coverageDifferences += coverage
                ownerDifferences += owners
                for layer in maxima.indices {
                    let a = images[layer * 2], b = images[layer * 2 + 1]
                    for i in a.indices {
                        if i % 4 == 3 {
                            guard layer == 0 || a[i] == b[i] else { throw failure("Glow or composite alpha changed.") }
                            continue
                        }
                        let delta = abs(Int(a[i]) - Int(b[i]))
                        channelDeltas[layer] += delta
                        maxima[layer] = max(maxima[layer], delta)
                    }
                    channelCounts[layer] += a.count / 4 * 3
                }
                frames += 1
            }
        }
    }
    let meanError = zip(channelDeltas, channelCounts).map { Double($0) / Double($1) }
    guard exactOwnerGlyphDifferences[Int(Mat.empty)] == 0,
        depthOutliers <= totalCells / 10_000, lightOutliers <= totalCells / 10_000,
        meanError.allSatisfy({ $0 < 0.1 }), maxima[1] <= 24
    else {
        throw failure("Excess background, depth, lighting, or RGB differences.")
    }
    print("\(frames) deterministic frame pairs, \(totalCells) grid cells.")
    print(
        "Glyph changes \(glyphDifferences), coverage changes \(coverageDifferences), owner changes \(ownerDifferences)."
    )
    print("Coverage by material: \(coverageByMaterial). HUD digit changes: \(hudDigitDifferences).")
    print("Same-owner body/arm glyph changes near an owner change: \(rimNeighborDifferences).")
    print("Same-owner glyph changes by material (empty/direct/body/arm/crevice): \(exactOwnerGlyphDifferences).")
    print("Worst frame rates (glyph/coverage): \(worstGlyphRate) / \(worstCoverageRate).")
    print(
        "Same-owner depth/light max error: \(maxDepthDelta) / \(maxLightingDelta); over 0.01: \(depthOutliers) / \(lightOutliers)."
    )
    print("Mean RGB error (cells/glow/composite): \(meanError). Max errors: \(maxima).")
    print(
        "Validated CPU and GPU stage accounting on \(verifiedProfiles) profiled frame pairs and verified unchanged output."
    )
    for backend in RenderBackend.allCases {
        for stage in GPUStageTimings.Stage.allCases {
            if let samples = stageSamples[backend]?[stage] {
                print(
                    String(
                        format: "%@ backend, Metal %@ %.3f ms (n=%d)", backend.title, stage.title,
                        samples.reduce(0, +) * 1000 / Double(samples.count), samples.count))
            } else {
                print("\(backend.title) backend, Metal \(stage.title) unavailable (n=0)")
            }
        }
    }
}

/// Exercise the same simulation state through both adapters and check that
/// every ground and sphere draw really reached the grid.
func compareSphereBackends(device: MTLDevice) throws {
    try checkSpanning(device: device)
    try checkHUDCounters(device: device)
    let size = CGSize(width: 960, height: 600)
    let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: Int(size.width), height: Int(size.height), mipmapped: false)
    desc.usage = .renderTarget
    guard let renderer = SceneRenderer(device: device, pixelFormat: desc.pixelFormat),
        let target = device.makeTexture(descriptor: desc), let queue = device.makeCommandQueue()
    else { throw snapshotError("Sphere parity setup failed.") }
    renderer.layout(pixels: size, scale: 1)
    let scene = try SceneChoice.spheres.make(
        cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: 7)
    var previousTick = 0
    var previousOwners: [UInt16] = []
    for tick in [90, 435, 900] {
        for _ in previousTick..<tick { scene.advance(1 / 60) }
        previousTick = tick
        let diagnostics = "Stats 12.3 ms"
        renderer.hud.performance = tick == 435 ? [diagnostics] : []
        renderer.selectBackend(.cpu)
        let cpu = try drawOffscreen(renderer, scene, into: target)
        cpu.waitUntilCompleted()
        guard cpu.status == .completed, let output = renderer.cpu?.output else {
            throw snapshotError("CPU sphere frame failed.")
        }
        let owners = output.buf.oid
        guard Set(owners) == Set([0, 1, 2, 3, 4]), owners != previousOwners else {
            throw snapshotError("Missing objects or motion at tick \(tick).")
        }
        previousOwners = owners
        renderer.selectBackend(.gpu)
        let gpu = try drawOffscreen(renderer, scene, into: target)
        gpu.waitUntilCompleted()
        guard gpu.status == .completed, let grid = renderer.gridTextures, let raster = renderer.rasterTextures else {
            throw snapshotError("GPU sphere frame failed.")
        }
        let layers = try readOffscreen([grid.cells, raster.tags], queue: queue)
        if tick == 435 {
            for (x, byte) in diagnostics.utf8.enumerated() {
                let offset = (2 * renderer.cols + 4 + x) * 4 + 3
                guard output.cells[offset] == byte - 32, layers[0][offset] == byte - 32 else {
                    throw snapshotError("Missing engine diagnostics on the Spheres grid.")
                }
            }
        }
        let ownerChanges = spheresOwnerChanges(owners, tags: layers[1])
        var glyphChanges = 0
        for i in owners.indices {
            if layers[0][4 * i + 3] != output.cells[4 * i + 3] { glyphChanges += 1 }
        }
        guard ownerChanges <= 3, glyphChanges <= 4 else {
            throw snapshotError("Sphere raster parity failed at tick \(tick).")
        }
        print(
            "Sphere tick \(tick): \(ownerChanges) owner and \(glyphChanges) glyph differences across \(owners.count) cells."
        )
    }
}
