import Metal
import simd
@testable import AsciineEngine

func checkPathTrace() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
        throw offscreenFailure("The ray tracing check requires a real Metal device.")
    }
    let settings = PathTracingSettings(sampling: RaytraceSampling(samples: 1), diagnostics: true)
    let size = CGSize(width: 165, height: 110)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let pass = try traceFixturePass(size, device: device)
    let scene = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2)
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols
    var camera = Camera(
        pos: V3(0, 2, 0), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: V3(0, -1, 0),
        focal: 12, aspect: 2, cx: Float(grid.cols) / 2, cy: Float(grid.rows) / 2)
    let vertices = [V3(-2, 0, -2), V3(-2, 0, 4), V3(4, 0, -2)].map {
        TraceVertex(position: $0, normal: V3(0, 1, 0))
    }
    let mesh = TraceMesh(vertices: vertices, indices: [0, 1, 2], faces: [TraceFace()])
    let ambient = V3(0.2, 0.1, 0.05)
    var light = TraceLighting(
        direction: V3(0, 1, 0), skyLow: ambient, skyHigh: ambient, directional: V3(repeating: 0.42))
    let pigment = V3(0.6, 0.3, 0.1)
    let otherPigment = V3(0, 0.3, 0.6)
    let materials = [
        TraceMaterial(pigment: pigment),
        TraceMaterial(pigment: otherPigment),
    ]
    // Neutral sky keeps the light-to-pigment ratio exactly below a glyph threshold.
    light.skyLow = V3(repeating: 0.2)
    light.skyHigh = light.skyLow
    var original = TraceInstance(
        mesh: 0, tag: 0x102, materialBase: 0, translation: .zero,
        linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: 7)
    var instances = [original]
    var input = TraceScene(
        meshes: [mesh], materials: materials, instanceCapacity: 2, instances: { instances }, lighting: { light })
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let tracer = try renderer.makePathTracer(input: input, settings: settings)

    func draw(_ camera: Camera, using activeTracer: PathTracer = tracer) throws -> TraceFixtureReadback {
        try waitForRaytrace(
            renderer.drawTrace(activeTracer, camera: camera, style: scene.style, pass: pass, present: nil))
        return try TraceFixtureReadback(readTraceDiagnostics(activeTracer, device: device))
    }

    let first = try draw(camera)
    try traceCheck(first.tag(center) == 0x102 && abs(first.depth(center) - 2) < 0.0001, "Perspective center ray")
    try traceCheck(error(first.rgb(center), pigment * 0.62) < 0.0001, "Diffuse directional and constant-sky radiance")
    let repeated = try draw(camera)
    try traceCheck(first.layers == repeated.layers, "Deterministic constant-radiance fixture")

    light.directional = V3(repeating: 0.431)
    let held = try draw(camera)
    try traceCheck(held.glyph(center) == first.glyph(center), "Stationary glyph hysteresis")
    var panned = camera
    panned.pos.x += 0.10
    let motion = try draw(panned)
    try traceCheck(motion.glyph(center) != first.glyph(center), "Screen-space camera motion releases hysteresis")
    light.directional = V3(repeating: 0.42)
    _ = try draw(camera)
    light.directional = V3(repeating: 0.431)
    _ = try draw(camera)
    original.id += 1 << 32
    instances[0] = original
    let replaced = try draw(camera)
    try traceCheck(
        replaced.tag(center) == first.tag(center) && replaced.glyph(center) != first.glyph(center),
        "Reject history after high-bit identity change with the same draw tag")

    camera.orthographic = true
    let ortho = try draw(camera)
    try traceCheck(abs(ortho.depth(center) - 2) < 0.0001, "Orthographic center ray")

    let shared = TraceInstance(
        mesh: 0, tag: 0x202, materialBase: 1, translation: V3(0, 0.5, 0),
        linear: matrix_identity_float3x3 * 0.5, normal: matrix_identity_float3x3, id: 9)
    instances.append(shared)
    let entered = try draw(camera)
    try traceCheck(
        entered.tag(center) == 0x202 && abs(entered.depth(center) - 1.5) < 0.0001,
        "Closest instance, affine transform and TLAS insertion")
    try traceCheck(error(entered.rgb(center), otherPigment * 0.631) < 0.0001, "Shared mesh instance material base")
    instances[1] = TraceInstance(
        mesh: 0, tag: 0x202, materialBase: 1, translation: V3(0, 0.75, 0),
        linear: shared.linear, normal: shared.normal, id: shared.id)
    let moved = try draw(camera)
    try traceCheck(
        abs(moved.depth(center) - 1.25) < 0.0001 && tracer.acceleration.refits == 1,
        "Transform update refits instead of rebuilding")
    instances[1] = TraceInstance(
        mesh: 0, tag: 0x202, materialBase: 0, translation: V3(0, 0.75, 0),
        linear: shared.linear, normal: shared.normal, id: shared.id)
    let remapped = try draw(camera)
    try traceCheck(
        tracer.acceleration.refits == 1 && tracer.acceleration.rebuilds == 2
            && error(remapped.rgb(center), pigment * 0.631) < 0.0001,
        "A material-only update changes surface shading without touching acceleration structures")
    instances.removeLast()
    let left = try draw(camera)
    try traceCheck(
        left.tag(center) == 0x102 && tracer.acceleration.rebuilds == 3,
        "TLAS rebuilds on replacement, entry and removal")

    var away = camera
    away.pos.x = 8
    let sky = try draw(away)
    try traceCheck(
        sky.tag(center) == 0 && sky.rgb(center) == .zero,
        "Disocclusion clears resolved diagnostic radiance")

    var below = camera
    below.pos.y = -2
    below.fwd = -camera.fwd
    let back = try draw(below)
    try traceCheck(
        back.tag(center) == 0x102 && back.rgb(center) == .zero,
        "One-sided backs remain opaque and return no outgoing light")

    // Coplanar patches see the same analytic light and sky. Neither can light the other.
    instances = [original, shared].enumerated().map { index, instance in
        TraceInstance(
            mesh: 0, tag: instance.tag, materialBase: instance.materialBase,
            translation: V3(index == 0 ? -0.50 : 0.40, 0, 0),
            linear: matrix_identity_float3x3 * 0.15, normal: matrix_identity_float3x3, id: instance.id)
    }
    let boundary = try draw(camera)
    let covered = (0..<(grid.cols * grid.rows)).filter { boundary.tag($0) != 0 }
    try traceCheck(
        Set(covered.map { boundary.tag($0) }).count == 2
            && covered.allSatisfy {
                let expected = boundary.tag($0) == 0x102 ? pigment : otherPigment
                return error(boundary.rgb($0), expected * 0.631) < 0.0001
            }, "Spatial filtering preserves the instance/material boundary")

    input = TraceScene(
        meshes: [TraceMesh(vertices: vertices, indices: [0, 1, 99], faces: [TraceFace()])],
        materials: materials, instances: { instances }, lighting: { light })
    do {
        _ = try TraceAcceleration(device: device, queue: queue, scene: input)
        throw offscreenFailure("Invalid mesh unexpectedly reached Metal.")
    } catch let error as NSError
        where error.localizedDescription == "Invalid path tracing geometry, instances or materials."
    {
        // Invalid AS inputs must fail before encoding.
    }

    light.skyLow = .zero
    light.skyHigh = .zero
    light.directional = .zero
    light.emissionScale.x = 1
    let emissive = TraceScene(
        meshes: [mesh],
        materials: [
            TraceMaterial(pigment: pigment, emission: TraceEmission(channel: 1, instanceGain: .primary)),
            TraceMaterial(pigment: otherPigment, emission: TraceEmission(channel: 1, instanceGain: .secondary)),
        ], instances: { instances }, lighting: { light })
    for index in instances.indices { instances[index].emissionGains = SIMD2(1.12, 0.85) }
    let lampTracer = try renderer.makePathTracer(input: emissive, settings: settings)
    let cruise = try draw(camera, using: lampTracer)
    for index in instances.indices { instances[index].emissionGains.y = 1.12 }
    let braking = try draw(camera, using: lampTracer)
    try traceCheck(
        covered.allSatisfy { cell in
            let front = boundary.tag(cell) == 0x102
            let color = front ? pigment : otherPigment
            return error(cruise.rgb(cell), color * (front ? 1.12 : 0.85)) < 0.0001
                && error(braking.rgb(cell), color * 1.12) < 0.0001
        }, "Instance emission gains vary independently during braking")

    try checkAreaLight(device: device)
    try checkIndexedOceanDrive(device: device)
    try checkLiveOceanWindows(device: device)
    try checkTracedBrakes(device: device)
    try checkProductionSpheres(device: device, queue: queue)
    try checkSpanningPathTracing(device: device)
    print("Metal path tracing fixture checks passed.")
}

private func checkIndexedOceanDrive(device: MTLDevice) throws {
    let size = CGSize(width: 40, height: 80)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let pass = try traceFixturePass(size, device: device)
    let positions = [V3(3, -3, -1), V3(-3, -3, -1), V3(-3, 3, -1), V3(3, 3, -1)]
    let normals = [V3(0, 0, 1), V3(0, 0, 1), V3(0, 0.8, 0.6), V3(0, 0, 1)]
    let mesh = OceanDriveIndexedMesh(
        vertices: zip(positions, normals).map { .init(position: $0, normal: $1) },
        triangles: [
            .init(indices: SIMD3(2, 1, 3), material: .init(finish: .paint, pigment: V3(1, 0, 0)), owner: 5),
            .init(indices: SIMD3(3, 1, 0), material: .init(finish: .paving, pigment: V3(0, 1, 0)), owner: 6),
        ])
    let lens = OceanDriveLens(eye: .zero, direction: V3(0, 0, -1), focalHeight: 0.125)
    let scene = OceanDriveScene(
        cols: grid.cols, rows: grid.rows, cellAspect: 1, seed: 7, lens: lens, trafficEnabled: false,
        geometry: OceanDriveGeometry(mesh: mesh))
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let tracer = try renderer.makePathTracer(
        input: scene.makeTraceInput(device: device, options: OceanDriveTraceOptions(pass: .visibility)),
        settings: PathTracingSettings(pass: .visibility, diagnostics: true))
    try waitForRaytrace(
        renderer.drawTrace(tracer, camera: scene.cam, style: scene.style, pass: pass, present: nil))
    let hit = try TraceFixtureReadback(readTraceDiagnostics(tracer, device: device))
    let first = 2 * 8 + 2, second = 5 * 8 + 5
    try traceCheck(hit.tag(first) == 0x508 && hit.tag(second) == 0x602, "Ocean Drive primitive tags")
    try traceCheck(abs(hit.depth(first) - 1) < 0.00001 && abs(hit.depth(second) - 1) < 0.00001, "Indexed hit depth")
    try traceCheck(hit.rgb(first).x > 0 && hit.rgb(first).y == 0, "Indexed paint material")
    try traceCheck(hit.rgb(second).y > 0 && hit.rgb(second).x == 0, "Indexed paving material")
    let normal = hit.layers[0].withUnsafeBytes {
        $0.loadUnaligned(fromByteOffset: first * 16, as: SIMD4<Float>.self)
    }
    // The (2.5, 2.5) ray has corner weights (0.5, 0.25, 0.25).
    let expected = norm(V3(0, 0.4, 0.8))
    try traceCheck(error(V3(normal.x, normal.y, normal.z), expected) < 0.00001, "Indexed shading normal interpolation")
}

private func checkLiveOceanWindows(device: MTLDevice) throws {
    let size = CGSize(width: 40, height: 80)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let pass = try traceFixturePass(size, device: device)
    let evening = 22 * 3600
    let occupancy = OceanDriveEnvironment(seconds: Double(evening)).windowOccupancy
    let overnight = OceanDriveEnvironment(seconds: 3.75 * 3600).windowOccupancy
    guard
        let key = (0..<200).lazy.map({ OceanDriveWindows.key(index: $0) }).first(where: {
            OceanDriveWindows.isLit(key: $0, seed: 7, time: 0, occupancy: occupancy)
                && !OceanDriveWindows.isLit(key: $0, seed: 7, time: 0, occupancy: overnight)
                && !OceanDriveWindows.isLit(key: $0, seed: 7, time: 120, occupancy: occupancy)
        })
    else { throw offscreenFailure("No suitable fixture window.") }
    let glass = V3(0.19, 0.24, 0.36)
    let mesh = OceanDriveIndexedMesh(
        vertices: [V3(-8, -8, -2), V3(8, -8, -2), V3(0, 8, -2)].map {
            .init(position: $0, normal: V3(0, 0, 1))
        },
        triangles: [
            .init(indices: SIMD3(0, 1, 2), material: .init(finish: .window, pigment: glass), owner: 10, windowKey: key)
        ])
    let scene = OceanDriveScene(
        cols: grid.cols, rows: grid.rows, cellAspect: 2, seed: 7,
        lens: OceanDriveLens(eye: .zero, direction: V3(0, 0, -1)), trafficEnabled: false,
        geometry: OceanDriveGeometry(mesh: mesh), clock: .fixed(evening))
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let input = try scene.makeTraceInput(device: device)
    let tracer = try renderer.makePathTracer(
        input: input, settings: PathTracingSettings(denoise: .off, diagnostics: true))
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols
    func check(_ finish: OceanDriveGeometry.Finish, lights: Int) throws {
        try waitForRaytrace(renderer.drawTrace(tracer, camera: scene.cam, style: scene.style, pass: pass, present: nil))
        let hit = try TraceFixtureReadback(readTraceDiagnostics(tracer, device: device))
        try traceCheck(hit.tag(center) == 10 << 8 | UInt32(finish.rawValue), "Live Ocean Drive window finish")
        try traceCheck(tracer.areaLightCount == lights, "Live Ocean Drive window light sampling")
        try traceCheck(
            tracer.acceleration.refits == 0 && tracer.acceleration.rebuilds == 0, "Window update preserves BVH")
    }
    try check(.window, lights: 1)
    scene.clock = .fixed(13_500)
    try check(.glass, lights: 0)
    scene.clock = .fixed(evening)
    try check(.window, lights: 1)
    scene.advance(120)
    try check(.glass, lights: 0)
}

private func checkProductionSpheres(device: MTLDevice, queue: MTLCommandQueue) throws {
    let viewports: [(CGSize, CellScale)] = [
        (CGSize(width: 960, height: 600), .normal), (CGSize(width: 832, height: 512), .denser),
    ]
    for (size, cellScale) in viewports {
        guard let renderer = SceneRenderer(device: device, pixelFormat: .bgra8Unorm) else { throw GridSetupError() }
        renderer.layout(pixels: size, scale: 1, cellScale: cellScale)
        renderer.hud.showStatus = false
        let scene = SpheresIndependentScene(cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect)
        scene.advance(7.25)
        let expected = try traceFixturePass(size, device: device)
        let actual = try traceFixturePass(size, device: device)
        let tracer = try renderer.makePathTracer(
            input: scene.makeTraceInput(device: device), settings: PathTracingSettings())
        try waitForRaytrace(
            renderer.drawTrace(tracer, camera: scene.cam, style: scene.style, pass: expected, present: nil))
        let requested = RenderConfiguration(technique: .pathTracing, backend: .gpu)
        renderer.selectConfiguration(requested, sceneSupportsPathTracing: scene.pathTracing != nil)
        try traceCheck(renderer.technique == .pathTracing, "Production Spheres selected Metal path tracing")
        for _ in 0..<3 {
            guard let frame = renderer.draw(scene: scene, pass: actual, present: nil) else { throw GridSetupError() }
            try waitForRaytrace(frame)
            if let target = actual.colorAttachments[0].texture, let reference = expected.colorAttachments[0].texture {
                let images = try readOffscreen([target, reference], queue: queue)
                try traceCheck(images[0] == images[1], "Production Spheres matches the frozen diagnostic frame")
            } else {
                throw GridSetupError()
            }
            renderer.selectBackend(.gpu)
            guard let raster = renderer.draw(scene: scene, pass: actual, present: nil) else { throw GridSetupError() }
            try waitForRaytrace(raster)
            renderer.selectConfiguration(requested, sceneSupportsPathTracing: true)
        }
        try traceCheck(scene.time == 7.25, "Technique switching preserves the scene clock")
    }
}

private func checkSpanningPathTracing(device: MTLDevice) throws {
    func region(_ id: String, x: Int, width: Int) -> DisplayRegion {
        let frame = CGRect(x: x, y: 0, width: width, height: 320)
        return DisplayRegion(id: id, frame: frame, pixels: frame.size, scale: 1, rotation: 0)
    }
    let left = region("left", x: 0, width: 320)
    let right = region("right", x: 320, width: 320)
    let world = SpheresWorld(layout: try DisplayLayout([left, right]))
    world.seek(to: 292)
    func draw(_ display: DisplayRegion) throws -> (grid: GridMetrics, pixels: TraceFixtureReadback) {
        guard let renderer = SceneRenderer(device: device, pixelFormat: .bgra8Unorm) else { throw GridSetupError() }
        renderer.layout(pixels: display.pixels, scale: display.scale)
        let scene = world.makeView(display: display, metrics: renderer.metrics)
        let pass = try traceFixturePass(display.pixels, device: device)
        let configuration = RenderConfiguration(technique: .pathTracing, backend: .gpu)
        renderer.selectConfiguration(configuration, sceneSupportsPathTracing: scene.pathTracing != nil)
        guard let frame = renderer.draw(scene: scene, pass: pass, present: nil), let tracer = renderer.pathTracer
        else { throw GridSetupError() }
        try waitForRaytrace(frame)
        return (renderer.metrics, try TraceFixtureReadback(readTraceDiagnostics(tracer, device: device)))
    }
    let continuous = try draw(region("continuous", x: 0, width: 640))
    let first = try draw(left), second = try draw(right)
    try traceCheck(world.tick == 292, "Rendering the split grid leaves the shared tick unchanged")
    for row in 0..<continuous.grid.rows {
        for col in 0..<continuous.grid.cols {
            let i = row * continuous.grid.cols + col
            let grid = col < first.grid.cols ? first : second
            let j = row * grid.grid.cols + col % grid.grid.cols
            let tag = continuous.pixels.tag(i)
            try traceCheck(tag == grid.pixels.tag(j), "Aligned split-grid path tracing ownership at cell \(i)")
            if tag != 0 {
                try traceCheck(
                    abs(continuous.pixels.depth(i) - grid.pixels.depth(j)) < 0.0001,
                    "Aligned split-grid path tracing depth at cell \(i)")
            }
        }
    }
}

private struct TraceFixtureReadback {
    let layers: [[UInt8]]

    init(_ layers: [[UInt8]]) throws {
        self.layers = layers
        try traceCheck(
            layers.count == 7
                && layers[3].withUnsafeBytes {
                    $0.bindMemory(to: Float.self).allSatisfy(\.isFinite)
                }, "Finite diagnostic radiance")
    }

    private func value<T>(_ layer: Int, at byte: Int, as type: T.Type) -> T {
        layers[layer].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: byte, as: type) }
    }

    func tag(_ index: Int) -> UInt32 { value(1, at: index * 4, as: UInt32.self) }
    func depth(_ index: Int) -> Float { value(0, at: index * 16 + 12, as: Float.self) }
    func glyph(_ index: Int) -> UInt8 { layers[2][index * 4 + 3] }

    func rgb(_ index: Int) -> V3 {
        let attributes = value(3, at: index * 16, as: SIMD4<Float>.self)
        return V3(attributes.x, attributes.y, attributes.z) * attributes.w
    }
}

private func error(_ a: V3, _ b: V3) -> Float { simd_length(a - b) }

private func traceCheck(_ condition: Bool, _ label: String) throws {
    guard condition else { throw offscreenFailure("Path tracing fixture failed: \(label).") }
}

private func traceFixturePass(_ size: CGSize, device: MTLDevice) throws -> MTLRenderPassDescriptor {
    let desc = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm, width: Int(size.width), height: Int(size.height), mipmapped: false)
    desc.storageMode = .private
    desc.usage = .renderTarget
    guard let target = device.makeTexture(descriptor: desc) else { throw offscreenFailure("Missing fixture target.") }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    return pass
}

private func checkAreaLight(device: MTLDevice) throws {
    let settings = PathTracingSettings(
        denoise: .off, sampling: RaytraceSampling(samples: 64), accumulate: true, diagnostics: true)
    let size = CGSize(width: 165, height: 110)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let pass = try traceFixturePass(size, device: device)
    let scene = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2)
    let camera = Camera(
        pos: V3(0, 1, 0), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: V3(0, -1, 0),
        focal: 12, aspect: 2, cx: Float(grid.cols) / 2, cy: Float(grid.rows) / 2)
    let corners = [V3(-0.6, 2, -0.6), V3(0.6, 2, -0.6), V3(-0.6, 2, 0.6)]
    let points = [V3(-2, 0, -2), V3(-2, 0, 4), V3(4, 0, -2)] + corners
    let vertices = points.enumerated().map { TraceVertex(position: $1, normal: V3(0, $0 < 3 ? 1 : -1, 0)) }
    let mesh = TraceMesh(
        vertices: vertices, indices: [0, 1, 2, 3, 4, 5],
        faces: [TraceFace(tag: 0x102), TraceFace(tag: 0x202, material: 1, sampledEmitter: 1)])
    let instance = TraceInstance(
        mesh: 0, tag: 0, materialBase: 0, translation: .zero,
        linear: matrix_identity_float3x3, normal: matrix_identity_float3x3)
    var light = TraceLighting(
        direction: V3(0, -1, 0), skyLow: .zero, skyHigh: .zero, directional: .zero,
        emissionScale: SIMD4(0, 0, 0, 1), emissionTransport: true)
    let input = TraceScene(
        meshes: [mesh],
        materials: [
            TraceMaterial(pigment: V3(repeating: 1)),
            TraceMaterial(pigment: V3(repeating: 1), emission: TraceEmission(channel: 4)),
        ],
        areaLights: [TraceAreaLight(a: corners[0], b: corners[1], c: corners[2], cumulativeArea: 0.72, material: 1)],
        exportsSpotlightIrradiance: true, instances: { [instance] }, lighting: { light })
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let tracer = try renderer.makePathTracer(input: input, settings: settings)
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols
    func draw() throws {
        try waitForRaytrace(
            renderer.drawTrace(tracer, camera: camera, style: scene.style, pass: pass, present: nil))
    }
    for _ in 0..<8 { try draw() }
    let result = try TraceFixtureReadback(readTraceDiagnostics(tracer, device: device))
    let value = result.rgb(center).x
    // Both cosines are height/distance; the integrand is bounded by the center and farthest corner.
    let minResult: Float = 0.72 * 4 / (.pi * 4.72 * 4.72)
    let maxResult: Float = 0.72 / (.pi * 4)
    try traceCheck(
        result.tag(center) == 0x102 && (minResult...maxResult).contains(value),
        "Sampled area-light energy matches the diffuse geometric bounds")

    // Replay the same two sample batches with compression enabled only for the last resolve.
    light.emissionScale.w = 10
    try draw()
    try draw()
    let linear = try TraceFixtureReadback(readTraceDiagnostics(tracer, device: device))
    tracer.resetHistory()
    try draw()
    light.toneCompression = 1
    try draw()
    let compressed = try TraceFixtureReadback(readTraceDiagnostics(tracer, device: device))
    try traceCheck(
        compressed.tag(center) == linear.tag(center) && compressed.rgb(center) == linear.rgb(center),
        "Changing tone compression preserves the accumulated linear radiance")
    let peak = linear.rgb(center).max()
    let displayByte = Int(255 * peak / (2 + peak))
    try traceCheck(
        abs(Int(compressed.layers[2][center * 4]) - displayByte) <= 1
            && compressed.glyph(center) != linear.glyph(center),
        "Tone compression changes the displayed color and glyph")

    light.emissionScale = .zero
    try draw()
    let off = try TraceFixtureReadback(readTraceDiagnostics(tracer, device: device))
    try traceCheck(off.rgb(center) == .zero, "Lighting change invalidates progressive history")

    // The downward-facing triangle at y=2 blocks the higher spotlight.
    guard let irradiance = tracer.spotlightIrradiance, let queue = device.makeCommandQueue() else {
        throw offscreenFailure("Missing spotlight irradiance fixture resources.")
    }
    func centerUnderSpot(height: Float, exportedCount: Int = 1) throws -> (radiance: V3, irradiance: V3) {
        light.spotLights = [
            TraceSpotLight(
                positionAndRange: SIMD4(-0.1, height, -0.1, 8),
                directionAndOuterCos: SIMD4(0, -1, 0, 0.95),
                intensityAndInnerCos: SIMD4(1, 0, 0, 0.98)),
            TraceSpotLight(
                positionAndRange: SIMD4(-0.1, 1.5, -0.1, 8),
                directionAndOuterCos: SIMD4(0, -1, 0, 0.95),
                intensityAndInnerCos: SIMD4(0, 0, 1, 0.98)),
        ]
        light.exportedSpotlightCount = exportedCount
        try draw()
        let result = try TraceFixtureReadback(readTraceDiagnostics(tracer, device: device))
        try traceCheck(result.tag(center) == 0x102, "The spotlight shadow leaves the camera hit visible")
        let exported = try readOffscreen([irradiance], queue: queue)[0].withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: center * 16, as: SIMD4<Float>.self)
        }
        return (result.rgb(center), V3(exported.x, exported.y, exported.z))
    }
    let clear = try centerUnderSpot(height: 1.5)
    let blocked = try centerUnderSpot(height: 3)
    let clearAgain = try centerUnderSpot(height: 1.5)
    let noExport = try centerUnderSpot(height: 1.5, exportedCount: 0)
    try traceCheck(
        clear.radiance.x > 0.3 && blocked.radiance.x < 0.001 && blocked.radiance.z > 0.3,
        "Moving spotlight respects finite visibility and resets history")
    try traceCheck(
        clear.irradiance.x > 0.3 && clear.irradiance.z == 0 && blocked.irradiance == .zero
            && clearAgain.irradiance == clear.irradiance && noExport.irradiance == .zero
            && noExport.radiance == clearAgain.radiance,
        "The primary irradiance export shares shadow visibility and only includes the selected spotlights")
}

private func checkTracedBrakes(device: MTLDevice) throws {
    let traceSettings = PathTracingSettings(pass: .shadows, denoise: .off, diagnostics: true)
    let size = CGSize(width: 960, height: 600)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let pass = try traceFixturePass(size, device: device)
    var settings = OceanDriveGeometry.trafficSettings
    settings.lanes = [TrafficLane(entry: -2, exit: 35, lateral: 7.5, arrivalTicks: nil)]
    let longest = settings.vehicleLengths.indices.max { settings.vehicleLengths[$0] < settings.vehicleLengths[$1] }!
    let leader = StreetCar(
        id: 7, lane: 0, appearance: 0, length: settings.vehicleLengths[0], desiredSpeed: 3, distance: 36, speed: 3,
        headlightTint: .warm)
    let follower = StreetCar(
        id: 8, lane: 0, appearance: longest, length: settings.vehicleLengths[longest], desiredSpeed: 8,
        distance: 10, speed: 8, lampGain: 1.35, headlightTint: .cool)
    let traffic = try OceanDriveTraffic(seed: 7, settings: settings, initial: [leader, follower])
    let lens = OceanDriveLens(eye: V3(-5, 1.4, 7.5), direction: V3(1, -0.03, 0), focalHeight: 3)
    let scene = OceanDriveScene(
        cols: grid.cols, rows: grid.rows, cellAspect: 2, seed: 7, lens: lens, traffic: traffic)
    try traceCheck(
        scene.geometry.missingBundledAssets(traffic: true).isEmpty, "Required production street and vehicle assets")
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let input = try scene.makeTraceInput(
        device: device, options: OceanDriveTraceOptions(pass: .shadows, visibleRain: false))
    for car in [leader, follower] {
        let instance = input.instances().first { $0.id == car.id }!
        let headlights = input.meshes[instance.mesh].faces
            .map { input.materials[Int($0.material + instance.materialBase)] }
            .filter { $0.emission?.instanceGain == .primary }
        try traceCheck(
            !headlights.isEmpty && headlights.allSatisfy { $0.pigment == car.headlightTint?.pigment },
            "Traced headlight materials use the car's tint")
    }
    let tracer = try renderer.makePathTracer(input: input, settings: traceSettings)
    func sample() throws -> Float {
        try waitForRaytrace(renderer.drawTrace(tracer, camera: scene.cam, style: scene.style, pass: pass, present: nil))
        let result = try TraceFixtureReadback(readTraceDiagnostics(tracer, device: device))
        let tag = follower.owner << 8 | UInt32(OceanDriveGeometry.Finish.neon.rawValue)
        let red = (0..<(grid.cols * grid.rows)).lazy.filter { result.tag($0) == tag }
            .map { result.rgb($0) }.filter { $0.x > 2 * $0.y }.map(\.x).max()
        guard let red else { throw offscreenFailure("No visible traced follower brake lamp.") }
        return red
    }
    var cruise: Float?, brake: Float?
    var speed = follower.speed
    for _ in 0..<(8 * OceanDriveTraffic.hz) {
        scene.advance(1 / Float(OceanDriveTraffic.hz))
        guard let car = scene.traffic.cars.first(where: { $0.id == follower.id }) else { break }
        let delta = car.speed - speed
        speed = car.speed
        if cruise == nil, abs(delta) < 0.0001 {
            cruise = try sample()
        } else if cruise != nil, brake == nil, delta < -0.01 {
            brake = try sample()
        } else if let cruise, let brake, abs(delta) < 0.0001, speed == follower.desiredSpeed,
            !scene.traffic.cars.contains(where: { $0.id == leader.id })
        {
            let recovered = try sample()
            try traceCheck(
                brake > cruise + 0.05 && abs(recovered - cruise) < 0.0001, "Brake emission rises and recovers")
            print("Traced rear-lamp red: cruise \(cruise), brake \(brake), recovered \(recovered).")
            return
        }
    }
    throw offscreenFailure("Brake fixture failed to observe all three production traffic phases.")
}

private func traceFixtureRenderer(_ device: MTLDevice, grid: GridMetrics) throws -> SceneRenderer {
    guard let renderer = SceneRenderer(device: device, pixelFormat: .bgra8Unorm)
    else { throw offscreenFailure("Could not create a path tracing fixture renderer.") }
    renderer.layout(grid)
    return renderer
}

func readTraceDiagnostics(_ tracer: PathTracer, device: MTLDevice) throws -> [[UInt8]] {
    guard let queue = device.makeCommandQueue()
    else { throw offscreenFailure("Could not create a diagnostic readback queue.") }
    return try readOffscreen(tracer.diagnosticTextures, queue: queue)
}
