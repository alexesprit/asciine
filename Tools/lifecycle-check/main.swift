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

NSApplication.shared.setActivationPolicy(.prohibited)
checkLifetime(size: NSSize(width: 640, height: 400), thumbnail: false)
checkLifetime(size: NSSize(width: 320, height: 200), thumbnail: true)
print("CPU stop and same-size restart passed for full-size and thumbnail views.")
