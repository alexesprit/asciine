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

guard let isolatedHome = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
    Settings.file.path.hasPrefix(isolatedHome + "/"),
    URL(fileURLWithPath: isolatedHome).lastPathComponent.hasPrefix("lifecycle.")
else { fail("Run lifecycle checks through make test-host to isolate settings.") }
NSApplication.shared.setActivationPolicy(.prohibited)
checkLifetime(size: NSSize(width: 640, height: 400), thumbnail: false)
checkLifetime(size: NSSize(width: 320, height: 200), thumbnail: true)
print("CPU stop and same-size restart passed for full-size and thumbnail views.")

private func checkOptionsPreview() {
    NSApp.setActivationPolicy(.accessory)
    Settings.scene = .aquarium
    Settings.backend = .cpu
    Settings.denser = false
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
            guard Date() < deadline else { fail("Options preview failed to draw or update density") }
            if let expectedPitch {
                guard preview.renderer?.metrics.cellW == expectedPitch else { return }
                timer.invalidate()
                parent.endSheet(window)
                window.orderOut(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard !preview.isAnimating else { fail("Hidden Options kept the preview running") }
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
                    let density = controls.arrangedSubviews.compactMap({ $0 as? NSStackView })
                        .flatMap(\.arrangedSubviews).compactMap({ $0 as? NSPopUpButton })
                        .first(where: { $0.itemTitles == ["Normal", "Denser"] }),
                    let action = density.action
                else { fail("Missing Options preview renderer or density control") }
                expectedPitch = (before + 1) / 2
                density.selectItem(at: 1)
                NSApp.sendAction(action, to: density.target, from: density)
            }
        }
    }
    withExtendedLifetime(sheet) { NSApp.run() }
    NSApp.setActivationPolicy(.prohibited)
    Settings.denser = false
}

checkOptionsPreview()
print("Options preview started, applied density live and stopped when hidden.")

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
