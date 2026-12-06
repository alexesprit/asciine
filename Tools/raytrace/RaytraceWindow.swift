import AppKit
import MetalKit
@testable import AsciineEngine

private final class RaytraceWindowDelegate: NSObject, MTKViewDelegate, NSWindowDelegate {
    let experiment: RaytraceExperiment
    let options: RaytraceOptions
    private var previous = CACurrentMediaTime()
    private var submitted = 0
    private var completed = 0
    private var firstCompletion: CFTimeInterval?
    private var lastCompletion: CFTimeInterval?
    private var presentationCallbacks = 0
    private var presentationTimes: [CFTimeInterval] = []

    init(_ options: RaytraceOptions, experiment: RaytraceExperiment) {
        self.options = options
        self.experiment = experiment
    }

    func mtkView(_: MTKView, drawableSizeWillChange _: CGSize) {}

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable else { return }
        let now = CACurrentMediaTime()
        if !options.frozen { experiment.scene.advanceLive(elapsed: now - previous) }
        previous = now
        do {
            if options.frames != nil {
                drawable.addPresentedHandler { [weak self] drawable in
                    let time = drawable.presentedTime
                    DispatchQueue.main.async { self?.recordPresentation(time) }
                }
            }
            let command = try experiment.draw(into: drawable.texture, drawable: drawable)
            submitted += 1
            if options.frames != nil {
                try waitForRaytrace(command)
                completed += 1
                let time = CACurrentMediaTime()
                if firstCompletion == nil { firstCompletion = time }
                lastCompletion = time
            }
            if options.frames == submitted {
                view.isPaused = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
                    self?.finish()
                }
            }
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private func recordPresentation(_ time: CFTimeInterval) {
        presentationCallbacks += 1
        if time > 0 { presentationTimes.append(time) }
        finishIfComplete()
    }

    private func finishIfComplete() {
        if completed == options.frames && presentationCallbacks == options.frames { finish() }
    }

    func finish() {
        let times = presentationTimes.sorted()
        let seconds = (times.last ?? 0) - (times.first ?? 0)
        let displayFPS = seconds > 0 ? String(format: "%.2f", Double(times.count - 1) / seconds) : "n/a"
        let completionSpan = (lastCompletion ?? 0) - (firstCompletion ?? 0)
        let completionFPS = completionSpan > 0 ? Double(completed - 1) / completionSpan : 0
        print(
            "submitted=\(submitted) gpu_completed=\(completed) presentation_callbacks=\(presentationCallbacks) "
                + "display_presented=\(times.count) "
                + String(format: "completion_fps=%.2f", completionFPS) + " display_fps=\(displayFPS)")
        exit(completed == options.frames ? 0 : 1)
    }

    func windowWillClose(_: Notification) { NSApp.terminate(nil) }
}

func runRaytraceWindow(_ options: RaytraceOptions, experiment: RaytraceExperiment, device: MTLDevice) {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let size = CGSize(width: options.pixels.width / options.scale, height: options.pixels.height / options.scale)
    let rect = CGRect(origin: .zero, size: size)
    let window = NSWindow(
        contentRect: rect, styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    window.title = "Asciine • \(experiment.scene.debugDescription) \(options.mode.rawValue)"
    window.center()
    let view = MTKView(frame: rect, device: device)
    view.autoResizeDrawable = false
    view.drawableSize = options.pixels
    view.preferredFramesPerSecond = options.windowFPS
    let delegate = RaytraceWindowDelegate(options, experiment: experiment)
    view.delegate = delegate
    window.delegate = delegate
    window.contentView = view
    window.makeKeyAndOrderFront(nil)
    if let frames = options.frames {
        DispatchQueue.main.asyncAfter(deadline: .now() + 10 + Double(frames) / 15) { [weak delegate] in
            delegate?.finish()
        }
    }
    if #available(macOS 14, *) {
        app.activate()
    } else {
        app.activate(ignoringOtherApps: true)
    }
    withExtendedLifetime((window, delegate)) { app.run() }
}
