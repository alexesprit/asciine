import AppKit
import Metal
import simd
@testable import AsciineEngine

struct RaytraceOptions {
    typealias Emission = OceanDriveTraceOptions.Emission

    typealias RoadGlyph = OceanDriveTraceOptions.RoadGlyph

    typealias Denoise = PathTracingSettings.Denoise

    enum MotionStress: String {
        case fast, camera, combined

        var sphereStep: Float { self == .camera ? 0 : 1 }

        func camera(_ base: Camera, frame: Int) -> Camera? {
            guard self != .fast else { return nil }
            let phase = Float(frame) * (2 * .pi / 78)
            let yaw = 0.46 * sin(phase)
            let target = V3(0, 0.8, 0)
            var camera = base
            camera.pos = V3(base.pos.z * sin(yaw), base.pos.y + 0.30 * sin(2 * phase), base.pos.z * cos(yaw))
            camera.fwd = norm(target - camera.pos)
            camera.right = norm(simd_cross(camera.fwd, V3(0, 1, 0)))
            camera.up = simd_cross(camera.right, camera.fwd)
            return camera
        }
    }

    enum Mode: String {
        case cpu, raster, rt1, rt2, rt3, rt4
        var pass: PathTracingSettings.Pass {
            switch self {
            case .rt4: return .transport
            case .rt3: return .mirror
            case .rt2: return .shadows
            default: return .visibility
            }
        }
        var rasterBackend: RenderBackend? {
            switch self {
            case .cpu: return .cpu
            case .raster: return .gpu
            default: return nil
            }
        }
    }

    var mode = Mode.rt1
    var scene = SceneChoice.spheres
    var clock = OceanDriveClock.fixed(0)
    var rain = RainMode.off
    var emission = Emission.transport
    var wetness: Float?
    var eyeHeight: Float?
    var cpuPalms = false
    var visibleRain = false
    var reflectionHistory = false
    var roughness: Float = 0.16
    var roadGlyph = RoadGlyph.highlight
    private var denoiseOverride: Denoise?
    var denoise: Denoise { denoiseOverride ?? (mode == .rt4 ? .adaptive : .off) }
    var motionStress: MotionStress?
    var width = 1080, height = 680
    var scale: CGFloat = 1
    var cellScale = CellScale.normal
    var glyphStyle = GlyphStyle.classic
    var time: Float = 7.25
    var frozen = false
    var progressive = false
    var accumulate: UInt32?
    var sequence = 1
    var sampling = RaytraceSampling()
    var output = "frame.png"
    var asset: String?
    var requireAssets = false
    var diagnostics: String?
    var benchmark = false
    var window = false
    var frames: Int?
    var windowFPS = 60
    var soak: Int?
    var pathSettings: PathTracingSettings {
        PathTracingSettings(
            pass: mode.pass, denoise: denoise, sampling: sampling, accumulate: progressive || accumulate != nil,
            diagnostics: diagnostics != nil, reflectionHistory: reflectionHistory)
    }

    var oceanTraceOptions: OceanDriveTraceOptions {
        OceanDriveTraceOptions(
            emission: emission, roadGlyph: roadGlyph, pass: mode.pass, wetness: wetness, roughness: roughness,
            cpuPalms: cpuPalms, frozen: frozen, visibleRain: visibleRain)
    }

    var pixels: CGSize { CGSize(width: width, height: height) }

    init(_ arguments: [String]) throws {
        var args = arguments[...]
        var hasSamplingOptions = false
        var oceanOptions = false
        var denser = false
        var cellScaleArgument: String?
        while let option = args.popFirst() {
            switch option {
            case "--cpu-palms": cpuPalms = true; oceanOptions = true
            case "--reflection-history": reflectionHistory = true; oceanOptions = true
            case "--visible-rain": visibleRain = true; oceanOptions = true
            case "--denser": denser = true
            case "--freeze": frozen = true
            case "--progressive": progressive = true
            case "--benchmark": benchmark = true
            case "--require-assets": requireAssets = true
            case "--window": window = true
            default:
                guard let value = args.popFirst() else { throw offscreenFailure("Missing value for \(option).") }
                switch option {
                case "--glyph-style":
                    guard let value = GlyphStyle(rawValue: value) else {
                        throw offscreenFailure("Expected --glyph-style \(GlyphStyle.arguments).")
                    }
                    glyphStyle = value
                case "--cell-scale":
                    guard cellScaleArgument == nil else { throw offscreenFailure("Repeated option --cell-scale.") }
                    cellScaleArgument = value
                case "--asset":
                    asset = value
                case "--scene":
                    guard let scene = SceneChoice(rawValue: value) else {
                        throw offscreenFailure("Expected --scene aquarium|spheres|ocean-drive.")
                    }
                    self.scene = scene
                case "--ocean-time":
                    guard let clock = OceanDriveClock(argument: value), clock != .local else {
                        throw offscreenFailure("Expected --ocean-time HH:MM or cycle.")
                    }
                    self.clock = clock
                    oceanOptions = true
                case "--emission":
                    guard let emission = Emission(rawValue: value) else {
                        throw offscreenFailure("Expected --emission off|visible|transport.")
                    }
                    self.emission = emission
                    oceanOptions = true
                case "--road-glyph":
                    guard let style = RoadGlyph(rawValue: value) else {
                        throw offscreenFailure("Expected --road-glyph fixed|radiance|highlight.")
                    }
                    roadGlyph = style
                    oceanOptions = true
                case "--eye-height":
                    guard let height = Float(value), (0.25...20).contains(height) else {
                        throw offscreenFailure("Expected --eye-height in 0.25...20 metres.")
                    }
                    eyeHeight = height
                    oceanOptions = true
                case "--wetness", "--roughness":
                    let range: ClosedRange<Float> = option == "--wetness" ? 0...1 : 0.03...1
                    guard let number = Float(value), range.contains(number) else {
                        throw offscreenFailure("Invalid value for \(option): \(value).")
                    }
                    if option == "--wetness" { wetness = number } else { roughness = number }
                    oceanOptions = true
                case "--rain-mode":
                    guard let rain = RainMode(rawValue: value) else {
                        throw offscreenFailure("Expected --rain-mode off|on|dynamic.")
                    }
                    self.rain = rain
                    oceanOptions = true
                case "--mode":
                    guard let mode = Mode(rawValue: value) else {
                        throw offscreenFailure("Expected --mode cpu|raster|rt1|rt2|rt3|rt4.")
                    }
                    self.mode = mode
                case "--motion-stress":
                    guard let motion = MotionStress(rawValue: value) else {
                        throw offscreenFailure("Expected --motion-stress fast|camera|combined.")
                    }
                    motionStress = motion
                case "--denoise":
                    guard let denoise = Denoise(rawValue: value) else {
                        throw offscreenFailure("Expected --denoise off|spatial|stable|adaptive.")
                    }
                    denoiseOverride = denoise
                case "--size":
                    let parts = value.split(separator: "x", omittingEmptySubsequences: false)
                    guard parts.count == 2, let w = Int(parts[0]), let h = Int(parts[1]),
                        (16...8192).contains(w), (16...8192).contains(h)
                    else { throw offscreenFailure("Expected --size WxH with both dimensions in 16...8192 pixels.") }
                    width = w
                    height = h
                case "--scale":
                    guard let scale = Double(value), (1...4).contains(scale)
                    else { throw offscreenFailure("Expected --scale in 1...4.") }
                    self.scale = CGFloat(scale)
                case "--time":
                    guard let time = Float(value), (0...86_400).contains(time)
                    else { throw offscreenFailure("Expected --time in 0...86400 seconds.") }
                    self.time = time
                case "--out": output = value
                case "--diagnostics": diagnostics = value
                case "--samples", "--bounces", "--seed", "--accumulate", "--sequence":
                    let max: UInt32
                    switch option {
                    case "--samples": max = 64
                    case "--bounces": max = 8
                    case "--accumulate": max = 65_536
                    case "--sequence": max = 120
                    default: max = .max
                    }
                    guard let number = UInt32(value), ((option == "--seed" ? 0 : 1)...max).contains(number)
                    else { throw offscreenFailure("Invalid value for \(option): \(value).") }
                    switch option {
                    case "--samples":
                        sampling.samples = number
                        hasSamplingOptions = true
                    case "--bounces":
                        sampling.bounces = number
                        hasSamplingOptions = true
                    case "--seed":
                        sampling.seed = number
                    case "--accumulate": accumulate = number
                    default: sequence = Int(number)
                    }
                case "--soak":
                    guard let count = Int(value), (1...20000).contains(count) else {
                        throw offscreenFailure("Expected --soak in 1...20000 frames.")
                    }
                    soak = count
                case "--window-fps":
                    guard let fps = Int(value), fps == 30 || fps == 60 else {
                        throw offscreenFailure("Expected --window-fps 30|60.")
                    }
                    windowFPS = fps
                case "--frames":
                    guard let frames = Int(value), (1...10_000).contains(frames)
                    else { throw offscreenFailure("Expected --frames in 1...10000.") }
                    self.frames = frames
                default: throw offscreenFailure("Unknown ray tracing option \(option).")
                }
            }
        }
        cellScale = try CellScale.commandLine(cellScaleArgument, density: denser ? "denser" : nil) ?? .normal
        guard !(window && benchmark), window || (frames == nil && windowFPS == 60),
            diagnostics == nil || (!window && !benchmark)
        else { throw offscreenFailure("Diagnostics require an offscreen capture. Use --frames with --window.") }
        if scene == .aquarium && mode.rasterBackend == nil {
            throw offscreenFailure("Aquarium requires a raster mode.")
        }
        guard !oceanOptions || scene == .oceanDrive else {
            throw offscreenFailure("Ocean time and rain require --scene ocean-drive.")
        }
        guard asset == nil || (scene == .oceanDrive && eyeHeight == nil) else {
            throw offscreenFailure("--asset requires Ocean Drive and uses its own camera framing.")
        }
        guard !requireAssets || (scene == .oceanDrive && asset == nil) else {
            throw offscreenFailure("--require-assets verifies the bundled Ocean Drive scene.")
        }
        if mode.rasterBackend != nil
            && (wetness != nil || roughness != 0.16 || roadGlyph != .highlight || emission != .transport)
        {
            throw offscreenFailure("Wetness, roughness, glyph and emission overrides require ray tracing.")
        }
        if visibleRain && mode.rasterBackend != nil {
            throw offscreenFailure("Use --rain-mode alone to enable rain in raster mode.")
        }
        if cpuPalms && (!frozen || mode.rasterBackend != nil) {
            throw offscreenFailure("--cpu-palms requires a frozen ray tracing capture.")
        }
        if reflectionHistory && denoise != .adaptive {
            throw offscreenFailure("--reflection-history requires adaptive denoising.")
        }
        if denoise != .off || progressive || accumulate != nil
            || hasSamplingOptions
        {
            guard mode == .rt4 else {
                throw offscreenFailure("Sampling, denoising and accumulation options require RT4.")
            }
        }
        if motionStress != nil {
            guard scene == .spheres, mode == .rt4, sequence > 1, !frozen else {
                throw offscreenFailure("--motion-stress requires a moving RT4 capture with --sequence N (N > 1).")
            }
        }
        if soak != nil {
            guard !window, !benchmark, !frozen, sequence == 1, diagnostics == nil,
                scene == .oceanDrive, mode.rasterBackend == nil
            else { throw offscreenFailure("--soak requires an advancing offscreen Ocean Drive RT run.") }
        }
        if progressive {
            guard frozen, window || benchmark else {
                throw offscreenFailure("--progressive requires --freeze and --window or --benchmark.")
            }
        }
        if sequence > 1 || accumulate != nil {
            guard !window, !benchmark, sequence == 1 || accumulate == nil
            else { throw offscreenFailure("Use either --sequence or --accumulate with an offscreen capture.") }
        }
    }
}

final class RaytraceExperiment {
    let scene: IndependentScene
    let raytracer: PathTracer?
    private let renderer: SceneRenderer
    let metrics: GridMetrics
    private(set) var cpuTiming: FrameTimings?

    init(
        options: RaytraceOptions, device: MTLDevice,
        inspection: (asset: OceanDriveTriangleAsset, lens: OceanDriveLens)? = nil
    ) throws {
        metrics = GridMetrics(
            pixels: options.pixels,
            cellWidth: GridMetrics.cellWidth(pixels: options.pixels, scale: options.scale, cellScale: options.cellScale)
        )
        let sceneOptions = SceneOptions(
            rain: options.rain, clock: options.clock, environment: ProcessInfo.processInfo.environment)
        let aspect = Float(metrics.cellH) / Float(metrics.cellW)
        var inspected = inspection
        if inspected == nil, let path = options.asset {
            let asset = try OceanDriveTriangleAsset(url: URL(fileURLWithPath: path))
            inspected = (asset, asset.inspectionLens())
            print("Loaded \(asset.url.path) (\(asset.kind.rawValue), \(asset.mesh.triangles.count) triangles)")
        }
        if let inspected {
            let ocean = try inspected.asset.makeScene(
                cols: metrics.cols, rows: metrics.rows, cellAspect: aspect, seed: UInt64(options.sampling.seed),
                lens: inspected.lens, ground: options.rain != .off || (options.wetness ?? 0) > 0)
            ocean.configure(sceneOptions)
            scene = ocean
        } else if let height = options.eyeHeight {
            var lens = OceanDriveLens()
            lens.eye.y = height
            let ocean = OceanDriveScene(
                cols: metrics.cols, rows: metrics.rows, cellAspect: aspect, seed: UInt64(options.sampling.seed),
                lens: lens, trafficEnabled: sceneOptions.trafficEnabled, clock: sceneOptions.clock)
            ocean.rainMode = sceneOptions.rain
            scene = ocean
        } else {
            scene = options.scene.make(
                cols: metrics.cols, rows: metrics.rows, cellAspect: aspect, seed: UInt64(options.sampling.seed),
                options: sceneOptions)
        }
        scene.advance(options.time)
        if options.requireAssets, let ocean = scene as? OceanDriveScene {
            let missing = ocean.geometry.missingBundledAssets(traffic: sceneOptions.trafficEnabled)
            guard missing.isEmpty else {
                throw offscreenFailure("Required assets failed: \(missing.joined(separator: ", "))")
            }
            for url in ocean.geometry.assetSources.values.sorted(by: { $0.path < $1.path }) {
                print("Loaded \(url.path)")
            }
        }
        guard let renderer = SceneRenderer(device: device, pixelFormat: .bgra8Unorm)
        else { throw offscreenFailure("Could not construct the ASCII renderer.") }
        renderer.layout(metrics)
        renderer.hud.showStatus = false
        self.renderer = renderer
        if let backend = options.mode.rasterBackend {
            renderer.selectBackend(backend)
            raytracer = nil
        } else {
            if let failure = PathTracingUnavailable.check(device) { throw offscreenFailure(failure.message) }
            let input: TraceScene
            switch scene {
            case let spheres as SpheresScene: input = spheres.makeTraceInput(device: device)
            case let ocean as OceanDriveScene:
                input = try ocean.makeTraceInput(device: device, options: options.oceanTraceOptions)
            default: throw offscreenFailure("This scene does not support path tracing.")
            }
            renderer.selectConfiguration(
                RenderConfiguration(technique: .pathTracing, backend: .gpu), sceneSupportsPathTracing: true)
            raytracer = try renderer.makePathTracer(input: input, settings: options.pathSettings)
        }
        if let reason = renderer.selectGlyphStyle(options.glyphStyle) {
            throw offscreenFailure(reason)
        }
    }

    func selectGlyphStyle(_ style: GlyphStyle) throws {
        if let reason = renderer.selectGlyphStyle(style) { throw offscreenFailure(reason) }
    }

    func draw(
        into texture: MTLTexture, drawable: MTLDrawable? = nil, profile: Bool = false, samples: UInt32? = nil,
        camera: Camera? = nil
    ) throws -> MTLCommandBuffer {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        if let raytracer {
            return try renderer.drawTrace(
                raytracer, camera: camera ?? scene.cam, style: scene.style, pass: pass,
                present: drawable, profileStages: profile, samples: samples)
        }
        if renderer.backend == .cpu { cpuTiming = renderer.renderCPU(scene, measure: profile) }
        guard let command = renderer.draw(scene: scene, pass: pass, present: drawable, profileStages: profile)
        else { throw offscreenFailure("Could not encode raster frame.") }
        return command
    }

    func saveRasterDiagnostics(_ directory: String, target: MTLTexture) throws {
        let folder = try newSnapshotDirectory(directory)
        let buffers: [[UInt8]]
        if let cpu = renderer.cpu?.output.buf {
            let tags = (0..<cpu.count).map { (UInt32(cpu.oid[$0]) << 8) | UInt32(cpu.mat[$0]) }
            let depth = (0..<cpu.count).map { cpu.mat[$0] == 0 ? 0 : cpu.depth[$0] / 64 }
            let attributes = (0..<cpu.count).map { SIMD4(cpu.par[$0], cpu.lum[$0]) }
            buffers = [
                tags.withUnsafeBytes(Array.init), depth.withUnsafeBytes(Array.init),
                attributes.withUnsafeBytes(Array.init),
            ]
        } else if let raster = renderer.rasterTextures, let queue = target.device.makeCommandQueue() {
            buffers = try readOffscreen([raster.tags, raster.depth, raster.attributes], queue: queue)
        } else {
            throw offscreenFailure("Raster diagnostics unavailable.")
        }
        for (name, bytes) in zip(["tags.u32", "depth.f32", "attributes.f32"], buffers) {
            try Data(bytes).write(to: folder.appendingPathComponent(name))
        }
    }

    func stages(for command: MTLCommandBuffer) -> [String: Double] {
        let times = renderer.gpuStages(for: command)
        var result = Dictionary(
            uniqueKeysWithValues: times.map { stage, value in
                (String(describing: stage), value)
            })
        if let cpuTiming {
            result["cpuGeometry"] = cpuTiming.geometry
            result["cpuResolve"] = cpuTiming.resolve
            result["cpuGlow"] = cpuTiming.glow
            result["cpuPacking"] = cpuTiming.packing
        }
        return result
    }
}

func runRaytrace(_ arguments: [String]) throws {
    if arguments == ["--check"] {
        try checkPathTrace()
        return
    }
    if arguments == ["--help"] {
        print(
            """
            asciine-render raytrace [--scene aquarium|spheres|ocean-drive] [--mode cpu|raster|rt1|rt2|rt3|rt4] [--size WxH] [--cell-scale 1|0.75|0.5|0.25] [--glyph-style \(GlyphStyle.arguments)] [--scale N]
              Legacy alias: --denser (0.5).
              [--time SECONDS] [--freeze] [--out PATH] [--diagnostics NEW_DIR] [--asset PATH | --require-assets]
              [--benchmark | --window [--frames N] [--window-fps 30|60] | --sequence N | --soak N]
              [--seed N] [--ocean-time HH:MM|cycle] [--rain-mode off|on|dynamic] [--emission off|visible|transport]
              [--wetness 0...1] [--roughness 0.03...1] [--road-glyph fixed|radiance|highlight] [--eye-height METRES] [--cpu-palms] [--visible-rain]
              RT4: [--samples N] [--bounces N]
              RT4 denoising: [--denoise off|spatial|stable|adaptive] (default: adaptive) [--reflection-history]
              RT4 sequence: [--motion-stress fast|camera|combined]
              RT4 accumulation: [--accumulate TOTAL_SAMPLES] or [--freeze --progressive]
            """)
        return
    }
    if arguments == ["--check-preview"] {
        try checkOceanAssetPreview()
        return
    }
    let options = try RaytraceOptions(arguments)
    guard let device = MTLCreateSystemDefaultDevice() else { throw offscreenFailure("No Metal device is available.") }
    if options.window, let asset = options.asset {
        runOceanAssetPreview(options, url: URL(fileURLWithPath: asset), device: device)
        return
    }
    if options.benchmark {
        try benchmarkRaytrace(options, device: device)
        return
    }
    let experiment = try RaytraceExperiment(options: options, device: device)
    printRaytraceConfiguration(experiment, options: options, device: device)
    if options.window {
        runRaytraceWindow(options, experiment: experiment, device: device)
        return
    }
    let target = try raytraceTarget(options, device: device)
    if let frames = options.soak {
        try soakRaytrace(frames, experiment: experiment, target: target)
    } else {
        try captureRaytrace(options, experiment: experiment, target: target)
    }
}

private func printRaytraceConfiguration(_ experiment: RaytraceExperiment, options: RaytraceOptions, device: MTLDevice) {
    print("glyph_style=\(options.glyphStyle.rawValue)")
    let metrics = experiment.metrics
    let path = experiment.raytracer == nil ? "\(options.mode.rawValue) raster" : "Metal hardware triangle intersections"
    print("\(device.name) RT=\(device.supportsRaytracing) Apple9+=\(device.supportsFamily(.apple9)) path=\(path)")
    print(
        "\(options.width)x\(options.height), grid \(metrics.cols)x\(metrics.rows), cell \(metrics.cellW)x\(metrics.cellH) px, scale \(options.cellScale.rawValue)"
    )
    if let acceleration = experiment.raytracer?.acceleration {
        print(
            "primary_rays/frame=\(metrics.cols * metrics.rows) blas_triangles=\(acceleration.triangleCount) instances=\(acceleration.instanceCount) area_lights=\(experiment.raytracer?.areaLightCount ?? 0)"
        )
        print(
            String(
                format: "as_build gpu_ms=%.5f wall_ms=%.5f persistent_bytes=%d build_scratch_bytes=%d",
                acceleration.buildGPU * 1000, acceleration.buildWall * 1000,
                acceleration.persistentBytes, acceleration.buildScratchBytes))
    }
    if options.mode == .rt4 {
        print(
            "samples/cell=\(options.sampling.samples) bounces=\(options.sampling.bounces) seed=\(options.sampling.seed)"
                + " progressive=\(options.progressive || options.accumulate != nil) denoise=\(options.denoise.rawValue)"
        )
    }
}

private func raytraceTarget(_ options: RaytraceOptions, device: MTLDevice) throws -> MTLTexture {
    let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: options.width, height: options.height, mipmapped: false)
    desc.usage = .renderTarget
    desc.storageMode = options.benchmark || options.soak != nil ? .private : .shared
    guard let target = device.makeTexture(descriptor: desc) else {
        throw offscreenFailure("Could not make capture target.")
    }
    return target
}

private func soakRaytrace(_ frames: Int, experiment: RaytraceExperiment, target: MTLTexture) throws {
    guard let tracer = experiment.raytracer else { throw offscreenFailure("Soak requires ray tracing.") }
    let acceleration = tracer.acceleration
    var counts: Set<Int> = []
    let start = CACurrentMediaTime()
    let interval = max(1, frames / 10)
    for frame in 1...frames {
        try autoreleasepool {
            experiment.scene.advance(1 / 60)
            try waitForRaytrace(experiment.draw(into: target))
        }
        counts.insert(acceleration.instanceCount)
        if frame.isMultiple(of: interval) || frame == frames {
            print(
                "frame=\(frame) instances=\(acceleration.instanceCount) refits=\(acceleration.refits)"
                    + " rebuilds=\(acceleration.rebuilds) mesh_refits=\(acceleration.deformRefits) allocated=\(target.device.currentAllocatedSize)"
            )
        }
    }
    print("completed=\(frames) time=\(CACurrentMediaTime() - start) instance_counts=\(counts.sorted())")
}

private func captureRaytrace(_ options: RaytraceOptions, experiment: RaytraceExperiment, target: MTLTexture) throws {
    let width = options.width, height = options.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for frame in 0..<options.sequence {
        if frame > 0 && !options.frozen {
            experiment.scene.advance(options.motionStress?.sphereStep ?? 1 / 60)
        }
        let camera = options.motionStress?.camera(experiment.scene.cam, frame: frame)
        var remaining = options.accumulate ?? options.sampling.samples
        while remaining > 0 {
            let samples = min(remaining, options.sampling.samples)
            try autoreleasepool {
                try waitForRaytrace(experiment.draw(into: target, samples: samples, camera: camera))
            }
            remaining -= samples
        }
        target.getBytes(&pixels, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        var output = URL(fileURLWithPath: options.output)
        let suffix = String(format: "-%04d", frame)
        if options.sequence > 1 {
            let path = output.deletingPathExtension().path + suffix
            output = URL(fileURLWithPath: path).appendingPathExtension("png")
        }
        try writeOffscreenPNG(pixels, width: width, height: height, to: output)
        if let path = options.diagnostics {
            let directory = options.sequence == 1 ? path : path + suffix
            if let raytracer = experiment.raytracer {
                try saveRaytraceDiagnostics(
                    raytracer, device: target.device, metrics: experiment.metrics, directory: directory,
                    mode: options.mode)
            } else {
                try experiment.saveRasterDiagnostics(directory, target: target)
            }
        }
    }
}

private func benchmarkRaytrace(_ options: RaytraceOptions, device: MTLDevice) throws {
    let baseline = device.currentAllocatedSize
    let target = try raytraceTarget(options, device: device)
    let warmupFrames = 180
    let measuredFrames = 360
    print(
        "3 trials per pass, matched setup, prewarm ≥0.25 s, warm-up \(warmupFrames) frames, measure \(measuredFrames) frames"
    )
    print("One frame in flight, zero display presents, no diagnostic readbacks")
    for profile in [false, true] {
        for trial in 1...3 {
            try autoreleasepool {
                let experiment = try RaytraceExperiment(options: options, device: device)
                if trial == 1 && !profile { printRaytraceConfiguration(experiment, options: options, device: device) }
                let prewarm = CACurrentMediaTime()
                repeat {
                    try autoreleasepool {
                        try waitForRaytrace(experiment.draw(into: target))
                    }
                } while CACurrentMediaTime() - prewarm < 0.25
                experiment.raytracer?.resetHistory()

                for _ in 0..<warmupFrames {
                    try autoreleasepool {
                        if !options.frozen { experiment.scene.advance(1 / 60) }
                        try waitForRaytrace(experiment.draw(into: target))
                    }
                }
                var wall = 0.0, prep = 0.0, gpu = 0.0, update = 0.0
                var stages: [String: Double] = [:]
                for _ in 0..<measuredFrames {
                    try autoreleasepool {
                        let start = CACurrentMediaTime()
                        if !options.frozen { experiment.scene.advance(1 / 60) }
                        let command = try experiment.draw(into: target, profile: profile)
                        let encoded = CACurrentMediaTime()
                        try waitForRaytrace(command)
                        wall += CACurrentMediaTime() - start
                        prep += encoded - start
                        gpu += command.gpuEndTime - command.gpuStartTime
                        update += experiment.raytracer?.updateCPU ?? 0
                        if profile {
                            for (stage, time) in experiment.stages(for: command) { stages[stage, default: 0] += time }
                        }
                    }
                }
                let n = Double(measuredFrames)
                let stats = stages.sorted(by: { $0.key < $1.key }).map {
                    String(format: "%@=%.5f", $0.key, $0.value * 1000 / n)
                }.joined(separator: " ")
                let memory = device.currentAllocatedSize - baseline
                print(
                    String(
                        format:
                            "profile=%@ trial=%d n=%d wall=%.5f prep=%.5f gpu=%.5f fps=%.2f update=%.5f alloc=%d %@",
                        String(profile), trial, measuredFrames, wall * 1000 / n, prep * 1000 / n, gpu * 1000 / n,
                        n / wall,
                        update * 1000 / n, memory, stats))
                if trial == 3 && profile && options.glyphStyle != .classic {
                    try measureGlyphSwitch(experiment, options: options, target: target)
                }
                if trial == 3 && profile && !options.frozen {
                    try measureRefit(experiment, device: device)
                }
            }
        }
    }
}

private func measureGlyphSwitch(_ experiment: RaytraceExperiment, options: RaytraceOptions, target: MTLTexture) throws {
    for pass in 1...3 {
        try experiment.selectGlyphStyle(.classic)
        try waitForRaytrace(experiment.draw(into: target))
        let start = CACurrentMediaTime()
        try experiment.selectGlyphStyle(options.glyphStyle)
        let prepared = CACurrentMediaTime()
        try waitForRaytrace(experiment.draw(into: target))
        print(
            String(
                format: "switch=%d atlas_ms=%.4f first_frame_ms=%.4f", pass, 1000 * (prepared - start),
                1000 * (CACurrentMediaTime() - prepared)))
    }
}

private func saveRaytraceDiagnostics(
    _ raytracer: PathTracer, device: MTLDevice, metrics: GridMetrics, directory: String, mode: RaytraceOptions.Mode
) throws {
    let folder = try newSnapshotDirectory(directory)
    let data = try readTraceDiagnostics(raytracer, device: device)
    for (name, bytes) in zip(
        [
            "normal-depth.f32", "tags.u32", "cells.rgba8", "attributes.f32", "effects.f32", "material-slots.u32",
            "raw-attributes.f32",
        ], data)
    {
        try Data(bytes).write(to: folder.appendingPathComponent(name))
    }

    let colors: [V3] = [.zero, V3(0.5, 0.5, 0.5), V3(1, 0.2, 0.1), V3(0.2, 0.6, 1), V3(1, 0.8, 0.2)]
    func colorForID(_ id: UInt32) -> V3 {
        if id < colors.count { return colors[Int(id)] }
        let hash = id &* 0x9E3779B9
        return V3(Float(hash & 255), Float((hash >> 8) & 255), Float((hash >> 16) & 255)) / 255
    }
    let count = metrics.cols * metrics.rows
    let images =
        ["normals", "depth", "objects", "shadows", "radiance", "raw-radiance", "materials"]
        + (mode == .rt3 ? ["reflections"] : [])
    for name in images {
        var image: [UInt8] = []
        image.reserveCapacity(count * 4)
        data[0].withUnsafeBytes { floats in
            data[1].withUnsafeBytes { tags in
                for i in 0..<count {
                    let tag = tags.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                    let value = floats.loadUnaligned(fromByteOffset: i * 16, as: SIMD4<Float>.self)
                    var color = V3.zero
                    if tag != 0 {
                        switch name {
                        case "normals": color = V3(value.x, value.y, value.z) * 0.5 + 0.5
                        case "depth": color = V3(repeating: max(0, 1 - value.w / 20))
                        case "shadows":
                            let blocker = data[4].withUnsafeBytes {
                                $0.loadUnaligned(fromByteOffset: i * 16, as: Float.self)
                            }
                            color = colorForID(UInt32(blocker))
                        case "radiance", "raw-radiance":
                            let value = data[name == "radiance" ? 3 : 6].withUnsafeBytes {
                                $0.loadUnaligned(fromByteOffset: i * 16, as: SIMD4<Float>.self)
                            }
                            color = V3(value.x, value.y, value.z) * value.w
                        case "reflections":
                            let hit = data[4].withUnsafeBytes {
                                $0.loadUnaligned(fromByteOffset: i * 16 + 8, as: Float.self)
                            }
                            if hit > 0 { color = hit == 1 ? V3(0.08, 0.1, 0.15) : colorForID(UInt32(hit) - 1) }
                        case "materials":
                            let slot = data[5].withUnsafeBytes {
                                $0.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)
                            }
                            color = colorForID((slot & 65535) + 1)
                        default: color = colorForID(tag >> 8)
                        }
                    }
                    image += [
                        UInt8(color.z.clamped01 * 255), UInt8(color.y.clamped01 * 255),
                        UInt8(color.x.clamped01 * 255), 255,
                    ]
                }
            }
        }
        try writeOffscreenPNG(
            image, width: metrics.cols, height: metrics.rows, to: folder.appendingPathComponent(name + ".png"))
    }
}

private extension Float {
    var clamped01: Float { min(1, max(0, self)) }
}
