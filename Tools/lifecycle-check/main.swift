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
    weak var scratch: CPURasterAdapter?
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

guard let isolatedHome = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
    Settings.file.path.hasPrefix(isolatedHome + "/"),
    URL(fileURLWithPath: isolatedHome).lastPathComponent.hasPrefix("lifecycle.")
else { fail("Run lifecycle checks through make test-host to isolate settings.") }
NSApplication.shared.setActivationPolicy(.prohibited)
if CommandLine.arguments.dropFirst().first == "--path-tracing" {
    checkPathTracingLifetime()
    checkOptionsPreview(pathTracing: true)
    exit(0)
}
checkLifetime(size: NSSize(width: 640, height: 400), thumbnail: false)
checkLifetime(size: NSSize(width: 320, height: 200), thumbnail: true)
print("CPU stop and same-size restart passed for full-size and thumbnail views.")

private func checkOptionsPreview(pathTracing: Bool = false) {
    NSApp.setActivationPolicy(.accessory)
    Settings.scene = pathTracing ? .spheres : .aquarium
    Settings.backend = pathTracing ? .gpu : .cpu
    Settings.technique = .rasterization
    Settings.cellScale = .normal
    let sheet = SettingsSheet()
    let window = sheet.prepare()
    guard let content = window.contentView, let preview = content.subviews.compactMap({ $0 as? AsciineView }).first,
        let controls = content.subviews.compactMap({ $0 as? NSStackView }).first
    else { fail("Options preview or controls missing") }

    let parent = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 830, height: 530), styleMask: [.titled], backing: .buffered, defer: false
    )
    parent.isReleasedWhenClosed = false
    DispatchQueue.main.async {
        parent.center()
        parent.makeKeyAndOrderFront(nil)
        parent.beginSheet(window)
        let deadline = Date(timeIntervalSinceNow: 4)
        var expectedPitch: Int?
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { timer in
            guard Date() < deadline else { fail("Options preview failed to draw or update character size") }
            if let expectedPitch {
                guard preview.renderer?.metrics.cellW == expectedPitch else { return }
                if pathTracing && preview.renderedTechnique != RenderTechnique.pathTracing.rawValue { return }
                timer.invalidate()
                guard let host = preview.window else { fail("Options preview lost its window") }
                if host === window {
                    parent.endSheet(window)
                    window.orderOut(nil)
                } else {
                    // The fallback panel owns the controls after a sheet fails to appear.
                    guard
                        let done = controls.arrangedSubviews.compactMap({ $0 as? NSStackView })
                            .flatMap(\.arrangedSubviews).compactMap({ $0 as? NSButton })
                            .first(where: { $0.title == "Done" })
                    else { fail("Options fallback panel is missing its Done button") }
                    done.performClick(nil)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard !host.isVisible, !preview.isAnimating, preview.renderer?.pathTracer == nil
                    else { fail("Hidden Options kept its animation or trace history alive") }
                    parent.close()
                    NSApp.stop(nil)
                    if let wake = NSEvent.otherEvent(
                        with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                        windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)
                    {
                        NSApp.postEvent(wake, atStart: false)
                    }
                }
            } else if preview.framesDrawn > 0 {
                guard let before = preview.renderer?.metrics.cellW,
                    let cellSize = controls.arrangedSubviews.compactMap({ $0 as? NSStackView })
                        .flatMap(\.arrangedSubviews).compactMap({ $0 as? NSPopUpButton })
                        .first(where: { $0.itemTitles == ["100%", "75%", "50%", "25%"] }),
                    let action = cellSize.action
                else { fail("Missing Options preview renderer or character size control") }
                expectedPitch = Int((Double(before) * 0.75).rounded())
                cellSize.selectItem(at: 1)
                NSApp.sendAction(action, to: cellSize.target, from: cellSize)
                if pathTracing {
                    guard
                        let technique = controls.arrangedSubviews.compactMap({ $0 as? NSStackView })
                            .flatMap(\.arrangedSubviews).compactMap({ $0 as? NSPopUpButton })
                            .first(where: { $0.itemTitles == RenderTechnique.allCases.map(\.title) }),
                        let action = technique.action, technique.item(at: 1)?.isEnabled == true
                    else { fail("Missing supported technique control in Options") }
                    technique.selectItem(at: 1)
                    NSApp.sendAction(action, to: technique.target, from: technique)
                }
            }
        }
    }
    withExtendedLifetime(sheet) { NSApp.run() }
    NSApp.setActivationPolicy(.prohibited)
    Settings.cellScale = .normal
    Settings.technique = .rasterization
}

checkOptionsPreview()
print("Options preview started, applied character size live and stopped when hidden.")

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
    guard let a = first.renderer?.cpuScene as? SpheresScene,
        let world = first.session?.world as? SpheresWorld
    else { fail("Missing first shared view or world") }
    weak var live: LiveWorld?
    live = first.session
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.12))
    let second = start("display-2")
    guard let b = second.renderer?.cpuScene as? SpheresScene, a !== b, a.time > 0, a.time == b.time,
        live != nil, first.session === live, second.session === live,
        (0..<3).map(a.center(at:)) == world.centers, (0..<3).map(b.center(at:)) == world.centers
    else {
        fail("Late join did not consume the live world revision")
    }
    let time = a.time
    let centers = world.centers
    for _ in 0..<4 { first.animateOneFrame(); second.animateOneFrame() }
    guard a.time == time, b.time == time, world.centers == centers
    else { fail("A render callback advanced the world") }
    first.stopAnimation()
    guard first.session == nil, live != nil, second.session === live else {
        fail("Stopping one participant dropped the remaining view's world")
    }
    second.configureVirtualLayout("Tests/layouts/portrait.json", displayID: "display-2")
    second.animateOneFrame()
    guard let portrait = second.renderer?.cpuScene as? SpheresScene, portrait !== b, portrait.time == time,
        second.session === live, (0..<3).map(portrait.center(at:)) == centers
    else {
        fail("Layout change reset the clock or reused stale projection")
    }
    second.stopAnimation()
    guard live == nil, second.session == nil else { fail("Final participant retained the live session") }
    let stoppedTick = world.tick
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
    guard world.tick == stoppedTick else { fail("A stopped live timer kept advancing the world") }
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
        for width in [15, 17] {
            let before = view.framesDrawn
            view.setFrameSize(CGSize(width: CGFloat(width) / scale, height: 20 / scale))
            view.animateOneFrame()
            view.animateOneFrame()
            guard (view.framesDrawn > before) == (width >= 16) else {
                fail("A supported/unsupported resize disagreed with frame publication")
            }
        }
        view.stopAnimation()
    }
}

checkSmallTargets()

private final class RetinaHUDWindow: NSWindow {
    override var backingScaleFactor: CGFloat { 2 }
}

private func checkNativeHUD() {
    Settings.scene = .aquarium
    Settings.hud = true
    Settings.showPerformance = true
    Settings.cellScale = .normal
    for backend in [RenderBackend.cpu, .gpu] {
        Settings.backend = backend
        guard let view = AsciineView(frame: CGRect(x: 0, y: 0, width: 520, height: 340), isPreview: false),
            let renderer = view.renderer,
            let panel = view.subviews.first?.layer?.sublayers?.first,
            let textLayer = panel.sublayers?.first as? CATextLayer
        else { fail("Missing native HUD layers.") }
        var normalCellWidth = 0
        for scale in [CellScale.normal, .denser] {
            Settings.cellScale = scale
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
            if scale == .denser {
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
    Settings.cellScale = .normal
    Settings.backend = .cpu
}

checkNativeHUD()
print("Native HUD font size, appearance, counters and profiler passed on CPU and GPU.")

private func checkMixedScaleHUD(layout: String, virtualSize: CGSize, previewWidth: CGFloat) {
    let fit = previewWidth / virtualSize.width
    let frame = CGRect(x: 0, y: 0, width: previewWidth, height: virtualSize.height * fit)
    let retinaScreen = NSScreen.screens.first { $0.backingScaleFactor == 2 }
    Settings.showPerformance = true
    Settings.cellScale = .denser
    defer {
        Settings.showPerformance = false
        Settings.cellScale = .normal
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
    let frames = view.framesDrawn
    let identities = Set(resized.traffic.cars.map(\.id))
    renderer.selectBackend(.gpu)
    view.animateOneFrame()
    guard view.framesDrawn > frames, renderer.rasterTextures != nil, resized.traffic.tick >= initial.traffic.tick
    else { fail("Switching to GPU did not render and advance the running street") }
    renderer.selectBackend(.cpu)
    view.animateOneFrame()
    guard renderer.cpuScene === resized, !identities.isDisjoint(with: resized.traffic.cars.map(\.id))
    else { fail("Switching back to CPU replaced the running fleet") }
    view.stopAnimation()
}

checkStreetReframe()

private func checkPathTracingLifetime() {
    Settings.scene = .spheres
    Settings.backend = .gpu
    Settings.technique = .pathTracing
    guard let view = AsciineView(frame: CGRect(x: 0, y: 0, width: 320, height: 200), isPreview: true),
        let renderer = view.renderer
    else { fail("Path tracing lifecycle requires a Metal device.") }
    if let reason = PathTracingUnavailable.check(renderer.device) { fail(reason.message) }

    func frame(_ view: AsciineView, expect technique: RenderTechnique) {
        let before = view.framesDrawn
        view.animateOneFrame()
        guard view.framesDrawn > before, view.renderedTechnique == technique.rawValue
        else { fail("The expected \(technique.title) frame did not reach the layer.") }
    }

    view.startAnimation()
    frame(view, expect: .pathTracing)
    for index in 0..<6 {
        weak var previous: PathTracer?
        previous = renderer.pathTracer
        Settings.cellScale = index.isMultiple(of: 2) ? .denser : .normal
        view.reloadOptions()
        view.setFrameSize(CGSize(width: 320 + 16 * index, height: 210))
        frame(view, expect: .pathTracing)
        guard previous == nil, renderer.pathTracer != nil else { fail("Trace resize retained its old viewport.") }

        weak var inactive: PathTracer?
        inactive = renderer.pathTracer
        Settings.technique = .rasterization
        view.reloadOptions()
        frame(view, expect: .rasterization)
        guard inactive == nil, renderer.rasterTextures != nil else { fail("Inactive path tracer was retained.") }

        Settings.technique = .pathTracing
        view.reloadOptions()
        frame(view, expect: .pathTracing)
        guard renderer.rasterTextures == nil else { fail("Inactive Metal raster grid was retained.") }
    }
    Settings.backend = .cpu
    view.reloadOptions()
    frame(view, expect: .rasterization)
    guard renderer.selection.fallbackReason == .backend, Settings.technique == .pathTracing
    else { fail("CPU fallback did not preserve and report the path-tracing request.") }
    Settings.backend = .gpu
    Settings.scene = .aquarium
    view.reloadOptions()
    frame(view, expect: .rasterization)
    guard renderer.selection.fallbackReason == .scene
    else { fail("Unsupported scene did not report its rasterization fallback.") }
    Settings.scene = .oceanDrive
    view.reloadOptions()
    frame(view, expect: .pathTracing)
    weak var stopped: PathTracer?
    stopped = renderer.pathTracer
    view.stopAnimation()
    guard stopped == nil else { fail("A retained thumbnail kept its trace history alive after stopping.") }
    view.startAnimation()
    frame(view, expect: .pathTracing)
    view.stopAnimation()

    func join(_ id: String) -> AsciineView {
        guard let participant = AsciineView(frame: CGRect(x: 0, y: 0, width: 640, height: 400), isPreview: false)
        else { fail("Could not create a shared path tracing view.") }
        participant.configureVirtualLayout("Tests/layouts/horizontal.json", displayID: id)
        participant.startAnimation()
        frame(participant, expect: .pathTracing)
        return participant
    }
    let first = join("display-1")
    let second = join("display-2")
    guard let world = first.session?.world as? SpheresWorld, first.session === second.session,
        let firstHistory = first.renderer?.pathTracer, let secondHistory = second.renderer?.pathTracer,
        firstHistory !== secondHistory
    else { fail("Spanning reused viewport state or created a second world.") }
    let tick = world.tick
    frame(first, expect: .pathTracing)
    frame(second, expect: .pathTracing)
    guard world.tick == tick else { fail("Rendering advanced the shared world.") }
    first.stopAnimation()
    guard first.renderer?.pathTracer == nil, second.renderer?.pathTracer === secondHistory
    else { fail("Removing one viewport affected the other tracer.") }
    second.configureVirtualLayout("Tests/layouts/portrait.json", displayID: "display-2")
    frame(second, expect: .pathTracing)
    guard second.renderer?.pathTracer !== secondHistory, second.session?.world === world, world.tick == tick
    else { fail("Layout changes kept stale tracing resources or reset the shared world.") }
    second.stopAnimation()
    print("Path tracing preview, reconfiguration, scene and backend fallback, and shared viewport lifetime passed.")
}
