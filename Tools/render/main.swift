// Renders frames of the scene off screen: a PNG to look at, or plain text.
//
//   asciine-render [--size 1512x982] [--scale 2] [--cell-scale 1|0.75|0.5|0.25] [--times 5,12,30] [--seed 7]
//               [--out frame.png] [--text] [--no-hud]
//   asciine-render --size 1920x1080 --scale 1 --video 2,30,30 | ffmpeg -f rawvideo -pix_fmt bgra ...

import AppKit
import AsciineDiagnostics
import AsciineRenderToolSupport
import Metal
@testable import AsciineEngine

if CommandLine.arguments.dropFirst().first == "--help" || CommandLine.arguments.dropFirst().first == "-h" {
    print(
        """
        Usage:
          asciine-render [--scene aquarium|spheres|ocean-drive] [--backend cpu|gpu] [--technique rasterization|path-tracing]
                         [--size WxH] [--scale N] [--cell-scale 1|0.75|0.5|0.25] [--glyph-style \(GlyphStyle.arguments)]
                         [--times T1,T2,...] [--seed N] [--time-of-day local|cycle|HH:MM] [--rain-mode off|on|dynamic]
                         [--out FILE.png] [--text] [--no-hud] [--debug] [--compare] [--video START,DURATION,FPS]
          asciine-render image-reference --help
          asciine-render raytrace --help
          asciine-render temporal --help
          asciine-render snapshot <capture|compare|inspect> ...
          asciine-render layout LAYOUT.json OUT_DIR [--backend cpu|gpu] [--tick N] [--boundaries] [--diagnostics]
          asciine-render validate-ocean-asset FILE.json [--bundled RELATIVE_ASSET_PATH]
        """)
    exit(0)
}

if CommandLine.arguments.dropFirst().first == "image-reference" {
    do {
        try runImageReference(Array(CommandLine.arguments.dropFirst(2)))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("Image reference failed: \(error.localizedDescription)\n".utf8))
        exit(2)
    }
}

if CommandLine.arguments.dropFirst().first == "validate-ocean-asset" {
    do {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 || (arguments.count == 5 && arguments[3] == "--bundled") else {
            throw offscreenFailure(
                "Usage: asciine-render validate-ocean-asset FILE.json [--bundled RELATIVE_ASSET_PATH]")
        }
        let url = URL(fileURLWithPath: arguments[2])
        if arguments.count == 5 && !arguments[4].contains("/") {
            throw offscreenFailure("Pass a path relative to Assets/Runtime, without .json, such as Vehicles/Coupe.")
        }
        let asset =
            try arguments.count == 5
            ? OceanDriveGeometry.checkedAsset(arguments[4], candidate: url) : OceanDriveTriangleAsset(url: url)
        print("Validated \(asset.url.path) (\(asset.kind.rawValue), \(asset.mesh.triangles.count) triangles)")
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(2)
    }
}

if CommandLine.arguments.dropFirst().first == "raytrace" {
    do {
        try runRaytrace(Array(CommandLine.arguments.dropFirst(2)))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("Path tracing failed. \(error.localizedDescription)\n".utf8))
        exit(2)
    }
}

if CommandLine.arguments.dropFirst().first == "temporal" {
    do {
        try TemporalCompare.run(Array(CommandLine.arguments.dropFirst(2)))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

if CommandLine.arguments.dropFirst().first == "layout" {
    do {
        try captureLayout(Array(CommandLine.arguments.dropFirst(2)))
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("Layout capture failed: \(error.localizedDescription)\n".utf8))
        exit(2)
    }
}

if CommandLine.arguments.dropFirst().first == "snapshot" {
    do {
        exit(
            try runSnapshots(
                Array(CommandLine.arguments.dropFirst(2))))
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(2)
    }
}

var width = 1512, height = 982
var scale: CGFloat = 2
var times: [Float] = [8]
var seed: UInt64 = 7
var out = "frame.png"
var asText = false
var hud = true
var debug = false
var choice = SceneChoice.aquarium
var backend = RenderBackend.cpu
var technique = RenderTechnique.rasterization
var glyphStyle = GlyphStyle.classic
var rainMode: RainMode?
var timeOfDay: SceneClock?
var weatherPreset: WeatherPreset?
var weatherSpeed: Float?
var cloudCoverageOverride: Float?
var cloudDensityOverride: Float?
var hazeOverride: Float?
var moonPhaseOverride: Float?
var moonAngleDegrees: Float?
var denser = false
var cellScaleArgument: String?
var compare = false
var video: (start: Double, length: Double, fps: Double)?

var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    func value() -> String { args.isEmpty ? "" : args.removeFirst() }
    switch a {
    case "--size":
        let p = value().split(separator: "x").compactMap { Int($0) }
        if p.count == 2 { width = p[0]; height = p[1] }
    case "--scale": scale = CGFloat(Double(value()) ?? 2)
    case "--times": times = value().split(separator: ",").compactMap { Float($0) }
    case "--seed": seed = UInt64(value()) ?? 7
    case "--out": out = value()
    case "--text": asText = true
    case "--no-hud": hud = false
    case "--debug": debug = true
    case "--denser": denser = true
    case "--cell-scale":
        guard cellScaleArgument == nil else {
            FileHandle.standardError.write(Data("Repeated option --cell-scale.\n".utf8))
            exit(2)
        }
        cellScaleArgument = value()
    case "--compare": compare = true
    case "--scene":
        guard let selected = SceneChoice(rawValue: value()) else {
            FileHandle.standardError.write(Data("Expected --scene aquarium|spheres|ocean-drive\n".utf8))
            exit(2)
        }
        choice = selected
    case "--rain": rainMode = .on
    case "--rain-mode":
        guard let mode = RainMode(rawValue: value()) else {
            FileHandle.standardError.write(Data("Expected --rain-mode off|on|dynamic.\n".utf8))
            exit(2)
        }
        rainMode = mode
    case "--time-of-day":
        guard let clock = SceneClock(argument: value()) else {
            FileHandle.standardError.write(Data("Expected --time-of-day local|cycle|HH:MM.\n".utf8))
            exit(2)
        }
        timeOfDay = clock
    case "--weather-preset":
        guard let preset = WeatherPreset(rawValue: value()) else {
            FileHandle.standardError.write(
                Data(
                    "Expected --weather-preset clear|partly-cloudy|hazy|overcast|light-rain|heavy-rain|post-rain.\n"
                        .utf8))
            exit(2)
        }
        weatherPreset = preset
    case "--weather-speed":
        guard let speed = OceanDriveWeatherSpeed.validated(Float(value())) else {
            FileHandle.standardError.write(Data("Expected --weather-speed in (0, 100].\n".utf8))
            exit(2)
        }
        weatherSpeed = speed
    case "--cloud-coverage":
        guard let cov = Float(value()), (0...1).contains(cov) else {
            FileHandle.standardError.write(Data("Expected --cloud-coverage in 0...1.\n".utf8))
            exit(2)
        }
        cloudCoverageOverride = cov
    case "--cloud-density":
        guard let den = Float(value()), (0...1).contains(den) else {
            FileHandle.standardError.write(Data("Expected --cloud-density in 0...1.\n".utf8))
            exit(2)
        }
        cloudDensityOverride = den
    case "--haze":
        guard let hz = Float(value()), (0...1).contains(hz) else {
            FileHandle.standardError.write(Data("Expected --haze in 0...1.\n".utf8))
            exit(2)
        }
        hazeOverride = hz
    case "--moon-phase":
        guard let phase = Float(value()), (0...1).contains(phase) else {
            FileHandle.standardError.write(Data("Expected --moon-phase in 0...1.\n".utf8))
            exit(2)
        }
        moonPhaseOverride = phase
    case "--moon-angle":
        guard let deg = Float(value()), deg.isFinite else {
            FileHandle.standardError.write(Data("Expected --moon-angle in degrees.\n".utf8))
            exit(2)
        }
        moonAngleDegrees = deg
    case "--glyph-style":
        guard let selected = GlyphStyle(rawValue: value()) else {
            FileHandle.standardError.write(Data("Expected --glyph-style \(GlyphStyle.arguments).\n".utf8))
            exit(2)
        }
        glyphStyle = selected
    case "--technique":
        guard let selected = RenderTechnique(rawValue: value()) else {
            FileHandle.standardError.write(Data("Expected --technique rasterization|path-tracing.\n".utf8))
            exit(2)
        }
        technique = selected
    case "--backend":
        guard let selected = RenderBackend(rawValue: value()) else {
            FileHandle.standardError.write(Data("Expected --backend cpu|gpu\n".utf8))
            exit(2)
        }
        backend = selected
    case "--video":
        // start,duration,fps: raw BGRA frames on standard output, for ffmpeg
        let p = value().split(separator: ",").compactMap { Double($0) }
        if p.count == 3 { video = (p[0], p[1], p[2]) }
    default:
        FileHandle.standardError.write("unknown option \(a)\n".data(using: .utf8)!)
        exit(2)
    }
}

let hasOceanEnvOptions =
    rainMode != nil || weatherPreset != nil || weatherSpeed != nil
    || cloudCoverageOverride != nil || cloudDensityOverride != nil || hazeOverride != nil
    || moonPhaseOverride != nil || moonAngleDegrees != nil
if hasOceanEnvOptions && (choice != .oceanDrive || compare) {
    FileHandle.standardError.write(Data("Weather options require an Ocean Drive capture.\n".utf8))
    exit(2)
}

if timeOfDay != nil && (!choice.supportsTimeOfDay || compare) {
    FileHandle.standardError.write(Data("--time-of-day requires an Aquarium or Ocean Drive capture.\n".utf8))
    exit(2)
}

if glyphStyle != .classic && (asText || compare) {
    FileHandle.standardError.write(Data("--text and --compare use Classic. Use PNG or video for other styles.\n".utf8))
    exit(2)
}

let cellScale: CellScale
do {
    if compare, cellScaleArgument != nil {
        throw offscreenFailure("--compare uses fixed grids. Use --cell-scale when capturing a render.")
    }
    cellScale = try CellScale.commandLine(cellScaleArgument, density: denser ? "denser" : nil) ?? .normal
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(2)
}

let device: MTLDevice
do {
    device = try requireOffscreenMetalDevice()
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
guard let renderer = SceneRenderer(device: device, pixelFormat: .bgra8Unorm) else {
    FileHandle.standardError.write(Data("\(offscreenRendererUnavailable)\n".utf8))
    exit(1)
}

if compare {
    guard technique == .rasterization else {
        FileHandle.standardError.write(Data("--compare exercises CPU and Metal rasterization.\n".utf8))
        exit(2)
    }
    do {
        switch choice {
        case .aquarium: try compareBackends(device: device)
        case .oceanDrive: try checkOceanDrive(device: device)
        case .spheres: try compareSphereBackends(device: device)
        }
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
}
if asText && backend == .gpu {
    FileHandle.standardError.write(Data("--text uses the CPU reference. Use PNG or video with GPU.\n".utf8))
    exit(2)
}
guard choice.supportedBackends.contains(backend) else { exit(2) }
let pw = Int(CGFloat(width) * scale), ph = Int(CGFloat(height) * scale)
let pixels = CGSize(width: pw, height: ph)
guard SceneRenderer.supports(pixels: pixels) else {
    FileHandle.standardError.write(Data("Render target must be at least 16 by 16 pixels.\n".utf8))
    exit(2)
}
renderer.layout(pixels: pixels, scale: scale, cellScale: cellScale)
var weatherOverride = weatherPreset.map(WeatherOverride.init(preset:))
if cloudCoverageOverride != nil || cloudDensityOverride != nil || hazeOverride != nil {
    var override = weatherOverride ?? WeatherOverride()
    if let cov = cloudCoverageOverride { override.cloudCoverage = cov }
    if let den = cloudDensityOverride { override.cloudDensity = den }
    if let hz = hazeOverride { override.haze = hz }
    weatherOverride = override
}
let options = SceneOptions(
    rain: rainMode ?? .off, clock: timeOfDay ?? .local,
    environment: ProcessInfo.processInfo.environment,
    weatherOverride: weatherOverride, weatherSpeed: weatherSpeed ?? 1)
let scene: IndependentScene
do {
    scene = try choice.make(
        cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect, seed: seed, options: options)
} catch {
    FileHandle.standardError.write(
        Data("Could not initialize \(choice.rawValue): \(error.localizedDescription)\n".utf8))
    exit(2)
}
(scene as? OceanDriveScene)?.configureMoon(
    phase: moonPhaseOverride.map(Double.init), angle: moonAngleDegrees.map(OceanDriveCelestial.hourAngle(degrees:)))
renderer.selectConfiguration(
    RenderConfiguration(technique: technique, backend: backend), sceneSupportsPathTracing: scene.pathTracing != nil)
if let reason = renderer.selection.fallbackReason {
    FileHandle.standardError.write(Data((reason.message + "\n").utf8))
    exit(2)
}
if let reason = renderer.selectGlyphStyle(glyphStyle) {
    FileHandle.standardError.write(Data((reason + "\n").utf8))
    exit(2)
}
renderer.hud.showStatus = hud
if technique == .pathTracing {
    FileHandle.standardError.write(Data("Path tracing · Metal GPU\n".utf8))
}
FileHandle.standardError.write(
    "\(glyphStyle.title) · grid \(renderer.cols)x\(renderer.rows), cell \(renderer.cellW)x\(renderer.cellH) px\n".data(
        using: .utf8)!)

let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pw, height: ph, mipmapped: false)
td.usage = [.renderTarget, .shaderRead]
td.storageMode = .shared
let target = device.makeTexture(descriptor: td)!

if let v = video {
    let step = Float(1 / v.fps)
    var t = 0.0
    while t < v.start {
        scene.advance(step)
        t += 1 / v.fps
    }
    let out = FileHandle.standardOutput
    var pixels = [UInt8](repeating: 0, count: pw * ph * 4)
    for _ in 0..<Int((v.length * v.fps).rounded()) {
        scene.advance(step)
        if backend == .cpu { renderer.renderCPU(scene) }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        guard let cmd = renderer.draw(scene: scene, pass: pass, present: nil) else { exit(1) }
        cmd.waitUntilCompleted()
        guard cmd.status == .completed else { exit(1) }
        target.getBytes(&pixels, bytesPerRow: pw * 4, from: MTLRegionMake2D(0, 0, pw, ph), mipmapLevel: 0)
        out.write(Data(pixels))
    }
    exit(0)
}

var now: Float = 0
var spent: Double = 0
var frames = 0
for (index, t) in times.sorted().enumerated() {
    while now < t {
        scene.advance(1 / 30)
        now += 1 / 30
        if backend == .cpu {
            let t0 = CFAbsoluteTimeGetCurrent()
            renderer.renderCPU(scene)
            spent += CFAbsoluteTimeGetCurrent() - t0
            frames += 1
        }
    }
    if backend == .cpu { renderer.renderCPU(scene) }
    if debug {
        FileHandle.standardError.write(Data((scene.debugDescription + "\n").utf8))
    }
    if asText {
        print(renderer.cpu!.output.text())
        continue
    }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    guard let cmd = renderer.draw(scene: scene, pass: pass, present: nil) else {
        FileHandle.standardError.write("draw failed\n".data(using: .utf8)!)
        exit(1)
    }
    cmd.waitUntilCompleted()
    guard cmd.status == .completed else { exit(1) }

    var pixels = [UInt8](repeating: 0, count: pw * ph * 4)
    target.getBytes(&pixels, bytesPerRow: pw * 4, from: MTLRegionMake2D(0, 0, pw, ph), mipmapLevel: 0)
    var path = out
    if times.count > 1 {
        let url = URL(fileURLWithPath: out)
        let stem = url.deletingPathExtension().path
        path = "\(stem)_\(index).\(url.pathExtension.isEmpty ? "png" : url.pathExtension)"
    }
    do {
        try writeOffscreenPNG(pixels, width: pw, height: ph, to: URL(fileURLWithPath: path))
    } catch {
        FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
        exit(1)
    }
    FileHandle.standardError.write("wrote \(path) (t=\(t))\n".data(using: .utf8)!)
}
if frames > 0 {
    FileHandle.standardError.write(
        String(format: "scene: %.2f ms per frame\n", spent / Double(frames) * 1000).data(using: .utf8)!)
}
