import AppKit
import AsciineDiagnostics
import AsciineRenderToolSupport
import Metal
import simd
@testable import AsciineEngine

struct RaytraceOptions {
    typealias Emission = OceanDriveTraceOptions.Emission

    typealias RoadGlyph = OceanDriveTraceOptions.RoadGlyph

    typealias Denoise = PathTracingSettings.Denoise

    enum MotionStress: String {
        case fast, camera, combined, cut

        var sphereStep: Float { self == .camera || self == .cut ? 0 : 1 }

        func camera(_ base: Camera, frame: Int, orbit: Bool) -> Camera? {
            guard self != .fast else { return nil }
            let phase = Float(frame) * (2 * .pi / 78)
            var camera = base
            if !orbit {
                camera.pos += 0.65 * sin(phase) * base.right
                return camera
            }
            let yaw = self == .cut ? (frame < 12 ? -0.6 : 0.6) : 0.46 * sin(phase)
            let target = V3(0, 0.8, 0)
            camera.pos = V3(base.pos.z * sin(yaw), base.pos.y + 0.30 * sin(2 * phase), base.pos.z * cos(yaw))
            camera.fwd = norm(target - camera.pos)
            camera.right = norm(simd_cross(camera.fwd, V3(0, 1, 0)))
            camera.up = simd_cross(camera.right, camera.fwd)
            return camera
        }
    }

    enum Mode: String, CaseIterable {
        case cpu, raster, visibility, shadows, mirror
        case pathTracing = "path-tracing"

        static let arguments = allCases.map(\.rawValue).joined(separator: "|")

        var title: String {
            switch self {
            case .cpu: return "CPU rasterization"
            case .raster: return "Metal rasterization"
            case .visibility: return "Visibility diagnostic"
            case .shadows: return "Shadow diagnostic"
            case .mirror: return "Mirror diagnostic"
            case .pathTracing: return "Metal path tracing"
            }
        }

        var pass: PathTracingSettings.Pass {
            switch self {
            case .pathTracing: return .transport
            case .mirror: return .mirror
            case .shadows: return .shadows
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

    var mode = Mode.visibility
    var scene = SceneChoice.spheres
    var clock: SceneClock?
    var rain = RainMode.off
    var weatherPreset: WeatherPreset?
    var weatherSpeed: Float = 1
    var cloudCoverage: Float?
    var cloudDensity: Float?
    var haze: Float?
    var moonPhase: Float?
    var moonAngleDegrees: Float?
    var emission = Emission.transport
    var wetness: Float?
    var eyeHeight: Float?
    var streetLamp = OceanDriveStreetLamp()
    var lampMode: OceanDriveTraceOptions.LampMode?
    var productionLighting = false
    var areaSampling = PathTracingSettings.AreaSampling.stratified
    var multipleImportance = true
    var suppressIsolated = true
    var lampEmission = OceanDriveTraceOptions.LampEmission.asymmetric
    private var hasLampEmissionOverride = false
    var streetLampClose = false
    var nightSkyFill: Float?
    var cpuPalms = false
    var wind = true
    var visibleRain = false
    var reflectionHistory = false
    var roughness: Float = 0.16
    var roadGlyph = RoadGlyph.highlight
    private var denoiseOverride: Denoise?
    var denoise: Denoise { denoiseOverride ?? (mode == .pathTracing ? .adaptive : .off) }
    var motionStress: MotionStress?
    var width = 1080, height = 680
    var scale: CGFloat = 1
    var cellScale = CellScale.normal
    var glyphStyle = GlyphStyle.classic
    var outputTransform: TraceOutputTransform?
    var cameraZOffset: Float = 0
    var cameraMotion: String?
    var time: Float = 7.25
    var frozen = false
    var progressive = false
    var accumulate: UInt32?
    var referenceSamples: UInt32?
    var traceSeed: UInt32?
    var temporal = PathTracingSettings.Temporal.off
    var freshOnly = false
    var dayAt: Int?
    var rainAt: Int?
    var sequenceStep: Float?
    var sequence = 1
    var sampling = RaytraceSampling()
    var output = "frame.png"
    var asset: String?
    var requireAssets = false
    var diagnostics: String?
    var aquariumDiagnostics: NSDictionary?
    var aquariumTraceOptions: ReefTraceOptions?
    var benchmark = false
    var benchmarkFrames: Int?
    var benchmarkLayer = false
    var benchmarkTrial = false
    var benchmarkProfile = false
    var benchmarkObserve = false
    var benchmarkWarmup: Int?
    var benchmarkPrewarmMS: Int?
    var window = false
    var frames: Int?
    var windowFPS = 60
    var soak: Int?
    var pathSettings: PathTracingSettings {
        var transportSampling = sampling
        transportSampling.seed = traceSeed ?? sampling.seed
        return PathTracingSettings(
            areaSampling: areaSampling, multipleImportance: multipleImportance, suppressIsolated: suppressIsolated,
            pass: mode.pass, denoise: denoise, sampling: transportSampling,
            accumulate: progressive || accumulate != nil || referenceSamples != nil,
            diagnostics: diagnostics != nil, reflectionHistory: reflectionHistory, temporal: temporal,
            freshOnly: freshOnly)
    }

    var oceanTraceOptions: OceanDriveTraceOptions {
        OceanDriveTraceOptions(
            emission: emission, roadGlyph: roadGlyph, pass: mode.pass, wetness: wetness, roughness: roughness,
            cpuPalms: cpuPalms, wind: wind, frozen: frozen && !productionLighting,
            visibleRain: visibleRain || productionLighting,
            lampDiagnostic: lampMode.map { .init(mode: $0, lamp: streetLamp) },
            lampEmission: lampEmission,
            nightSkyFill: nightSkyFill ?? (productionLighting ? OceanDriveTraceOptions.productionNightSkyFill : 0))
    }

    var pixels: CGSize { CGSize(width: width, height: height) }

    var simulationStep: Float {
        guard !frozen, motionStress != .camera else { return 0 }
        let stressStep = scene == .spheres ? motionStress?.sphereStep : nil
        return sequenceStep ?? stressStep ?? 1 / 60
    }

    init(_ arguments: [String]) throws {
        var args = arguments[...]
        var hasSamplingOptions = false
        var oceanOptions = false
        var denser = false
        var cellScaleArgument: String?
        var lampOptions = false
        while let option = args.popFirst() {
            switch option {
            case "--cpu-palms": cpuPalms = true; oceanOptions = true
            case "--no-wind": wind = false; oceanOptions = true
            case "--reflection-history": reflectionHistory = true; oceanOptions = true
            case "--fresh-only": freshOnly = true
            case "--visible-rain": visibleRain = true; oceanOptions = true
            case "--production-lighting": productionLighting = true
            case "--street-lamp-close": streetLampClose = true; lampOptions = true
            case "--denser": denser = true
            case "--freeze": frozen = true
            case "--progressive": progressive = true
            case "--benchmark": benchmark = true
            case "--benchmark-trial": benchmarkTrial = true; benchmark = true
            case "--benchmark-profile": benchmarkProfile = true
            case "--benchmark-observe": benchmarkObserve = true
            case "--benchmark-layer": benchmarkLayer = true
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
                case "--output-transform":
                    guard let mode = TraceOutputTransform(rawValue: value) else {
                        throw offscreenFailure("Expected --output-transform legacy|bounded-peak.")
                    }
                    outputTransform = mode
                case "--camera-motion":
                    guard ["stationary", "translation", "rotation"].contains(value) else {
                        throw offscreenFailure("Expected --camera-motion stationary|translation|rotation.")
                    }
                    cameraMotion = value
                case "--camera-z-offset":
                    guard let offset = Float(value), (-3...8).contains(offset) else {
                        throw offscreenFailure("Expected --camera-z-offset in -3...8 scene units.")
                    }
                    cameraZOffset = offset
                case "--cell-scale":
                    guard cellScaleArgument == nil else { throw offscreenFailure("Repeated option --cell-scale.") }
                    cellScaleArgument = value
                case "--firefly-filter":
                    guard value == "on" || value == "off" else {
                        throw offscreenFailure("Expected --firefly-filter on|off.")
                    }
                    suppressIsolated = value == "on"
                    hasSamplingOptions = true
                case "--mis":
                    guard value == "on" || value == "off" else { throw offscreenFailure("Expected --mis on|off.") }
                    multipleImportance = value == "on"
                    hasSamplingOptions = true
                case "--area-sampling":
                    guard let mode = PathTracingSettings.AreaSampling(rawValue: value)
                    else { throw offscreenFailure("Expected --area-sampling area|power|stratified.") }
                    areaSampling = mode
                    hasSamplingOptions = true
                case "--street-lamp-emission":
                    hasLampEmissionOverride = true
                    if value == "lambertian" {
                        lampEmission = .lambertian
                    } else {
                        let components = value.split(separator: ",", omittingEmptySubsequences: false)
                        let fields = components.compactMap { Float($0) }
                        guard components.count == 3, fields.count == 3 else {
                            throw offscreenFailure(
                                "Expected --street-lamp-emission lambertian|aim,exponent,transverse.")
                        }
                        lampEmission = .custom(
                            try TraceAngularEmission(
                                tangent: V3(0, 0, 1), aimDegrees: fields[0], exponent: fields[1],
                                transverseSharpness: fields[2]))
                    }
                    oceanOptions = true
                case "--street-lamp":
                    guard let lampMode = OceanDriveTraceOptions.LampMode(rawValue: value)
                    else {
                        throw offscreenFailure("Expected --street-lamp off|dark|bsdf|area.")
                    }
                    self.lampMode = lampMode
                    lampOptions = true
                case "--street-lamp-base", "--street-lamp-height", "--street-lamp-intensity", "--street-lamp-color",
                    "--street-lamp-size", "--street-lamp-orientation":
                    try adjustStreetLamp(option, value: value)
                    lampOptions = true
                case "--asset":
                    asset = value
                case "--scene":
                    guard let scene = SceneChoice(rawValue: value) else {
                        throw offscreenFailure("Expected --scene aquarium|spheres|ocean-drive.")
                    }
                    self.scene = scene
                case "--time-of-day":
                    guard let clock = SceneClock(argument: value) else {
                        throw offscreenFailure("Expected --time-of-day local|cycle|HH:MM.")
                    }
                    self.clock = clock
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
                case "--night-sky-fill":
                    guard let fill = Float(value), (0...1).contains(fill) else {
                        throw offscreenFailure("Expected --night-sky-fill in 0...1.")
                    }
                    nightSkyFill = fill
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
                case "--weather-preset":
                    guard let preset = WeatherPreset(rawValue: value) else {
                        throw offscreenFailure(
                            "Expected --weather-preset clear|partly-cloudy|hazy|overcast|light-rain|heavy-rain|post-rain."
                        )
                    }
                    weatherPreset = preset
                    oceanOptions = true
                case "--weather-speed":
                    guard let speed = OceanDriveWeatherSpeed.validated(Float(value)) else {
                        throw offscreenFailure("Expected --weather-speed in (0, 100].")
                    }
                    weatherSpeed = speed
                    oceanOptions = true
                case "--cloud-coverage", "--cloud-density", "--haze", "--moon-phase":
                    guard let number = Float(value), (0...1).contains(number) else {
                        throw offscreenFailure("Expected \(option) in 0...1.")
                    }
                    switch option {
                    case "--cloud-coverage": cloudCoverage = number
                    case "--cloud-density": cloudDensity = number
                    case "--haze": haze = number
                    default: moonPhase = number
                    }
                    oceanOptions = true
                case "--moon-angle":
                    guard let deg = Float(value), deg.isFinite else {
                        throw offscreenFailure("Expected --moon-angle in degrees.")
                    }
                    moonAngleDegrees = deg
                    oceanOptions = true
                case "--mode":
                    guard let mode = Mode(rawValue: value) else {
                        throw offscreenFailure("Expected --mode \(Mode.arguments).")
                    }
                    self.mode = mode
                case "--motion-stress":
                    guard let motion = MotionStress(rawValue: value) else {
                        throw offscreenFailure("Expected --motion-stress fast|camera|combined|cut.")
                    }
                    motionStress = motion
                case "--denoise":
                    guard let denoise = Denoise(rawValue: value) else {
                        throw offscreenFailure("Expected --denoise off|spatial|stable|adaptive.")
                    }
                    denoiseOverride = denoise
                case "--temporal":
                    guard let mode = PathTracingSettings.Temporal(rawValue: value)
                    else { throw offscreenFailure("Expected --temporal off|bounded.") }
                    temporal = mode
                case "--day-at", "--rain-at":
                    guard let frame = Int(value), (1...119).contains(frame)
                    else { throw offscreenFailure("Expected a frame index in 1...119 for \(option).") }
                    if option == "--day-at" { dayAt = frame } else { rainAt = frame }
                case "--sequence-step":
                    guard let seconds = Float(value), (1.0 / 240...1).contains(seconds)
                    else { throw offscreenFailure("Expected --sequence-step in 1/240...1 seconds.") }
                    sequenceStep = seconds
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
                case "--aquarium-diagnostics":
                    guard let data = value.data(using: .utf8),
                        let fields = try JSONSerialization.jsonObject(with: data) as? NSDictionary,
                        fields.allKeys.allSatisfy({
                            [
                                "directional", "sky", "waves", "background", "backgroundVariation", "glow",
                                "anemone", "sand", "fishChroma", "keySide",
                                "anemoneBody", "anemoneTip", "sandWarmth", "waterPalette", "sandRamp", "waterOptics",
                            ].contains(
                                $0 as? String ?? "")
                        }), fields.allValues.allSatisfy({ ($0 as? NSNumber)?.floatValue.isFinite == true })
                    else { throw offscreenFailure("Expected an Aquarium diagnostic multiplier JSON object.") }
                    aquariumDiagnostics = fields
                case "--aquarium-inspection":
                    guard let data = value.data(using: .utf8),
                        let fields = try JSONSerialization.jsonObject(with: data) as? NSDictionary,
                        fields.allKeys.allSatisfy({ ReefTraceInspection.keys.contains($0 as? String ?? "") }),
                        fields.allValues.allSatisfy({
                            guard let number = ($0 as? NSNumber)?.floatValue else { return false }
                            return number.isFinite && (0...2).contains(number)
                        }), (fields["exposure"] as? NSNumber)?.floatValue != 0
                    else {
                        throw offscreenFailure(
                            "Expected Aquarium capture-only transport multipliers in 0...2 (exposure > 0).")
                    }
                    aquariumTraceOptions = ReefTraceInspection.decode(fields)
                case "--samples", "--bounces", "--seed", "--trace-seed", "--sample-seed", "--accumulate",
                    "--reference-spp",
                    "--sequence",
                    "--benchmark-frames":
                    let max: UInt32
                    switch option {
                    case "--samples": max = 64
                    case "--bounces": max = 8
                    case "--accumulate", "--reference-spp": max = 65_536
                    case "--sequence": max = 120
                    case "--benchmark-frames": max = 10_000
                    default: max = .max
                    }
                    let minimum: UInt32 =
                        option == "--seed" || option == "--trace-seed" || option == "--sample-seed" ? 0 : 1
                    guard let number = UInt32(value), (minimum...max).contains(number)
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
                    case "--trace-seed", "--sample-seed":
                        traceSeed = number
                        hasSamplingOptions = true
                    case "--accumulate": accumulate = number
                    case "--reference-spp": referenceSamples = number
                    case "--benchmark-frames": benchmarkFrames = Int(number)
                    default: sequence = Int(number)
                    }
                case "--soak":
                    guard let count = Int(value), (1...20000).contains(count) else {
                        throw offscreenFailure("Expected --soak in 1...20000 frames.")
                    }
                    soak = count
                case "--benchmark-warmup", "--benchmark-prewarm-ms":
                    guard let count = Int(value), (0...10_000).contains(count) else {
                        throw offscreenFailure("Expected \(option) in 0...10000.")
                    }
                    if option == "--benchmark-warmup" { benchmarkWarmup = count } else { benchmarkPrewarmMS = count }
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
        if cameraMotion != nil && (!benchmark || !frozen || motionStress != nil || cameraZOffset != 0) {
            throw offscreenFailure(
                "--camera-motion requires --benchmark --freeze and excludes --motion-stress/--camera-z-offset.")
        }
        cellScale = try CellScale.commandLine(cellScaleArgument, density: denser ? "denser" : nil) ?? .normal
        guard !(window && benchmark), window || (frames == nil && windowFPS == 60),
            diagnostics == nil || (!window && !benchmark)
        else { throw offscreenFailure("Diagnostics require an offscreen capture. Use --frames with --window.") }
        guard clock == nil || scene.supportsTimeOfDay else {
            throw offscreenFailure("--time-of-day requires --scene aquarium or ocean-drive.")
        }
        guard !oceanOptions || scene == .oceanDrive else {
            throw offscreenFailure("Ocean Drive weather options require --scene ocean-drive.")
        }
        guard !hasLampEmissionOverride || (mode.rasterBackend == nil && asset == nil) else {
            throw offscreenFailure("Directional street lamp emission requires ray tracing without --asset.")
        }
        guard !lampOptions || (scene == .oceanDrive && mode == .pathTracing && asset == nil) else {
            throw offscreenFailure("Street lamp controls require the full Ocean Drive scene in path tracing.")
        }
        if lampOptions, lampMode == nil { lampMode = .off }
        guard !productionLighting || (scene == .oceanDrive && mode == .pathTracing && asset == nil && !lampOptions)
        else {
            throw offscreenFailure(
                "--production-lighting requires the full Ocean Drive scene in path tracing without lamp overrides.")
        }
        guard nightSkyFill == nil || (scene == .oceanDrive && mode == .pathTracing) else {
            throw offscreenFailure("--night-sky-fill requires Ocean Drive in path tracing.")
        }
        guard !streetLampClose || eyeHeight == nil else {
            throw offscreenFailure("--street-lamp-close sets its own eye height.")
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
        if !wind && (cpuPalms || mode.rasterBackend != nil) {
            throw offscreenFailure("--no-wind requires ray tracing without --cpu-palms.")
        }
        if cpuPalms && (!frozen || mode.rasterBackend != nil) {
            throw offscreenFailure("--cpu-palms requires a frozen ray tracing capture.")
        }
        if outputTransform != nil && mode != .pathTracing {
            throw offscreenFailure("--output-transform requires path tracing.")
        }
        if scene == .aquarium && outputTransform != nil {
            throw offscreenFailure("--output-transform is unavailable for Aquarium.")
        }
        if reflectionHistory && denoise != .adaptive {
            throw offscreenFailure("--reflection-history requires adaptive denoising.")
        }
        if denoise != .off || progressive || accumulate != nil
            || hasSamplingOptions
        {
            guard mode == .pathTracing else {
                throw offscreenFailure("Sampling, denoising and accumulation options require path tracing.")
            }
        }
        if motionStress != nil {
            let supportsSequence =
                sequence > 1
                && (scene == .spheres
                    || (scene == .oceanDrive && (motionStress == .camera || motionStress == .combined)))
            guard supportsSequence || (scene == .spheres && benchmark), mode == .pathTracing,
                !frozen, !window, soak == nil
            else {
                throw offscreenFailure(
                    "--motion-stress requires an advancing Ocean Drive or Spheres path tracing sequence, or a Spheres path tracing benchmark."
                )
            }
        }
        if soak != nil {
            guard !window, !benchmark, !frozen, sequence == 1, diagnostics == nil,
                scene.supportsPathTracing, mode.rasterBackend == nil
            else { throw offscreenFailure("--soak requires an advancing offscreen path tracing run.") }
        }
        if progressive {
            guard sequence > 1 || (frozen && (window || benchmark)) else {
                throw offscreenFailure("--progressive requires a sequence or a frozen window or benchmark.")
            }
        }
        if sequence > 1 || accumulate != nil {
            guard !window, !benchmark, sequence == 1 || accumulate == nil
            else { throw offscreenFailure("Use either --sequence or --accumulate with an offscreen capture.") }
        }
        if referenceSamples != nil {
            guard mode == .pathTracing, denoise == .off, !window, !benchmark, soak == nil,
                !progressive, accumulate == nil, traceSeed != nil
            else {
                throw offscreenFailure(
                    "--reference-spp requires an offscreen path tracing capture with --denoise off and --trace-seed.")
            }
        }
        if benchmarkFrames != nil && !benchmark {
            throw offscreenFailure("--benchmark-frames requires --benchmark.")
        }
        if benchmarkLayer && !benchmark {
            throw offscreenFailure("--benchmark-layer requires --benchmark.")
        }
        if benchmarkWarmup != nil || benchmarkPrewarmMS != nil || benchmarkProfile || benchmarkObserve {
            guard benchmarkTrial else { throw offscreenFailure("Trial settings require --benchmark-trial.") }
        }
        if benchmarkTrial {
            guard dayAt == nil, rainAt == nil, sequenceStep == nil else {
                throw offscreenFailure(
                    "Scheduled lighting, rain and sequence steps require a capture, not a benchmark trial.")
            }
            guard !benchmarkLayer, soak == nil, sequence == 1, asset == nil,
                mode.rasterBackend != nil || mode == .pathTracing
            else { throw offscreenFailure("Use a built-in raster or path tracing workload for --benchmark-trial.") }
            if mode.rasterBackend != nil && cameraZOffset != 0 {
                throw offscreenFailure("Benchmark --camera-z-offset requires path tracing.")
            }
            guard !scene.supportsTimeOfDay || (clock != nil && clock != .local)
            else { throw offscreenFailure("Benchmark trials require a fixed or cycle --time-of-day for this scene.") }
            if scene == .oceanDrive { requireAssets = true }
        }
        if let issue = pathSettings.temporalCompatibilityIssue { throw offscreenFailure(issue) }
        if temporal == .off && freshOnly {
            throw offscreenFailure("--fresh-only requires --temporal bounded.")
        }
        if dayAt != nil || rainAt != nil {
            guard scene == .oceanDrive, mode == .pathTracing, !window, !benchmark, soak == nil,
                max(dayAt ?? 0, rainAt ?? 0) < sequence, rainAt == nil || (!frozen && rain == .off)
            else { throw offscreenFailure("Lighting and rain steps require an Ocean Drive path tracing sequence.") }
        }
        if sequenceStep != nil && (sequence == 1 || frozen || motionStress != nil) {
            throw offscreenFailure("--sequence-step requires an advancing sequence without --motion-stress.")
        }
    }

    private mutating func adjustStreetLamp(_ option: String, value: String) throws {
        let ranges: [ClosedRange<Float>]
        switch option {
        case "--street-lamp-base": ranges = [-24...68, -10...10, -12...18]
        case "--street-lamp-height": ranges = [1...12]
        case "--street-lamp-intensity": ranges = [0...1000]
        case "--street-lamp-color": ranges = Array(repeating: 0...1, count: 3)
        case "--street-lamp-size": ranges = [0.05...3, 0.05...3]
        default: ranges = [-60...60, -180...180]
        }
        let parts = value.split(separator: ",", omittingEmptySubsequences: false)
        let values = parts.compactMap { Float($0) }
        guard parts.count == ranges.count, values.count == ranges.count,
            zip(values, ranges).allSatisfy({ $1.contains($0) })
        else { throw offscreenFailure("Invalid value for \(option): \(value). Expected \(ranges).") }
        switch option {
        case "--street-lamp-base": streetLamp.base = V3(values[0], values[1], values[2])
        case "--street-lamp-height": streetLamp.height = values[0]
        case "--street-lamp-intensity": streetLamp.intensity = values[0]
        case "--street-lamp-color": streetLamp.color = V3(values[0], values[1], values[2])
        case "--street-lamp-size": streetLamp.size = SIMD2(values[0], values[1])
        default:
            streetLamp.tilt = values[0]
            streetLamp.yaw = values[1]
        }
    }
}

final class RaytraceExperiment {
    let scene: IndependentScene
    let raytracer: PathTracer?
    private let renderer: SceneRenderer
    let metrics: GridMetrics
    private(set) var cpuTiming: FrameTimings?
    private let initialCamera: Camera

    init(
        options: RaytraceOptions, device: MTLDevice,
        inspection: (asset: OceanDriveTriangleAsset, lens: OceanDriveLens)? = nil
    ) throws {
        metrics = GridMetrics(
            pixels: options.pixels,
            cellWidth: GridMetrics.cellWidth(pixels: options.pixels, scale: options.scale, cellScale: options.cellScale)
        )
        var weatherOverride = options.weatherPreset.map(WeatherOverride.init(preset:))
        if options.cloudCoverage != nil || options.cloudDensity != nil || options.haze != nil {
            var override = weatherOverride ?? WeatherOverride()
            if let cov = options.cloudCoverage { override.cloudCoverage = cov }
            if let den = options.cloudDensity { override.cloudDensity = den }
            if let hz = options.haze { override.haze = hz }
            weatherOverride = override
        }
        let sceneOptions = SceneOptions(
            rain: options.rain, clock: options.clock ?? .local,
            environment: ProcessInfo.processInfo.environment,
            weatherOverride: weatherOverride, weatherSpeed: options.weatherSpeed)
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
                lens: inspected.lens,
                ground: options.rain != .off || (options.wetness ?? weatherOverride?.wetness ?? 0) > 0
                    || (weatherOverride?.rainIntensity ?? 0) > 0)
            ocean.configure(sceneOptions)
            scene = ocean
        } else if options.streetLampClose || options.eyeHeight != nil {
            var lens = OceanDriveLens()
            if options.streetLampClose {
                let lamp = options.streetLamp
                let eye = lamp.base + V3(-2.6, 2.1, 6.4)
                let target = lamp.base + V3(0, lamp.height * 0.48, 0.8)
                lens = OceanDriveLens(eye: eye, direction: target - eye, focalHeight: 0.9)
            }
            lens.eye.y = options.eyeHeight ?? lens.eye.y
            let ocean = OceanDriveScene(
                cols: metrics.cols, rows: metrics.rows, cellAspect: aspect, seed: UInt64(options.sampling.seed),
                lens: lens, trafficEnabled: sceneOptions.trafficEnabled, clock: sceneOptions.clock,
                weatherRates: WeatherRates(atmosphereScale: sceneOptions.weatherSpeed),
                weatherOverride: sceneOptions.weatherOverride, celestial: sceneOptions.celestial)
            ocean.rainMode = sceneOptions.rain
            scene = ocean
        } else {
            scene = options.scene.make(
                cols: metrics.cols, rows: metrics.rows, cellAspect: aspect, seed: UInt64(options.sampling.seed),
                options: sceneOptions)
        }
        (scene as? OceanDriveScene)?.configureMoon(
            phase: options.moonPhase.map(Double.init),
            angle: options.moonAngleDegrees.map(OceanDriveCelestial.hourAngle(degrees:)))
        scene.advance(options.time)
        initialCamera = scene.cam
        if options.aquariumTraceOptions != nil && (options.scene != .aquarium || options.mode != .pathTracing) {
            throw offscreenFailure("--aquarium-inspection requires Aquarium path tracing.")
        }
        if let fields = options.aquariumDiagnostics {
            guard let reef = scene as? ReefScene else {
                throw offscreenFailure("--aquarium-diagnostics requires Aquarium.")
            }
            reef.configureDiagnostics(ReefDiagnosticPayload.decode(fields))
        }
        if options.requireAssets, let ocean = scene as? OceanDriveScene {
            let missing = ocean.geometry.missingBundledAssets(traffic: sceneOptions.trafficEnabled)
            guard missing.isEmpty else {
                throw offscreenFailure("Required assets failed: \(missing.joined(separator: ", "))")
            }
            if !options.benchmarkTrial {
                for url in ocean.geometry.assetSources.values.sorted(by: { $0.path < $1.path }) {
                    print("Loaded \(url.path)")
                }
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
            var input: TraceScene
            if let ocean = scene as? OceanDriveScene {
                input = try ocean.makeTraceInput(device: device, options: options.oceanTraceOptions)
            } else if let reef = scene as? ReefScene {
                input = try reef.makeTraceInput(
                    device: device, pass: options.mode.pass,
                    options: options.aquariumTraceOptions ?? ReefTraceOptions())
            } else if let adapter = scene.pathTracing {
                input = try adapter.makeTraceInput(device: device)
            } else {
                throw offscreenFailure("This scene does not support path tracing.")
            }
            if let outputTransform = options.outputTransform { input.outputTransform = { outputTransform } }
            renderer.selectConfiguration(
                RenderConfiguration(technique: .pathTracing, backend: .gpu), sceneSupportsPathTracing: true)
            raytracer = try renderer.makePathTracer(input: input, settings: options.pathSettings)
        }
        if let reason = renderer.selectGlyphStyle(options.glyphStyle) {
            throw offscreenFailure(reason)
        }
    }

    func trialSelection(for mode: RaytraceOptions.Mode) throws -> RenderSelection {
        let selection = renderer.selection
        let requested =
            mode.rasterBackend.map { RenderConfiguration(backend: $0) }
            ?? RenderConfiguration(technique: .pathTracing, backend: .gpu)
        guard selection.requested == requested, selection.effective == requested else {
            throw offscreenFailure("Unexpected rendering selection. \(selection.fallbackReason?.message ?? "")")
        }
        return selection
    }

    func prepareFrame(_ options: RaytraceOptions, index frame: Int) -> Camera {
        if options.rainAt == frame, let ocean = scene as? OceanDriveScene { ocean.rainMode = .on }
        if frame > 0 {
            let interval = options.simulationStep
            if interval > 0 { scene.advance(interval) }
        }
        if options.dayAt == frame, let ocean = scene as? OceanDriveScene {
            ocean.clock = .fixed(12 * 60 * 60)
        }
        var camera =
            options.motionStress?.camera(scene.cam, frame: frame, orbit: options.scene == .spheres) ?? scene.cam
        if let motion = options.cameraMotion {
            camera = initialCamera
            // Frame-indexed poses reproduce identical coverage in historical and candidate builds.
            let phase = Float(frame) / 60
            if motion == "translation" { camera.pos += initialCamera.right * (0.15 * sin(phase)) }
            if motion == "rotation" {
                let angle = 0.1 * sin(phase)
                camera.fwd = norm(initialCamera.fwd * cos(angle) + initialCamera.right * sin(angle))
                camera.right = norm(simd_cross(camera.fwd, initialCamera.up))
                camera.up = simd_cross(camera.right, camera.fwd)
            }
            guard let adjustable = scene as? DevelopmentCameraScene else {
                preconditionFailure("Camera benchmark requires a standalone camera scene")
            }
            adjustable.developmentCameraPose = CameraPose(camera)
        }
        camera.pos.z += options.cameraZOffset
        return camera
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
            let depth = (0..<cpu.count).map { cpu.mat[$0] == 0 ? 0 : cpu.linearDepth(at: $0) / 64 }
            let attributes = (0..<cpu.count).map { SIMD4(cpu.par[$0], cpu.lum[$0]) }
            buffers = [
                tags.withUnsafeBytes(Array.init), depth.withUnsafeBytes(Array.init),
                attributes.withUnsafeBytes(Array.init),
            ]
        } else if let raster = renderer.rasterTextures, let queue = target.device.makeCommandQueue() {
            let raw = try readOffscreen([raster.tags, raster.depth, raster.attributes], queue: queue)
            // Keep the diagnostic file format normalized by 64 on both backends.
            let depth: [Float] = raw[1].withUnsafeBytes { bytes in
                bytes.bindMemory(to: Float.self).enumerated().map { i, z in
                    raw[0][i * 4] == 0 ? 1 : raster.mapping.linearDepth(z) / 64
                }
            }
            buffers = [raw[0], depth.withUnsafeBytes(Array.init), raw[2]]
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
    let entry = DispatchTime.now().uptimeNanoseconds
    if arguments == ["--benchmark-protocol"] {
        print(RaytraceTrial.protocolJSON)
        return
    }
    if arguments.first == "color-audit" {
        try runColorAudit(Array(arguments.dropFirst()))
        return
    }
    if arguments.first == "denoise-metrics" {
        try DenoiseMetrics.run(Array(arguments.dropFirst()))
        return
    }
    if arguments == ["--check"] {
        try checkPathTrace()
        return
    }
    if arguments == ["--help"] {
        print(
            """
            asciine-render raytrace [--scene aquarium|spheres|ocean-drive] [--mode \(RaytraceOptions.Mode.arguments)] [--size WxH] [--cell-scale 1|0.75|0.5|0.25] [--glyph-style \(GlyphStyle.arguments)] [--scale N]
              Diagnostics: visibility (default), shadows, mirror.
              Legacy alias: --denser (0.5).
              [--time SECONDS] [--freeze] [--out PATH] [--diagnostics NEW_DIR] [--asset PATH | --require-assets]
              Aquarium: [--aquarium-diagnostics '{"directional":4,"sky":0.4,"sandRamp":1}'] (session-only multipliers)
              Capture-only Aquarium path tracing: [--aquarium-inspection JSON] (0...2 multipliers; exposure > 0)
                Keys: absorptionRed, absorptionGreen, absorptionBlue, scattering, exposure, fishChroma,
                anemone, sand, coral, clam, fill, keySide (1 = authored direction).
              [--benchmark | --window [--frames N] [--window-fps 30|60] | --sequence N | --soak N]
              [--seed N] [--time-of-day local|cycle|HH:MM] [--rain-mode off|on|dynamic] [--emission off|visible|transport]
              [--weather-preset clear|partly-cloudy|hazy|overcast|light-rain|heavy-rain|post-rain] [--weather-speed N]
              [--cloud-coverage 0...1] [--cloud-density 0...1] [--haze 0...1] [--moon-phase 0...1] [--moon-angle DEG]
              [--wetness 0...1] [--roughness 0.03...1] [--road-glyph fixed|radiance|highlight] [--eye-height METRES] [--cpu-palms] [--no-wind] [--visible-rain]
              --no-wind keeps ray-traced palms in their rest pose.
              Path tracing: [--samples N] [--bounces N] [--trace-seed N] [--area-sampling area|power|stratified] [--mis on|off]
              Non-Aquarium path tracing output: [--output-transform legacy|bounded-peak] (bounded requires linear-light composition)
              Capture camera: [--camera-z-offset -3...8] (scene units; leaves simulation state unchanged)
              Path tracing denoising: [--denoise off|spatial|stable|adaptive] (default: adaptive) [--reflection-history] [--firefly-filter on|off]
              Path tracing sequence: [--motion-stress fast|camera|combined|cut]
              Path tracing accumulation: [--accumulate TOTAL_SAMPLES] or [--freeze --progressive] or [--progressive --sequence N]
              Path tracing reference capture: [--reference-spp N --trace-seed N --denoise off] with optional --sequence N
              Lamp emission: [--street-lamp-emission lambertian|AIM_DEGREES,EXPONENT,TRANSVERSE_SHARPNESS]
              Benchmark: [--benchmark --benchmark-frames N] [--benchmark-layer]
                [--freeze --camera-motion stationary|translation|rotation]
              Offscreen JSON trial: --benchmark-trial [--benchmark-frames N] [--benchmark-warmup N]
                [--benchmark-prewarm-ms N] [--benchmark-profile] [--benchmark-observe]
                Defaults: 120 measured frames, 30 scene warmup frames, 250 ms device prewarm.
                Use a fixed or cycle clock on Aquarium and Ocean Drive.
              Path tracing temporal experiment: [--temporal off|bounded] [--fresh-only] with --samples 1|2|4
              Ocean Drive transitions: [--day-at FRAME] [--rain-at FRAME] [--sequence-step SECONDS]
              Ocean Drive path tracing: [--production-lighting] [--night-sky-fill 0...1]
              [--street-lamp off|dark|bsdf|area] [--street-lamp-close]
              [--street-lamp-base X,Y,Z] [--street-lamp-height METRES] [--street-lamp-intensity N]
              [--street-lamp-color R,G,B] [--street-lamp-size WIDTH,LENGTH] [--street-lamp-orientation TILT,YAW]
              Denoise summary: asciine-render raytrace denoise-metrics DIRECTORY [--extra DIRECTORY]
              Color pipeline audit: asciine-render raytrace color-audit NEW_DIRECTORY [--output-transform legacy|bounded-peak]
              Aquarium color audit: asciine-render raytrace color-audit aquarium NEW_DIRECTORY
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
        if options.benchmarkTrial {
            let target = try raytraceTarget(options, device: device)
            try RaytraceTrial.run(options, arguments: arguments, device: device, target: target, entry: entry)
            return
        }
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
    print("mode=\(options.mode.rawValue)")
    print("glyph_style=\(options.glyphStyle.rawValue)")
    if let mode = options.outputTransform { print("output_transform=\(mode.rawValue)") }
    let metrics = experiment.metrics
    let path = experiment.raytracer == nil ? "\(options.mode.rawValue) raster" : "Metal hardware triangle intersections"
    print("\(device.name) RT=\(device.supportsRaytracing) Apple9+=\(device.supportsFamily(.apple9)) path=\(path)")
    print(
        "\(options.width)x\(options.height), grid \(metrics.cols)x\(metrics.rows), cell \(metrics.cellW)x\(metrics.cellH) px, scale \(options.cellScale.rawValue)"
    )
    if let ocean = experiment.scene as? OceanDriveScene {
        print("environment: \(ocean.environment.diagnosticSummary)")
    }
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
    if options.mode == .pathTracing {
        print(
            "samples/cell=\(options.sampling.samples) bounces=\(options.sampling.bounces) seed=\(options.sampling.seed)"
                + " area_sampling=\(options.areaSampling.rawValue)"
                + " mis=\(options.multipleImportance) firefly_filter=\(options.suppressIsolated)"
                + " progressive=\(options.pathSettings.accumulate) denoise=\(options.denoise.rawValue)"
        )
        if let traceSeed = options.traceSeed { print("trace_seed=\(traceSeed)") }
        if let referenceSamples = options.referenceSamples { print("reference_spp=\(referenceSamples)") }
        if options.temporal != .off {
            print("temporal=\(options.temporal.rawValue) fresh_only=\(options.freshOnly)")
        }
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
        let camera = experiment.prepareFrame(options, index: frame)
        if options.referenceSamples != nil { experiment.raytracer?.resetHistory() }
        var remaining = options.referenceSamples ?? options.accumulate ?? options.sampling.samples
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
                    options: options, frame: frame, camera: camera, composite: output)
            } else {
                try experiment.saveRasterDiagnostics(directory, target: target)
            }
        }
    }
}

private func benchmarkRaytrace(_ options: RaytraceOptions, device: MTLDevice) throws {
    let baseline = device.currentAllocatedSize
    let layer =
        options.benchmarkLayer
        ? try RaytraceLayerBenchmark(device: device, width: options.width, height: options.height) : nil
    let target = try layer?.target ?? raytraceTarget(options, device: device)
    let measuredFrames = options.benchmarkFrames ?? 360
    let warmupFrames = max(1, measuredFrames / 2)
    print(
        "3 trials per pass, matched setup, prewarm ≥0.25 s, warm-up \(warmupFrames) frames, measure \(measuredFrames) frames"
    )
    print("One frame in flight, zero display presents, no diagnostic readbacks")
    if let motion = options.cameraMotion {
        print("fly_camera=\(motion) trajectory=frame-index/60 translation=0.15*sin(phase) rotation=0.1*sin(phase)")
    }
    if let motion = options.motionStress {
        print("motion=\(motion.rawValue) first_frame=\(warmupFrames) last_frame=\(warmupFrames + measuredFrames - 1)")
    }
    if layer != nil { print("Wall rate counts uncapped IOSurface assignments to a standalone window layer") }
    for profile in [false, true] {
        for trial in 1...3 {
            try autoreleasepool {
                try autoreleasepool {
                    let warming = try RaytraceExperiment(options: options, device: device)
                    let prewarm = CACurrentMediaTime()
                    repeat {
                        try autoreleasepool {
                            try waitForRaytrace(warming.draw(into: layer?.target ?? target))
                            layer?.publish()
                        }
                    } while CACurrentMediaTime() - prewarm < 0.25
                }

                let experiment = try RaytraceExperiment(options: options, device: device)
                if trial == 1 && !profile { printRaytraceConfiguration(experiment, options: options, device: device) }
                for frame in 0..<warmupFrames {
                    try autoreleasepool {
                        let camera = experiment.prepareFrame(options, index: frame)
                        try waitForRaytrace(experiment.draw(into: layer?.target ?? target, camera: camera))
                        layer?.publish()
                    }
                }
                var wall = 0.0, prep = 0.0, gpu = 0.0, update = 0.0, cpu = 0.0
                var stages: [String: Double] = [:]
                var temporalTimedFrames = 0
                var frameTimes: [Double] = []
                let initialAllocation = device.currentAllocatedSize
                var peakAllocation = initialAllocation
                for frame in warmupFrames..<(warmupFrames + measuredFrames) {
                    try autoreleasepool {
                        let start = CACurrentMediaTime()
                        let cpuStart = options.benchmarkFrames != nil ? threadCPUTime() : 0
                        let camera = experiment.prepareFrame(options, index: frame)
                        let command = try experiment.draw(
                            into: layer?.target ?? target, profile: profile, camera: camera)
                        let encoded = CACurrentMediaTime()
                        try waitForRaytrace(command)
                        layer?.publish()
                        if options.benchmarkFrames != nil { cpu += threadCPUTime() - cpuStart }
                        let elapsed = CACurrentMediaTime() - start
                        wall += elapsed
                        if options.cameraMotion != nil {
                            frameTimes.append(elapsed)
                            peakAllocation = max(peakAllocation, device.currentAllocatedSize)
                        }
                        prep += encoded - start
                        gpu += command.gpuEndTime - command.gpuStartTime
                        update += experiment.raytracer?.updateCPU ?? 0
                        if profile {
                            let frameStages = experiment.stages(for: command)
                            if frameStages["temporal"] != nil { temporalTimedFrames += 1 }
                            for (stage, time) in frameStages { stages[stage, default: 0] += time }
                        }
                    }
                }
                let n = Double(measuredFrames)
                if options.benchmarkFrames != nil { stages["threadCPU"] = cpu }
                if temporalTimedFrames != measuredFrames { stages.removeValue(forKey: "temporal") }
                let stats = stages.sorted(by: { $0.key < $1.key }).map {
                    String(format: "%@=%.5f", $0.key, $0.value * 1000 / n)
                }.joined(separator: " ")
                let memory = device.currentAllocatedSize - baseline
                let rate = layer == nil ? "fps" : "layer_updates_per_second"
                print(
                    String(
                        format:
                            "profile=%@ trial=%d n=%d wall=%.5f prep=%.5f gpu=%.5f %@=%.2f update=%.5f alloc=%d %@",
                        String(profile), trial, measuredFrames, wall * 1000 / n, prep * 1000 / n, gpu * 1000 / n,
                        rate, n / wall,
                        update * 1000 / n, memory, stats))
                if !frameTimes.isEmpty {
                    let sorted = frameTimes.sorted()
                    let p95 = sorted[min(Int(Double(sorted.count) * 0.95), sorted.count - 1)]
                    print(
                        String(
                            format: "frame_tail profile=%@ trial=%d p95_ms=%.5f max_ms=%.5f allocation_growth_bytes=%d",
                            String(profile), trial, p95 * 1000, (sorted.last ?? 0) * 1000,
                            peakAllocation - initialAllocation))
                }
                if trial == 3 && profile && options.motionStress == nil && options.glyphStyle != .classic {
                    try measureGlyphSwitch(experiment, options: options, target: target)
                }
                if trial == 3 && profile && options.motionStress == nil && !options.frozen {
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

private struct RaytraceCaptureManifest: Encodable {
    let version = 1
    let cols, rows, width, height, frame: Int
    let samples: UInt32
    let temporal: String
    let freshOnly: Bool
    let scene: String
    let sceneSeed, traceSeed: UInt32
    let device: String
    let arguments, planes: [String]
    let composite: String
    let camera: [Float]
}

private func saveRaytraceDiagnostics(
    _ raytracer: PathTracer, device: MTLDevice, metrics: GridMetrics, directory: String,
    options: RaytraceOptions, frame: Int, camera: Camera, composite: URL
) throws {
    let folder = try newSnapshotDirectory(directory)
    let data = try readTraceDiagnostics(raytracer, device: device)
    let baseNames = [
        "normal-depth.f32", "tags.u32", "cells.rgba8", "attributes.f32", "effects.f32", "material-slots.u32",
        "raw-attributes.f32",
    ]
    let temporalNames = [
        "fresh-radiance.f32", "temporal-radiance.f32", "temporal-stats.f32", "temporal-events.u32",
    ]
    var names = options.temporal == .off ? baseNames : baseNames + temporalNames
    if raytracer.hasVolumeRadiance { names.append(TemporalPlanes.volume) }
    let count = metrics.cols * metrics.rows
    guard data.count == names.count else { throw offscreenFailure("Unexpected diagnostic layer count.") }
    for (name, bytes) in zip(names, data) {
        let stride = name.hasSuffix(".f32") ? 16 : 4
        guard bytes.count == stride * count else {
            throw offscreenFailure("Invalid diagnostic layer size for \(name).")
        }
        try Data(bytes).write(to: folder.appendingPathComponent(name))
    }

    let colors: [V3] = [.zero, V3(0.5, 0.5, 0.5), V3(1, 0.2, 0.1), V3(0.2, 0.6, 1), V3(1, 0.8, 0.2)]
    func colorForID(_ id: UInt32) -> V3 {
        if id < colors.count { return colors[Int(id)] }
        let hash = id &* 0x9E3779B9
        return V3(Float(hash & 255), Float((hash >> 8) & 255), Float((hash >> 16) & 255)) / 255
    }
    let images =
        ["normals", "depth", "objects", "shadows", "radiance", "raw-radiance", "materials"]
        + (options.mode == .mirror ? ["reflections"] : [])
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

    let manifest = RaytraceCaptureManifest(
        cols: metrics.cols, rows: metrics.rows, width: options.width, height: options.height,
        frame: frame, samples: options.referenceSamples ?? options.accumulate ?? options.sampling.samples,
        temporal: options.temporal.rawValue, freshOnly: options.freshOnly, scene: options.scene.rawValue,
        sceneSeed: options.sampling.seed, traceSeed: options.traceSeed ?? options.sampling.seed,
        device: device.name, arguments: CommandLine.arguments, planes: names, composite: composite.path,
        camera: [camera.pos, camera.right, camera.up, camera.fwd].flatMap { [$0.x, $0.y, $0.z] }
            + [camera.focal, camera.aspect, camera.cx, camera.cy, camera.orthographic ? 1 : 0]
    )
    try writeSnapshotJSON(manifest, to: folder.appendingPathComponent("capture.json"))
}

private extension Float {
    var clamped01: Float { min(1, max(0, self)) }
}
