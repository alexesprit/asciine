import AsciineDiagnostics
import AsciineRenderToolSupport
import Foundation
import Metal

@testable import AsciineEngine

enum RaytraceTrial {
    private static let schemaVersion = 2
    private static let measurementVersion = 1

    static var protocolJSON: String {
        #"{"schemaVersion":\#(schemaVersion),"measurementVersion":\#(measurementVersion)}"#
    }

    private struct Sample {
        let latencyMS: Double
        let preparationMS: Double
        let gpuMS: Double
        let stagesMS: [String: Double]
    }

    private static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    private static func milliseconds(_ nanoseconds: UInt64) -> Double { Double(nanoseconds) / 1e6 }

    static func run(
        _ options: RaytraceOptions, arguments: [String], device: MTLDevice, target: MTLTexture, entry: UInt64
    ) throws {
        let setupStart = now()
        let process = ProcessInfo.processInfo
        let thermalStart = process.thermalState.rawValue
        let prewarmMS = options.benchmarkPrewarmMS ?? 250
        let warmup = 0..<(options.benchmarkWarmup ?? 30)
        let measured = warmup.upperBound..<(warmup.upperBound + (options.benchmarkFrames ?? 120))
        let profile = options.benchmarkProfile
        let prewarmStart = now()
        var prewarmFrames = 0
        var prewarmInitializationMS = 0.0
        if prewarmMS > 0 {
            try autoreleasepool {
                let warming = try RaytraceExperiment(options: options, device: device)
                let start = now()
                prewarmInitializationMS = milliseconds(start - prewarmStart)
                repeat {
                    try autoreleasepool { try waitForRaytrace(warming.draw(into: target)) }
                    prewarmFrames += 1
                } while milliseconds(now() - start) < Double(prewarmMS)
            }
        }
        let initializationStart = now()
        let experiment = try RaytraceExperiment(options: options, device: device)
        let selection = try experiment.trialSelection(for: options.mode)
        let camera = experiment.scene.cam
        let warmupStart = now()
        for frame in warmup {
            try autoreleasepool {
                let pose = experiment.prepareFrame(options, index: frame)
                try waitForRaytrace(experiment.draw(into: target, camera: pose))
            }
        }
        let warmupEnd = now()

        var samples: [Sample] = []
        samples.reserveCapacity(measured.count)
        let initialAllocation = device.currentAllocatedSize
        var peakAllocation = initialAllocation
        let trackPeak = options.cameraMotion != nil
        let observe = options.benchmarkObserve
        var lastObservedCommand: MTLCommandBuffer?
        let beforeCPUClocks = now()
        let processStart = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        let threadStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let start = now()
        for frame in measured {
            try autoreleasepool {
                let frameStart = now()
                let pose = experiment.prepareFrame(options, index: frame)
                let command = try experiment.draw(into: target, profile: profile, camera: pose)
                let submitted = now()
                try waitForRaytrace(command)
                let completed = now()
                let gpuStart = command.gpuStartTime
                let gpuEnd = command.gpuEndTime
                guard gpuStart.isFinite, gpuEnd.isFinite, gpuStart > 0, gpuEnd > gpuStart else {
                    throw offscreenFailure("Metal timestamps are unavailable or invalid at frame \(frame).")
                }
                samples.append(
                    Sample(
                        latencyMS: milliseconds(completed - frameStart),
                        preparationMS: milliseconds(submitted - frameStart),
                        gpuMS: (gpuEnd - gpuStart) * 1000,
                        stagesMS: profile ? experiment.stages(for: command).mapValues { $0 * 1000 } : [:]))
                if trackPeak { peakAllocation = max(peakAllocation, device.currentAllocatedSize) }
                if observe { lastObservedCommand = command }
            }
        }
        let end = now()
        let threadEnd = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        let processEnd = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        let afterCPUClocks = now()
        guard processStart > 0, processEnd >= processStart, threadStart > 0, threadEnd >= threadStart
        else { throw offscreenFailure("CPU clocks are unavailable or invalid.") }
        let count = Double(samples.count)
        let latency = samples.map(\.latencyMS).sorted()
        let middle = latency.count / 2
        let median = (latency[(latency.count - 1) / 2] + latency[middle]) / 2
        let measurementMS = milliseconds(end - start)
        let timings = [
            "loopMSPerFrame": measurementMS / count,
            "processCPUMSPerFrame": milliseconds(processEnd - processStart) / count,
            "threadCPUMSPerFrame": milliseconds(threadEnd - threadStart) / count,
            "gpuMSPerFrame": samples.map(\.gpuMS).reduce(0, +) / count,
            "preparationMSPerFrame": samples.map(\.preparationMS).reduce(0, +) / count,
            "medianLatencyMS": median,
            "p95LatencyMS": nearestRankP95(sortedSamples: latency)!,
            "maxLatencyMS": latency[latency.count - 1],
            "completionsPerSecond": count * 1000 / measurementMS,
        ]
        let grid = experiment.metrics
        var result: [String: Any] = [
            "schemaVersion": schemaVersion, "measurementVersion": measurementVersion,
            "status": "completed", "completedFrames": samples.count, "arguments": arguments,
            "workload": workload(options, selection: selection, camera: camera, grid: grid, scene: experiment.scene),
            "plan": [
                "firstWarmupFrame": warmup.lowerBound, "warmupFrames": warmup.count,
                "firstMeasuredFrame": measured.lowerBound, "measuredFrames": measured.count,
                "prewarmMS": prewarmMS, "profile": profile,
            ] as [String: Any],
            "timings": timings,
            "durationsMS": [
                "entryToTarget": milliseconds(setupStart - entry),
                "prewarm": milliseconds(initializationStart - prewarmStart),
                "prewarmInitialization": prewarmInitializationMS,
                "initialization": milliseconds(warmupStart - initializationStart),
                "warmup": milliseconds(warmupEnd - warmupStart), "measurement": measurementMS,
                // Upper bound on wall time in the CPU clock intervals outside the measured loop.
                "cpuClockBracketing": milliseconds((start - beforeCPUClocks) + (afterCPUClocks - end)),
            ],
            "prewarmCompletedFrames": prewarmFrames,
            "allocations": [
                "startBytes": initialAllocation, "endBytes": device.currentAllocatedSize,
                "peakGrowthBytes": trackPeak ? peakAllocation - initialAllocation as Any : NSNull(),
            ],
            "environment": [
                "device": device.name, "deviceRegistryID": String(device.registryID),
                "os": process.operatingSystemVersionString,
                "thermalStart": thermalStart, "thermalEnd": process.thermalState.rawValue,
            ] as [String: Any],
            "samples": samples.map { sample in
                ["latencyMS": sample.latencyMS, "preparationMS": sample.preparationMS, "gpuMS": sample.gpuMS]
            },
            "stageSamplesMS": profile ? samples.map(\.stagesMS) as Any : NSNull(),
        ]
        if let lastObservedCommand {
            // Read the scene state and Metal's native clock values after the measured clocks stop.
            result["lastFrameObservation"] = [
                "sceneSeconds": Double(experiment.scene.time),
                "gpuStartSeconds": lastObservedCommand.gpuStartTime,
                "gpuEndSeconds": lastObservedCommand.gpuEndTime,
            ]
        }
        let json = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        print(String(decoding: json, as: UTF8.self))
    }

    private static func workload(
        _ options: RaytraceOptions, selection: RenderSelection, camera: Camera, grid: GridMetrics,
        scene: IndependentScene
    ) -> [String: Any] {
        let settings = options.pathSettings
        return [
            "scene": options.scene.rawValue,
            "requestedBackend": selection.requested.backend.rawValue,
            "effectiveBackend": selection.effective.backend.rawValue,
            "requestedTechnique": selection.requested.technique.rawValue,
            "effectiveTechnique": selection.effective.technique.rawValue,
            "viewport": [options.width, options.height], "scale": Double(options.scale),
            "grid": [grid.cols, grid.rows], "cellPixels": [grid.cellW, grid.cellH],
            "cellScale": options.cellScale.rawValue,
            "glyphStyle": options.glyphStyle.rawValue, "outputFormat": "bgra8Unorm-sdr",
            "seed": options.sampling.seed, "initialSeconds": options.time,
            "clock": options.clock?.argument ?? "none",
            "simulationStepSeconds": options.simulationStep, "frozen": options.frozen,
            "camera": [
                "position": vector(camera.pos), "right": vector(camera.right), "up": vector(camera.up),
                "forward": vector(camera.fwd), "focal": camera.focal, "aspect": camera.aspect,
                "center": [camera.cx, camera.cy], "orthographic": camera.orthographic,
                "motion": options.cameraMotion ?? "authored", "stress": options.motionStress?.rawValue ?? "none",
                "zOffset": options.cameraZOffset,
            ] as [String: Any],
            "oceanDrive": jsonValue((scene as? OceanDriveScene).map { oceanDriveWorkload(options, street: $0) }),
            "aquarium": jsonValue((scene as? ReefScene).map { aquariumWorkload(options, parameters: $0.diagnostics) }),
            "trace": options.mode == .pathTracing
                ? [
                    "samples": settings.sampling.samples, "bounces": settings.sampling.bounces,
                    "seed": settings.sampling.seed, "temporal": settings.temporal.rawValue,
                    "freshOnly": settings.freshOnly, "progressive": settings.accumulate,
                    "denoise": settings.denoise.rawValue, "areaSampling": settings.areaSampling.rawValue,
                    "multipleImportance": settings.multipleImportance, "fireflyFilter": settings.suppressIsolated,
                    "reflectionHistory": settings.reflectionHistory,
                    "outputTransform": options.outputTransform?.rawValue ?? "authored",
                ] as [String: Any] : NSNull(),
        ]
    }

    // Record the applied configuration. The changing simulation state and renderer caches
    // are deliberately outside the workload fingerprint.
    private static func oceanDriveWorkload(
        _ options: RaytraceOptions, street: OceanDriveScene
    ) -> [String: Any] {
        let weather = street.weather.override
        return [
            "rainMode": options.rain.rawValue, "weatherSpeed": options.weatherSpeed,
            "traffic": ProcessInfo.processInfo.environment["ASCIINE_OCEAN_NO_TRAFFIC"] != "1",
            "moonPhaseOverride": jsonValue(options.moonPhase),
            "moonHourAngleOverrideRadians": jsonValue(options.moonAngleDegrees.map(OceanDriveCelestial.hourAngle)),
            "weatherOverride": jsonValue(
                weather.map {
                    [
                        "cloudCoverage": jsonValue($0.cloudCoverage), "cloudDensity": jsonValue($0.cloudDensity),
                        "haze": jsonValue($0.haze), "rainIntensity": jsonValue($0.rainIntensity),
                        "wetness": jsonValue($0.wetness), "windSpeed": jsonValue($0.windSpeed),
                    ]
                }),
            "trace": options.mode == .pathTracing
                ? oceanDriveTraceWorkload(options.oceanTraceOptions) as Any : NSNull(),
        ]
    }

    private static func oceanDriveTraceWorkload(_ options: OceanDriveTraceOptions) -> [String: Any] {
        let lampEmission: [String: Any]
        switch options.lampEmission {
        case .lambertian: lampEmission = ["kind": "lambertian"]
        case .asymmetric: lampEmission = ["kind": "asymmetric"]
        case .custom(let profile):
            lampEmission = [
                "kind": "custom", "tangent": vector(profile.tangent),
                "lobe": [profile.lobe.x, profile.lobe.y, profile.lobe.z, profile.lobe.w],
                "normalization": profile.normalization,
            ]
        }
        return [
            "emission": options.emission.rawValue, "roadGlyph": options.roadGlyph.rawValue,
            "wetnessOverride": jsonValue(options.wetness), "roughness": options.roughness,
            "cpuPalms": options.cpuPalms, "wind": options.wind, "frozen": options.frozen,
            "visibleRain": options.visibleRain, "nightSkyFill": options.nightSkyFill,
            "lampEmission": lampEmission,
            "lampDiagnostic": jsonValue(
                options.lampDiagnostic.map { diagnostic in
                    let lamp = diagnostic.lamp
                    return [
                        "mode": diagnostic.mode.rawValue, "base": vector(lamp.base), "height": lamp.height,
                        "intensity": lamp.intensity, "color": jsonValue(lamp.color.map(vector)),
                        "size": [lamp.size.x, lamp.size.y], "tilt": lamp.tilt, "yaw": lamp.yaw,
                    ]
                }),
        ]
    }

    private static func aquariumWorkload(
        _ options: RaytraceOptions, parameters: ReefRenderParameters
    ) -> [String: Any] {
        return [
            "diagnostics": [
                "directional": parameters.directional, "sky": parameters.sky, "waves": parameters.waves,
                "waterOptics": parameters.waterOptics, "background": parameters.background,
                "backgroundVariation": parameters.backgroundVariation, "glow": parameters.glow,
                "anemone": parameters.anemone, "anemoneBody": parameters.anemoneBody,
                "anemoneTip": parameters.anemoneTip,
                "sandRamp": parameters.sandRamp, "sand": parameters.sand, "sandWarmth": parameters.sandWarmth,
                "waterPalette": parameters.waterPalette, "fishChroma": parameters.fishChroma,
                "keySide": parameters.keySide, "exposure": parameters.exposure, "scattering": parameters.scattering,
            ] as [String: Any],
            "trace": options.mode == .pathTracing
                ? aquariumTraceWorkload(options.aquariumTraceOptions ?? ReefTraceOptions()) as Any
                : NSNull(),
        ]
    }

    private static func aquariumTraceWorkload(_ options: ReefTraceOptions) -> [String: Any] {
        [
            "showsTransportBackdrop": options.showsTransportBackdrop,
            "absorption": jsonValue(options.absorption.map(vector)),
            "exposureOverride": jsonValue(options.exposure), "scatteringOverride": jsonValue(options.scattering),
            "keySideOverride": jsonValue(options.keySide), "fill": options.fill,
            "pigments": jsonValue(
                options.pigments.map {
                    [
                        "anemone": $0.anemone, "anemoneBody": $0.anemoneBody, "anemoneTip": $0.anemoneTip,
                        "sandScale": $0.sandScale, "sandWarmth": $0.sandWarmth, "fishChroma": $0.fishChroma,
                        "coral": $0.coral, "clam": $0.clam,
                    ]
                }),
        ]
    }

    private static func vector(_ value: SIMD3<Float>) -> [Float] { [value.x, value.y, value.z] }

    private static func jsonValue<Value>(_ value: Value?) -> Any { value.map { $0 as Any } ?? NSNull() }
}
