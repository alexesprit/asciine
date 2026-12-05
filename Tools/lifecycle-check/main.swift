import AppKit

private func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

private func startCPUFrame(_ view: AsciineView, renderer: SceneRenderer) {
    let before = view.framesDrawn
    view.startAnimation()
    renderer.selectBackend(.cpu)
    view.animateOneFrame()
    let deadline = Date(timeIntervalSinceNow: 3)
    while view.framesDrawn == before && Date() < deadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
    }
    guard view.framesDrawn > before, renderer.cpu != nil else { fail("CPU frame did not reach the layer.") }
}

private func checkLifetime(size: NSSize, thumbnail: Bool) {
    guard let view = AsciineView(frame: NSRect(origin: .zero, size: size), isPreview: thumbnail),
        let renderer = view.renderer
    else { fail("Could not initialize the saver.") }

    startCPUFrame(view, renderer: renderer)
    weak var scene: RenderScene?
    weak var scratch: SceneCPU?
    scene = renderer.cpuScene
    scratch = renderer.cpu
    view.stopAnimation()
    if thumbnail {
        guard scene != nil, scratch != nil else { fail("Stopping a thumbnail discarded its scene.") }
    } else {
        guard scene == nil, scratch == nil else { fail("Stopped view retained its CPU scene or scratch.") }
    }
    startCPUFrame(view, renderer: renderer)
    if thumbnail && renderer.cpuScene !== scene { fail("Thumbnail restarted with a different scene.") }
    view.stopAnimation()
}

precondition(Camera.nearDistance == ASCIINE_NEAR_DISTANCE)
precondition(OceanDriveScene.bloomThreshold == OCEAN_BLOOM_THRESHOLD)
precondition(OceanDriveGeometry.Finish.window.rawValue == OCEAN_WINDOW)
precondition(OceanDriveGeometry.Finish.neon.rawValue == OCEAN_NEON)
precondition(OceanDriveGeometry.Finish.tailLamp.rawValue == OCEAN_TAIL_LAMP)
precondition(OceanDriveGeometry.Finish.canopyLamp.rawValue == OCEAN_CANOPY_LAMP)

NSApplication.shared.setActivationPolicy(.prohibited)
checkLifetime(size: NSSize(width: 640, height: 400), thumbnail: false)
checkLifetime(size: NSSize(width: 320, height: 200), thumbnail: true)
print("CPU stop and same-size restart passed for full-size and thumbnail views.")

private func checkSharedLifetime() {
    let layout = "Tests/layouts/horizontal.json"
    func start(_ id: String) -> AsciineView {
        guard let view = AsciineView(frame: CGRect(x: 0, y: 0, width: 640, height: 400), isPreview: false),
            let renderer = view.renderer
        else { fail("Missing virtual saver") }
        view.configureVirtualLayout(layout, displayID: id)
        startCPUFrame(view, renderer: renderer)
        return view
    }

    let first = start("display-1")
    guard let a = first.renderer?.cpuScene else { fail("Missing first view") }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
    let second = start("display-2")
    guard let b = second.renderer?.cpuScene, a !== b, a.time > 0, a.time == b.time else {
        fail("Late join did not consume the live world revision")
    }
    let time = a.time
    for _ in 0..<4 { first.animateOneFrame(); second.animateOneFrame() }
    guard a.time == time, b.time == time else { fail("A render callback advanced the world") }
    first.stopAnimation()
    second.configureVirtualLayout("Tests/layouts/portrait.json", displayID: "display-2")
    second.animateOneFrame()
    guard let portrait = second.renderer?.cpuScene, portrait !== b, portrait.time == time else {
        fail("Layout change reset the clock or reused stale projection")
    }
    second.stopAnimation()
}

checkSharedLifetime()
print("Shared virtual saver late join, render cadence, stop and layout replacement passed.")

private func checkSmallTargets() {
    Settings.scene = .aquarium
    Settings.frameLimit = .fps30
    for dimension in [15, 16, 17] {
        let size = NSSize(width: dimension, height: dimension)
        guard let view = AsciineView(frame: NSRect(origin: .zero, size: size), isPreview: true),
            let renderer = view.renderer
        else { fail("Missing small preview") }
        let scale = view.convertToBacking(CGSize(width: 1, height: 1)).width
        view.setFrameSize(CGSize(width: size.width / scale, height: size.height / scale))
        view.startAnimation()
        renderer.selectBackend(.cpu)
        view.animateOneFrame()
        let first = renderer.cpuScene
        let frames = view.framesDrawn
        view.animateOneFrame()
        if dimension < 16 {
            guard first == nil, renderer.cpuScene == nil, view.framesDrawn == 0 else {
                fail("Undersized frame accepted at \(renderer.targetSize), backing scale \(scale)")
            }
        } else {
            guard let first, renderer.cpuScene === first, first.cols == renderer.cols, first.rows == renderer.rows,
                view.framesDrawn > frames
            else { fail("Small preview failed to reuse and publish its scene") }
        }
        view.stopAnimation()
    }
}

guard let isolatedHome = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
    Settings.file.path.hasPrefix(isolatedHome + "/"),
    URL(fileURLWithPath: isolatedHome).lastPathComponent.hasPrefix("lifecycle.")
else { fail("Run lifecycle checks through make check to isolate settings.") }
checkSmallTargets()

private final class RetinaHUDWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
}

private func checkHUDDisplayName() {
    let bounds = CGRect(x: 0, y: 0, width: 520, height: 340)
    let prefix = "View 1  Display 1234567890 "
    let shortLine = prefix + "Studio Display"
    let longLine = prefix + String(repeating: "External Display ", count: 8)
    let shortened = HUDOverlay.fittingLine(longLine, in: bounds)
    guard HUDOverlay.fittingLine(shortLine, in: bounds) == shortLine,
        shortened.hasPrefix(prefix + "External Display"), shortened.hasSuffix("…"),
        longLine.hasPrefix(String(shortened.dropLast()))
    else { fail("HUD display name did not truncate with an ellipsis at 520 points.") }
    let overlay = HUDOverlay()
    overlay.update(HUDLayout(performance: [shortened]), backingScale: 2, bounds: bounds)
    guard let textLayer = overlay.layer.sublayers?.first as? CATextLayer,
        overlay.layer.bounds.contains(textLayer.frame),
        let label = textLayer.string as? NSAttributedString, label.string == shortened
    else { fail("Ellipsized display name did not fit the HUD panel at 520 points.") }
}

checkHUDDisplayName()
print("Long display names fit the 520-point HUD with an ellipsis.")

private func checkNativeHUD() {
    Settings.scene = .aquarium
    Settings.hud = true
    Settings.showPerformance = true
    Settings.denser = false
    for backend in [RenderBackend.cpu, .gpu] {
        Settings.backend = backend
        guard let view = AsciineView(frame: CGRect(x: 0, y: 0, width: 520, height: 340), isPreview: false),
            let renderer = view.renderer,
            let panel = view.subviews.first?.layer?.sublayers?.first,
            let textLayer = panel.sublayers?.first as? CATextLayer
        else { fail("Missing native HUD layers.") }
        var normalCellWidth = 0
        for denser in [false, true] {
            Settings.denser = denser
            view.startAnimation()
            view.animateOneFrame()
            guard !panel.isHidden, let label = textLayer.string as? NSAttributedString,
                let status = label.string.split(separator: "\n").first,
                let count = status.components(separatedBy: "chars ").last.flatMap(UInt32.init),
                count > 0,
                let font = label.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
                font.isFixedPitch,
                label.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .white,
                let background = panel.backgroundColor, background.alpha > 0, background.alpha < 1,
                panel.bounds.height > font.pointSize
            else { fail("\(backend.title) native HUD failed to show a styled scene counter.") }
            guard font.pointSize == 12 else {
                fail("\(backend.title) HUD font was \(font.pointSize) pt instead of 12 pt.")
            }
            if denser {
                guard renderer.cellW < normalCellWidth else {
                    fail("\(backend.title) Denser did not reduce the ASCII cell width.")
                }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.05))
                view.animateOneFrame()
                guard let profile = textLayer.string as? NSAttributedString,
                    profile.string.contains("callback FPS"), panel.bounds.height > font.pointSize * 2
                else { fail("\(backend.title) profiler did not reach the native HUD.") }
                guard panel.bounds.contains(textLayer.frame) else {
                    fail("\(backend.title) native profiler clipped at 520×340.")
                }
            } else {
                normalCellWidth = renderer.cellW
            }
            view.stopAnimation()
            guard panel.isHidden else { fail("Stopped saver retained its native HUD.") }
        }
    }
    Settings.showPerformance = false
    Settings.denser = false
    Settings.backend = .cpu
}

checkNativeHUD()
print("Native HUD font size, appearance, counters and profiler passed on CPU and GPU.")

private func checkMixedScaleHUD(layout: String, virtualSize: CGSize, previewWidth: CGFloat) {
    let fit = previewWidth / virtualSize.width
    let frame = CGRect(x: 0, y: 0, width: previewWidth, height: virtualSize.height * fit)
    let retinaScreen = NSScreen.screens.first { $0.backingScaleFactor == 2 }
    Settings.showPerformance = true
    Settings.denser = true
    defer {
        Settings.showPerformance = false
        Settings.denser = false
        Settings.backend = .cpu
    }
    for backend in [RenderBackend.cpu, .gpu] {
        Settings.backend = backend
        guard let view = AsciineView(frame: frame, isPreview: false),
            let renderer = view.renderer,
            let panel = view.subviews.first?.layer?.sublayers?.first,
            let textLayer = panel.sublayers?.first as? CATextLayer
        else { fail("Missing mixed-scale HUD layers.") }
        let window: NSWindow
        if let retinaScreen {
            window = NSWindow(
                contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false, screen: retinaScreen)
        } else {
            window = RetinaHUDWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        }
        window.contentView = view
        view.configureVirtualLayout(layout, displayID: "display-1")
        view.startAnimation()
        view.animateOneFrame()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.05))
        view.animateOneFrame()
        guard view.window === window, window.backingScaleFactor == 2,
            renderer.targetSize == virtualSize,
            !panel.isHidden, let label = textLayer.string as? NSAttributedString, label.string.contains("callback FPS"),
            let font = label.attribute(.font, at: 0, effectiveRange: nil) as? NSFont, textLayer.contentsScale == 2
        else { fail("\(backend.title) HUD did not render at 2× for \(layout).") }
        guard panel.bounds.contains(textLayer.frame) else { fail("\(backend.title) profiler clipped in \(layout).") }
        guard font.pointSize == 12 else {
            fail("\(backend.title) HUD font was \(font.pointSize) pt instead of 12 pt in \(layout).")
        }
        view.stopAnimation()
        window.contentView = nil
    }
    let host = retinaScreen == nil ? "simulated 2× backing scale" : "a 2× Retina screen"
    print("Verified \(virtualSize) fitted to \(frame.size) without HUD clipping on CPU and GPU with \(host).")
}

checkMixedScaleHUD(layout: "Tests/layouts/single.json", virtualSize: CGSize(width: 640, height: 400), previewWidth: 640)
checkMixedScaleHUD(
    layout: "Tests/layouts/scaled-preview.json", virtualSize: CGSize(width: 3840, height: 2160), previewWidth: 1000)

private func checkStreetReframe() {
    Settings.scene = .oceanDrive
    Settings.oceanRain = .on
    Settings.oceanTime = "12:00"
    guard let view = AsciineView(frame: CGRect(x: 0, y: 0, width: 320, height: 200), isPreview: true),
        let renderer = view.renderer
    else { fail("Missing street preview") }
    startCPUFrame(view, renderer: renderer)
    guard let initial = renderer.cpuScene as? OceanDriveScene,
        initial.clock == .fixed(43200), initial.weather.mode == .on
    else { fail("Live options were lost") }
    view.setFrameSize(CGSize(width: 420, height: 220))
    view.layoutSubtreeIfNeeded()
    view.animateOneFrame()
    guard let resized = renderer.cpuScene as? OceanDriveScene, initial !== resized,
        resized.time > initial.time, resized.weather.tick >= initial.weather.tick,
        resized.traffic.tick >= initial.traffic.tick, resized.clock == initial.clock,
        resized.weather.seed == initial.weather.seed
    else { fail("Live reframe reset the street") }
    view.stopAnimation()
}

checkStreetReframe()

private func checkResumption() {
    var civil = Date(timeIntervalSince1970: 0)
    let scene = OceanDriveScene(cols: 32, rows: 16, cellAspect: 2, seed: 7, now: { civil })
    scene.clock = .local
    let before = scene.environment
    civil.addTimeInterval(12 * 3600)
    scene.advanceLive(elapsed: 12 * 3600)
    guard scene.weather.tick == 6, scene.traffic.tick == 6, scene.environment != before,
        !scene.needsRestart
    else { fail("A live gap replayed history or kept stale civil lighting") }
    scene.advance(60)
    guard scene.weather.tick == 3606, scene.traffic.tick == 3606 else { fail("Offline replay lost ticks") }
    let spheres = SpheresIndependentScene(cols: 32, rows: 16, cellAspect: 2)
    spheres.advanceLive(elapsed: 7 * 3600)
    guard spheres.time == 7 * 3600, spheres.needsRestart else { fail("Float clock rollover was lost") }
}

checkResumption()

private final class SteppedWorld: SharedWorld {
    private(set) var tick = 0
    func seek(to tick: Int) { self.tick = tick }
    func makeView(display _: DisplayRegion, metrics _: GridMetrics) -> RenderScene {
        fail("Clock-only fixture received a display")
    }
}

private func checkSharedResumption() {
    let world = SteppedWorld()
    let live = LiveWorld(world)
    live.update(scheduledTick: 21600)
    guard world.tick == 6 else { fail("Shared scheduler replayed the entire live gap") }
    live.update(scheduledTick: 21600)
    live.update(scheduledTick: 21601)
    guard world.tick == 7 else { fail("Shared scheduler retained a catch-up backlog") }
    world.seek(to: 21602)
    guard world.tick == 21602 else { fail("Explicit offline target was limited") }
}

checkSharedResumption()

private func checkFixedStepReef() {
    let batched = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 7)
    let individual = ReefScene(cols: 120, rows: 64, cellAspect: 2, seed: 7)
    batched.advance(4)
    for _ in 0..<240 { individual.advance(1 / 60) }
    guard batched.time == individual.time, batched.world.fish.pos == individual.world.fish.pos,
        batched.cam == individual.cam
    else { fail("Offline Reef replay changed with step partition") }
}

checkFixedStepReef()
