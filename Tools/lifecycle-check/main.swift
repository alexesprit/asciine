import AppKit
import AsciineHostUI
@testable import AsciineEngine

private var closeCaptureWindow: (() -> Void)?

private func fail(_ message: String) -> Never {
    closeCaptureWindow?()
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

private func checkRenderInspectorControl(in content: NSView, view: AsciineView) {
    guard
        let picker = allViews(content).compactMap({ $0 as? NSPopUpButton }).first(where: {
            $0.accessibilityLabel() == "Render inspection view"
        }),
        let menu = picker.menu,
        let ascii = picker.item(withTitle: "ASCII"),
        let packed = picker.item(withTitle: "Packed Cell RGB"),
        let normals = picker.itemArray.first(where: { $0.representedObject as? String == "shadingNormals" }),
        picker.titleOfSelectedItem == "ASCII"
    else { fail("Missing Inspector picker or incorrect initial view.") }
    let before = view.framesDrawn
    menu.performActionForItem(at: picker.index(of: packed))
    guard view.framesDrawn == before,
        view.renderInspectionDiagnostics()?["pending"] as? Bool == true
    else { fail("Inspector selection did not wait for the next frame.") }
    view.animateOneFrame()
    guard view.framesDrawn > before,
        view.renderInspectionDiagnostics()?["effectiveTitle"] as? String == "Packed Cell RGB"
    else { fail("Inspector picker did not present packed cell RGB.") }
    // Simulate the AppKit item states from a menu with three checkmarks.
    ascii.state = .on
    normals.state = .on
    menu.performActionForItem(at: picker.index(of: packed))
    guard picker.itemArray.filter({ $0.state == .on }) == [packed] else {
        fail("Inspector picker retained stale checkmarks.")
    }
    menu.performActionForItem(at: picker.index(of: ascii))
    view.animateOneFrame()
    guard view.renderInspectionDiagnostics()?["effectiveTitle"] as? String == "ASCII",
        picker.itemArray.filter({ $0.state == .on }) == [ascii]
    else { fail("Inspector picker did not restore ASCII as the only checked view.") }
    print("Development Inspector picker switching passed.")
}

private func checkLightingControls(in content: NSView, view: AsciineView) {
    func control<T: NSControl>(_ label: String, as _: T.Type) -> T? {
        allViews(content).compactMap { $0 as? T }.first { $0.accessibilityLabel() == label }
    }
    func send(_ control: NSControl) {
        guard let action = control.action, NSApp.sendAction(action, to: control.target, from: control)
        else { fail("Missing action for a Lighting control.") }
    }
    guard let picker = control("Lighting source", as: NSPopUpButton.self) else {
        fail("Missing Lighting source picker.")
    }
    picker.selectItem(withTitle: "Primary Directional")
    send(picker)
    guard let well = control("Directional color", as: NSColorWell.self), well.isEnabled,
        !well.isHiddenOrHasHiddenAncestor,
        let azimuth = control("Azimuth", as: NSSlider.self), !azimuth.isHiddenOrHasHiddenAncestor
    else { fail("Missing primary directional controls.") }
    well.color = NSColor(srgbRed: 0.5, green: 0.25, blue: 1, alpha: 1)
    send(well)
    func sources() -> [String: [String: Any]] {
        view.developmentLightingDiagnostics()["sources"] as? [String: [String: Any]] ?? [:]
    }
    guard let color = sources()["primary"]?["color"] as? [NSNumber], color.count == 3,
        abs(color[0].doubleValue - 0.5) < 1e-6, abs(color[1].doubleValue - 0.25) < 1e-6,
        abs(color[2].doubleValue - 1) < 1e-6
    else { fail("Spheres color well did not update the primary light's sRGB channels.") }
    picker.selectItem(withTitle: "Secondary Directional")
    send(picker)
    guard let enabled = control("Lighting enabled", as: NSButton.self), enabled.state == .off
    else { fail("Secondary directional light did not start disabled.") }
    enabled.state = .on
    send(enabled)
    guard sources()["secondary"]?["enabled"] as? Bool == true else { fail("Secondary light toggle did not apply.") }
    picker.selectItem(withTitle: "Environment")
    send(picker)
    guard azimuth.isHiddenOrHasHiddenAncestor,
        let sky = control("Sky low color", as: NSColorWell.self), !sky.isHiddenOrHasHiddenAncestor
    else { fail("Environment source did not show its gradient controls.") }
    guard let reset = allViews(content).compactMap({ $0 as? NSButton }).first(where: { $0.title == "Reset Lighting" })
    else { fail("Missing Reset Lighting button.") }
    send(reset)
    guard sources()["secondary"]?["enabled"] as? Bool == false else { fail("Lighting reset did not restore defaults.") }
    print("Development Spheres Lighting controls passed.")
}

private func checkMaterialModelControl(in content: NSView) {
    let popups = allViews(content).compactMap { $0 as? NSPopUpButton }
    guard let surface = popups.first(where: { $0.accessibilityLabel() == "Editable surface" }),
        let surfaceAction = surface.action,
        let picker = popups.first(where: { $0.accessibilityLabel() == "Reflection model" }),
        let menu = picker.menu,
        let authored = picker.item(withTitle: "Authored Default"),
        let diffuse = picker.item(withTitle: "Diffuse"),
        let ggx = picker.item(withTitle: "Isotropic GGX"),
        let mixed = picker.item(withTitle: "Diffuse + GGX")
    else { fail("Missing Materials pickers.") }
    NSApp.sendAction(surfaceAction, to: surface.target, from: surface)
    guard picker.isEnabled, picker.selectedItem === authored else {
        fail("Materials picker did not show the authored model.")
    }
    func visibleSliderLabels() -> Set<String> {
        Set(
            allViews(content).compactMap { view in
                guard let slider = view as? NSSlider, !slider.isHiddenOrHasHiddenAncestor else { return nil }
                return slider.accessibilityLabel()
            })
    }
    guard visibleSliderLabels().contains("Mirror p") else { fail("Missing authored mirror control.") }
    menu.performActionForItem(at: picker.index(of: ggx))
    guard picker.selectedItem === ggx else { fail("Materials picker did not select GGX.") }
    authored.state = .on
    diffuse.state = .on
    menu.performActionForItem(at: picker.index(of: ggx))
    guard picker.itemArray.filter({ $0.state == .on }) == [ggx] else {
        fail("Materials picker retained stale checkmarks.")
    }
    menu.performActionForItem(at: picker.index(of: mixed))
    guard picker.selectedItem === mixed, picker.itemArray.filter({ $0.state == .on }) == [mixed] else {
        fail("Materials picker did not select Diffuse + GGX.")
    }
    let labels = visibleSliderLabels()
    guard labels.isSuperset(of: ["Pigment R", "Roughness", "F0 R"]), !labels.contains("Mirror p")
    else { fail("Diffuse + GGX control visibility is incorrect.") }
    menu.performActionForItem(at: picker.index(of: authored))
    guard picker.selectedItem === authored, picker.itemArray.filter({ $0.state == .on }) == [authored] else {
        fail("Materials picker did not restore Authored Default as the only checked model.")
    }
    print("Development Materials picker switching passed.")
}

var arguments = Array(CommandLine.arguments.dropFirst())
var settingsOverride: String?
var runPathTracing = false
var runForeground = false
while !arguments.isEmpty {
    let arg = arguments.removeFirst()
    switch arg {
    case "--settings":
        guard !arguments.isEmpty else { fail("Missing path for --settings.") }
        settingsOverride = arguments.removeFirst()
    case "--path-tracing":
        runPathTracing = true
    case "--foreground":
        runForeground = true
    default:
        fail("Unknown lifecycle-check option \(arg).")
    }
}
guard !(runForeground && runPathTracing) else {
    fail("Use --foreground or --path-tracing separately. Foreground checks include the path-tracing Options sheet.")
}
let foregroundLock: FileHandle?
if runForeground {
    guard ProcessInfo.processInfo.environment["ASCIINE_FOREGROUND_AUTHORIZED"] == "1" else {
        fail("With the desktop owner's permission, run ASCIINE_FOREGROUND_AUTHORIZED=1 make test-foreground.")
    }
    do {
        foregroundLock = try acquireForegroundLock()
    } catch let error as POSIXError where error.code == .EWOULDBLOCK {
        fail("Another Asciine foreground test holds the desktop lock. Let that run finish before trying again.")
    } catch {
        fail("Could not acquire the Asciine foreground desktop lock: \(error.localizedDescription)")
    }
} else {
    foregroundLock = nil
}
guard let settingsOverride, !settingsOverride.isEmpty else {
    fail("Pass --settings PATH (or run via make test-host) to isolate lifecycle settings.")
}
if !runForeground {
    for name in [
        NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification,
        NSWindow.didBecomeMainNotification,
    ] {
        _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { notification in
            fail(
                "Non-interactive lifecycle check received unexpected AppKit notification \(notification.name.rawValue)."
            )
        }
    }
}
let configuredFile: URL
do {
    configuredFile = try Settings.configure(.custom(URL(fileURLWithPath: settingsOverride)))
} catch {
    fail("Could not configure isolated settings: \(error.localizedDescription)")
}
guard case .custom = Settings.environment, Settings.file == configuredFile else {
    fail("Lifecycle check requires an explicit custom settings context.")
}
guard AsciineView.hostLifecycle == .systemScreenSaver else {
    fail("Expected default HostLifecycle.systemScreenSaver before configuration.")
}
guard AsciineView.configureHostLifecycle(.standalone), AsciineView.hostLifecycle == .standalone else {
    fail("Could not configure standalone host lifecycle before view initialization.")
}
let app = NSApplication.shared
guard CGSessionCopyCurrentDictionary() != nil, !NSScreen.screens.isEmpty else {
    fail("Native lifecycle checks require a graphical login session.")
}
// Keep foreground windows in one activation policy. Switching through .prohibited
// between Options and the development controller can leave its window occluded.
let activationPolicy: NSApplication.ActivationPolicy = runForeground ? .regular : .prohibited
if app.activationPolicy() != activationPolicy { app.setActivationPolicy(activationPolicy) }
guard app.activationPolicy() == activationPolicy else {
    fail("Could not set the lifecycle check's AppKit activation policy to \(activationPolicy).")
}

private func verifyInactiveWindows() {
    guard NSApp.activationPolicy() == .prohibited, !NSApp.isActive, NSApp.keyWindow == nil, NSApp.mainWindow == nil,
        NSApp.windows.allSatisfy({ !$0.isVisible && !$0.isKeyWindow && !$0.isMainWindow })
    else { fail("Non-interactive lifecycle verification presented or focused an AppKit window.") }
    print("AppKit inactive; windows unordered and without focus.")
}

if runForeground {
    withExtendedLifetime(foregroundLock) {
        checkStandaloneWillStopIsolation()
        checkOptionsPreview()
        checkOptionsPreview(pathTracing: true)
        checkDevelopmentWindowLifecycle(foreground: true)
        print("Development window visibility, hide, minimize and close passed.")
        checkDevelopmentFlyCamera()
    }
    print("Foreground Options, development window lifecycle and fly-camera checks passed.")
    exit(0)
}
if runPathTracing {
    checkPathTracingLifetime()
    verifyInactiveWindows()
    exit(0)
}
checkLifetime(size: NSSize(width: 640, height: 400), thumbnail: false)
checkLifetime(size: NSSize(width: 320, height: 200), thumbnail: true)
print("CPU stop and same-size restart passed for full-size and thumbnail views.")

private func checkHostContextLock(settingsPath: String) {
    // Once a view has initialized, dynamic reconfiguration to a different context must be refused.
    guard !AsciineView.configureSettingsContext("development", path: nil),
        !AsciineView.configureHostLifecycle("systemScreenSaver"),
        AsciineView.configureSettingsContext("custom", path: settingsPath),
        AsciineView.configureHostLifecycle("standalone")
    else {
        fail("Post-init host/settings context lock did not enforce immutability or idempotency.")
    }
}

private func checkStandaloneWillStopIsolation() {
    guard let view = AsciineView(frame: CGRect(x: 0, y: 0, width: 640, height: 400), isPreview: false),
        let renderer = view.renderer
    else { fail("Could not initialize standalone view for willstop check.") }

    startCPUFrame(view, renderer: renderer)
    let before = view.framesDrawn
    DistributedNotificationCenter.default().postNotificationName(
        Notification.Name("com.apple.screensaver.willstop"),
        object: nil,
        userInfo: nil,
        deliverImmediately: true)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
    guard view.isAnimating, renderer.cpuScene != nil else {
        fail("Standalone view was stopped or discarded by com.apple.screensaver.willstop.")
    }
    view.animateOneFrame()
    guard view.framesDrawn > before else {
        fail("Standalone view stopped drawing after com.apple.screensaver.willstop.")
    }
    view.stopAnimation()
    print("Standalone willstop isolation passed.")
}

checkHostContextLock(settingsPath: settingsOverride)
print("Post-init context locking passed.")

private func checkOptionsPreview(pathTracing: Bool = false) {
    Settings.scene = pathTracing ? .spheres : .aquarium
    Settings.backend = pathTracing ? .gpu : .cpu
    Settings.technique = .rasterization
    Settings.cellScale = .normal
    let sheet = SettingsSheet()
    let window = sheet.prepare()
    guard let content = window.contentView, let preview = content.subviews.compactMap({ $0 as? AsciineView }).first
    else { fail("Options preview or controls missing") }
    let controls = sheet.controls.stack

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
    Settings.cellScale = .normal
    Settings.technique = .rasterization
    print("\(pathTracing ? "Path-traced" : "Raster") Options preview and teardown passed.")
}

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
    Settings.apply(["timeOfDay": "12:00"])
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

private func allViews(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(allViews)
}

private func checkOceanWeatherSidebar(in root: NSView, view: AsciineView) {
    let controls = allViews(root)
    guard
        let weather = controls.compactMap({ $0 as? NSPopUpButton }).first(where: {
            $0.itemTitles.contains("Heavy Rain") && $0.itemTitles.contains("Custom")
        }), let weatherAction = weather.action,
        let clouds = controls.compactMap({ $0 as? NSStackView }).first(where: { row in
            row.arrangedSubviews.contains { ($0 as? NSTextField)?.stringValue == "Clouds" }
        })?.arrangedSubviews.compactMap({ $0 as? NSSlider }).first,
        let cloudsAction = clouds.action
    else { fail("Development sidebar could not load the saver’s weather presets.") }

    weather.selectItem(withTitle: "Heavy Rain")
    NSApp.sendAction(weatherAction, to: weather.target, from: weather)
    view.animateOneFrame()
    let authored = WeatherOverride(preset: .heavyRain)
    guard let street = view.renderer?.cpuScene as? OceanDriveScene, street.weather.override == authored,
        clouds.doubleValue == authored.cloudCoverage.map(Double.init)
    else { fail("Sidebar did not display and apply the saver-authored Heavy Rain preset.") }

    clouds.doubleValue = 0.63
    NSApp.sendAction(cloudsAction, to: clouds.target, from: clouds)
    var expected = authored
    expected.cloudCoverage = 0.63
    guard weather.titleOfSelectedItem == "Custom", street.weather.override == expected else {
        fail("Editing the cloud slider changed another weather preset value.")
    }

    weather.selectItem(withTitle: "Dynamic")
    NSApp.sendAction(weatherAction, to: weather.target, from: weather)
    guard street.weather.override == nil else { fail("Dynamic weather did not clear the preset and slider overrides.") }
}

private func checkAquariumControls(
    in contentView: NSView, view: AsciineView, renderer: SceneRenderer, foreground: Bool,
    pump: (TimeInterval, () -> Bool) -> Void
) {
    guard let reef = renderer.cpuScene as? ReefScene,
        let settingsFile = Settings.file,
        let diagnosticSettings = try? Data(contentsOf: settingsFile),
        let backdrop = allViews(contentView).compactMap({ $0 as? NSSlider }).first(where: {
            $0.accessibilityLabel() == "Water gradient brightness"
        }), let backdropAction = backdrop.action,
        let direct = allViews(contentView).compactMap({ $0 as? NSSlider }).first(where: {
            $0.accessibilityLabel() == "Direct light"
        }), let directAction = direct.action,
        let reset = allViews(contentView).compactMap({ $0 as? NSButton }).first(where: {
            $0.title == "Reset Aquarium"
        })
    else { fail("Missing Aquarium diagnostic controls or settings snapshot.") }
    let defaultLight = reef.diagnostics
    guard defaultLight.directional == 4, defaultLight.sky == 0.18, defaultLight.sand == 2.4,
        defaultLight.keySide == 0.65, defaultLight.exposure == 0.8, defaultLight.sandRamp, direct.doubleValue == 4
    else { fail("Aquarium did not start with Grounded lighting.") }
    // The diagnostic timer is started by showAndStart in the foreground check.
    if foreground {
        pump(0.5) { !backdrop.isHiddenOrHasHiddenAncestor }
        guard !backdrop.isHiddenOrHasHiddenAncestor, direct.isHiddenOrHasHiddenAncestor else {
            fail("Aquarium diagnostics must show backdrop and hide path-tracing controls in raster.")
        }
    }
    view.applyDevelopmentPlayback(["paused": true])
    let pose = reef.time
    let camera = reef.cam
    let civilTime = reef.environment.seconds
    let backdropTop = reef.style.top
    backdrop.doubleValue = 0.5
    NSApp.sendAction(backdropAction, to: backdrop.target, from: backdrop)
    view.animateOneFrame()
    guard renderer.cpuScene === reef, reef.style.top == backdropTop * 0.5, reef.time == pose,
        reef.cam == camera, reef.environment.seconds == civilTime
    else { fail("Editing the Aquarium backdrop did not preserve the running scene.") }

    if PathTracingUnavailable.check(renderer.device) == nil {
        func drawDiagnosticFrame() {
            let before = view.framesDrawn
            view.animateOneFrame()
            pump(3) {
                if view.framesDrawn > before { return true }
                view.animateOneFrame()
                return view.framesDrawn > before
            }
            guard view.framesDrawn > before else {
                fail(
                    "Aquarium diagnostic frame did not draw (animating: \(view.isAnimating), technique: \(renderer.technique), setup failure: \(renderer.traceSetupFailure ?? "none"))."
                )
            }
        }

        view.applyDevelopmentPlayback(["paused": true, "renderTechnique": "path-tracing"])
        drawDiagnosticFrame()
        if foreground {
            pump(2) { !direct.isHiddenOrHasHiddenAncestor }
            guard !direct.isHiddenOrHasHiddenAncestor else { fail("Path-tracing controls did not appear.") }
        }
        guard let tracer = renderer.pathTracer else { fail("Aquarium path tracer did not start.") }
        direct.doubleValue = 0.5
        NSApp.sendAction(directAction, to: direct.target, from: direct)
        drawDiagnosticFrame()
        guard renderer.pathTracer === tracer, reef.time == pose,
            reef.diagnostics.directional == 0.5
        else {
            fail(
                "Aquarium light update failed (reused tracer: \(renderer.pathTracer === tracer), held pose: \(reef.time == pose), directional: \(reef.diagnostics.directional))."
            )
        }

        guard
            let exposure = allViews(contentView).compactMap({ $0 as? NSSlider }).first(where: {
                $0.accessibilityLabel() == "Exposure"
            }), let exposureAction = exposure.action, exposure.doubleValue == 0.8
        else {
            fail("Aquarium exposure did not start at the Grounded default.")
        }
        exposure.doubleValue = 1
        NSApp.sendAction(exposureAction, to: exposure.target, from: exposure)
        drawDiagnosticFrame()
        guard let replacement = renderer.pathTracer, replacement !== tracer, reef.diagnostics.exposure == 1,
            reef.time == pose, reef.cam == camera, reef.environment.seconds == civilTime
        else { fail("Editing Aquarium exposure did not rebuild the tracer while preserving playback.") }

        guard
            let waterOptics = allViews(contentView).compactMap({ $0 as? NSButton }).first(where: {
                $0.title == "Water optics"
            }), waterOptics.state == .on, !foreground || !waterOptics.isHiddenOrHasHiddenAncestor
        else { fail("Aquarium water optics should be on by default.") }
        waterOptics.performClick(nil)
        drawDiagnosticFrame()
        guard let bypass = renderer.pathTracer, bypass !== replacement, !bypass.hasVolumeRadiance,
            !reef.diagnostics.waterOptics, reef.time == pose,
            reef.cam == camera, reef.environment.seconds == civilTime
        else { fail("Disabling water optics did not redraw the paused scene without water scattering.") }
        waterOptics.performClick(nil)
        drawDiagnosticFrame()
        guard let restored = renderer.pathTracer, restored !== bypass, restored.hasVolumeRadiance,
            reef.diagnostics.waterOptics
        else { fail("Enabling water optics did not restore water scattering.") }
        waterOptics.performClick(nil)
    }

    reset.performClick(nil)
    guard reef.diagnostics == ReefRenderParameters(), reef.style.top == backdropTop,
        backdrop.doubleValue == 1, direct.doubleValue == 4,
        (try? Data(contentsOf: settingsFile)) == diagnosticSettings
    else { fail("Reset Aquarium did not restore production defaults or changed persisted settings.") }
    view.applyDevelopmentPlayback(nil)
}

private func checkDevelopmentWindowLifecycle(foreground: Bool) {
    Settings.scene = .aquarium
    Settings.backend = .cpu
    Settings.technique = .rasterization
    Settings.cellScale = .normal
    Settings.glyphStyle = .classic

    defer {
        Settings.scene = .aquarium
        Settings.backend = .cpu
        Settings.technique = .rasterization
        Settings.glyphStyle = .classic
    }

    guard let view = AsciineView(frame: CGRect(x: 0, y: 0, width: 960, height: 640), isPreview: false),
        let renderer = view.renderer,
        let settingsView = view.makeDevelopmentSettingsView() as? SettingsControlsView
    else { fail("Missing development host view or shared settings controls.") }

    let controller = DevelopmentWindowController(
        saverView: view,
        settingsView: settingsView,
        environmentLabel: "Development",
        terminateOnClose: false)
    let window = controller.window
    NSApp.delegate = controller
    defer { NSApp.delegate = nil }

    // 1. Initial maximized placement on target screen without entering fullscreen Space, and exactly one AsciineView.
    guard window.styleMask.contains(.resizable),
        window.collectionBehavior.contains(.fullScreenPrimary),
        !window.styleMask.contains(.fullScreen)
    else { fail("Development window has incorrect initial window style or fullscreen state.") }
    if let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first {
        let visible = screen.visibleFrame
        guard abs(window.frame.width - visible.width) <= 4,
            abs(window.frame.height - visible.height) <= 4
        else { fail("Development window did not open maximized to visibleFrame (\(window.frame) vs \(visible)).") }
    }
    func allAsciineViews(in root: NSView) -> [AsciineView] {
        var found: [AsciineView] = []
        if let saver = root as? AsciineView { found.append(saver) }
        for child in root.subviews { found.append(contentsOf: allAsciineViews(in: child)) }
        return found
    }
    guard let contentView = window.contentView else { fail("Development window has no contentView.") }
    let saverViews = allAsciineViews(in: contentView)
    guard saverViews.count == 1, saverViews[0] === view else {
        fail("Expected exactly one AsciineView in development window, found \(saverViews.count).")
    }
    guard !view.isAnimating else { fail("Development view started animating before window was shown.") }

    func pump(_ seconds: TimeInterval, until condition: () -> Bool = { false }) {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while Date() < deadline {
            if condition() { return }
            while let event = NSApp.nextEvent(
                matching: .any, until: Date(timeIntervalSinceNow: 0.02), inMode: .default, dequeue: true)
            {
                NSApp.sendEvent(event)
                NSApp.updateWindows()
                if condition() { return }
            }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
    }

    // 2. Show window and verify live animation starts.
    if foreground {
        controller.showAndStart()
    } else {
        window.contentView?.layoutSubtreeIfNeeded()
        view.startAnimation()
        view.animateOneFrame()
    }
    pump(1.5) { view.isAnimating && view.framesDrawn > 0 }
    guard view.isAnimating, view.framesDrawn > 0 else {
        fail(
            "Development window did not start animating (foreground=\(foreground), appActive=\(NSApp.isActive), appHidden=\(NSApp.isHidden), key=\(window.isKeyWindow), isAnimating=\(view.isAnimating), framesDrawn=\(view.framesDrawn), visible=\(window.isVisible), occluded=\(!window.occlusionState.contains(.visible)), bounds=\(view.bounds), canvas=\(view.subviews.first?.bounds ?? .zero), root=\(contentView.bounds))."
        )
    }
    let initialScene = renderer.cpuScene
    guard initialScene is ReefScene else { fail("Expected initial ReefScene in development window.") }

    checkRenderInspectorControl(in: contentView, view: view)
    checkAquariumControls(in: contentView, view: view, renderer: renderer, foreground: foreground, pump: pump)

    // 3. Live scene, backend, and technique switching through shared sidebar controls.
    let popups = settingsView.stack.arrangedSubviews
        .compactMap { $0 as? NSStackView }
        .flatMap(\.arrangedSubviews)
        .compactMap { $0 as? NSPopUpButton }
    guard let scenePopup = popups.first(where: { $0.itemTitles.contains("Spheres") }),
        let sceneAction = scenePopup.action,
        let backendPopup = popups.first(where: { $0.itemTitles.contains("GPU") }),
        let backendAction = backendPopup.action,
        let techniquePopup = popups.first(where: { $0.itemTitles == RenderTechnique.allCases.map(\.title) }),
        let techniqueAction = techniquePopup.action,
        let glyphPopup = popups.first(where: { $0.itemTitles == GlyphStyle.allCases.map(\.title) })
    else { fail("Missing expected settings popups in development sidebar.") }

    scenePopup.selectItem(withTitle: "Spheres")
    NSApp.sendAction(sceneAction, to: scenePopup.target, from: scenePopup)
    view.animateOneFrame()
    guard Settings.scene == .spheres, let spheresScene = renderer.cpuScene as? SpheresScene,
        spheresScene !== initialScene
    else { fail("Sidebar scene switch did not update persisted settings or live scene.") }

    func aquariumControlsHidden() -> Bool {
        allViews(contentView).compactMap { $0 as? NSSlider }.first {
            $0.accessibilityLabel() == "Water gradient brightness"
        }?.isHiddenOrHasHiddenAncestor == true
    }
    if foreground {
        pump(0.5, until: aquariumControlsHidden)
        guard aquariumControlsHidden() else { fail("Spheres showed Aquarium controls.") }
    }
    guard view.aquariumDiagnosticSummary() == nil,
        view.timeOfDayDiagnosticSummary() == nil
    else { fail("Spheres exposed Aquarium or civil-time controls.") }

    // 4. Simulation restart replaces scene while preserving persisted settings.
    controller.restartSimulation()
    guard renderer.cpuScene == nil else { fail("restartSimulation() did not release active CPU scene.") }
    view.animateOneFrame()
    guard let restartedScene = renderer.cpuScene as? SpheresScene, restartedScene !== spheresScene,
        Settings.scene == .spheres
    else { fail("restartSimulation() did not recreate scene cleanly.") }

    // 5. Switch to GPU backend and (when supported) path tracing, verifying live renderers.
    backendPopup.selectItem(withTitle: "GPU")
    NSApp.sendAction(backendAction, to: backendPopup.target, from: backendPopup)
    let beforeGPU = view.framesDrawn
    view.animateOneFrame()
    guard Settings.backend == .gpu, renderer.backend == .gpu, view.framesDrawn > beforeGPU else {
        fail("Sidebar backend switch did not render on GPU.")
    }
    if PathTracingUnavailable.check(renderer.device) == nil {
        techniquePopup.selectItem(withTitle: RenderTechnique.pathTracing.title)
        NSApp.sendAction(techniqueAction, to: techniquePopup.target, from: techniquePopup)
        let beforePT = view.framesDrawn
        view.animateOneFrame()
        guard Settings.technique == .pathTracing, view.renderedTechnique == RenderTechnique.pathTracing.rawValue,
            view.framesDrawn > beforePT
        else { fail("Sidebar technique switch did not engage Metal path tracing.") }
        checkMaterialModelControl(in: contentView)
        checkLightingControls(in: contentView, view: view)
        techniquePopup.selectItem(withTitle: RenderTechnique.rasterization.title)
        NSApp.sendAction(techniqueAction, to: techniquePopup.target, from: techniquePopup)
        view.animateOneFrame()
        guard view.renderedTechnique == RenderTechnique.rasterization.rawValue, renderer.pathTracer == nil else {
            fail("Switching back to rasterization did not release path tracer.")
        }
    }

    // 6. Unified glyph-style cycling updates Settings, sidebar popup, and renderer together.
    controller.cycleGlyphStyle()
    view.animateOneFrame()
    guard Settings.glyphStyle == .blocks, glyphPopup.titleOfSelectedItem == GlyphStyle.blocks.title,
        renderer.glyphStyle == .blocks
    else { fail("Development glyph-style cycle did not keep settings, sidebar, and renderer in sync.") }

    // 7. Sidebar hide/restore and narrow resize without ambiguous layout, updating drawable backing size.
    backendPopup.selectItem(withTitle: "CPU")
    NSApp.sendAction(backendAction, to: backendPopup.target, from: backendPopup)
    scenePopup.selectItem(withTitle: "Ocean Drive")
    NSApp.sendAction(sceneAction, to: scenePopup.target, from: scenePopup)
    view.animateOneFrame()
    if foreground {
        pump(0.5, until: aquariumControlsHidden)
        guard aquariumControlsHidden() else { fail("Ocean Drive showed Aquarium controls.") }
    }
    checkOceanWeatherSidebar(in: contentView, view: view)
    guard view.aquariumDiagnosticSummary() == nil,
        view.timeOfDayDiagnosticSummary() != nil
    else { fail("Ocean Drive exposed Aquarium controls or lost its civil-time controls.") }
    scenePopup.selectItem(withTitle: "Spheres")
    NSApp.sendAction(sceneAction, to: scenePopup.target, from: scenePopup)
    backendPopup.selectItem(withTitle: "GPU")
    NSApp.sendAction(backendAction, to: backendPopup.target, from: backendPopup)

    let saverWidthWithSidebar = view.frame.width
    controller.toggleSidebar()
    guard !controller.isSidebarVisible, !contentView.hasAmbiguousLayout,
        view.frame.width > saverWidthWithSidebar + 250
    else { fail("Hiding sidebar did not expand saver view cleanly without layout ambiguity.") }
    view.animateOneFrame()
    let expectedBacking = view.convertToBacking(view.bounds).size
    guard abs(renderer.targetSize.width - expectedBacking.width.rounded()) <= 1,
        abs(renderer.targetSize.height - expectedBacking.height.rounded()) <= 1
    else { fail("Drawable targetSize \(renderer.targetSize) did not track resized backing size \(expectedBacking).") }

    // Resize to minimum window size and restore sidebar.
    window.setFrame(
        NSRect(origin: window.frame.origin, size: window.minSize), display: true)
    controller.toggleSidebar()
    guard controller.isSidebarVisible, !contentView.hasAmbiguousLayout, view.frame.width >= 540 else {
        fail("Restoring sidebar at narrow minSize violated layout constraints.")
    }
    view.animateOneFrame()

    if foreground {
        // 8. Real occlusion (orderOut) stops animation and freezes frame count; re-showing resumes.
        window.orderOut(nil)
        pump(0.5) { !view.isAnimating }
        guard !view.isAnimating, renderer.cpuScene == nil, renderer.pathTracer == nil else {
            fail("Ordering development window out did not stop animation or release resources.")
        }
        let frozenAfterOrderOut = view.framesDrawn
        pump(0.15)
        guard view.framesDrawn == frozenAfterOrderOut else { fail("Hidden development window kept drawing frames.") }

        controller.showAndStart()
        pump(1.0) { view.isAnimating && view.framesDrawn > frozenAfterOrderOut }
        guard view.isAnimating, view.framesDrawn > frozenAfterOrderOut else {
            fail("Development window did not resume drawing after becoming visible again.")
        }

        // 9. App hide / unhide pauses and resumes animation.
        NSApp.hide(nil)
        pump(1) { NSApp.isHidden && !view.isAnimating }
        guard NSApp.isHidden, !view.isAnimating else { fail("Hiding the app did not stop development animation.") }
        let frozenWhileHidden = view.framesDrawn
        pump(0.15)
        guard view.framesDrawn == frozenWhileHidden else { fail("Hidden app kept drawing frames.") }
        NSApp.unhide(nil)
        pump(1) { !NSApp.isHidden && view.isAnimating && view.framesDrawn > frozenWhileHidden }
        guard !NSApp.isHidden, view.isAnimating, view.framesDrawn > frozenWhileHidden else {
            fail("Unhiding the app did not resume development animation.")
        }

        // 10. Real window miniaturize / deminiaturize pauses and resumes animation.
        window.miniaturize(nil)
        pump(1.5) { window.isMiniaturized && !view.isAnimating }
        guard window.isMiniaturized, !view.isAnimating else {
            fail("Miniaturizing development window did not pause animation.")
        }
        let frozenWhileMinimized = view.framesDrawn
        pump(0.15)
        guard view.framesDrawn == frozenWhileMinimized else {
            fail("Minimized development window kept drawing frames.")
        }
        window.deminiaturize(nil)
        pump(1.5) { !window.isMiniaturized && view.isAnimating && view.framesDrawn > frozenWhileMinimized }
        guard !window.isMiniaturized, view.isAnimating, view.framesDrawn > frozenWhileMinimized else {
            fail("Deminiaturizing development window did not resume animation.")
        }

        // 11. Closing the window stops animation and releases resources cleanly.
        window.performClose(nil)
    } else {
        verifyInactiveWindows()
        window.close()
    }
    pump(0.5) { !view.isAnimating }
    guard !view.isAnimating, renderer.cpuScene == nil, renderer.pathTracer == nil else {
        fail("Closing development window did not stop animation or release resources.")
    }

    // 12. Persistent development settings survive across a fresh window launch.
    guard let secondView = AsciineView(frame: CGRect(x: 0, y: 0, width: 960, height: 640), isPreview: false),
        let secondControls = secondView.makeDevelopmentSettingsView() as? SettingsControlsView
    else { fail("Could not initialize second development launch.") }
    let secondController = DevelopmentWindowController(
        saverView: secondView,
        settingsView: secondControls,
        environmentLabel: "Development",
        terminateOnClose: false)
    let secondPopups = secondControls.stack.arrangedSubviews
        .compactMap { $0 as? NSStackView }
        .flatMap(\.arrangedSubviews)
        .compactMap { $0 as? NSPopUpButton }
    let secondScenePopup = secondPopups.first(where: { $0.itemTitles.contains("Spheres") })
    let secondBackendPopup = secondPopups.first(where: { $0.itemTitles.contains("GPU") })
    let secondGlyphPopup = secondPopups.first(where: { $0.itemTitles == GlyphStyle.allCases.map(\.title) })
    guard secondScenePopup?.titleOfSelectedItem == "Spheres",
        secondBackendPopup?.titleOfSelectedItem == "GPU",
        secondGlyphPopup?.titleOfSelectedItem == GlyphStyle.blocks.title
    else { fail("Persisted development settings were not restored on second window launch.") }
    secondController.window.close()
}

checkDevelopmentWindowLifecycle(foreground: false)
verifyInactiveWindows()
print("Unordered development window sidebar, resize, renderer changes, close and persistence passed.")

private func checkDevelopmentFlyCamera() {
    final class KeyProbe: NSView {
        var deliveredKeys: [(key: String, timestamp: CGEventTimestamp)] = []
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { record(event, phase: "down") }
        override func keyUp(with event: NSEvent) { record(event, phase: "up") }
        private func record(_ event: NSEvent, phase: String) {
            guard let timestamp = event.cgEvent?.timestamp else { fail("Missing keyboard event timestamp.") }
            deliveredKeys.append(("\(phase):\(event.keyCode)", timestamp))
        }
    }
    Settings.scene = .aquarium
    Settings.backend = .cpu
    Settings.technique = .rasterization
    guard let view = AsciineView(frame: CGRect(x: 0, y: 0, width: 960, height: 640), isPreview: false) else {
        fail("Missing fly-camera preview.")
    }
    let controller = DevelopmentWindowController(
        saverView: view, settingsView: view.makeDevelopmentSettingsView(), environmentLabel: "Ephemeral",
        terminateOnClose: false)
    let window = controller.window
    NSApp.delegate = controller
    defer { NSApp.delegate = nil }
    let probe = KeyProbe(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    window.contentView?.addSubview(probe)
    closeCaptureWindow = { window.close() }
    defer { closeCaptureWindow?(); closeCaptureWindow = nil }
    let focusTarget = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled], backing: .buffered,
        defer: false)
    focusTarget.isReleasedWhenClosed = false
    focusTarget.center()
    defer { focusTarget.close() }
    controller.showAndStart()
    var dispatchedKeys: Set<CGEventTimestamp> = []
    func pump(_ seconds: TimeInterval = 2, until condition: () -> Bool) {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !condition(), Date() < deadline {
            if let event = NSApp.nextEvent(
                matching: .any, until: Date(timeIntervalSinceNow: 0.005), inMode: .default, dequeue: true)
            {
                NSApp.sendEvent(event)
                if (event.type == .keyDown || event.type == .keyUp), let timestamp = event.cgEvent?.timestamp {
                    dispatchedKeys.insert(timestamp)
                }
            }
            view.animateOneFrame()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }
    }
    func button(_ title: String) -> NSButton {
        guard let root = window.contentView,
            let button = allViews(root).compactMap({ $0 as? NSButton }).first(where: { $0.title == title })
        else { fail("Missing \(title) control.") }
        return button
    }
    @discardableResult
    func key(_ code: UInt16, type: NSEvent.EventType) -> CGEventTimestamp {
        let characters = [13: "w", 49: " ", 35: "p", 15: "r", 53: "\u{1b}"][code]!
        guard
            let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false, keyCode: code)
        else { fail("Could not create fly-camera key event.") }
        guard let timestamp = event.cgEvent?.timestamp else { fail("Missing synthetic keyboard timestamp.") }
        NSApp.postEvent(event, atStart: false)
        return timestamp
    }
    func armCamera() {
        let fly = button("Fly Camera")
        // The scene can draw before the controller's diagnostic timer refreshes the checkbox.
        pump { fly.isEnabled }
        guard fly.isEnabled else { fail("Fly Camera did not become available.") }
        if fly.state == .off { fly.performClick(nil) }
        guard fly.state == .on else { fail("Fly Camera could not be armed.") }
    }
    func capture() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let fly = button("Fly Camera")
        pump { window.isKeyWindow && NSApp.isActive }
        guard window.isKeyWindow, NSApp.isActive, fly.isEnabled, fly.state == .on,
            !window.acceptsMouseMovedEvents
        else {
            fail("Fly-camera capture requires an active, key development window with Fly Camera armed.")
        }
        let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        guard
            let click = NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)
        else { fail("Could not create viewport click.") }
        NSApp.postEvent(click, atStart: false)
        pump { window.acceptsMouseMovedEvents }
        guard window.acceptsMouseMovedEvents else {
            fail(
                "Viewport click did not capture fly-camera input: key=\(window.isKeyWindow), appActive=\(NSApp.isActive), fly=\(button("Fly Camera").state.rawValue), enabled=\(button("Fly Camera").isEnabled), diagnostics=\(view.developmentCameraDiagnostics())."
            )
        }
    }
    func copyPose(expected: String) {
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        guard let items = pasteboard.pasteboardItems else { fail("Could not read the pasteboard before copying.") }
        let original = items.map { source in
            let copy = NSPasteboardItem()
            for type in source.types {
                guard let data = source.data(forType: type), copy.setData(data, forType: type) else {
                    fail(
                        "Could not preserve pasteboard representation \(type.rawValue) before copying the camera pose.")
                }
            }
            return copy
        }
        guard pasteboard.changeCount == before else { fail("The pasteboard changed while saving its contents.") }
        button("Copy Camera Pose").performClick(nil)
        // The Copy action clears the pasteboard once, then writes into that ownership generation.
        let written = before + 1
        guard pasteboard.changeCount == written, pasteboard.string(forType: .string) == expected else {
            fail("The Copy action did not leave the expected camera instruction on the pasteboard.")
        }
        // Reading a representation can give another process time to take ownership.
        guard pasteboard.changeCount == written else { return }
        let restored = pasteboard.clearContents()
        guard restored == written + 1, pasteboard.changeCount == restored else { return }
        if !original.isEmpty, !pasteboard.writeObjects(original) {
            fail("Could not restore the saved pasteboard representations.")
        }
    }
    for choice in SceneChoice.allCases {
        Settings.scene = choice
        controller.restartSimulation()
        view.applyDevelopmentPlayback(["paused": true])
        pump {
            view.renderer?.cpuScene != nil && button("Fly Camera").isEnabled
        }
        guard let sceneRenderer = view.renderer, let scene = sceneRenderer.cpuScene else {
            fail(
                "Missing \(choice) camera scene: animating=\(view.isAnimating), frames=\(view.framesDrawn), backend=\(view.renderedBackend ?? "none"), technique=\(view.renderedTechnique ?? "none")."
            )
        }
        let authored = scene.cam
        let time = scene.time
        armCamera()
        capture()
        guard window.makeFirstResponder(probe), window.firstResponder === probe else {
            fail("Could not install the keyboard routing probe.")
        }
        probe.deliveredKeys.removeAll()
        // Non-camera keys are intentionally forwarded; desktop input can also arrive here.
        let forwarded = [UInt16(49), 35, 15].flatMap {
            [key($0, type: .keyDown), key($0, type: .keyUp)]
        }
        let movementDown = key(13, type: .keyDown)
        pump { scene.cam.pos != authored.pos || !window.acceptsMouseMovedEvents }
        let movementUp = key(13, type: .keyUp)
        pump { dispatchedKeys.contains(movementUp) }
        guard dispatchedKeys.contains(movementUp), scene.cam.pos != authored.pos, scene.time == time,
            window.acceptsMouseMovedEvents
        else {
            fail("Fly camera did not move independently of paused playback in \(choice).")
        }
        let escape = key(53, type: .keyDown)
        pump { dispatchedKeys.contains(escape) }
        // AppKit round-trips integer CG timestamps, not the original floating-point seconds.
        let consumed = Set([movementDown, movementUp, escape])
        let leaked = probe.deliveredKeys.filter { consumed.contains($0.timestamp) }
        guard leaked.isEmpty else {
            fail("Captured WASD/Escape leaked to the normal responder in \(choice): \(leaked).")
        }
        let delivered = Set(probe.deliveredKeys.map(\.timestamp))
        guard delivered.isSuperset(of: forwarded) else {
            fail(
                "Unrelated Space/P/R keys did not reach the normal responder in \(choice): posted=\(forwarded), delivered=\(probe.deliveredKeys)."
            )
        }
        guard dispatchedKeys.contains(escape), !window.acceptsMouseMovedEvents else {
            fail("The posted Escape event did not release camera capture.")
        }
        let instructionToCopy = CameraPose(scene.cam).instruction(scene: choice)
        guard instructionToCopy.contains(choice.rawValue) else { fail("Camera instruction omits the scene name.") }
        copyPose(expected: instructionToCopy)
        capture()
        let beforeFocusLoss = scene.cam.pos
        key(13, type: .keyDown)
        pump { scene.cam.pos != beforeFocusLoss || !window.acceptsMouseMovedEvents }
        guard scene.cam.pos != beforeFocusLoss, window.acceptsMouseMovedEvents else {
            fail("Camera was not moving under capture before the focus-loss check.")
        }
        // Transfer native key-window status without activating another application.
        focusTarget.makeKeyAndOrderFront(nil)
        pump { focusTarget.isKeyWindow && !window.isKeyWindow }
        guard focusTarget.isKeyWindow, !window.isKeyWindow, !window.acceptsMouseMovedEvents else {
            fail("Native focus transfer did not release camera capture.")
        }
        focusTarget.orderOut(nil)
        let released = scene.cam
        let beforeReleaseFrames = view.framesDrawn
        pump { view.framesDrawn > beforeReleaseFrames }
        guard view.framesDrawn > beforeReleaseFrames, scene.cam == released else {
            fail("Camera did not draw with cleared movement after focus loss.")
        }
        let techniques =
            PathTracingUnavailable.check(sceneRenderer.device) == nil
            ? ["raster", "path-tracing"] : ["raster"]
        let instruction = view.developmentCameraInstruction()
        for technique in techniques {
            let frames = view.framesDrawn
            view.applyDevelopmentPlayback(["paused": true, "renderTechnique": technique])
            let expected = technique == "raster" ? RenderTechnique.rasterization : .pathTracing
            pump { view.framesDrawn > frames && view.renderedTechnique == expected.rawValue }
            guard view.developmentCameraInstruction() == instruction, scene.cam == released,
                view.renderedBackend == "gpu", view.framesDrawn > frames,
                view.renderedTechnique == expected.rawValue
            else { fail("Renderer switch lost the fly-camera framing in \(choice).") }
        }
        view.applyDevelopmentPlayback(["paused": true])
        button("Reset Camera").performClick(nil)
        pump { scene.cam == authored && view.developmentCameraInstruction() == nil }
        guard scene.cam == authored, view.developmentCameraInstruction() == nil else {
            fail("Reset Camera did not restore authored framing for \(choice).")
        }
        print("\(choice.rawValue) fly-camera routing, capture release, reset and clipboard passed.")
    }
    armCamera()
    capture()
    controller.restartSimulation()
    guard !window.acceptsMouseMovedEvents else { fail("Restarting the scene did not release camera capture.") }
    armCamera()
    capture()
    window.close()
    closeCaptureWindow = nil
    guard !window.acceptsMouseMovedEvents, !view.isAnimating else {
        fail("Closing the window did not release camera capture and stop animation.")
    }
    print("Fly-camera capture cleanup on restart and close passed.")
}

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
    frame(view, expect: .pathTracing)
    guard renderer.selection.fallbackReason == nil
    else { fail("Aquarium did not activate Metal path tracing.") }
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
