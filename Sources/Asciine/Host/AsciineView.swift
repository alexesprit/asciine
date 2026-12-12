import AppKit
import CoreVideo
import IOSurface
import Metal
import ScreenSaver
import os

private let log = Logger(subsystem: "io.github.alexesprit.asciine", category: "saver")

/// Explicit lifecycle contract separating the macOS system screensaver from standalone hosts.
/// Strictly orthogonal to `SettingsEnvironment`.
package enum HostLifecycle: String, Equatable {
    case systemScreenSaver
    case standalone
}

@objc(AsciineView)
public final class AsciineView: ScreenSaverView {
    private static let registeredViews = NSHashTable<AsciineView>.weakObjects()
    private static var processPerformance = ProcessPerformance()
    private static var activeHostLifecycle: HostLifecycle = .systemScreenSaver
    private static var contextLocked = false
    package static var hostLifecycle: HostLifecycle { activeHostLifecycle }
    private static let displayNumberKey = NSDeviceDescriptionKey("NSScreenNumber")
    private static let isLegacyHost = ProcessInfo.processInfo.processName == "legacyScreenSaver"
    private let profileID = AsciineView.processPerformance.nextViewID()
    // The frame is drawn with Metal into an IOSurface and handed to a plain
    // layer. A CAMetalLayer would be simpler, but it stays blank on some
    // displays: macOS 26 can give the saver a window that belongs to no
    // screen (seen with a DisplayLink monitor above the main one), and
    // nothing a Metal layer presents in such a window ever shows, while
    // ordinary layer contents do.
    private var canvas: NSView?
    private let hudOverlay = HUDOverlay()
    private var device: MTLDevice?
    private var surfaces: [IOSurface] = []
    private var targets: [MTLTexture] = []
    private var front = 0
    private(set) var renderer: SceneRenderer?
    private var scene: RenderScene?
    private var sceneInitializationFailure: String?
    private(set) var session: LiveWorld?
    private var projectedLayout: DisplayLayout?
    private var projectedDisplay: DisplayRegion?
    private var virtualLayout: DisplayLayout?
    private var virtualID: String?
    private var spanning = false
    private var nativeActivation = false
    private var activeSettings = SettingsValues()

    /// Configures the process-scoped host lifecycle before any view initializes.
    @objc public static func configureHostLifecycle(_ mode: String) -> Bool {
        guard let lifecycle = HostLifecycle(rawValue: mode) else { return false }
        return configureHostLifecycle(lifecycle)
    }

    @discardableResult
    package static func configureHostLifecycle(_ lifecycle: HostLifecycle) -> Bool {
        if contextLocked {
            return lifecycle == activeHostLifecycle
        }
        activeHostLifecycle = lifecycle
        return true
    }

    /// Configures the process-scoped settings environment before any view initializes.
    @objc public static func configureSettingsContext(_ mode: String, path: String?) -> Bool {
        guard let environment = SettingsEnvironment(mode: mode, path: path) else { return false }
        if contextLocked {
            return environment == Settings.environment
        }
        return (try? Settings.configure(environment)) != nil
    }

    /// Returns reusable production settings controls bound to this view for the standalone development host.
    @objc public func makeDevelopmentSettingsView() -> NSView {
        let controls = SettingsControlsView(
            titleText: "Scene & Rendering",
            insets: NSEdgeInsets(top: 12, left: 16, bottom: 12, right: 16))
        controls.deviceProvider = { [weak self] in self?.renderer?.device }
        controls.onChange = { [weak self] in self?.reloadOptions() }
        controls.load()
        return controls
    }

    /// Restarts the active simulation from a fresh seed without restarting the host application.
    @objc public func restartSimulation() {
        lastFrame = 0
        performance = PerformanceSample()
        reloadOptions()
    }

    /// The standalone host loads this bundle dynamically.
    @objc public func configureVirtualLayout(_ path: String, displayID: String) {
        virtualLayout = try? DisplayLayout(file: URL(fileURLWithPath: path))
        virtualID = displayID
    }

    private var sceneChoice = SceneChoice.aquarium

    private var allowsStandaloneInteraction: Bool {
        Self.activeHostLifecycle == .standalone && !isPreview && !isOptionsPreview && virtualLayout == nil
            && session == nil
    }

    @objc public func applyDevelopmentMaterials(_ payload: NSDictionary?) {
        guard allowsStandaloneInteraction, sceneChoice == .spheres, let fields = payload as? [String: Any] else {
            return
        }
        sceneDiagnostics.spheresMaterials.update(fields)
    }

    @objc public func developmentMaterialDiagnostics() -> NSDictionary {
        guard allowsStandaloneInteraction, sceneChoice == .spheres else {
            return ["summary": "Material editing is available in standalone Spheres."]
        }
        let materials = sceneDiagnostics.spheresMaterials
        let tracer = renderer?.pathTracer
        let active = renderer?.technique == .pathTracing
        let completed = active && tracer != nil && tracer === diagnosticFrameTracer ? renderedMaterialRevision : nil
        let summary: String
        if !active {
            summary =
                renderer?.selection.fallbackReason.map { "Inactive. " + $0.message }
                ?? "Inactive. Select Metal Path Trace in Playback."
        } else if let failure = renderer?.traceSetupFailure {
            summary = failure
        } else if let rejected = tracer?.materialRejection, rejected.revision == materials.revision {
            summary = "Edit rejected. " + rejected.message
        } else if completed != materials.revision {
            summary = completed == nil ? "Awaiting a completed path-traced frame." : "Material edits pending."
        } else {
            summary = "Materials applied to the displayed frame."
        }
        var fields: [String: Any] = [
            "surfaces": materials.controls(), "active": active, "summary": summary,
            "requestedRevision": materials.revision,
        ]
        fields["renderedRevision"] = completed
        return fields as NSDictionary
    }

    @objc public func applyDevelopmentLighting(_ payload: NSDictionary?) {
        guard allowsStandaloneInteraction, sceneChoice == .spheres, let fields = payload as? [String: Any] else {
            return
        }
        do {
            try sceneDiagnostics.spheresLighting.apply(fields)
        } catch {
            log.error("Spheres lighting edit rejected: \(error.localizedDescription, privacy: .public)")
        }
    }

    @objc public func developmentLightingDiagnostics() -> NSDictionary {
        guard allowsStandaloneInteraction, sceneChoice == .spheres else { return [:] }
        let edits = sceneDiagnostics.spheresLighting
        let tracer = renderer?.pathTracer
        let active = renderer?.technique == .pathTracing
        let completed = active && tracer != nil && tracer === diagnosticFrameTracer ? renderedLightingRevision : nil
        let summary: String
        if !active {
            summary =
                renderer?.selection.fallbackReason.map { "Inactive. " + $0.message }
                ?? "Inactive. Select Metal Path Trace in Playback."
        } else if let failure = renderer?.traceSetupFailure {
            summary = failure
        } else if let completed {
            summary =
                completed == edits.revision ? "Lighting applied to the displayed frame." : "Lighting edits pending."
        } else {
            summary = "Awaiting a completed path-traced frame."
        }
        var fields: [String: Any] = [
            "sources": edits.controls, "active": active, "summary": summary, "requestedRevision": edits.revision,
        ]
        fields["renderedRevision"] = completed
        return fields as NSDictionary
    }

    @objc public func applyDevelopmentCamera(_ payload: NSDictionary?) {
        guard allowsStandaloneInteraction else { return }
        sceneDiagnostics.updateCamera(payload, scene: scene)
    }

    @objc public func developmentCameraDiagnostics() -> NSDictionary {
        let available = allowsStandaloneInteraction && scene is DevelopmentCameraScene
        return [
            "available": available, "active": available && sceneDiagnostics.flyCamera.pose != nil,
            "scene": sceneChoice.rawValue,
        ]
    }

    @objc public func developmentCameraInstruction() -> NSString? {
        guard allowsStandaloneInteraction, scene is DevelopmentCameraScene,
            let pose = sceneDiagnostics.flyCamera.pose
        else { return nil }
        return pose.instruction(scene: sceneChoice) as NSString
    }
    private var renderConfiguration = RenderConfiguration(backend: .cpu)
    /// Session HDR/EDR experiment state (development-only; not a saved preference).
    private var requestedHDR = false
    private var hdrGain: Float = 1
    private var lastFrame: CFTimeInterval = 0
    private var stopped = false
    private var showHUD = true
    private var showPerformance = false {
        didSet { Self.processPerformance.setEnabled(showPerformance, for: profileID) }
    }
    private var performance = PerformanceSample()
    #if ASCIINE_ENERGY_BENCHMARK
    private static let energyLog = Logger(subsystem: Settings.module, category: "EnergyBenchmark")
    private var energy = EnergySample()
    private var benchmarkReefs: [BenchmarkReef]?
    private var benchmarkReef: BenchmarkReef?
    #endif
    private var cellScale = CellScale.normal
    private var glyphStyleOverride: GlyphStyle?
    private var glyphFallback: String?
    private var sceneDiagnostics = DevelopmentSceneDiagnostics()
    private weak var diagnosticFrameTracer: PathTracer?
    private var renderedMaterialRevision: UInt64?
    private var renderedLightingRevision: UInt64?
    private var developmentPlayback = DevelopmentPlaybackOverrides()
    private var developmentPlaybackError: String?
    private var inspectionRequest = InspectionRequest()
    private var completedInspection: InspectionFrame?
    // Readiness describes the last attempt for a configuration. The completed
    // inspection describes the surface that remains visible across failed attempts.
    private var inspectionAttempt: (configuration: InspectionConfiguration, failure: String?)?

    private struct InspectionConfiguration: Equatable {
        let selection: RenderSelection?
        let pathTracing: PathTracingSettings?
        let tracer: ObjectIdentifier?
        let size: CGSize
        let cellWidth: Int
        let hdrRequested: Bool
        let desiredHDR: Bool
        let effectiveHDR: Bool
    }

    private var inspectionConfiguration: InspectionConfiguration {
        let size = canvas.map { renderTargetSize(for: $0) } ?? .zero
        let scale = canvas.map { backingScale(for: $0) } ?? 1
        return inspectionConfiguration(
            size: size, cellWidth: GridMetrics.cellWidth(pixels: size, scale: scale, cellScale: cellScale),
            desiredHDR: requestedPresentation.enabled)
    }

    private func inspectionConfiguration(size: CGSize, cellWidth: Int, desiredHDR: Bool) -> InspectionConfiguration {
        InspectionConfiguration(
            selection: renderer?.selection,
            pathTracing: renderer?.technique == .pathTracing ? renderer?.pathTracingSelection.effective : nil,
            tracer: renderer?.pathTracer.map(ObjectIdentifier.init), size: size, cellWidth: cellWidth,
            hdrRequested: requestedHDR,
            desiredHDR: desiredHDR, effectiveHDR: renderer?.presentationHDR.enabled ?? false)
    }

    private var allowsRenderInspector: Bool {
        Self.activeHostLifecycle == .standalone && !isPreview && !isOptionsPreview && virtualID == nil && session == nil
    }

    @objc public func applyRenderInspection(_ payload: NSDictionary?) {
        guard allowsRenderInspector, let payload else { return }
        if let id = payload["view"] as? String, let view = InspectionView(rawValue: id) {
            inspectionRequest.view = view
        }
        if let ev = payload["exposureEV"] as? NSNumber, ev.floatValue.isFinite {
            inspectionRequest.exposureEV = min(8, max(-8, ev.floatValue))
        }
        if let depth = payload["depthLimit"] as? NSNumber, depth.floatValue.isFinite {
            inspectionRequest.depthLimit = min(1000, max(1, depth.floatValue))
        }
    }

    @objc public func renderInspectionDiagnostics() -> NSDictionary? {
        guard allowsRenderInspector else { return nil }
        let frame = completedInspection
        let attempt = inspectionAttempt.flatMap { $0.configuration == inspectionConfiguration ? $0 : nil }
        let sources = attempt != nil && attempt?.failure == nil ? frame?.sources : nil
        let views: [[String: String]] = InspectionView.allCases.map { view in
            var item = ["id": view.rawValue, "title": view.title]
            item["reason"] = sources?.unavailableReason(for: view)
            return item
        }
        let current = sources != nil && frame?.request == inspectionRequest
        return [
            "views": views, "requested": inspectionRequest.view.rawValue,
            "effectiveTitle": frame?.effective.title ?? "",
            "showsExposure": inspectionRequest.view.showsExposure,
            "showsDepth": inspectionRequest.view == .forwardDepth,
            "exposureEV": inspectionRequest.exposureEV, "depthLimit": inspectionRequest.depthLimit,
            "capabilitiesReady": sources != nil,
            "pending": attempt?.failure == nil && !current,
            "failure": attempt?.failure ?? (current ? frame?.failure ?? "" : ""),
            "explanation": frame?.explanation ?? "",
        ]
    }

    private struct DevelopmentPlaybackOverrides {
        var paused = false
        var speed: Float = 1
        var renderConfiguration: RenderConfiguration?
        var pathTracingSettings = PathTracingSettings.saverPreset
    }

    private var effectiveRenderConfiguration: RenderConfiguration {
        developmentPlayback.renderConfiguration ?? renderConfiguration
    }

    /// Session controls for the independent view in the standalone development window.
    @objc public func applyDevelopmentPlayback(_ payload: NSDictionary?) {
        guard Self.activeHostLifecycle == .standalone, !isPreview, virtualLayout == nil else { return }
        let fields = payload as? [String: Any] ?? [:]
        var playback = DevelopmentPlaybackOverrides()
        if let raw = fields["pathTracingSamples"] {
            guard let number = raw as? NSNumber, let samples = UInt32(exactly: number.doubleValue),
                PathTracingSettings.diagnosticSamples.contains(samples)
            else {
                developmentPlaybackError = "Samples per cell must be 1, 2, 4, 8, or 16."
                return
            }
            playback.pathTracingSettings.sampling.samples = samples
        }
        developmentPlaybackError = nil
        playback.paused = (fields["paused"] as? NSNumber)?.boolValue ?? false
        if let speed = (fields["simulationSpeed"] as? NSNumber)?.floatValue, speed.isFinite, speed > 0 {
            playback.speed = clampf(speed, 0.05, 16)
        }
        switch fields["renderTechnique"] as? String {
        case "raster":
            playback.renderConfiguration = RenderConfiguration(technique: .rasterization, backend: .gpu)
        case "path-tracing":
            playback.renderConfiguration = RenderConfiguration(technique: .pathTracing, backend: .gpu)
        default:
            break
        }
        if playback.paused != developmentPlayback.paused && lastFrame != 0 {
            lastFrame = CACurrentMediaTime()
        }
        developmentPlayback = playback
        applyDevelopmentPathTracingSettings()
        renderer?.selectConfiguration(effectiveRenderConfiguration, sceneSupportsPathTracing: scene?.pathTracing != nil)
    }

    private func applyDevelopmentPathTracingSettings() {
        renderer?.selectPathTracingSettings(developmentPlayback.pathTracingSettings)
    }

    /// Session control for the HDR/EDR experiment (standalone development host only).
    @objc public func applyHDRDiagnostics(_ payload: NSDictionary?) {
        guard Self.activeHostLifecycle == .standalone, !isPreview, virtualLayout == nil else { return }
        let fields = payload as? [String: Any] ?? [:]
        if let raw = fields["enabled"] as? NSNumber { requestedHDR = raw.boolValue }
        if let raw = fields["gain"] as? NSNumber {
            let gain = raw.floatValue
            if gain.isFinite, gain >= 0 { hdrGain = gain }
        }
    }

    @objc public func hdrDiagnostics() -> NSDictionary {
        let screen = EDRScreenInfo.query(window?.screen)
        let enabled = renderer?.presentationHDR.enabled ?? false
        let requested = requestedHDR
        let requestedMode = requested ? "HDR" : "SDR"
        let effectiveMode = enabled ? "HDR" : "SDR"
        let mode =
            requested == enabled
            ? effectiveMode
            : "\(requestedMode)→\(effectiveMode)"
                + (requested && !screen.supportsEDR ? " (no headroom)" : " (surface transition pending)")
        let summary = String(
            format: "Mode %@  gain %.2f  headroom current %.2f / potential %.2f",
            mode, hdrGain, screen.current, screen.potential)
        return [
            "enabled": NSNumber(value: requested),
            "gain": NSNumber(value: hdrGain),
            "effectiveEnabled": NSNumber(value: enabled),
            "headroom": NSNumber(value: screen.potential),
            "currentHeadroom": NSNumber(value: screen.current),
            "summary": summary,
        ]
    }

    @objc public func developmentPathTracingDiagnostics() -> NSDictionary {
        let selection = renderer?.pathTracingSelection ?? developmentPlayback.pathTracingSettings.resolvingTemporal()
        var summary = selection.summary
        if let error = developmentPlaybackError {
            summary = error + "\n" + summary
        } else if let renderer {
            if renderer.technique != .pathTracing {
                summary += "\nInactive: rasterization"
            } else if let failure = renderer.traceSetupFailure {
                summary += "\nSetup failed: " + failure
            } else if renderer.pathTracer == nil {
                summary += "\nAwaiting first frame"
            }
        } else {
            summary += "\nRenderer has not started"
        }
        return [
            "choices": PathTracingSettings.diagnosticSamples.map(NSNumber.init(value:)),
            "defaultSamples": NSNumber(value: PathTracingSettings.saverPreset.sampling.samples),
            "requestedSamples": NSNumber(value: selection.requested.sampling.samples),
            "effectiveSamples": NSNumber(value: selection.effective.sampling.samples),
            "requestedTemporal": selection.requested.temporal.rawValue,
            "effectiveTemporal": selection.effective.temporal.rawValue,
            "reason": selection.reason ?? "", "summary": summary,
        ]
    }

    @objc public func applyTimeOfDayDiagnostics(_ payload: NSDictionary?) {
        guard Self.activeHostLifecycle == .standalone, !isOptionsPreview, virtualLayout == nil else { return }
        sceneDiagnostics.updateClock(payload, scene: scene, savedClock: activeSettings.timeOfDay, choice: sceneChoice)
    }

    @objc public func oceanDiagnosticDefaults() -> NSDictionary { OceanDriveDiagnosticOverrides.defaults }

    @objc public func applyOceanDiagnostics(_ payload: NSDictionary?) {
        sceneDiagnostics.updateOcean(payload, scene: scene, options: activeSettings.sceneOptions(), choice: sceneChoice)
    }

    @objc public func timeOfDayDiagnosticSummary() -> NSString? {
        guard let clock = (scene as? DevelopmentClockScene)?.civilClock else { return nil }
        let pauseTag = developmentPlayback.paused ? " [PAUSED]" : ""
        let freezeTag = clock.frozen ? " [CLOCK FROZEN]" : ""
        let tech =
            renderer?.technique == .pathTracing
            ? RenderTechnique.pathTracing.title : (renderer?.backend == .gpu ? "Metal" : "CPU")
        return "clock=\(clock.diagnosticText) (\(tech))\(pauseTag)\(freezeTag)" as NSString
    }

    @objc public func aquariumDiagnosticDefaults() -> NSDictionary { ReefDiagnosticPayload.defaults }

    @objc public func applyAquariumDiagnostics(_ payload: NSDictionary?) {
        guard Self.activeHostLifecycle == .standalone, !isOptionsPreview, !isPreview, virtualLayout == nil else {
            return
        }
        sceneDiagnostics.updateAquarium(
            payload, scene: scene,
            invalidateTrace: {
                renderer?.discardPathTracing()
                if renderer?.technique == .pathTracing {
                    // A failed attempt may have already discarded its tracer.
                    inspectionAttempt = nil
                }
            })
    }

    @objc public func aquariumDiagnosticSummary() -> NSString? {
        sceneDiagnostics.aquariumSummary(for: scene, renderedTechnique: renderedTechnique) as NSString?
    }

    @objc public func oceanDiagnosticSummary() -> NSString? {
        sceneDiagnostics.oceanSummary(for: scene) as NSString?
    }

    @objc public func cyclePreviewGlyphStyle() {
        let styles = GlyphStyle.allCases
        let index = styles.firstIndex(of: glyphStyleOverride ?? activeSettings.glyphStyle) ?? 0
        glyphStyleOverride = styles[(index + 1) % styles.count]
        log.info("preview glyph style: \(self.glyphStyleOverride?.rawValue ?? "classic", privacy: .public)")
    }
    private var frameLimit = FrameLimit.fps30
    private var unlimitedFramePending = false
    private var sheet: SettingsSheet?
    private var isOptionsPreview = false
    private static let live = NSHashTable<AsciineView>.weakObjects()
    private var startedAt: CFTimeInterval = 0
    private var dismissedAt: CFTimeInterval?
    private var lastWatch: CFTimeInterval = 0
    private var dormant = false
    /// Successful layer updates (the test host reads this).
    @objc public private(set) dynamic var framesDrawn = 0
    @objc var renderedBackend: String? { renderer?.backend.rawValue }
    @objc private(set) var renderedTechnique: String?
    @objc var renderFallbackReason: String? { renderer?.selection.fallbackReason?.rawValue }
    @objc var renderSetupFailure: String? { sceneInitializationFailure ?? renderer?.traceSetupFailure }

    // Views and render callbacks are confined to the AppKit main thread.
    private struct ProcessPerformance {
        private var viewID = 0
        private var observers: Set<Int> = []
        private var windowStart: CFTimeInterval?
        private var callbacks = 0
        private var layerUpdates = 0
        private var renderingViews: Set<Int> = []
        private(set) var totalCPU: CFTimeInterval = 0
        private(set) var lines: [String] = []
        var isEnabled: Bool { !observers.isEmpty }

        mutating func nextViewID() -> Int {
            viewID += 1
            return viewID
        }

        mutating func setEnabled(_ enabled: Bool, for id: Int) {
            if enabled {
                observers.insert(id)
            } else if observers.remove(id) != nil, observers.isEmpty {
                self = ProcessPerformance(viewID: viewID)
            }
        }

        mutating func advanceWindow(at entry: CFTimeInterval) {
            guard let start = windowStart else {
                windowStart = entry
                return
            }
            let elapsed = entry - start
            guard elapsed >= 1 else { return }
            let views = AsciineView.registeredViews.allObjects
            let active = views.filter { $0.isAnimating && !$0.stopped }.count
            // Count live views that submitted a layer update in the completed window.
            let rendering = views.filter { !$0.stopped && renderingViews.contains($0.profileID) }
            let displays = Set(rendering.compactMap(\.displayID).filter { CGDisplayIsOnline($0) != 0 })
            lines = [
                "Process views: \(views.count) registered, \(active) active, \(rendering.count) rendering",
                String(
                    format: "Process: %.1f callbacks/s  %.1f updates/s  displays %d",
                    Double(callbacks) / elapsed, Double(layerUpdates) / elapsed, displays.count),
            ]
            windowStart = entry
            callbacks = 0
            layerUpdates = 0
            renderingViews.removeAll(keepingCapacity: true)
        }

        mutating func record(id: Int, cpu: CFTimeInterval, updatedLayer: Bool) {
            callbacks += 1
            totalCPU += cpu
            guard updatedLayer else { return }
            layerUpdates += 1
            renderingViews.insert(id)
        }
    }

    struct FrameTiming {
        let entry: CFTimeInterval
        let entryCPU: CFTimeInterval
        var exit: CFTimeInterval = 0
        var exitCPU: CFTimeInterval = 0
        var processCPUAtExit: CFTimeInterval = 0
        var updatedLayer = false
        var scene: FrameTimings?
        var cpuProfile: CPUFrameProfile?
        var backend: RenderBackend = .cpu
        var technique: RenderTechnique = .rasterization
        var temporalActive = false
        var wait: CFTimeInterval = 0
        var waitCPU: CFTimeInterval = 0
        var gpu: CFTimeInterval?
        var gpuStages: [GPUStageTimings.Stage: Double] = [:]
    }

    #if ASCIINE_ENERGY_BENCHMARK
    private struct EnergySample {
        private var start: CFTimeInterval?
        private var previous: FrameTiming?
        private var callbacks = 0
        private var updates = 0
        private var gpuCount = 0
        private var callback = 0.0
        private var maxCallback = 0.0
        private var maxInterval = 0.0
        private var cpu = 0.0
        private var wait = 0.0
        private var gpu = 0.0
        private var geometry = 0.0
        private var resolve = 0.0
        private var glow = 0.0
        private var packing = 0.0
        private var technique: RenderTechnique?
        private var mixedTechniques = false

        mutating func record(_ frame: FrameTiming) -> (values: String, technique: String)? {
            defer { previous = frame }
            guard let last = previous else {
                start = frame.entry
                return nil
            }
            callbacks += 1
            if last.updatedLayer {
                updates += 1
                if let technique, technique != last.technique { mixedTechniques = true }
                technique = last.technique
            }
            let wall = last.exit - last.entry
            callback += wall
            maxCallback = max(maxCallback, wall)
            maxInterval = max(maxInterval, frame.entry - last.entry)
            cpu += last.exitCPU - last.entryCPU
            wait += last.wait
            if let duration = last.gpu {
                gpu += duration
                gpuCount += 1
            }
            if let scene = last.scene {
                geometry += scene.geometry
                resolve += scene.resolve
                glow += scene.glow
                packing += scene.packing
            }
            let elapsed = frame.entry - (start ?? last.entry)
            guard elapsed >= 1 else { return nil }
            let times = [elapsed, callback, maxCallback, maxInterval, cpu, wait, gpu, geometry, resolve, glow, packing]
            let values = times.enumerated().map { index, value in
                String(format: "%.6f", index == 0 ? value : value * 1000)
            }
            let result =
                ([values[0], String(callbacks), String(updates)] + values[1...6]
                + [String(gpuCount)] + values[7...]).joined(separator: " ")
            let techniqueLabel = mixedTechniques ? "mixed" : technique?.rawValue ?? "unavailable"
            self = EnergySample()
            start = frame.entry
            return (result, techniqueLabel)
        }
    }

    private func recordEnergy(_ frame: FrameTiming) {
        guard let sample = energy.record(frame) else { return }
        let size = renderer?.targetSize ?? .zero
        let stamp = Date().timeIntervalSince1970 - (CACurrentMediaTime() - frame.entry)
        // Keep the legacy telemetry fields for silence, minimum swim height, and the Blue workload.
        let fields =
            "\(ProcessInfo.processInfo.processIdentifier) \(profileID) \(displayID ?? 0) \(Int(size.width)) \(Int(size.height)) \(renderer?.cols ?? 0) \(renderer?.rows ?? 0) \(cellScale == .denser ? 1 : 0) \(frameLimit.rawValue) \(showHUD ? 1 : 0) 0 \(showPerformance ? 1 : 0) 0 \(isThumbnail ? 1 : 0)"
        let reef =
            "\(benchmarkReef?.displayID ?? 0) \(benchmarkReef == nil ? 0 : 1) \(benchmarkReef?.seed ?? 0)"
        let row =
            "\(stamp) \(fields) \(sample.values) \(reef) \(renderer?.backend.telemetryID ?? 0) \(cellScale.rawValue) \(sample.technique)"
        Self.energyLog.notice("ASCIINE_ENERGY \(row, privacy: .public)")
    }

    private func loadBenchmarkReefs() {
        benchmarkReef = nil
        benchmarkReefs = nil
        let settings = Settings.readRaw()
        guard let bindings = settings["benchmarkReefs"] as? [[String: Any]] else { return }
        benchmarkReefs = bindings.compactMap(BenchmarkReef.init)
    }
    #endif

    struct PerformanceSample {
        var previous: FrameTiming?
        var lines: [String] = []
        private var elapsed: CFTimeInterval = 0
        private var callbacks = 0
        private var layerUpdates = 0
        private var gpuSamples = 0
        private var callbackTotal: CFTimeInterval = 0
        private var gapTotal: CFTimeInterval = 0
        private var gapCPU: CFTimeInterval = 0
        private var otherViewsCPU: CFTimeInterval = 0
        private var callbackCPU: CFTimeInterval = 0
        private var wait: CFTimeInterval = 0
        private var gpu: CFTimeInterval = 0
        private var gpuStages: [GPUStageTimings.Stage: (sum: Double, count: Int)] = [:]
        private var cpuStages = [CFTimeInterval](repeating: 0, count: 5)

        mutating func record(
            nextEntry: CFTimeInterval, nextEntryCPU: CFTimeInterval,
            processCPU: CFTimeInterval, viewLines: @autoclosure () -> [String]
        ) {
            guard let frame = previous else { return }
            // Close the previous frame's interval with this callback's entry.
            let callback = frame.exit - frame.entry
            elapsed += nextEntry - frame.entry
            assert(frame.entry <= frame.exit && frame.exit <= nextEntry)
            callbacks += 1
            if frame.updatedLayer { layerUpdates += 1 }
            callbackTotal += callback
            gapTotal += nextEntry - frame.exit
            gapCPU += nextEntryCPU - frame.exitCPU
            otherViewsCPU += processCPU - frame.processCPUAtExit
            callbackCPU += frame.exitCPU - frame.entryCPU - frame.waitCPU
            wait += frame.wait
            if let duration = frame.gpu {
                gpuSamples += 1
                gpu += duration
            }
            for (stage, time) in frame.gpuStages {
                gpuStages[stage, default: (0, 0)].sum += time
                gpuStages[stage, default: (0, 0)].count += 1
            }
            if let cpu = frame.cpuProfile {
                let durations = [cpu.geometry, cpu.preparation, cpu.softwareRaster, cpu.resolve, cpu.glow]
                for index in cpuStages.indices { cpuStages[index] += durations[index] }
            }
            guard elapsed >= 1 else { return }

            let count = Double(callbacks)
            func ms(_ seconds: CFTimeInterval) -> Double { 1000 * seconds / count }
            let outsideWait = callbackTotal - wait
            assert(abs(elapsed - callbackTotal - gapTotal) < 0.000_001)
            let gpuLine =
                gpuSamples > 0
                ? String(format: "GPU command buffer %.2f ms   n=%d", 1000 * gpu / Double(gpuSamples), gpuSamples)
                : "GPU command buffer timestamps unavailable"
            var report =
                viewLines() + [
                    String(format: "%.1f callback FPS   %.2f ms/frame   n=%d", count / elapsed, ms(elapsed), callbacks),
                    String(format: "%.1f layer updates/s   n=%d", Double(layerUpdates) / elapsed, layerUpdates),
                    String(format: "Callback %.2f ms   Gap %.2f ms", ms(callbackTotal), ms(gapTotal)),
                    String(format: "Thread CPU outside wait %.2f ms   Gap CPU %.2f ms", ms(callbackCPU), ms(gapCPU)),
                    String(format: "Other views CPU during gap %.2f ms", ms(otherViewsCPU)),
                    String(format: "Wall outside wait %.2f ms   Metal wait wall %.2f ms", ms(outsideWait), ms(wait)),
                    gpuLine,
                ]
            let expectedStages: [GPUStageTimings.Stage]
            if frame.technique == .pathTracing {
                expectedStages =
                    [.geometry, .trace] + (frame.temporalActive ? [.temporal] : [])
                    + [.resolve, .postProcessing, .composite]
            } else {
                expectedStages =
                    frame.backend == .gpu
                    ? [.geometry, .lighting, .raster, .resolve, .postProcessing, .composite] : [.composite]
            }
            for stage in expectedStages {
                if let sample = gpuStages[stage] {
                    report.append(
                        String(
                            format: "GPU %@ %.3f ms   n=%d/%d", stage.title,
                            sample.sum * 1000 / Double(sample.count), sample.count, callbacks))
                } else {
                    report.append("GPU \(stage.title) unavailable   n=0/\(callbacks)")
                }
            }
            let cpuLabels =
                frame.technique == .pathTracing
                ? []
                : frame.backend == .gpu
                    ? ["CPU scene preparation"]
                    : [
                        "CPU geometry generation", "CPU geometry prep + uploads",
                        "CPU software rasterization", "CPU ASCII resolve", "CPU glow blur",
                    ]
            let reportedCPUStages = frame.backend == .gpu ? Array(cpuStages.dropFirst()) : cpuStages
            for (label, total) in zip(cpuLabels, reportedCPUStages) {
                report.append(String(format: "%@ %.3f ms", label, ms(total)))
            }
            self = PerformanceSample()
            lines = report
        }
    }

    public override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        setUp()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    init?(optionsPreviewFrame frame: NSRect) {
        isOptionsPreview = true
        super.init(frame: frame, isPreview: true)
        setUp()
    }

    deinit {
        Self.processPerformance.setEnabled(false, for: profileID)
        DistributedNotificationCenter.default().removeObserver(self)
        sheet?.closePanel()
    }

    private func setUp() {
        Self.contextLocked = true
        Self.registeredViews.add(self)
        animationTimeInterval = frameLimit.timerInterval
        wantsLayer = true
        AsciineView.live.add(self)
        log.info(
            "view \(Int(self.bounds.width))x\(Int(self.bounds.height)) in \(ProcessInfo.processInfo.processName, privacy: .public)[\(getpid())]"
        )

        guard let device = MTLCreateSystemDefaultDevice() else { return }
        let cv = NSView(frame: bounds)
        cv.autoresizingMask = [.width, .height]
        cv.wantsLayer = true
        cv.layer?.contentsGravity = .resize
        cv.layer?.backgroundColor = NSColor.black.cgColor
        cv.layer?.isOpaque = true
        cv.layer?.addSublayer(hudOverlay.layer)
        addSubview(cv)
        canvas = cv
        self.device = device
        renderer = SceneRenderer(device: device, pixelFormat: .bgra8Unorm)
        applyDevelopmentPathTracingSettings()
        renderer?.hud.showStatus = false

        switch Self.activeHostLifecycle {
        case .systemScreenSaver:
            // Since macOS 14 the host process is kept around after the saver is
            // dismissed and stopAnimation is not always called, so listen for
            // the system-wide notice as well.
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(saverWillStop),
                name: Notification.Name("com.apple.screensaver.willstop"), object: nil)
        case .standalone:
            break
        }
    }

    /// The little picture in System Settings, as opposed to the real thing.
    /// Judged by size: `isPreview` is not reliable on recent systems.
    private var isThumbnail: Bool {
        bounds.width < 520 || bounds.height < 340
    }

    public override func startAnimation() {
        activeSettings = Settings.values
        let values = activeSettings
        stopped = false
        sceneInitializationFailure = nil
        inspectionAttempt = nil
        frameLimit = values.frameLimit
        animationTimeInterval = frameLimit.timerInterval
        lastFrame = 0
        startedAt = CACurrentMediaTime()
        dismissedAt = nil
        dormant = false
        log.info("start \(Int(self.bounds.width))x\(Int(self.bounds.height))")
        showHUD = values.hud
        showPerformance = values.showPerformance
        performance = PerformanceSample()
        #if ASCIINE_ENERGY_BENCHMARK
        energy = EnergySample()
        loadBenchmarkReefs()
        #endif
        cellScale = values.cellScale
        switch Self.activeHostLifecycle {
        case .systemScreenSaver:
            nativeActivation = !isOptionsPreview && isRealScreenSaver
        case .standalone:
            nativeActivation = false
        }
        applySceneSettings(values)
        super.startAnimation()
    }

    private func applySceneSettings(_ values: SettingsValues) {
        let choice =
            virtualLayout.flatMap { _ in SceneChoice.allCases.first(where: \.supportsSpanning) } ?? values.scene
        spanning = virtualLayout != nil || values.spanning
        sceneDiagnostics.selectScene(choice)
        if sceneChoice != choice {
            sceneChoice = choice
            discardScene()
        }
        sceneDiagnostics.configure(scene, options: values.sceneOptions(), choice: sceneChoice)
        renderConfiguration = values.renderConfiguration
        renderer?.selectConfiguration(effectiveRenderConfiguration, sceneSupportsPathTracing: scene?.pathTracing != nil)
    }

    private func discardScene() {
        renderer?.discardScene()
        scene = nil
        sceneInitializationFailure = nil
        inspectionAttempt = nil
        session = nil
        projectedLayout = nil
        projectedDisplay = nil
    }

    public override func stopAnimation() {
        sceneDiagnostics.releaseCameraInput()
        stopped = true
        super.stopAnimation()
        log.info("stop \(Int(self.bounds.width))x\(Int(self.bounds.height))")
        if isOptionsPreview { showPerformance = false }
        sheet?.closePanel()
        hudOverlay.layer.isHidden = true
        if !isThumbnail || session != nil {
            discardScene()
        } else {
            renderer?.discardPathTracing()
        }
    }

    /// System Settings loads the saver into the same kind of host process
    /// as the real screen saver does: a small preview and, out of sight, a
    /// full-size one that can outlive the Settings window. Nothing about the
    /// view or its window tells that one from the real thing. What does is
    /// who is in front: the login window, which shows the real saver (since
    /// macOS 26 without ScreenSaverEngine running at all), or
    /// ScreenSaverEngine. During a preview it is System Settings, and for a
    /// left-over instance whatever the user is working in.
    /// Any other host (the test host, for one) is taken at its word.
    private var isRealScreenSaver: Bool {
        guard ProcessInfo.processInfo.processName == "legacyScreenSaver" else { return true }
        if AsciineView.isRunning("com.apple.ScreenSaver.Engine") {
            return true
        }
        return NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.loginwindow"
    }

    @objc private func saverWillStop(_: Notification) {
        guard Self.activeHostLifecycle == .systemScreenSaver, !isOptionsPreview, !isThumbnail else { return }
        discardScene()
        log.info("willstop: leaving")
        stopped = true
        if #available(macOS 14.0, *) {
            // The host process can linger behind the desktop after dismissal.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { exit(0) }
        }
    }

    public override func draw(_ rect: NSRect) {
        NSColor.black.setFill()
        rect.fill()
    }

    public override func animateOneFrame() {
        guard !stopped else { return }
        if frameLimit == .unlimited {
            scheduleUnlimitedFrame()
        } else {
            runFrame(unlimited: false)
        }
    }

    private func scheduleUnlimitedFrame() {
        guard !unlimitedFramePending else { return }
        unlimitedFramePending = true
        // Yield to the main queue between frames so the host can deliver stop events.
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.unlimitedFramePending = false
            guard !self.stopped, self.frameLimit == .unlimited else { return }
            self.runFrame(unlimited: true)
        }
    }

    private static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    private static var screenIsLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    /// Behind the lock screen the saver goes on; the System Settings preview
    /// is a full-size view shown scaled down.
    private var mayBeSeen: Bool {
        isRealScreenSaver || AsciineView.screenIsLocked
            || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences"
    }

    /// The host can outlive the saver and keep asking for frames (seen: 20 hours).
    private func watchForDismissal() {
        let now = CACurrentMediaTime()
        guard Self.activeHostLifecycle == .systemScreenSaver, !isOptionsPreview, !isThumbnail, now - lastWatch >= 1
        else { return }
        lastWatch = now
        if spanning && Self.isLegacyHost { nativeActivation = isRealScreenSaver }
        if mayBeSeen {
            if dormant || dismissedAt != nil { log.info("may be seen again") }
            dormant = false
            dismissedAt = nil
            return
        }
        if dormant {
            leaveIfNothingToShow()
            return
        }
        let sinceStart = now - startedAt
        let sinceInput = CGEventSource.secondsSinceLastEventType(
            .combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
        if dismissedAt == nil, sinceStart > 3, sinceInput < sinceStart - 2 {
            dismissedAt = now - sinceInput
            log.info("input \(Int(sinceInput)) s ago, \(Int(sinceStart)) s after the start: dismissed")
        }
        if let at = dismissedAt, now - at > 60 { goDormant() }
    }

    private func goDormant() {
        dormant = true
        discardScene()
        surfaces = []
        targets = []
        canvas?.layer?.contents = nil
        hudOverlay.layer.isHidden = true
        let all = AsciineView.live.allObjects
        log.notice("dormant; \(all.filter { !$0.dormant }.count) of \(all.count) views still drawing")
        leaveIfNothingToShow()
    }

    private func leaveIfNothingToShow() {
        guard ProcessInfo.processInfo.processName == "legacyScreenSaver",
            AsciineView.live.allObjects.allSatisfy({ $0.dormant }),
            !AsciineView.isRunning("com.apple.systempreferences")
        else { return }
        log.notice("nothing left to show: leaving")
        exit(0)
    }

    /// Two surfaces the size of the view in pixels: one on screen, one to
    /// draw the next frame into. `hdr` selects an extended half-float IOSurface
    /// for EDR presentation; otherwise the historical 8-bit sRGB surface.
    private func makeTargets(_ device: MTLDevice, width w: Int, height h: Int, hdr: Bool) -> Bool {
        surfaces = []
        targets = []
        let pixelFormat: MTLPixelFormat = hdr ? .rgba16Float : .bgra8Unorm
        let bytesPerElement: Int = hdr ? 8 : 4
        let iosurfaceFormat: OSType = hdr ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA
        // Metal wants each row of a texture over an IOSurface to start on an
        // aligned address; a window can be any width, so pad the rows
        let align = max(device.minimumLinearTextureAlignment(for: pixelFormat), 64)
        let row = (w * bytesPerElement + align - 1) / align * align
        for _ in 0..<2 {
            guard
                let surface = IOSurface(properties: [
                    .width: w, .height: h, .bytesPerElement: bytesPerElement, .bytesPerRow: row,
                    .pixelFormat: iosurfaceFormat,
                ])
            else { return false }
            let ref = unsafeBitCast(surface, to: IOSurfaceRef.self)
            // HDR content is tagged with the extended sRGB color space so values
            // above reference white are carried into the display headroom.
            let space = CGColorSpace(name: hdr ? CGColorSpace.extendedSRGB : CGColorSpace.sRGB)
            if let propertyList = space?.copyPropertyList() {
                IOSurfaceSetValue(ref, kIOSurfaceColorSpace, propertyList)
            }
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: pixelFormat, width: w, height: h, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .shared
            guard let texture = device.makeTexture(descriptor: d, iosurface: ref, plane: 0) else { return false }
            surfaces.append(surface)
            targets.append(texture)
        }
        return true
    }

    /// Marks the canvas layer to carry extended-range float contents and request
    /// EDR headroom on its display (SDR mode resets these to the defaults).
    private func applyEDRLayer(_ hdr: Bool) {
        guard let layer = canvas?.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contentsFormat = hdr ? .RGBA16Float : .RGBA8Uint
        if #available(macOS 14, *) {
            // deprecated in macOS 26 in favour of preferredDynamicRange but still honored.
            layer.wantsExtendedDynamicRangeContent = hdr
        }
        CATransaction.commit()
    }

    private func runFrame(unlimited: Bool) {
        watchForDismissal()
        guard !dormant else { return }
        let trackProcess = Self.processPerformance.isEnabled
        #if ASCIINE_ENERGY_BENCHMARK
        let trackFrame = true
        #else
        let trackFrame = trackProcess
        #endif
        let entry = trackFrame ? CACurrentMediaTime() : 0
        let entryCPU = trackFrame ? threadCPUTime() : 0
        var timing: FrameTiming?
        if trackProcess { Self.processPerformance.advanceWindow(at: entry) }
        if showPerformance && !isThumbnail {
            performance.record(
                nextEntry: entry, nextEntryCPU: entryCPU,
                processCPU: Self.processPerformance.totalCPU, viewLines: profileLines)
            timing = FrameTiming(entry: entry, entryCPU: entryCPU)
        }
        #if ASCIINE_ENERGY_BENCHMARK
        if timing == nil { timing = FrameTiming(entry: entry, entryCPU: entryCPU) }
        #endif

        let updatedLayer: Bool
        switch drawFrame(timing: &timing) {
        case .published:
            updatedLayer = true
        case .failed(let message):
            updatedLayer = false
            if allowsRenderInspector {
                inspectionAttempt = (inspectionConfiguration, message)
            }
        }
        if updatedLayer && unlimited { scheduleUnlimitedFrame() }

        #if ASCIINE_ENERGY_BENCHMARK
        if var frame = timing {
            frame.updatedLayer = updatedLayer
            frame.exitCPU = threadCPUTime()
            frame.exit = CACurrentMediaTime()
            recordEnergy(frame)
        }
        #endif
        if trackProcess {
            let exitCPU = threadCPUTime()
            let exit = timing != nil ? CACurrentMediaTime() : 0
            Self.processPerformance.record(id: profileID, cpu: exitCPU - entryCPU, updatedLayer: updatedLayer)
            guard var frame = timing else { return }
            frame.updatedLayer = updatedLayer
            frame.exitCPU = exitCPU
            frame.exit = exit
            frame.processCPUAtExit = Self.processPerformance.totalCPU
            performance.previous = frame
        }
    }

    private var displayID: CGDirectDisplayID? {
        (window?.screen?.deviceDescription[Self.displayNumberKey] as? NSNumber)?.uint32Value
    }

    private var profileLines: [String] {
        let display = displayID.map(String.init) ?? "unknown"
        let name = window?.screen?.localizedName ?? ""
        let asciiName = String(
            name.folding(options: .diacriticInsensitive, locale: nil).unicodeScalars.map {
                (32...126).contains($0.value) ? Character($0) : "?"
            })
        let preview = isPreview ? "yes" : Self.isLegacyHost ? "unknown" : "no"
        let visibility: String
        if let window = window, window.isVisible, !window.isMiniaturized, !isHiddenOrHasHiddenAncestor {
            // A legacy service window can feed visible output from an occluded surface.
            visibility =
                window.occlusionState.contains(.visible) ? "visible" : Self.isLegacyHost ? "unknown" : "occluded"
        } else {
            visibility = window == nil ? "detached" : "hidden"
        }
        let size = renderer?.targetSize ?? .zero
        let displayLine = HUDOverlay.fittingLine("View \(profileID)  Display \(display) \(asciiName)", in: bounds)
        return [
            displayLine,
            "Preview \(preview)  Visibility \(visibility)",
            "\(renderer?.technique.title ?? "Rasterization") · \(renderer?.backend.title ?? "CPU")  \(cellScale.percent)  Limit \(frameLimit.title)  \(Int(size.width))x\(Int(size.height)) px  \(renderer?.cols ?? 0)x\(renderer?.rows ?? 0) cells",
        ]
    }

    private func joinWorld(_ layout: DisplayLayout) -> LiveWorld? {
        for view in Self.registeredViews.allObjects
        where view.sceneChoice == sceneChoice
            && (virtualLayout == nil) == (view.virtualLayout == nil) && (virtualLayout == nil || view.window === window)
        {
            if let session = view.session { return session }
        }
        return sceneChoice.makeWorld(layout: layout).map(LiveWorld.init)
    }

    private func spanningTarget() -> (DisplayLayout, DisplayRegion)? {
        guard spanning, sceneChoice.supportsSpanning else { return nil }
        if let layout = virtualLayout, let display = layout.displays.first(where: { $0.id == virtualID }) {
            return (layout, display)
        }
        guard nativeActivation, !isPreview, !isThumbnail, let screen = window?.screen,
            let layout = ScreenLayout.current.layout, let displayID, let id = ScreenLayout.current.ids[displayID],
            let display = layout.displays.first(where: { $0.id == id }),
            session != nil
                || Self.registeredViews.allObjects.contains(where: {
                    $0 !== self && $0.nativeActivation && $0.spanning && $0.sceneChoice == sceneChoice && !$0.isPreview
                        && !$0.isThumbnail
                        && !$0.stopped && !$0.dormant && $0.isAnimating && $0.window?.screen != nil
                        && $0.window?.screen != screen
                })
        else { return nil }
        return (layout, display)
    }

    private enum FramePublication {
        case published
        case failed(String)
    }

    private func renderTargetSize(for canvas: NSView, virtualPixels: CGSize? = nil) -> CGSize {
        let pixels = virtualPixels ?? canvas.convertToBacking(canvas.bounds).size
        return CGSize(width: pixels.width.rounded(), height: pixels.height.rounded())
    }

    private func backingScale(for canvas: NSView) -> CGFloat {
        canvas.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    private var requestedPresentation: HDRPresentation {
        let screen = requestedHDR ? EDRScreenInfo.query(window?.screen) : nil
        return HDRPresentation(enabled: screen?.supportsEDR == true, gain: hdrGain)
    }

    private func drawFrame(timing: inout FrameTiming?) -> FramePublication {
        if let sceneInitializationFailure { return .failed(sceneInitializationFailure) }
        let measurePerformance = timing != nil
        let profileStages = showPerformance && !isThumbnail
        let cpuProfile = profileStages ? CPUFrameProfile() : nil
        #if ASCIINE_ENERGY_BENCHMARK
        let measureEnergy = measurePerformance
        #else
        let measureEnergy = false
        #endif
        guard let renderer = renderer, let canvas = canvas, let device = device else {
            return .failed("The renderer is unavailable.")
        }
        let virtual = virtualLayout?.displays.first { $0.id == virtualID }
        let size = renderTargetSize(for: canvas, virtualPixels: virtual?.pixels)
        let w = Int(size.width), h = Int(size.height)
        guard SceneRenderer.supports(pixels: size) else { return .failed("The viewport is too small to render.") }
        // Resolve the HDR/EDR output capability for this view's display. The
        // request is honored only when the screen exposes EDR headroom.
        let requested = requestedPresentation
        renderer.selectHDRPresentation(requested)
        let hdrPresentation = renderer.presentationHDR
        let effectiveHDR = hdrPresentation.enabled
        if targets.count != 2 || targets[0].width != w || targets[0].height != h
            || targets[0].pixelFormat != hdrPresentation.surfacePixelFormat
        {
            guard makeTargets(device, width: w, height: h, hdr: effectiveHDR) else {
                return .failed("Could not create the presentation surfaces.")
            }
            applyEDRLayer(effectiveHDR)
        }
        let backingScale = backingScale(for: canvas)
        let scale = virtual?.scale ?? backingScale

        #if ASCIINE_ENERGY_BENCHMARK
        if let benchmarkReefs, benchmarkReef == nil {
            // The benchmark runner verifies native activation outside the saver host.
            guard !isThumbnail,
                let reef = BenchmarkReef.match(benchmarkReefs, displayID: displayID, width: w, height: h)
            else { return .failed("No benchmark workload matches this display.") }
            benchmarkReef = reef
            discardScene()
        }
        #endif
        // a new scene when the grid changes, and now and then on a very long
        // run, before its clock loses precision
        let resized = renderer.layout(pixels: size, scale: scale, cellScale: cellScale)
        if let (layout, display) = spanningTarget(),
            let shared = session ?? joinWorld(layout)
        {
            if resized || session !== shared || projectedDisplay != display || projectedLayout != layout {
                shared.world.updateLayout(layout)
                scene = shared.world.makeView(display: display, metrics: renderer.metrics)
                projectedLayout = layout
                projectedDisplay = display
                session = shared
            }
        } else if session != nil || resized || scene == nil || scene?.cols != renderer.cols
            || scene?.rows != renderer.rows
            || (scene as? IndependentScene)?.needsRestart == true
        {
            session = nil
            projectedDisplay = nil
            projectedLayout = nil
            if let previous = scene as? IndependentScene, !previous.needsRestart,
                let reframed = previous.reframed(
                    cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect)
            {
                scene = reframed
            } else {
                #if ASCIINE_ENERGY_BENCHMARK
                let seed = benchmarkReef.map { UInt64($0.seed) } ?? UInt64.random(in: 1...UInt64.max >> 1)
                #else
                let seed = UInt64.random(in: 1...UInt64.max >> 1)
                #endif
                do {
                    scene = try sceneChoice.make(
                        cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect,
                        seed: seed, options: sceneDiagnostics.options(activeSettings.sceneOptions(), for: sceneChoice))
                    sceneDiagnostics.apply(to: scene, choice: sceneChoice)
                } catch {
                    discardScene()
                    // Subsequent callbacks stay idle until animation or scene selection restarts.
                    let message = error.localizedDescription
                    sceneInitializationFailure = message
                    log.error(
                        "Could not initialize \(self.sceneChoice.rawValue, privacy: .public): \(message, privacy: .public)"
                    )
                    hudOverlay.update(
                        HUDLayout(
                            fields: "Scene initialization failed",
                            performance: [HUDOverlay.fittingLine(message, in: bounds)][...]),
                        backingScale: backingScale, bounds: canvas.bounds)
                    return .failed(message)
                }
            }
            if let spheres = scene as? SpheresIndependentScene, allowsStandaloneInteraction {
                spheres.materialEdits = sceneDiagnostics.spheresMaterials
                spheres.lightingEdits = sceneDiagnostics.spheresLighting
            }
        }
        guard let scene = scene else { return .failed("The scene is unavailable.") }
        let activeRender = effectiveRenderConfiguration
        if activeRender.technique == .pathTracing {
            renderer.selectConfiguration(activeRender, sceneSupportsPathTracing: scene.pathTracing != nil)
        }

        let requestedGlyph = glyphStyleOverride ?? activeSettings.glyphStyle
        let fallback = renderer.selectGlyphStyle(requestedGlyph)
        if glyphFallback != fallback {
            glyphFallback = fallback
            if let fallback { log.notice("Glyph style: \(fallback, privacy: .public) Showing Classic.") }
        }

        let now = CACurrentMediaTime()
        let dt = lastFrame == 0 ? animationTimeInterval : now - lastFrame
        lastFrame = now
        let showStatus = showHUD && !isThumbnail
        if !developmentPlayback.paused {
            (scene as? IndependentScene)?.advanceLive(elapsed: dt, playbackRate: Double(developmentPlayback.speed))
        }
        if allowsStandaloneInteraction { sceneDiagnostics.advanceCamera(elapsed: dt, scene: scene) }
        timing?.backend = renderer.backend
        timing?.technique = renderer.technique
        timing?.temporalActive = renderer.pathTracingSelection.effective.temporal == .bounded
        timing?.cpuProfile = cpuProfile
        if renderer.backend == .cpu {
            let sceneTiming = renderer.renderCPU(scene, measure: measureEnergy, profile: cpuProfile)
            timing?.scene = sceneTiming
        }

        // draw into the surface that is not on screen, then swap
        let nextSurface = 1 - front
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = targets[nextSurface]
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        // Standalone edits and frame encoding run synchronously on the host thread.
        let lightingRevision = (scene as? SpheresIndependentScene)?.lightingEdits?.revision
        guard
            let cmd = renderer.draw(
                scene: scene, pass: pass, present: nil,
                profileStages: profileStages, measureGeometry: measureEnergy,
                cpuProfile: cpuProfile, collectOverlayStatus: showStatus,
                inspection: allowsRenderInspector ? inspectionRequest : nil)
        else {
            if let failure = renderer.traceSetupFailure {
                hudOverlay.update(
                    HUDLayout(
                        fields: "Path tracing setup failed",
                        performance: [HUDOverlay.fittingLine(failure, in: bounds)][...]),
                    backingScale: backingScale, bounds: canvas.bounds)
                return .failed(failure)
            }
            return .failed("Could not prepare the render frame.")
        }
        if measureEnergy && renderer.backend == .gpu {
            timing?.scene = FrameTimings(
                geometry: renderer.gpuScenePreparationTime, resolve: 0, glow: 0, packing: 0)
        }
        let waitStart = measurePerformance ? CACurrentMediaTime() : 0
        let waitCPUStart = measurePerformance ? threadCPUTime() : 0
        cmd.waitUntilCompleted()
        if measurePerformance {
            timing?.waitCPU = threadCPUTime() - waitCPUStart + (cpuProfile?.previousWaitCPU ?? 0)
            timing?.wait = CACurrentMediaTime() - waitStart + (cpuProfile?.previousWait ?? 0)
            let gpuStart = cmd.gpuStartTime, gpuEnd = cmd.gpuEndTime
            if gpuStart > 0 && gpuEnd >= gpuStart {
                timing?.gpu = gpuEnd - gpuStart
            }
        }
        guard cmd.status == .completed else {
            return .failed(cmd.error?.localizedDescription ?? "The Metal frame did not complete.")
        }
        front = nextSurface
        renderedTechnique = renderer.technique.rawValue
        let completedTracer = renderer.technique == .pathTracing ? renderer.pathTracer : nil
        diagnosticFrameTracer = completedTracer
        renderedMaterialRevision = completedTracer?.materialRevision
        renderedLightingRevision = completedTracer != nil ? lightingRevision : nil
        if profileStages { timing?.gpuStages = renderer.gpuStages(for: cmd) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.layer?.contents = surfaces[front]
        completedInspection = renderer.completedInspection(for: cmd)
        if completedInspection != nil {
            inspectionAttempt = (
                inspectionConfiguration(size: size, cellWidth: renderer.cellW, desiredHDR: requested.enabled), nil
            )
        }
        var status = showStatus ? scene.status?.text ?? "" : ""
        if showStatus {
            if let fallback = renderer.selection.fallbackReason {
                status = "Rasterization · \(renderer.backend.title)\n\(fallback.message)"
            } else if renderer.technique == .pathTracing {
                status = "Path tracing · \(renderer.backend.title)\n\(renderer.pathTracingSelection.summary)"
            }
        }
        if let glyphFallback {
            status += (status.isEmpty ? "" : "\n") + glyphFallback + " Showing Classic."
        } else if renderer.glyphStyle != .classic && (showStatus || glyphStyleOverride != nil) {
            status += (status.isEmpty ? "" : "\n") + renderer.glyphStyle.title
        }
        if showStatus, renderer.presentationHDR.enabled || requestedHDR {
            let screen = EDRScreenInfo.query(window?.screen)
            let requested = requestedHDR ? "HDR" : "SDR"
            let effective = renderer.presentationHDR.enabled ? "HDR" : "SDR"
            let fallback =
                requestedHDR && !renderer.presentationHDR.enabled
                ? (screen.supportsEDR ? " (surface transition pending)" : " (no EDR headroom)") : ""
            status +=
                (status.isEmpty ? "" : "\n")
                + String(
                    format: "HDR %@→%@%@  gain %.2f  headroom %.2f",
                    requested, effective, fallback, hdrGain, screen.potential)
        }
        hudOverlay.update(
            HUDLayout(
                fields: status,
                counter: showStatus ? renderer.overlayStatusCounter(for: cmd) : nil,
                performance: profileStages ? ArraySlice(Self.processPerformance.lines + performance.lines) : []),
            backingScale: backingScale, bounds: canvas.bounds)
        CATransaction.commit()
        framesDrawn += 1
        return .published
    }

    // MARK: options

    public override var hasConfigureSheet: Bool { true }

    public override var configureSheet: NSWindow? {
        let s = sheet ?? SettingsSheet()
        sheet = s
        log.info("options sheet")
        s.onChange = { [weak self] in self?.reloadOptions() }
        return s.prepare()
    }

    func reloadOptions() {
        guard !nativeActivation || stopped else { return }
        activeSettings = Settings.values
        let values = activeSettings
        if Self.activeHostLifecycle == .standalone { discardScene() }
        glyphStyleOverride = nil
        showHUD = values.hud
        if showPerformance != values.showPerformance || cellScale != values.cellScale
            || renderConfiguration != values.renderConfiguration
        {
            showPerformance = values.showPerformance
            performance = PerformanceSample()
        }
        applySceneSettings(values)
        cellScale = values.cellScale
        updateFrameLimit(values.frameLimit)
    }

    private func updateFrameLimit(_ limit: FrameLimit) {
        guard frameLimit != limit else { return }
        frameLimit = limit
        performance = PerformanceSample()
        let restart = isAnimating && !stopped
        if restart { super.stopAnimation() }
        animationTimeInterval = limit.timerInterval
        if restart { super.startAnimation() }
    }
}
