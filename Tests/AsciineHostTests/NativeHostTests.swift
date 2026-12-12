import AppKit
import IOSurface
import Metal
import Testing

@testable import AsciineEngine

@MainActor
@Suite(
    .serialized,
    .enabled(
        if: ProcessInfo.processInfo.environment["ASCIINE_RUN_HOST"] == "1", "Run make test-host to enable this suite"))
struct NativeHostTests {
    private static let focusObservers = [
        NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification,
        NSWindow.didBecomeMainNotification,
    ].map { name in
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { notification in
            Issue.record("Native host tests received unexpected AppKit notification \(notification.name.rawValue).")
        }
    }

    init() throws {
        _ = Self.focusObservers
        try #require(CGSessionCopyCurrentDictionary() != nil, "A graphical macOS login session is required")
        try #require(!NSScreen.screens.isEmpty, "WindowServer must provide a screen")
        let app = NSApplication.shared
        if app.activationPolicy() != .prohibited { app.setActivationPolicy(.prohibited) }
        try #require(app.activationPolicy() == .prohibited, "Could not prohibit activation for the test application")
        try #require(!app.isActive && app.keyWindow == nil && app.mainWindow == nil)
    }

    @Test func completedFramesPublishTheRenderedIOSurfaceToTheCanvas() throws {
        let original = Settings.environment
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            _ = try? Settings.configure(original)
            try? FileManager.default.removeItem(at: directory)
        }
        try Settings.configure(.custom(directory.appendingPathComponent("settings.plist")))
        try #require(AsciineView.configureHostLifecycle(.standalone))
        Settings.apply(["scene": "spheres", "backend": "gpu", "technique": "rasterization", "frameLimit": 30])
        let rect = NSRect(x: 0, y: 0, width: 323, height: 195)
        let view = try #require(AsciineView(frame: rect, isPreview: false))
        let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.startAnimation()
        defer { view.stopAnimation(); window.close() }
        var publications: [IOSurfaceID] = []
        var targetIDs: [IOSurfaceID] = []
        for _ in 0..<3 {
            let before = view.framesDrawn
            view.animateOneFrame()
            try #require(view.framesDrawn == before + 1)
            let fields = Mirror(reflecting: view).children
            let front = try #require(fields.first { $0.label == "front" }?.value as? Int)
            let targets = try #require(fields.first { $0.label == "targets" }?.value as? [MTLTexture])
            let surfaces = try #require(fields.first { $0.label == "surfaces" }?.value as? [IOSurface])
            let canvas = try #require(fields.first { $0.label == "canvas" }?.value as? NSView)
            try #require(targets.count == 2 && surfaces.count == 2 && (0..<2).contains(front))
            let ids = surfaces.map { IOSurfaceGetID(unsafeBitCast($0, to: IOSurfaceRef.self)) }
            if targetIDs.isEmpty { targetIDs = ids }
            #expect(ids == targetIDs && ids[0] != ids[1])
            let rendered = try #require(targets[front].iosurface)
            let published = try #require(canvas.layer?.contents as? IOSurface)
            let publishedID = IOSurfaceGetID(unsafeBitCast(published, to: IOSurfaceRef.self))
            #expect(publishedID == IOSurfaceGetID(rendered))
            #expect(publishedID == ids[front])
            publications.append(publishedID)
            #expect(!window.isVisible && !window.isKeyWindow && !window.isMainWindow)
        }
        #expect(publications[0] != publications[1] && publications[0] == publications[2])
    }

    @Test func boundedHistoryTimingReachesNativeHUD() throws {
        let original = Settings.environment
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            _ = try? Settings.configure(original)
            try? FileManager.default.removeItem(at: directory)
        }
        try Settings.configure(.custom(directory.appendingPathComponent("settings.plist")))
        try #require(AsciineView.configureHostLifecycle(.standalone))
        Settings.apply([
            "scene": "spheres", "backend": "gpu", "technique": "path-tracing",
            "showPerformance": true, "frameLimit": 30,
        ])
        let rect = NSRect(x: 0, y: 0, width: 520, height: 340)
        let view = try #require(AsciineView(frame: rect, isPreview: false))
        let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.startAnimation()
        defer { view.stopAnimation(); window.close() }
        view.animateOneFrame()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.05))
        view.animateOneFrame()
        let sample = try #require(
            Mirror(reflecting: view).children.first { $0.label == "performance" }?.value
                as? AsciineView.PerformanceSample)
        let temporal = try #require(sample.lines.first { $0.contains("Temporal accumulation") })
        #expect(temporal.contains(" ms   n=") && !temporal.contains("unavailable"))
        #expect(!window.isVisible && !window.isKeyWindow && !window.isMainWindow)
        let panel = try #require(view.subviews.first?.layer?.sublayers?.first)
        let text = try #require(panel.sublayers?.first as? CATextLayer)
        let label = try #require(text.string as? NSAttributedString)
        #expect(label.string.contains(temporal))
        #expect(panel.bounds.contains(text.frame))
    }

    @Test func realWindowHUDTruncatesDisplayNameAndKeepsNativeTextInside() throws {
        let bounds = CGRect(x: 0, y: 0, width: 520, height: 340)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = try #require(window.contentView)
        view.wantsLayer = true
        let prefix = "View 1  Display 1234567890 "
        let short = prefix + "Studio Display"
        let long = prefix + String(repeating: "External Display ", count: 8)
        let shortened = HUDOverlay.fittingLine(long, in: view.bounds)
        #expect(HUDOverlay.fittingLine(short, in: view.bounds) == short)
        #expect(shortened.hasPrefix(prefix + "External Display") && shortened.hasSuffix("…"))
        #expect(long.hasPrefix(String(shortened.dropLast())))
        let overlay = HUDOverlay()
        view.layer?.addSublayer(overlay.layer)
        overlay.update(HUDLayout(performance: [shortened]), backingScale: 2, bounds: view.bounds)
        let text = try #require(overlay.layer.sublayers?.first as? CATextLayer)
        let label = try #require(text.string as? NSAttributedString)
        #expect(overlay.layer.bounds.contains(text.frame))
        #expect(label.string == shortened)
        #expect(text.contentsScale == 2)
    }

    @Test func releasingLiveWorldInvalidatesItsRunLoopTimer() throws {
        let rect = CGRect(x: 0, y: 0, width: 320, height: 240)
        let display = DisplayRegion(id: "test", frame: rect, pixels: rect.size, scale: 1, rotation: 0)
        let world = SpheresWorld(layout: try DisplayLayout([display]))
        var live: LiveWorld? = LiveWorld(world)
        weak var observed: LiveWorld?
        observed = live
        // Observe the existing timer by type without exposing a mutable timer handle on LiveWorld.
        let timers = Mirror(reflecting: try #require(live)).children.compactMap { $0.value as? Timer }
        try #require(timers.count == 1)
        let timer = try #require(timers.first)
        #expect(timer.isValid)
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while world.tick == 0 && ProcessInfo.processInfo.systemUptime < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        try #require(live != nil && world.tick > 0)
        live = nil
        #expect(observed == nil)
        #expect(!timer.isValid)
        let stopped = world.tick
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
        #expect(world.tick == stopped)
    }
    @Test func hdrDiagnosticsReportRequestedGainAndUnavailableDisplayCapability() throws {
        try #require(AsciineView.configureHostLifecycle(.standalone))
        let view = try #require(AsciineView(frame: NSRect(x: 0, y: 0, width: 480, height: 300), isPreview: false))
        defer { view.stopAnimation() }
        view.applyHDRDiagnostics(["enabled": true, "gain": 0.5])
        let diagnostics = view.hdrDiagnostics()
        #expect(diagnostics["enabled"] as? Bool == true)
        #expect(diagnostics["effectiveEnabled"] as? Bool == false)
        #expect(diagnostics["gain"] as? Float == 0.5)
        #expect(diagnostics["headroom"] as? Float == 1)
        #expect(diagnostics["currentHeadroom"] as? Float == 1)
        #expect((diagnostics["summary"] as? String)?.contains("no headroom") == true)
    }

    @Test(arguments: ["ggx", "diffuse-ggx"])
    func diagnosticSamplesReportResolutionAndRecreateOnlyTraceHistory(mode: String) throws {
        let original = Settings.environment
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            _ = try? Settings.configure(original)
            try? FileManager.default.removeItem(at: directory)
        }
        try Settings.configure(.custom(directory.appendingPathComponent("settings.plist")))
        try #require(AsciineView.configureHostLifecycle(.standalone))
        Settings.apply(["scene": "spheres", "backend": "gpu", "technique": "path-tracing", "frameLimit": 30])
        let settingsFile = try #require(Settings.file)
        let storedSettings = try Data(contentsOf: settingsFile)
        let rect = NSRect(x: 0, y: 0, width: 480, height: 300)
        let view = try #require(AsciineView(frame: rect, isPreview: false))
        let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.startAnimation()
        defer { view.stopAnimation(); window.close() }
        func select(_ samples: NSNumber, technique: String = "path-tracing") {
            view.applyDevelopmentPlayback(["paused": true, "renderTechnique": technique, "pathTracingSamples": samples])
            view.animateOneFrame()
        }
        select(4)
        let renderer = try #require(view.renderer)
        let first = try #require(renderer.pathTracer)
        let scene = try #require(Mirror(reflecting: view).children.first { $0.label == "scene" }?.value as? RenderScene)
        #expect(view.developmentMaterialDiagnostics()["renderedRevision"] as? NSNumber == 0)
        #expect(view.developmentLightingDiagnostics()["renderedRevision"] as? NSNumber == 0)
        let structure = first.acceleration.structure
        func tracePipeline(_ tracer: PathTracer) -> MTLComputePipelineState? {
            Mirror(reflecting: tracer).children.first { $0.label == "trace" }?.value as? MTLComputePipelineState
        }
        let pipeline = try #require(tracePipeline(first))
        view.applyDevelopmentLighting(["secondary": ["enabled": true, "intensity": 2]])
        let lightingPending = view.developmentLightingDiagnostics()
        #expect(lightingPending["requestedRevision"] as? NSNumber == 1)
        #expect(lightingPending["renderedRevision"] as? NSNumber == 0)
        #expect(lightingPending["summary"] as? String == "Lighting edits pending.")
        let sources = try #require(lightingPending["sources"] as? [String: [String: Any]])
        #expect(sources["secondary"]?["enabled"] as? Bool == true)
        #expect(sources["secondary"]?["intensity"] as? NSNumber == 2)
        view.applyDevelopmentMaterials([
            "surface": "coral", "mode": mode, "pigment": [0.8, 0.2, 0.3], "roughness": 0.4, "f0": [0.8, 0.3, 0.1],
        ])
        let pending = view.developmentMaterialDiagnostics()
        #expect(pending["requestedRevision"] as? NSNumber == 1)
        #expect(pending["renderedRevision"] as? NSNumber == 0)
        let surfaces = try #require(pending["surfaces"] as? [[String: Any]])
        let coral = try #require(surfaces.first { $0["id"] as? String == "coral" })
        #expect(coral["mode"] as? String == mode)
        #expect((coral["roughness"] as? NSNumber)?.floatValue == 0.4)
        #expect((coral["f0"] as? [NSNumber])?.map(\.floatValue) == [0.8, 0.3, 0.1])
        #expect((coral["pigment"] as? [NSNumber])?.map(\.floatValue) == [0.8, 0.2, 0.3])
        view.animateOneFrame()
        #expect(renderer.pathTracer === first)
        #expect(first.acceleration.structure === structure)
        #expect(renderer.pathTracer.flatMap(tracePipeline) === pipeline)
        #expect(view.developmentLightingDiagnostics()["renderedRevision"] as? NSNumber == 1)
        #expect(
            view.developmentLightingDiagnostics()["summary"] as? String == "Lighting applied to the displayed frame.")
        #expect(view.developmentMaterialDiagnostics()["renderedRevision"] as? NSNumber == 1)
        select(8)
        let eight = try #require(renderer.pathTracer)
        #expect(eight !== first)
        let diagnostics = view.developmentPathTracingDiagnostics()
        #expect(diagnostics["requestedSamples"] as? NSNumber == 8)
        #expect(diagnostics["effectiveSamples"] as? NSNumber == 8)
        #expect(diagnostics["requestedTemporal"] as? String == "bounded")
        #expect(diagnostics["effectiveTemporal"] as? String == "off")
        #expect((diagnostics["reason"] as? String)?.isEmpty == false)
        select(8)
        #expect(renderer.pathTracer === eight)
        select(3)
        #expect(renderer.pathTracer === eight)
        #expect((view.developmentPathTracingDiagnostics()["summary"] as? String)?.contains("must be") == true)
        select(4)
        let four = try #require(renderer.pathTracer)
        #expect(four !== eight)
        #expect(view.developmentPathTracingDiagnostics()["effectiveTemporal"] as? String == "bounded")
        select(8, technique: "raster")
        let rasterAttributes = try #require(renderer.rasterTextures?.attributes)
        #expect(view.developmentMaterialDiagnostics()["active"] as? Bool == false)
        #expect(view.developmentMaterialDiagnostics()["renderedRevision"] == nil)
        #expect(view.developmentLightingDiagnostics()["active"] as? Bool == false)
        #expect(view.developmentLightingDiagnostics()["renderedRevision"] == nil)
        select(16, technique: "raster")
        #expect(renderer.pathTracer == nil)
        #expect(renderer.rasterTextures?.attributes === rasterAttributes)
        #expect((view.developmentPathTracingDiagnostics()["summary"] as? String)?.contains("Inactive") == true)
        select(16)
        #expect(renderer.pathTracer != nil)
        #expect(view.developmentPathTracingDiagnostics()["effectiveSamples"] as? NSNumber == 16)
        #expect(view.developmentPathTracingDiagnostics()["effectiveTemporal"] as? String == "off")
        #expect(Mirror(reflecting: view).children.first { $0.label == "scene" }?.value as? RenderScene === scene)
        #expect(view.developmentMaterialDiagnostics()["renderedRevision"] as? NSNumber == 1)
        view.restartSimulation()
        view.animateOneFrame()
        #expect(view.developmentMaterialDiagnostics()["renderedRevision"] as? NSNumber == 1)
        view.frame.size = NSSize(width: 540, height: 340)
        view.animateOneFrame()
        #expect(view.developmentMaterialDiagnostics()["renderedRevision"] as? NSNumber == 1)
        #expect(Settings.values.technique == .pathTracing)
        #expect(try Data(contentsOf: settingsFile) == storedSettings)
        #expect(view.developmentLightingDiagnostics()["renderedRevision"] as? NSNumber == 1)
        Settings.apply(["scene": "aquarium"])
        view.restartSimulation()
        #expect(view.developmentMaterialDiagnostics()["surfaces"] == nil)
        #expect(view.developmentLightingDiagnostics()["sources"] == nil)
        Settings.apply(["scene": "spheres"])
        view.restartSimulation()
        view.animateOneFrame()
        #expect(view.developmentMaterialDiagnostics()["renderedRevision"] as? NSNumber == 0)
        #expect(view.developmentLightingDiagnostics()["renderedRevision"] as? NSNumber == 0)
    }

    @Test func developmentPlaybackIsIndependentOfOceanDiagnostics() throws {
        let original = Settings.environment
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            _ = try? Settings.configure(original)
            try? FileManager.default.removeItem(at: directory)
        }
        try Settings.configure(.custom(directory.appendingPathComponent("settings.plist")))
        try #require(AsciineView.configureHostLifecycle(.standalone))
        Settings.apply(["scene": "ocean-drive", "backend": "cpu", "frameLimit": 30, "timeOfDay": "14:00"])
        let rect = NSRect(x: 0, y: 0, width: 480, height: 300)
        let view = try #require(AsciineView(frame: rect, isPreview: false))
        let window = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.startAnimation()
        defer {
            view.stopAnimation()
            window.close()
        }

        func draw() throws -> RenderScene {
            view.animateOneFrame()
            return try #require(Mirror(reflecting: view).children.first { $0.label == "scene" }?.value as? RenderScene)
        }

        view.applyOceanDiagnostics([
            "weatherSpeed": 100, "paused": true, "renderTechnique": "raster",
        ])
        let ocean = try #require(try draw() as? OceanDriveScene)
        #expect(ocean.civilSeconds == 14 * 3600 && ocean.time > 0)
        #expect(ocean.weather.rates.atmosphereScale == 100)
        #expect(view.renderedBackend == "cpu")
        view.applyOceanDiagnostics(["weatherSpeed": 1e22])
        #expect(ocean.weather.rates.atmosphereScale == 1)
        view.applyOceanDiagnostics(["weatherSpeed": 20])
        #expect(ocean.weather.rates.atmosphereScale == 20)
        view.applyAquariumDiagnostics(["background": 0.5])

        let beforePause = ocean.time
        view.applyDevelopmentPlayback(["paused": true, "renderTechnique": "raster"])
        #expect(try draw() === ocean)
        #expect(ocean.time == beforePause)
        #expect(view.renderedBackend == "gpu")

        Settings.apply(["scene": "aquarium"])
        view.restartSimulation()
        let aquarium = try #require(try draw() as? ReefScene)
        let pausedAquariumTime = aquarium.time
        #expect(aquarium.diagnostics.background == 0.5)
        #expect(aquarium.environment.seconds == 14 * 3600)
        view.applyTimeOfDayDiagnostics(["timeOfDay": "18:30", "freezeCivilTime": true])
        #expect(aquarium.environment.seconds == 18 * 3600 + 30 * 60)
        #expect(view.timeOfDayDiagnosticSummary()?.contains("18:30") == true)
        view.applyOceanDiagnostics(nil)
        #expect(try draw() === aquarium)
        #expect(aquarium.time == pausedAquariumTime)
        #expect(view.renderedBackend == "gpu")

        Settings.apply(["scene": "ocean-drive"])
        view.restartSimulation()
        let pausedOcean = try #require(try draw() as? OceanDriveScene)
        #expect(pausedOcean.weather.rates.atmosphereScale == 1)
        #expect(pausedOcean.time == 0 && pausedOcean.civilTimeFrozen)
        #expect(pausedOcean.civilSeconds == 18 * 3600 + 30 * 60)
        view.applyDevelopmentPlayback(["simulationSpeed": 4])
        view.applyOceanDiagnostics(["weatherSpeed": 20, "moonPhase": 0.5])
        view.restartSimulation()
        let fast = try #require(try draw() as? OceanDriveScene)
        #expect(fast.weather.rates.atmosphereScale == 20)
        #expect(fast.environment.lunarPhase == 0.5)
        #expect(abs(Double(fast.time) - view.animationTimeInterval * 4) < 1e-5)
        #expect(view.renderedBackend == "cpu")

        Settings.apply(["scene": "aquarium"])
        view.restartSimulation()
        let fastAquarium = try #require(try draw() as? ReefScene)
        #expect(fastAquarium.diagnostics.background == 0.5)
        #expect(fastAquarium.environment.seconds == 18 * 3600 + 30 * 60)
        view.applyTimeOfDayDiagnostics(nil)
        #expect(fastAquarium.environment.seconds == 14 * 3600)
        let initialized = Mirror(reflecting: fastAquarium).children.first { $0.label == "startedLive" }
        #expect(initialized?.value as? Bool == true)

        view.applyDevelopmentPlayback(nil)
        Settings.apply(["scene": "spheres"])
        view.restartSimulation()
        let spheres = try draw()
        #expect(spheres is SpheresIndependentScene)
        #expect(abs(Double(spheres.time) - view.animationTimeInterval) < 1e-5)
        #expect(view.renderedBackend == "cpu")
        #expect(view.renderedTechnique == "rasterization")
        #expect(view.timeOfDayDiagnosticSummary() == nil)
        #expect(Settings.values.timeOfDay == .fixed(14 * 3600))

        view.applyDevelopmentPlayback(["paused": true])
        for scene in ["aquarium", "ocean-drive"] {
            Settings.apply(["scene": scene, "timeOfDay": "cycle"])
            view.restartSimulation()
            _ = try draw()
            let saved = try #require(view.timeOfDayDiagnosticSummary())
            view.applyTimeOfDayDiagnostics(["timeOfDay": "18:30", "freezeCivilTime": true])
            #expect(view.timeOfDayDiagnosticSummary()?.contains("18:30") == true)
            view.applyTimeOfDayDiagnostics(nil)
            #expect(view.timeOfDayDiagnosticSummary() == saved)
        }
    }

}
