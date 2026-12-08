import AppKit
import AsciineRenderToolSupport
import MetalKit
import simd
@testable import AsciineEngine

final class OceanAssetPreview {
    typealias ExperimentFactory =
        (RaytraceOptions, MTLDevice, (asset: OceanDriveTriangleAsset, lens: OceanDriveLens)?) throws ->
        RaytraceExperiment

    private enum Revision: Equatable {
        case missing
        case file(inode: UInt64, size: UInt64, modified: Date)

        init(_ url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                let inode = attributes[.systemFileNumber] as? NSNumber,
                let size = attributes[.size] as? NSNumber,
                let modified = attributes[.modificationDate] as? Date
            else {
                self = .missing
                return
            }
            self = .file(inode: inode.uint64Value, size: size.uint64Value, modified: modified)
        }
    }

    private let url: URL
    private let device: MTLDevice
    private let makeExperiment: ExperimentFactory
    private var options: RaytraceOptions
    private var requestedOptions: RaytraceOptions?
    private var lastRequestedCellScale: CellScale
    private var observed, handled: Revision?
    private var nextPoll = 0.0
    private var contents: Data?
    private var asset: OceanDriveTriangleAsset?
    private var experiment: RaytraceExperiment?
    private var previousDraw: CFTimeInterval?
    private var configurationChanged = false
    private(set) var lens: OceanDriveLens?
    private(set) var generation = 0
    private(set) var reloadMilliseconds = 0.0
    private var sourceProblem, configurationProblem: String?
    var problem: String? { sourceProblem ?? configurationProblem }

    var status: String {
        if let problem { return problem }
        guard let asset else { return "Waiting for \(url.lastPathComponent)" }
        let quality = options.cellScale.title
        let names: [RaytraceOptions.Mode: String] = [.cpu: "CPU", .raster: "Metal raster", .rt4: "Metal path tracing"]
        let mode = names[options.mode] ?? options.mode.rawValue.uppercased()
        return "\(url.lastPathComponent)  •  \(asset.mesh.triangles.count) triangles  •  \(mode)  •  \(quality)"
    }

    init(
        options: RaytraceOptions, url: URL, device: MTLDevice,
        makeExperiment: @escaping ExperimentFactory = RaytraceExperiment.init(options:device:inspection:)
    ) {
        self.options = options
        self.url = url
        self.device = device
        self.makeExperiment = makeExperiment
        lastRequestedCellScale = options.cellScale
    }

    func drag(dx: Float, dy: Float) {
        guard var lens else { return }
        let center = lens.eye + lens.direction
        let yaw = simd_quatf(angle: -dx * 0.012, axis: V3(0, 1, 0))
        let offset = yaw.act(lens.eye - center)
        let right = norm(simd_cross(-offset, V3(0, 1, 0)), V3(1, 0, 0))
        let rotated = simd_quatf(angle: dy * 0.012, axis: right).act(offset)
        let canPitch = abs(norm(rotated).y) < 0.995 || abs(rotated.y) < abs(offset.y)
        let next = canPitch ? rotated : offset
        lens.eye = center + next
        lens.direction = -next
        self.lens = lens
        configurationChanged = true
    }

    func zoom(_ delta: Float) {
        guard var lens else { return }
        lens.focalHeight = clampf(lens.focalHeight * exp(delta * 0.025), 0.05, 8)
        self.lens = lens
        configurationChanged = true
    }

    func key(_ key: String) {
        var requested = requestedOptions ?? options
        switch key {
        case "r": lens = asset?.inspectionLens()
        case "1": requested.mode = .cpu
        case "2": requested.mode = .raster
        case "3": requested.mode = .rt4
        case "d":
            let scales = CellScale.allCases
            let currentIndex = scales.firstIndex(of: lastRequestedCellScale)!
            lastRequestedCellScale = scales[(currentIndex + 1) % scales.count]
            requested.cellScale = lastRequestedCellScale
        default: return
        }
        requestedOptions = requested
        configurationChanged = true
    }

    func draw(into target: MTLTexture, drawable: MTLDrawable? = nil, now: CFTimeInterval) throws {
        let refreshed = refresh(target, now: now)
        if configurationChanged {
            configurationChanged = false
            let settings = requestedOptions ?? options
            requestedOptions = nil
            if let asset, let lens {
                do {
                    experiment = try prepare(asset, lens: lens, target: target, options: settings)
                    options = settings
                    configurationProblem = nil
                    // Retry a previously decoded file that the former technique could not prepare.
                    if sourceProblem != nil { handled = nil }
                } catch {
                    configurationProblem = error.localizedDescription
                }
            } else {
                options = settings
                handled = nil
            }
        }
        guard let experiment else { return }
        if !options.frozen, let previousDraw { experiment.scene.advanceLive(elapsed: now - previousDraw) }
        previousDraw = now
        if !refreshed || drawable != nil {
            try waitForRaytrace(experiment.draw(into: target, drawable: drawable))
        }
    }

    private func refresh(_ target: MTLTexture, now: CFTimeInterval) -> Bool {
        guard now >= nextPoll else { return false }
        nextPoll = now + 0.18
        let revision = Revision(url)
        // Require a stable directory entry across polls after the initial load.
        if let observed, revision != observed {
            self.observed = revision
            return false
        }
        observed = revision
        guard revision != handled else { return false }
        handled = revision
        let start = CACurrentMediaTime()
        do {
            let bytes = try Data(contentsOf: url)
            if bytes == contents {
                sourceProblem = nil
                return false
            }
            let candidate = try OceanDriveTriangleAsset(url: url, contents: bytes)
            let camera = lens ?? candidate.inspectionLens()
            let prepared = try prepare(candidate, lens: camera, target: target, options: options)
            experiment = prepared
            lens = camera
            asset = candidate
            contents = bytes
            sourceProblem = nil
            configurationProblem = nil
            previousDraw = nil
            generation += 1
            reloadMilliseconds = (CACurrentMediaTime() - start) * 1000
            return true
        } catch {
            sourceProblem = error.localizedDescription
            return false
        }
    }

    private func prepare(
        _ asset: OceanDriveTriangleAsset, lens: OceanDriveLens, target: MTLTexture, options: RaytraceOptions
    ) throws -> RaytraceExperiment {
        var settings = options
        if let experiment { settings.time = experiment.scene.time }
        let candidate = try makeExperiment(settings, device, (asset, lens))
        // Complete the first real frame before discarding the previous adapters or acceleration data.
        try waitForRaytrace(candidate.draw(into: target))
        return candidate
    }
}

private final class OceanAssetView: MTKView {
    var preview: OceanAssetPreview?

    override var acceptsFirstResponder: Bool { true }

    override func mouseDragged(with event: NSEvent) {
        preview?.drag(dx: Float(event.deltaX), dy: Float(event.deltaY))
    }

    override func scrollWheel(with event: NSEvent) {
        preview?.zoom(Float(event.scrollingDeltaY))
    }

    override func keyDown(with event: NSEvent) {
        if let key = event.charactersIgnoringModifiers?.lowercased() { preview?.key(key) }
    }
}

private final class OceanAssetWindow: NSObject, NSWindowDelegate, MTKViewDelegate {
    let preview: OceanAssetPreview
    let label: NSTextField
    let frameLimit: Int?
    private var frames = 0

    init(preview: OceanAssetPreview, label: NSTextField, frameLimit: Int?) {
        self.preview = preview
        self.label = label
        self.frameLimit = frameLimit
    }

    func mtkView(_: MTKView, drawableSizeWillChange _: CGSize) {}

    func draw(in view: MTKView) {
        autoreleasepool {
            guard let drawable = view.currentDrawable else { return }
            do {
                try preview.draw(into: drawable.texture, drawable: drawable, now: CACurrentMediaTime())
                label.stringValue = preview.status
                frames += 1
                if frames == frameLimit {
                    print(preview.status)
                    exit(preview.generation > 0 && preview.problem == nil ? 0 : 2)
                }
            } catch {
                label.stringValue = error.localizedDescription
            }
            label.toolTip = label.stringValue
        }
    }

    func windowWillClose(_: Notification) { NSApp.terminate(nil) }
}

func runOceanAssetPreview(_ options: RaytraceOptions, url: URL, device: MTLDevice) {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let width = options.pixels.width / options.scale, height = options.pixels.height / options.scale
    let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: width, height: height + 42),
        styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
    window.title = "Asciine Asset Preview"
    let content = NSView(frame: CGRect(x: 0, y: 0, width: width, height: height + 42))
    let view = OceanAssetView(frame: CGRect(x: 0, y: 42, width: width, height: height), device: device)
    view.autoResizeDrawable = false
    view.drawableSize = options.pixels
    view.preferredFramesPerSecond = options.windowFPS
    let preview = OceanAssetPreview(options: options, url: url, device: device)
    view.preview = preview
    let status = NSTextField(labelWithString: preview.status)
    status.lineBreakMode = .byTruncatingMiddle
    status.frame = CGRect(x: 10, y: 22, width: width - 20, height: 18)
    let help = NSTextField(
        labelWithString: "Drag to rotate · Scroll to zoom · R reset · 1 CPU · 2 Metal · 3 Trace · D character size")
    help.textColor = .secondaryLabelColor
    help.frame = CGRect(x: 10, y: 3, width: width - 20, height: 17)
    content.addSubview(view)
    content.addSubview(status)
    content.addSubview(help)
    let delegate = OceanAssetWindow(preview: preview, label: status, frameLimit: options.frames)
    view.delegate = delegate
    window.delegate = delegate
    window.contentView = content
    window.center()
    window.makeKeyAndOrderFront(nil)
    window.makeFirstResponder(view)
    if #available(macOS 14, *) {
        app.activate()
    } else {
        app.activate(ignoringOtherApps: true)
    }
    withExtendedLifetime((window, delegate)) { app.run() }
}

func checkOceanAssetPreview() throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw offscreenFailure("No Metal device is available.") }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("Preview.json")
    let format = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: 320, height: 200, mipmapped: false)
    format.storageMode = .shared
    format.usage = .renderTarget
    guard let target = device.makeTexture(descriptor: format) else {
        throw offscreenFailure("Cannot allocate preview target.")
    }

    func write(_ x: Float) throws {
        let json = """
            {"version":1,"kind":"street","vertices":[
            {"position":[0,0,0],"normal":[0,0,1]},
            {"position":[\(x),0,0],"normal":[0,0,1]},
            {"position":[0,1,0],"normal":[0,0,1]}],
            "triangles":[{"indices":[0,1,2],"material":0}],
            "materials":[{"finish":3,"pigment":[0.8,0.3,0.5]}],"surfaces":[]}
            """
        try Data(json.utf8).write(to: url, options: .atomic)
    }

    func pixels() -> [UInt8] {
        var result = [UInt8](repeating: 0, count: 320 * 200 * 4)
        target.getBytes(&result, bytesPerRow: 320 * 4, from: MTLRegionMake2D(0, 0, 320, 200), mipmapLevel: 0)
        return result
    }

    for mode in ["cpu", "raster", "rt4"] {
        try autoreleasepool {
            try write(1)
            let options = try RaytraceOptions([
                "--scene", "ocean-drive", "--asset", url.path, "--mode", mode, "--size", "320x200", "--freeze",
            ])
            weak var preparedExperiment: RaytraceExperiment?
            let preview = OceanAssetPreview(options: options, url: url, device: device) {
                settings, device, inspection in
                guard settings.cellScale != .quarter else { throw offscreenFailure("25% preview setup failed.") }
                let experiment = try RaytraceExperiment(options: settings, device: device, inspection: inspection)
                preparedExperiment = experiment
                return experiment
            }
            var time = 1.0
            func sample() throws {
                time += 0.25
                try preview.draw(into: target, now: time)
            }
            func observeReplacement() throws {
                try sample()
                try sample()
            }
            try sample()
            guard preview.generation == 1, preview.problem == nil else { throw offscreenFailure(preview.status) }
            preview.drag(dx: 12, dy: 4)
            preview.zoom(2)
            preview.key("d")
            try sample()
            let camera = preview.lens
            let before = pixels()
            try Data("invalid update".utf8).write(to: url, options: .atomic)
            try observeReplacement()
            guard preview.generation == 1, preview.problem?.contains("Preview.json") == true else {
                throw offscreenFailure("Invalid replacement did not retain the last good preview.")
            }
            try write(1.5)
            try observeReplacement()
            guard preview.generation == 2, preview.problem == nil,
                preview.lens?.eye == camera?.eye, preview.lens?.direction == camera?.direction,
                preview.lens?.focalHeight == camera?.focalHeight, preview.status.contains("75%"), pixels() != before
            else { throw offscreenFailure("Valid replacement did not preserve controls and update the image.") }

            try write(1.5)
            try observeReplacement()
            guard preview.generation == 2 else { throw offscreenFailure("Unchanged asset rebuilt after replacement.") }

            preview.key("d")
            try sample()
            guard preview.status.contains("50%"), let beforeFailure = preparedExperiment.map(ObjectIdentifier.init)
            else { throw offscreenFailure("Preview did not switch to 50%.") }
            preview.key("d")
            try sample()
            guard preview.problem == "25% preview setup failed.",
                preparedExperiment.map(ObjectIdentifier.init) == beforeFailure
            else {
                throw offscreenFailure("Failed character size change did not retain the last good preview.")
            }
            preview.key("d")
            try sample()
            guard preview.problem == nil, preview.status.contains("100%"),
                let recovered = preparedExperiment.map(ObjectIdentifier.init), recovered != beforeFailure
            else {
                throw offscreenFailure("Preview could not cycle past a failed character size.")
            }

            let allocated = device.currentAllocatedSize
            var times: [Double] = []
            for index in 0..<12 {
                try autoreleasepool {
                    try write(index.isMultiple(of: 2) ? 0.75 : 1.5)
                    try observeReplacement()
                    guard preview.generation == index + 3 else { throw offscreenFailure("Preview reload was dropped.") }
                    times.append(preview.reloadMilliseconds)
                }
            }
            let delta = Int64(device.currentAllocatedSize) - Int64(allocated)
            let median = times.sorted()[times.count / 2]
            print(
                String(
                    format: "Preview %@: %d rebuilds, median %.3f ms, Metal allocation delta %lld bytes.",
                    mode, times.count, median, delta))
        }
    }
}

extension OceanDriveTriangleAsset {
    func inspectionLens() -> OceanDriveLens {
        let extent = upper - lower
        let center = lower + extent / 2
        let radius = max(0.25, simd_length(extent) / 2)
        let flat = extent.y < 0.08 * max(extent.x, extent.z)
        // Keep large ground assets within the production grid's depth range.
        let distance = min(45, radius * 3)
        let offset = norm(flat ? V3(0, 1, 0.001) : V3(1, 0.55, 1.25)) * distance
        return OceanDriveLens(eye: center + offset, direction: -offset, focalHeight: 0.94 * distance / (radius * 3))
    }

    func makeScene(
        cols: Int, rows: Int, cellAspect: Float, seed: UInt64, lens: OceanDriveLens, ground: Bool = false
    ) throws -> OceanDriveScene {
        let traffic: OceanDriveTraffic?
        let cars: [OceanDriveGeometry.CarMesh]
        var model = mesh
        if let vehicle {
            // A stationary trip at the origin uses the same vehicle adapter as moving traffic.
            var settings = OceanDriveGeometry.trafficSettings
            settings.lanes = [TrafficLane(entry: 0, exit: 10, lateral: 0, arrivalTicks: nil)]
            settings.vehicleLengths = [vehicle.front - vehicle.rear]
            let car = StreetCar(
                id: 0, lane: 0, appearance: 0, length: settings.vehicleLengths[0], desiredSpeed: 0,
                distance: OceanDriveGeometry.nose, speed: 0)
            traffic = try OceanDriveTraffic(seed: seed, settings: settings, initial: [car])
            let radius = max(simd_length(simd_max(upper, -lower)), 0.25)
            var firstVertex = 0, firstTriangle = 0
            if ground {
                model = OceanDriveIndexedMesh()
                let side = max(4, radius * 2)
                model.appendQuad(
                    V3(-side, 0, side), V3(side, 0, side), V3(side, 0, -side), V3(-side, 0, -side),
                    material: .init(finish: .paving, pigment: rgb(63, 68, 100)), owner: 1)
                firstVertex = model.vertices.count
                firstTriangle = model.triangles.count
                model.append(mesh, owner: OceanDriveGeometry.firstCarOwner)
            }
            cars = [
                .init(
                    vertices: firstVertex..<model.vertices.count, triangles: firstTriangle..<model.triangles.count,
                    radius: radius, paint: rgb(238, 90, 109))
            ]
        } else {
            traffic = nil
            cars = []
        }
        let geometry = OceanDriveGeometry(mesh: model, carMeshes: cars, palms: palm.map { [$0] } ?? [])
        return OceanDriveScene(
            cols: cols, rows: rows, cellAspect: cellAspect, seed: seed, lens: lens, traffic: traffic,
            trafficEnabled: false, geometry: geometry)
    }
}
