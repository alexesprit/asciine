import Metal
import simd
@testable import AsciineEngine

package func checkPathTrace() throws {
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
        let layers = try readTraceDiagnostics(activeTracer, device: device)
        return try TraceFixtureReadback(Array(layers.prefix(7)))
    }

    let first = try draw(camera)
    try traceCheck(first.tag(center) == 0x102 && abs(first.depth(center) - 2) < 0.0001, "Perspective center ray")
    try traceCheck(error(first.rgb(center), pigment * 0.62) < 0.0001, "Diffuse directional and constant-sky radiance")
    let repeated = try draw(camera)
    try traceCheck(first.layers == repeated.layers, "Deterministic constant-radiance fixture")

    var pigmentEdit: TracePigments?
    var editable = input
    editable.pigments = TracePigmentSource(
        initialRevision: 0,
        updateSince: { revision in
            pigmentEdit.flatMap { $0.revision == revision ? nil : $0 }
        })
    let editableTracer = try renderer.makePathTracer(input: editable, settings: settings)
    _ = try draw(camera, using: editableTracer)
    let editCounts = [editableTracer.acceleration.rebuilds, editableTracer.acceleration.refits]
    pigmentEdit = TracePigments(revision: 1, pigments: [otherPigment, otherPigment])
    let recolored = try draw(camera, using: editableTracer)
    try traceCheck(
        error(recolored.rgb(center), otherPigment * 0.62) < 0.0001,
        "A live pigment upload changes deterministic diffuse radiance")
    try traceCheck(
        editCounts == [editableTracer.acceleration.rebuilds, editableTracer.acceleration.refits],
        "A live pigment upload preserves acceleration structures")
    pigmentEdit = TracePigments(revision: 2, pigments: [pigment, otherPigment])
    let restoredPigment = try draw(camera, using: editableTracer)
    try traceCheck(
        error(restoredPigment.rgb(center), first.rgb(center)) < 0.0001,
        "Reset restores production pigment radiance")
    try traceCheck(
        editCounts == [editableTracer.acceleration.rebuilds, editableTracer.acceleration.refits],
        "Reset preserves acceleration structures")

    var linearDisplay = input
    linearDisplay.compositeStyle = {
        var style = scene.style
        style.linearLight = true
        return style
    }
    let displayTracer = try renderer.makePathTracer(input: linearDisplay, settings: settings)
    light.directional = V3(repeating: 0.32)
    let displayed = try draw(camera, using: displayTracer)
    try traceCheck(
        displayed.glyph(center) == ch("*") - 32 && error(displayed.rgb(center), pigment * 0.52) < 0.0001,
        "A perceptual glyph step leaves linear surface radiance unchanged")
    linearDisplay.resolveExposure = 1.25
    let exposedTracer = try renderer.makePathTracer(input: linearDisplay, settings: settings)
    let exposed = try draw(camera, using: exposedTracer)
    let exposedRed = Int((pigment.x * 0.52 * 1.25 * 255).rounded())
    try traceCheck(
        exposed.rgb(center) == displayed.rgb(center) && exposed.glyph(center) == ch("#") - 32
            && abs(Int(exposed.layers[2][center * 4]) - exposedRed) <= 1,
        "Resolve exposure scales the surface color and glyph without changing transport radiance")
    light.directional = V3(repeating: 0.33)
    let displayHeld = try draw(camera, using: displayTracer)
    var displayPan = camera
    displayPan.pos.x += 0.10
    let displayMoved = try draw(displayPan, using: displayTracer)
    try traceCheck(
        displayHeld.glyph(center) == displayed.glyph(center) && displayMoved.glyph(center) == ch("#") - 32,
        "Stationary glyph hysteresis and camera motion operate in perceptual steps")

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

    let rightPatch = instances[1]
    let appearanceInstances = [
        instances[0],
        TraceInstance(
            mesh: 1, tag: rightPatch.tag, materialBase: rightPatch.materialBase, translation: rightPatch.translation,
            linear: rightPatch.linear, normal: rightPatch.normal, id: rightPatch.id),
    ]
    var reviseAppearance = false
    let appearance = TraceAppearanceSource(initialRevision: 0) { revision in
        guard reviseAppearance && revision == 0 else { return nil }
        return TraceAppearance(revision: 1, faces: [TraceFace(material: 1), TraceFace()])
    }
    let appearanceInput = TraceScene(
        meshes: [mesh, mesh], materials: materials, appearance: appearance,
        instances: { appearanceInstances }, lighting: { light })
    let boundedAppearance = try renderer.makePathTracer(
        input: appearanceInput, settings: PathTracingSettings(denoise: .off, diagnostics: true, temporal: .bounded))
    let progressiveAppearance = try renderer.makePathTracer(
        input: appearanceInput, settings: PathTracingSettings(denoise: .off, accumulate: true, diagnostics: true))
    for _ in 0..<2 {
        _ = try draw(camera, using: boundedAppearance)
        _ = try draw(camera, using: progressiveAppearance)
    }
    reviseAppearance = true
    let revised = try draw(camera, using: boundedAppearance)
    let diagnostics = try readTraceDiagnostics(boundedAppearance, device: device)
    let progressiveRevised = try draw(camera, using: progressiveAppearance)
    try traceCheck(
        covered.allSatisfy { cell in
            let changed = boundary.tag(cell) == 0x102
            let age = diagnostics[9].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cell * 16, as: Float.self) }
            let event = diagnostics[10].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cell * 4, as: UInt32.self) }
            return revised.tag(cell) == boundary.tag(cell)
                && event == (changed ? (5 | 2 << 8) : 0) && age == (changed ? 1 : 3)
                && error(revised.rgb(cell), otherPigment * 0.631) < 0.0001
        }, "An appearance revision rejects history only on changed primary surfaces")
    try traceCheck(
        covered.allSatisfy { error(progressiveRevised.rgb($0), otherPigment * 0.631) < 0.0001 },
        "An appearance revision restarts progressive accumulation")

    input = TraceScene(
        meshes: [TraceMesh(vertices: vertices, indices: [0, 1, 99], faces: [TraceFace()])],
        materials: materials, instances: { instances }, lighting: { light })
    do {
        _ = try TraceAcceleration(device: device, queue: queue, scene: input, areaSampling: .stratified)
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

    let temporalLamps = try renderer.makePathTracer(
        input: emissive, settings: PathTracingSettings(denoise: .off, diagnostics: true, temporal: .bounded))
    _ = try draw(camera, using: temporalLamps)
    instances[1] = TraceInstance(
        mesh: shared.mesh, tag: shared.tag, materialBase: shared.materialBase,
        translation: instances[1].translation + V3(0.025, 0, 0),
        linear: instances[1].linear, normal: instances[1].normal, id: shared.id, emissionGains: SIMD2(1, 0.85))
    let movingLamp = try draw(camera, using: temporalLamps)
    let movingCells = (0..<(grid.cols * grid.rows)).filter { movingLamp.tag($0) == 0x202 }
    try traceCheck(
        !movingCells.isEmpty && movingCells.allSatisfy { error(movingLamp.rgb($0), otherPigment * 0.85) < 0.0001 },
        "A reprojected moving emitter uses its current visible emission")

    try checkDualDirectionalLights(device: device)
    try checkSkyField(device: device, queue: queue)
    try checkAtmosphereAndCloudShadows(device: device)
    try checkTemporalHistory(device: device)
    try checkDeformingHistory(device: device, queue: queue)
    try checkReefDeformation(device: device)
    try checkDeformingGlyphs(device: device)
    try checkWaterAbsorption(device: device)
    try checkDielectricTransport(device: device)
    try checkThinTransmission(device: device)
    try checkSingleScattering(device: device)
    try checkFocusedDirectionalLight(device: device)
    try checkAreaLight(device: device)
    try checkIndexedOceanDrive(device: device)
    try checkLiveOceanWindows(device: device)
    try checkTracedBrakes(device: device)
    try checkProductionSpheres(device: device, queue: queue)
    try checkSpanningPathTracing(device: device)
    print("Metal path tracing fixture checks passed.")
}

private func checkDualDirectionalLights(device: MTLDevice) throws {
    let size = CGSize(width: 165, height: 110)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let pass = try traceFixturePass(size, device: device)
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let style = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2).style
    let camera = Camera(
        pos: V3(0, 3, 0), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: V3(0, -1, 0),
        focal: 12, aspect: 2, cx: Float(grid.cols) / 2, cy: Float(grid.rows) / 2, orthographic: true)
    let ground = TraceMesh(
        vertices: [V3(-4, 0, -4), V3(-4, 0, 4), V3(4, 0, 4), V3(4, 0, -4)].map {
            TraceVertex(position: $0, normal: V3(0, 1, 0))
        },
        indices: [0, 1, 2, 0, 2, 3], faces: [TraceFace(), TraceFace()])
    let card = TraceMesh(
        vertices: [V3(-0.35, 1, -0.35), V3(-0.35, 1, 0.35), V3(0.35, 1, 0.35), V3(0.35, 1, -0.35)].map {
            TraceVertex(position: $0, normal: V3(0, 1, 0))
        },
        indices: [0, 1, 2, 0, 2, 3], faces: [TraceFace(), TraceFace()])
    // Use high owner IDs (>= 256 and 0x7F80) to exercise 24-bit float-exact effects.x and NaN-free temporal blockers.
    let instances = [
        TraceInstance(
            mesh: 0, tag: 0x000102, materialBase: 0, translation: .zero,
            linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: 1),
        TraceInstance(
            mesh: 1, tag: 0x018002, materialBase: 0, translation: V3(-0.9, 0, 0),
            linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: 2),
        TraceInstance(
            mesh: 1, tag: 0x7F8002, materialBase: 0, translation: V3(0.9, 0, 0),
            linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: 3),
    ]
    var lighting = TraceLighting(
        direction: norm(V3(-0.9, 1, 0)), skyLow: .zero, skyHigh: .zero, directional: V3(0.6, 0.2, 0.1),
        secondaryDirection: norm(V3(0.9, 1, 0)), secondaryDirectional: V3(0.1, 0.2, 0.5))
    let input = TraceScene(
        meshes: [ground, card], materials: [TraceMaterial(pigment: .one)], instanceCapacity: 3,
        instances: { instances }, lighting: { lighting })
    let settings = PathTracingSettings(
        denoise: .off, sampling: RaytraceSampling(samples: 1), diagnostics: true, temporal: .bounded)
    let tracer = try renderer.makePathTracer(input: input, settings: settings)
    func draw() throws -> (readback: TraceFixtureReadback, layers: [[UInt8]]) {
        try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: style, pass: pass, present: nil))
        let layers = try readTraceDiagnostics(tracer, device: device)
        return (try TraceFixtureReadback(Array(layers.prefix(7))), layers)
    }
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols
    let both = try draw()
    // Center is shadowed from BOTH lights by cards at x=-0.9 (primary) and x=+0.9 (secondary).
    try traceCheck(both.readback.rgb(center) == .zero, "Dual directional shadows occlude both lights at center")
    let centerEffects = both.layers[4].withUnsafeBytes {
        $0.loadUnaligned(fromByteOffset: center * 16, as: SIMD4<Float>.self)
    }
    try traceCheck(
        centerEffects.x > 0 && centerEffects.x.isFinite && centerEffects.y == 2,
        "Dual directional light records finite blocker hash and 2 shadow rays")
    // Far corner is lit by both lights simultaneously.
    let corner = 2 + 2 * grid.cols
    let cos1 = norm(V3(-0.9, 1, 0)).y
    let cos2 = norm(V3(0.9, 1, 0)).y
    let expectedLit = V3(0.6, 0.2, 0.1) * cos1 + V3(0.1, 0.2, 0.5) * cos2
    try traceCheck(error(both.readback.rgb(corner), expectedLit) < 0.001, "Dual directional lights sum cleanly")

    // Zero secondary light skips the second shadow ray and dormant direction changes do not reset history.
    lighting.secondaryDirectional = .zero
    _ = try draw()
    lighting.secondaryDirection = norm(V3(0, 1, 0.9))
    let dormantMove = try draw()
    let cornerStats = dormantMove.layers[9].withUnsafeBytes {
        $0.loadUnaligned(fromByteOffset: corner * 16, as: SIMD4<Float>.self)
    }
    let cornerEffects = dormantMove.layers[4].withUnsafeBytes {
        $0.loadUnaligned(fromByteOffset: corner * 16, as: SIMD4<Float>.self)
    }
    try traceCheck(cornerEffects.y == 1, "Zero secondary light skips secondary shadow ray")
    try traceCheck(cornerStats.x >= 2, "Dormant secondary direction change preserves temporal history")
    print("Dual directional light shadow, blocker, and temporal checks passed.")
}

private func checkSkyField(device: MTLDevice, queue: MTLCommandQueue) throws {
    let size = CGSize(width: 165, height: 110)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let pass = try traceFixturePass(size, device: device)
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols

    // Ground quad directly below camera; sky has a bright disk straight up (0, 1, 0).
    let ground = TraceMesh(
        vertices: [V3(-4, 0, -4), V3(-4, 0, 4), V3(4, 0, 4), V3(4, 0, -4)].map {
            TraceVertex(position: $0, normal: V3(0, 1, 0))
        },
        indices: [0, 1, 2, 0, 2, 3], faces: [TraceFace(), TraceFace()])
    let diffuseMat = TraceMaterial(pigment: .one, reflection: .mirror(0))
    let mirrorMat = TraceMaterial(pigment: .one, reflection: .mirror(1))
    var materialBase: UInt32 = 0
    let instances = {
        [
            TraceInstance(
                mesh: 0, tag: 0x0102, materialBase: materialBase, translation: .zero,
                linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: 1)
        ]
    }
    var sky = SkyField(
        skyLow: SIMD4(0.05, 0.05, 0.05, 1),
        skyHigh: SIMD4(0.05, 0.05, 0.05, 1),
        horizonTint: .zero,
        cloudLayout: SIMD4(100, 1 / 120, 0, 0),
        cloudShape: SIMD4(0.45, 0.5, 0.10, 0),
        cloudLitColor: SIMD4(0.25, 0.25, 0.25, 0),
        cloudShadowColor: SIMD4(0.10, 0.10, 0.10, 0),
        disk0DirAndCos: SIMD4(0, 1, 0, cos(6 * Float.pi / 180)),
        disk0ColorAndGlow: SIMD4(10, 8, 6, 0.25),
        disk1DirAndCos: SIMD4(0, -1, 0, 1),
        disk1ColorAndPhase: SIMD4(0, 0, 0, -1))
    var lighting = TraceLighting(
        direction: V3(0, 1, 0), skyLow: .zero, skyHigh: .zero, directional: .zero, sky: sky)
    var presentationSky = sky
    let input = TraceScene(
        meshes: [ground], materials: [diffuseMat, mirrorMat], instanceCapacity: 1,
        presentationSky: { presentationSky },
        instances: instances, lighting: { lighting })
    let camera = Camera(
        pos: V3(-2, 3, -2), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: V3(0, -1, 0),
        focal: 12, aspect: 2, cx: Float(grid.cols) / 2, cy: Float(grid.rows) / 2)

    // 1. Specular mirror bounce sees the Sun disk while diffuse bounce excludes disks (preventing double-counting).
    let settings = PathTracingSettings(
        denoise: .off, sampling: RaytraceSampling(samples: 4, bounces: 2), diagnostics: true, temporal: .bounded)
    let tracer = try renderer.makePathTracer(input: input, settings: settings)
    let skyStyle = ASCIICompositeStyle(top: .zero, bottom: .zero, glowStrength: 0, surfaceBacking: .zero)

    materialBase = 0
    try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: skyStyle, pass: pass, present: nil))
    let diffuseRead = try TraceFixtureReadback(Array(readTraceDiagnostics(tracer, device: device).prefix(7)))

    materialBase = 1
    try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: skyStyle, pass: pass, present: nil))
    let mirrorRead = try TraceFixtureReadback(Array(readTraceDiagnostics(tracer, device: device).prefix(7)))
    try traceCheck(
        mirrorRead.rgb(center).x > 4.0 && diffuseRead.rgb(center).x < 0.6,
        "Mirror bounce reflects celestial disk while diffuse bounce excludes disk double-counting")

    // 2. Drifting cloudOffset and presentationSky changes do NOT reset bounded temporal history.
    materialBase = 0
    _ = try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: skyStyle, pass: pass, present: nil))
    sky.cloudLayout.z += 12
    lighting.sky = sky
    presentationSky = sky
    presentationSky.cloudLitColor = SIMD4(0.9, 0.85, 0.8, 0.2)
    try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: skyStyle, pass: pass, present: nil))
    let driftLayers = try readTraceDiagnostics(tracer, device: device)
    let driftStats = driftLayers[9].withUnsafeBytes {
        $0.loadUnaligned(fromByteOffset: center * 16, as: SIMD4<Float>.self)
    }
    try traceCheck(driftStats.x >= 2, "Cloud drift and presentationSky updates preserve bounded temporal history")

    // 3. Path resolve renders ASCII sky glyphs (clouds + celestial disk) directly into grid cells
    //    for both orthographic and perspective views while keeping sky glow at zero.
    let skyForward = norm(V3(0, 0.22, -0.975))
    let skyUp = norm(simd_cross(V3(1, 0, 0), skyForward))
    var skyCam = Camera(
        pos: V3(-5, 2, -5), right: V3(1, 0, 0), up: skyUp, fwd: skyForward,
        focal: 12, aspect: 2, cx: Float(grid.cols) / 2, cy: Float(grid.rows) / 2, orthographic: true)
    sky.disk0DirAndCos = SIMD4(skyForward, cos(4 * Float.pi / 180))
    sky.disk0ColorAndGlow = SIMD4(1.4, 1.2, 0.9, 0.35)
    lighting.sky = sky
    presentationSky = sky
    let presenterStyle = ASCIICompositeStyle(top: .zero, bottom: .zero, glowStrength: 0, surfaceBacking: .zero)
    try waitForRaytrace(renderer.drawTrace(tracer, camera: skyCam, style: presenterStyle, pass: pass, present: nil))
    let skyRead = try readOffscreen(
        [tracer.grid.cells, tracer.grid.glow, pass.colorAttachments[0].texture!], queue: queue)
    let orthoGlyphs = stride(from: 3, to: skyRead[0].count, by: 4).filter { skyRead[0][$0] > 0 }.count
    let orthoGlow = stride(from: 0, to: skyRead[1].count, by: 4).contains {
        skyRead[1][$0] > 0 || skyRead[1][$0 + 1] > 0 || skyRead[1][$0 + 2] > 0
    }
    let nonZero = skyRead[2].enumerated().contains { index, byte in index % 4 != 3 && byte > 0 }
    try traceCheck(
        orthoGlyphs > 0 && !orthoGlow && nonZero,
        "Orthographic path resolve writes visible ASCII sky glyphs with zero sky glow")

    // Perspective sky cells match CPU ASCIISky.resolve across uncovered sky.
    skyCam.orthographic = false
    try waitForRaytrace(renderer.drawTrace(tracer, camera: skyCam, style: presenterStyle, pass: pass, present: nil))
    let perspCells = try readOffscreen([tracer.grid.cells], queue: queue)[0]
    let camRay = CameraRay(skyCam)
    var matchedSkyCells = 0, mismatchedSkyCells = 0
    for row in 0..<grid.rows {
        for col in 0..<grid.cols {
            let disp =
                V3(camRay.firstCell.x, camRay.firstCell.y, camRay.firstCell.z)
                + Float(col) * V3(camRay.stepX.x, camRay.stepX.y, camRay.stepX.z)
                + Float(row) * V3(camRay.stepY.x, camRay.stepY.y, camRay.stepY.z)
            let dir = simd_normalize(V3(camRay.forwardAndFar.x, camRay.forwardAndFar.y, camRay.forwardAndFar.z) + disp)
            let origin = V3(camRay.positionAndNear.x, camRay.positionAndNear.y, camRay.positionAndNear.z)
            let expected = ASCIISky.resolve(sky: presentationSky, origin: origin, direction: dir)
            let offset = (row * grid.cols + col) * 4
            let gpuGlyph = perspCells[offset + 3]
            let cpuGlyph: UInt8 = expected.map { $0.glyph > 32 ? $0.glyph - 32 : 0 } ?? 0
            if gpuGlyph == cpuGlyph {
                if gpuGlyph > 0 { matchedSkyCells += 1 }
            } else {
                mismatchedSkyCells += 1
            }
        }
    }
    try traceCheck(
        matchedSkyCells > 10 && mismatchedSkyCells <= max(2, grid.cols * grid.rows / 200),
        "Perspective ASCII sky cells match CPU ASCIISky.resolve (\(matchedSkyCells) matched, \(mismatchedSkyCells) mismatched)"
    )

    // 4. Downward looking sky ray produces finite output with empty sky glyphs.
    skyCam.fwd = norm(V3(0, -0.4, -0.9))
    skyCam.up = norm(simd_cross(skyCam.right, skyCam.fwd))
    try waitForRaytrace(renderer.drawTrace(tracer, camera: skyCam, style: presenterStyle, pass: pass, present: nil))
    let downCells = try readOffscreen([tracer.grid.cells], queue: queue)[0]
    let downGlyphs = stride(from: 3, to: downCells.count, by: 4).filter { downCells[$0] > 0 }.count
    try traceCheck(downGlyphs == 0, "Downward looking sky produces empty sky cells")
    print("SkyField presentation, reflection/diffuse separation, and temporal checks passed.")
}

private func checkAtmosphereAndCloudShadows(device: MTLDevice) throws {
    let size = CGSize(width: 165, height: 110)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let pass = try traceFixturePass(size, device: device)
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let style = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2).style
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols

    // Two quads: diffuse receiver at y=0 (d=10) and emissive quad nearby at x=0.
    let ground = TraceMesh(
        vertices: [V3(-4, 0, -4), V3(-4, 0, 4), V3(4, 0, 4), V3(4, 0, -4)].map {
            TraceVertex(position: $0, normal: V3(0, 1, 0))
        },
        indices: [0, 1, 2, 0, 2, 3], faces: [TraceFace(), TraceFace()])
    let diffuseMat = TraceMaterial(pigment: .one)
    let emissiveMat = TraceMaterial(pigment: .one, emission: TraceEmission(channel: 1))
    var materialBase: UInt32 = 0
    let instances = {
        [
            TraceInstance(
                mesh: 0, tag: 0x0102, materialBase: materialBase, translation: .zero,
                linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: 1)
        ]
    }
    let camera = Camera(
        pos: V3(0, 10, 0), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: V3(0, -1, 0),
        focal: 12, aspect: 2, cx: Float(grid.cols) / 2, cy: Float(grid.rows) / 2, orthographic: true)

    // 1. Cloud transmittance attenuates directional light (matching CPU SkyField) while leaving spotlights intact.
    let overcastSky = SkyField(
        skyLow: SIMD4(0, 0, 0, 1), skyHigh: SIMD4(0, 0, 0, 1), horizonTint: .zero,
        cloudLayout: SIMD4(100, 1 / 100, 37, 23),
        cloudShape: SIMD4(1, 1, 0.04, 0.9),
        cloudLitColor: .zero, cloudShadowColor: .zero,
        disk0DirAndCos: SIMD4(0, 1, 0, 1), disk0ColorAndGlow: .zero,
        disk1DirAndCos: SIMD4(0, 1, 0, 1), disk1ColorAndPhase: SIMD4(0, 0, 0, -1))
    let expectedCloudT = overcastSky.cloudTransmittance(point: .zero, lightDirection: V3(0, 1, 0))
    try traceCheck(expectedCloudT < 0.5, "Fixture cloud sample is densely overcast")
    var lighting = TraceLighting(
        direction: V3(0, 1, 0), skyLow: .zero, skyHigh: .zero, directional: V3(1, 0, 0),
        secondaryDirection: V3(0, 1, 0), secondaryDirectional: V3(0, 0, 1),
        emissionScale: SIMD4(2, 0, 0, 0),
        spotLights: [
            SpotLight(
                positionAndRange: SIMD4(0, 1.5, 0, 8),
                directionAndOuterCos: SIMD4(0, -1, 0, 0.9),
                intensityAndInnerCos: SIMD4(0, 1, 0, 0.98))
        ])
    let input = TraceScene(
        meshes: [ground], materials: [diffuseMat, emissiveMat], instanceCapacity: 1,
        instances: instances, lighting: { lighting })
    let tracer = try renderer.makePathTracer(
        input: input,
        settings: PathTracingSettings(
            denoise: .off, sampling: RaytraceSampling(samples: 1, bounces: 1), diagnostics: true, temporal: .bounded))
    let freshTracer = try renderer.makePathTracer(
        input: input,
        settings: PathTracingSettings(
            denoise: .off, sampling: RaytraceSampling(samples: 1, bounces: 1), diagnostics: true, temporal: .bounded,
            freshOnly: true))
    let progTracer = try renderer.makePathTracer(
        input: input,
        settings: PathTracingSettings(
            denoise: .off, sampling: RaytraceSampling(samples: 1, bounces: 1), accumulate: true, diagnostics: true))

    try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: style, pass: pass, present: nil))
    let unshadowed = try TraceFixtureReadback(Array(readTraceDiagnostics(tracer, device: device).prefix(7))).rgb(center)

    lighting.sky = overcastSky
    try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: style, pass: pass, present: nil))
    let shadowed = try TraceFixtureReadback(Array(readTraceDiagnostics(tracer, device: device).prefix(7))).rgb(center)
    try traceCheck(
        abs(shadowed.x - unshadowed.x * expectedCloudT) < 0.01
            && abs(shadowed.z - unshadowed.z * expectedCloudT) < 0.01
            && abs(shadowed.y - unshadowed.y) < 0.001,
        "Cloud transmittance matches CPU SkyField and attenuates both directional lights without affecting spotlights")

    // 2. Analytical exponential haze attenuates diffuse surfaces, preserves emissives, matches fresh-only,
    //    and does not decay across progressive accumulation frames.
    lighting.sky = nil
    lighting.spotLights = []
    lighting.directional = V3(1, 0, 0)
    lighting.secondaryDirectional = .zero
    lighting.skyLow = V3(0, 0.5, 0)
    lighting.skyHigh = V3(0, 0.5, 0)
    let hazeColor = V3(0.2, 0.4, 0.8)
    let density: Float = 0.1
    let maxOpacity: Float = 0.8
    let keep: Float = 0.75
    let expectedHaze = maxOpacity * (1 - exp(-density * 10))
    let expectedT = 1 - expectedHaze
    lighting.atmosphere = TraceAtmosphere(
        hazeColor: hazeColor, hazeDensity: density, hazeMaxOpacity: maxOpacity, hazeEmissionKeep: keep)

    try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: style, pass: pass, present: nil))
    let hazedDiffuse = try TraceFixtureReadback(Array(readTraceDiagnostics(tracer, device: device).prefix(7)))
        .rgb(center)
    try waitForRaytrace(renderer.drawTrace(freshTracer, camera: camera, style: style, pass: pass, present: nil))
    let freshHazed = try TraceFixtureReadback(Array(readTraceDiagnostics(freshTracer, device: device).prefix(7)))
        .rgb(center)
    let expectedDiffuse = V3(1, 0.5, 0) * expectedT + hazeColor * expectedHaze
    try traceCheck(
        error(hazedDiffuse, expectedDiffuse) < 0.01 && error(freshHazed, hazedDiffuse) < 0.001,
        "Analytical haze attenuates direct/indirect radiance and matches fresh-only temporal output")

    // Emissive surface preserves emission via hazeEmissionKeep.
    materialBase = 1
    try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: style, pass: pass, present: nil))
    let hazedEmissive = try TraceFixtureReadback(Array(readTraceDiagnostics(tracer, device: device).prefix(7)))
        .rgb(center)
    let emitT = lerp(expectedT, 1, keep)
    let expectedEmissive = V3(1, 0.5, 0) * expectedT + V3(2, 2, 2) * emitT + hazeColor * expectedHaze
    try traceCheck(
        error(hazedEmissive, expectedEmissive) < 0.01,
        "Analytical haze preserves emissive radiance via hazeEmissionKeep")

    // Progressive accumulation stays steady across frames instead of multiplying T repeatedly.
    materialBase = 0
    try waitForRaytrace(renderer.drawTrace(progTracer, camera: camera, style: style, pass: pass, present: nil))
    let prog1 = try TraceFixtureReadback(Array(readTraceDiagnostics(progTracer, device: device).prefix(7))).rgb(center)
    for _ in 0..<4 {
        try waitForRaytrace(renderer.drawTrace(progTracer, camera: camera, style: style, pass: pass, present: nil))
    }
    let prog5 = try TraceFixtureReadback(Array(readTraceDiagnostics(progTracer, device: device).prefix(7))).rgb(center)
    try traceCheck(
        error(prog1, expectedDiffuse) < 0.01 && error(prog5, expectedDiffuse) < 0.01,
        "Progressive accumulation keeps analytical haze attenuation constant across frames")
    print("Analytical haze, emissive preservation, progressive stability, and cloud shadow checks passed.")
}

private func checkWaterAbsorption(device: MTLDevice) throws {
    let size = CGSize(width: 65, height: 90)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let pass = try traceFixturePass(size, device: device)
    let style = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2).style
    var camera = Camera(
        pos: V3(0, 4, 0), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: V3(0, -1, 0),
        focal: 12, aspect: 2, cx: Float(grid.cols) / 2, cy: Float(grid.rows) / 2, orthographic: true)
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols
    func medium(_ boundary: Float = 2, _ cap: Float = 8, sigma: V3? = nil) -> TraceMedium {
        TraceMedium(absorption: sigma ?? V3(log(2), log(3), 0), boundaryY: boundary, distantLightDistance: cap)
    }
    func expected(_ distance: Float) -> V3 { V3(pow(2, -distance), pow(3, -distance), 1) }
    func plate(y: Float, down: Bool, material: UInt32, tag: UInt32) -> TraceMesh {
        let points = [V3(-3, y, 3), V3(3, y, 3), V3(3, y, -3), V3(-3, y, -3)]
        return TraceMesh(
            vertices: points.map { TraceVertex(position: $0, normal: V3(0, down ? -1 : 1, 0)) },
            indices: down ? [0, 2, 1, 0, 3, 2] : [0, 1, 2, 0, 2, 3],
            faces: Array(repeating: TraceFace(tag: tag, material: material), count: 2))
    }
    let floor = plate(y: 0, down: false, material: 0, tag: 0x102)
    let ceiling = plate(y: 5, down: true, material: 1, tag: 0x202)
    let white = V3(repeating: 1)
    let dark = TraceLighting(direction: V3(0, 1, 0), skyLow: .zero, skyHigh: .zero, directional: .zero)
    func tracer(
        _ medium: TraceMedium?, light: TraceLighting, reflection: Float = 0, emitter: Bool = false,
        temporal: PathTracingSettings.Temporal = .off
    ) throws -> PathTracer {
        let meshes = emitter ? [floor, ceiling] : [floor]
        let input = TraceScene(
            meshes: meshes,
            materials: [
                TraceMaterial(pigment: white, reflection: .mirror(reflection)),
                TraceMaterial(pigment: white, emission: TraceEmission(channel: 1)),
            ],
            medium: medium,
            instances: {
                meshes.indices.map { i in
                    TraceInstance(
                        mesh: i, tag: 0, materialBase: 0, translation: .zero,
                        linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: UInt64(i))
                }
            }, lighting: { light })
        return try renderer.makePathTracer(
            input: input,
            settings: PathTracingSettings(
                denoise: .off, sampling: RaytraceSampling(samples: 1, bounces: 1), diagnostics: true, temporal: temporal
            ))
    }
    func draw(_ tracer: PathTracer) throws -> [[UInt8]] {
        try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: style, pass: pass, present: nil))
        return try readTraceDiagnostics(tracer, device: device)
    }
    func rgb(_ frame: [[UInt8]]) -> V3 {
        let raw = frame[6].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * 16, as: SIMD4<Float>.self) }
        return V3(raw.x, raw.y, raw.z) * raw.w
    }

    var daylight = dark
    daylight.directional = white
    let unconfigured = try draw(tracer(nil, light: daylight))
    try traceCheck(
        try draw(tracer(medium(sigma: .zero), light: daylight)) == unconfigured,
        "A configured zero absorption medium matches legacy outputs")
    try traceCheck(
        error(rgb(try draw(tracer(medium(), light: daylight))), expected(4)) < 0.0001,
        "Primary and directional rays each traverse exactly two units of water")
    try traceCheck(
        error(rgb(try draw(tracer(medium(0), light: daylight))), white) < 0.0001,
        "Rays that reach the boundary from above travel through dry space")

    var spot = dark
    spot.spotLights = [
        SpotLight(
            positionAndRange: SIMD4(0, 1, 0, 4), directionAndOuterCos: SIMD4(0, -1, 0, 0.5),
            intensityAndInnerCos: SIMD4(1, 1, 1, 0.9))
    ]
    let spotDry = rgb(try draw(tracer(nil, light: spot)))
    try traceCheck(
        spotDry.x > 0.5 && error(rgb(try draw(tracer(medium(), light: spot))), spotDry * expected(3)) < 0.0001,
        "Spot attenuation uses its true endpoint in addition to the primary segment")

    var emission = dark
    emission.emissionScale.x = 1
    emission.emissionTransport = true
    try traceCheck(
        error(rgb(try draw(tracer(medium(), light: emission, reflection: 1, emitter: true))), expected(4)) < 0.0001,
        "A reflected emitter hit includes the water on the secondary segment")

    var sky = dark
    sky.skyHigh = white
    sky.skyLow = white
    let mirror = try tracer(medium(2, 0.75), light: sky, reflection: 1, temporal: .bounded)
    try traceCheck(
        error(rgb(try draw(mirror)), expected(2.75)) < 0.0001,
        "A reflection that misses uses the finite environment optical cap")
    camera.pos.y = 1.5
    let moved = try draw(mirror)
    let event = moved[10].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * 4, as: UInt32.self) }
    try traceCheck(
        event == 0 && error(rgb(moved), expected(2.25)) < 0.0001,
        "Reprojected indirect radiance uses the new camera-leg transmittance")
    print("Water absorption, finite environment paths, and temporal camera distance checks passed.")
}

private func checkDielectricTransport(device: MTLDevice) throws {
    let size = CGSize(width: 65, height: 90)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let pass = try traceFixturePass(size, device: device)
    let style = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2).style
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols
    let white = V3(repeating: 1)
    let air = TraceMaterial(pigment: white, reflection: .dielectric(1))
    let emitter = TraceMaterial(pigment: white, emission: TraceEmission(channel: 1))
    var light = TraceLighting(direction: V3(0, 1, 0), skyLow: .zero, skyHigh: .zero, directional: .zero)
    light.emissionScale.x = 1
    light.emissionTransport = true

    func face(_ y: Float, down: Bool = false, x: Float = 0, halfWidth: Float = 12, material: UInt32 = 0)
        -> TraceMesh
    {
        let points = [
            V3(x - halfWidth, y, 4), V3(x + halfWidth, y, 4),
            V3(x + halfWidth, y, -4), V3(x - halfWidth, y, -4),
        ]
        return TraceMesh(
            vertices: points.map { TraceVertex(position: $0, normal: V3(0, down ? -1 : 1, 0)) },
            indices: down ? [0, 2, 1, 0, 3, 2] : [0, 1, 2, 0, 2, 3],
            faces: Array(repeating: TraceFace(tag: 0x101 + material, material: material), count: 2))
    }
    let slab = [face(3), face(2, down: true)]
    let floor = face(0, material: 1)
    func fixture(
        _ meshes: [TraceMesh], index: Float, sigma: Float = 0, samples: UInt32 = 1,
        temporal: PathTracingSettings.Temporal = .off
    ) throws -> PathTracer {
        let input = TraceScene(
            meshes: meshes, materials: [air, emitter],
            medium: TraceMedium(
                absorption: V3(repeating: sigma), boundaryY: 10, distantLightDistance: 8,
                refractiveIndex: index),
            instances: {
                meshes.indices.map {
                    TraceInstance(
                        mesh: $0, tag: 0, materialBase: 0, translation: .zero,
                        linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: UInt64($0))
                }
            }, lighting: { light })
        return try renderer.makePathTracer(
            input: input,
            settings: PathTracingSettings(
                denoise: .off, sampling: RaytraceSampling(samples: samples, bounces: 2),
                diagnostics: true, temporal: temporal))
    }
    func draw(_ tracer: PathTracer, angle: Float = 0) throws -> [[UInt8]] {
        let camera = Camera(
            pos: V3(0, 4, 0), right: V3(cos(angle), sin(angle), 0), up: V3(0, 0, -1),
            fwd: V3(sin(angle), -cos(angle), 0), focal: 40, aspect: 2,
            cx: Float(grid.cols / 2) + 0.5, cy: Float(grid.rows / 2) + 0.5, orthographic: true)
        try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: style, pass: pass, present: nil))
        return try readTraceDiagnostics(tracer, device: device)
    }
    func rgb(_ frame: [[UInt8]]) -> V3 {
        let raw = frame[6].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * 16, as: SIMD4<Float>.self) }
        return V3(raw.x, raw.y, raw.z) * raw.w
    }

    let water: Float = 4 / 3
    let reflectance: Float = 1 / 49
    let normal = rgb(try draw(fixture(slab + [floor], index: water, samples: 512)))
    try traceCheck(
        error(normal, white * pow(1 - reflectance, 2)) < 0.035,
        "A two-interface air slab at normal incidence transmits the expected Fresnel fraction (\(normal))")

    let angle = Float.pi / 6
    let refractedX = 3 * tan(angle) + tan(asin(water * sin(angle)))
    let receiver = face(0, x: refractedX, halfWidth: 0.13, material: 1)
    try traceCheck(
        rgb(try draw(fixture(slab + [receiver], index: water, samples: 32), angle: angle)).x > 0.75
            && rgb(try draw(fixture(slab + [receiver], index: 1), angle: angle)).x < 0.0001,
        "Snell refraction displaces the exit ray onto the predicted receiver")

    let ceiling = face(5, down: true, material: 1)
    let tir = rgb(try draw(fixture(slab + [ceiling], index: water), angle: .pi / 3))
    try traceCheck(error(tir, white) < 0.0001, "Water-to-air rays above the critical angle reflect all radiance")

    let overlap = [face(3), face(1.5, down: true), face(2.5), face(1, down: true), floor]
    let attenuated = rgb(try draw(fixture(overlap, index: 1, sigma: log(2))))
    try traceCheck(
        error(attenuated, white * 0.25) < 0.0001,
        "Index-matched overlapping air regions exclude exactly their union from absorption")

    let temporal = try fixture(slab + [floor], index: water, temporal: .bounded)
    _ = try draw(temporal)
    let frame = try draw(temporal)
    let event = frame[10].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * 4, as: UInt32.self) }
    try traceCheck(event & 255 == 12, "A primary dielectric hit rejects temporal surface radiance")
    print("Dielectric Fresnel, Snell refraction, total internal reflection, air overlap, and history checks passed.")
}

private func checkThinTransmission(device: MTLDevice) throws {
    let size = CGSize(width: 65, height: 90)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let pass = try traceFixturePass(size, device: device)
    let style = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2).style
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols
    let white = V3(repeating: 1)
    let up = V3(0, 1, 0)
    let dark = TraceLighting(direction: up, skyLow: .zero, skyHigh: .zero, directional: .zero)
    let camera = Camera(
        pos: V3(0, 1, 0), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: -up,
        focal: 40, aspect: 2, cx: Float(grid.cols / 2) + 0.5, cy: Float(grid.rows / 2) + 0.5,
        orthographic: true)

    func plate(
        _ y: Float, x: Float = 0, width: Float = 6, down: Bool = false, material: UInt32 = 0,
        samplesEmission: Bool = false
    ) -> TraceMesh {
        let points = [
            V3(x - width, y, width), V3(x + width, y, width),
            V3(x + width, y, -width), V3(x - width, y, -width),
        ]
        return TraceMesh(
            vertices: points.map { TraceVertex(position: $0, normal: down ? -up : up) },
            indices: down ? [0, 2, 1, 0, 3, 2] : [0, 1, 2, 0, 2, 3],
            faces: Array(repeating: TraceFace(tag: 0x101 + material * 0x100, material: material), count: 2),
            samplesEmission: samplesEmission)
    }
    let sheet = plate(0)
    let emitter = TraceMaterial(pigment: white, emission: TraceEmission(channel: 1))
    func draw(
        _ transmission: Float, light: TraceLighting, extra: [TraceMesh] = [], medium: TraceMedium? = nil,
        mis: Bool = true, samples: UInt32 = 1
    ) throws -> V3 {
        let meshes = [sheet] + extra
        let input = TraceScene(
            meshes: meshes,
            materials: [TraceMaterial(pigment: white, twoSided: true, thinTransmission: transmission), emitter],
            medium: medium,
            instances: {
                meshes.indices.map {
                    TraceInstance(
                        mesh: $0, tag: 0, materialBase: 0, translation: .zero,
                        linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: UInt64($0))
                }
            }, lighting: { light })
        let tracer = try renderer.makePathTracer(
            input: input,
            settings: PathTracingSettings(
                multipleImportance: mis, denoise: .off, sampling: RaytraceSampling(samples: samples, bounces: 1),
                diagnostics: true))
        try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: style, pass: pass, present: nil))
        let bytes = try readTraceDiagnostics(tracer, device: device)[6]
        let raw = bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * 16, as: SIMD4<Float>.self) }
        return V3(raw.x, raw.y, raw.z) * raw.w
    }
    var front = dark
    front.directional = white
    var back = front
    back.direction = -up
    try traceCheck(
        error(try draw(0, light: front), white) < 0.0001 && error(try draw(0, light: back), .zero) < 0.0001
            && error(try draw(0.25, light: front), white * 0.75) < 0.0001
            && error(try draw(0.25, light: back), white * 0.25) < 0.0001,
        "Thin diffuse transport partitions matched directional front and back illumination")
    try traceCheck(
        error(try draw(0.25, light: back, extra: [plate(-0.5, material: 1)]), .zero) < 0.0001,
        "Occlusion is evaluated from the back side of a thin sheet")

    let water = TraceMedium(absorption: V3(log(2), log(3), 0), boundaryY: 4, distantLightDistance: 2)
    try traceCheck(
        error(try draw(0.25, light: back, medium: water), V3(1 / 8, 1 / 27, 1) * 0.25) < 0.0001,
        "Thin transmission retains water attenuation on both sides of the sheet")

    var spot = dark
    spot.spotLights = [
        SpotLight(
            positionAndRange: SIMD4(0, -1, 0, 4), directionAndOuterCos: SIMD4(0, 1, 0, 0.5),
            intensityAndInnerCos: SIMD4(1, 1, 1, 0.9))
    ]
    try traceCheck(
        error(try draw(0.25, light: spot), white * (0.25 * pow(15.0 / 16, 2))) < 0.0001,
        "Spotlights can illuminate the opposite side with their ordinary falloff")

    var emission = dark
    emission.emissionScale.x = 1
    emission.emissionTransport = true
    let bounceEmitter = plate(-0.02, width: 100, material: 1)
    try traceCheck(
        error(try draw(1, light: emission, extra: [bounceEmitter], samples: 32), white) < 0.0001
            && error(try draw(0, light: emission, extra: [bounceEmitter], samples: 32), .zero) < 0.0001,
        "The thin BSDF crosses the sheet and preserves emitter radiance at full transmission")

    let upperLight = plate(0.75, x: 1, width: 0.5, down: true, material: 1, samplesEmission: true)
    let lowerLight = plate(-0.75, x: 1, width: 0.5, material: 1, samplesEmission: true)
    let upper = try draw(0.25, light: emission, extra: [upperLight], samples: 1024)
    let lower = try draw(0.25, light: emission, extra: [lowerLight], samples: 1024)
    let lowerNEE = try draw(0.25, light: emission, extra: [lowerLight], mis: false, samples: 1024)
    try traceCheck(
        lower.x > 0.01 && error(upper, lower * 3) < 0.009 && error(lower, lowerNEE) < 0.004,
        "Front and back area paths agree with the lobe weights and MIS (\(upper), \(lower), \(lowerNEE))")
    print("Thin diffuse transmission, back-side visibility, water attenuation, and area MIS checks passed.")
}

private func checkSingleScattering(device: MTLDevice) throws {
    let size = CGSize(width: 65, height: 90)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let pass = try traceFixturePass(size, device: device)
    let style = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2).style
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols
    let white = V3(repeating: 1)
    let absorption = V3(0.2, 0.1, 0)
    let scattering: Float = 0.25
    let distance: Float = 3
    let cap: Float = 4
    let towardLight = V3(1, 0, 0)
    var camera = Camera(
        pos: V3(0, 1, 0), right: V3(1, 0, 0), up: V3(0, 1, 0), fwd: V3(0, 0, -1),
        focal: 40, aspect: 2, cx: Float(grid.cols / 2) + 0.5, cy: Float(grid.rows / 2) + 0.5,
        orthographic: true)

    func quad(_ points: [V3], normal: V3, material: UInt32 = 0) -> TraceMesh {
        TraceMesh(
            vertices: points.map { TraceVertex(position: $0, normal: normal) },
            indices: [0, 1, 2, 0, 2, 3],
            faces: Array(repeating: TraceFace(tag: 0x101, material: material), count: 2))
    }
    let wall = quad(
        [V3(-3, -1, -3), V3(3, -1, -3), V3(3, 3, -3), V3(-3, 3, -3)], normal: V3(0, 0, 1), material: 1)
    let blocker = quad(
        [V3(1, -1, 1), V3(1, -1, -5), V3(1, 3, -5), V3(1, 3, 1)], normal: towardLight)
    func draw(
        _ meshes: [TraceMesh], direction: V3 = V3(1, 0, 0), active: Bool = true,
        sigmaA: V3? = nil, sigmaS: Float? = nil, temporal: PathTracingSettings.Temporal = .off,
        exposure: Float = 1
    ) throws -> [[UInt8]] {
        let light = TraceLighting(
            direction: direction, skyLow: .zero, skyHigh: .zero, directional: active ? white : .zero,
            emissionScale: SIMD4(active ? 0 : 1, 0, 0, 0))
        let input = TraceScene(
            meshes: meshes,
            materials: [
                TraceMaterial(pigment: .zero), TraceMaterial(pigment: white, emission: TraceEmission(channel: 1)),
            ],
            resolveExposure: exposure,
            medium: TraceMedium(
                absorption: sigmaA ?? absorption, boundaryY: 2, distantLightDistance: cap,
                scattering: sigmaS ?? scattering),
            instances: {
                meshes.indices.map {
                    TraceInstance(
                        mesh: $0, tag: 0, materialBase: 0, translation: .zero,
                        linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: UInt64($0))
                }
            }, lighting: { light })
        let tracer = try renderer.makePathTracer(
            input: input,
            settings: PathTracingSettings(denoise: .off, diagnostics: true, temporal: temporal))
        try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: style, pass: pass, present: nil))
        return try readTraceDiagnostics(tracer, device: device)
    }
    func value(_ bytes: [UInt8]) -> SIMD4<Float> {
        bytes.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * 16, as: SIMD4<Float>.self) }
    }
    func rgb(_ value: SIMD4<Float>) -> V3 { V3(value.x, value.y, value.z) }
    func expected(_ view: Float, light: Float) -> V3 {
        func channel(_ sigmaA: Float) -> Float {
            let sigmaT = sigmaA + scattering
            return scattering / (4 * .pi) * exp(-sigmaT * light) * (1 - exp(-sigmaT * view)) / sigmaT
        }
        return V3(channel(absorption.x), channel(absorption.y), channel(absorption.z))
    }
    let lit = try draw([wall])
    let volume = value(lit[7])
    try traceCheck(
        volume.w == 6 && error(rgb(volume), expected(distance, light: cap)) < 0.00001,
        "Directional single scattering matches the analytical homogeneous RGB integral (\(volume))")
    let shadow = value(try draw([wall, blocker])[7])
    let reversed = value(try draw([wall, blocker], direction: -towardLight)[7])
    try traceCheck(
        shadow.w == 6 && rgb(shadow) == .zero && error(rgb(reversed), rgb(volume)) < 0.00001,
        "Volume illumination is occluded and responds to directional changes")

    let miss = try draw([blocker], direction: -towardLight, temporal: .bounded)
    let missTag = miss[1].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * 4, as: UInt32.self) }
    try traceCheck(
        missTag == 0 && miss[2][center * 4 + 3] != 0
            && error(rgb(value(miss[11])), expected(cap, light: cap)) < 0.00001,
        "A miss shows volume glyphs within the optical cap without claiming a surface or history")
    let exposedMiss = try draw([blocker], direction: -towardLight, temporal: .bounded, exposure: 1.25)
    let exposedRed = Int((expected(cap, light: cap).x * 1.25 * 255).rounded())
    try traceCheck(
        exposedMiss[11] == miss[11] && abs(Int(exposedMiss[2][center * 4]) - exposedRed) <= 1,
        "Resolve exposure scales displayed volume on a miss while preserving the physical volume plane")
    try traceCheck(
        try draw([wall], temporal: .bounded)[11] == lit[7],
        "Surface temporal accumulation leaves the separate deterministic volume plane intact")

    let withoutSource = try draw([wall], active: false)
    let absorptionOnly = try draw([wall], active: false, sigmaA: absorption + scattering, sigmaS: 0)
    try traceCheck(
        Array(withoutSource.dropLast()) == absorptionOnly && value(withoutSource[7]) == .zero,
        "With no incident light, scattering extinction matches equivalent absorption and adds no radiance")

    camera.pos.y = 3
    let dry = try draw([blocker], direction: -towardLight)
    try traceCheck(value(dry[7]) == .zero, "A primary miss above the waterline launches no volume queries")
    camera.fwd = V3(0, -1, 0)
    camera.up = V3(0, 0, -1)
    let floor = quad(
        [V3(-3, -1, 3), V3(3, -1, 3), V3(3, -1, -3), V3(-3, -1, -3)], normal: V3(0, 1, 0), material: 1)
    let crossing = value(try draw([floor])[7])
    try traceCheck(
        error(rgb(crossing), expected(3, light: cap)) < 0.00001,
        "A ray that crosses the waterline integrates only the submerged part of the camera path")
    print("Homogeneous volume radiance, directional occlusion, miss glyphs, and extinction checks passed.")
}

private func checkFocusedDirectionalLight(device: MTLDevice) throws {
    let size = CGSize(width: 65, height: 90)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let pass = try traceFixturePass(size, device: device)
    let style = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2).style
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols
    let up = V3(0, 1, 0)
    let white = V3(repeating: 1)
    let direction = V3(0.6, 0.8, 0)
    let index: Float = 4 / 3
    let sigma: Float = 0.1
    let camera = Camera(
        pos: V3(0, 1, 0), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: -up,
        focal: 40, aspect: 2, cx: Float(grid.cols / 2) + 0.5, cy: Float(grid.rows / 2) + 0.5,
        orthographic: true)

    func plate(y: Float, x: Float = 0, span: Float = 5, tag: UInt32) -> TraceMesh {
        let vertices = [
            V3(x - span, y, span), V3(x + span, y, span), V3(x + span, y, -span), V3(x - span, y, -span),
        ]
        return TraceMesh(
            vertices: vertices.map { TraceVertex(position: $0, normal: up) },
            indices: [0, 1, 2, 0, 2, 3], faces: Array(repeating: TraceFace(tag: tag), count: 2))
    }
    let floor = plate(y: 0, tag: 0x101)
    let flat = TraceSurfaceWaves(first: .zero, second: .zero, third: .zero)
    func render(
        _ waves: TraceSurfaceWaves?, blocker: TraceMesh? = nil, sun: V3? = nil, samples: UInt32 = 1,
        boundaryY: Float = 2
    ) throws -> (radiance: V3, shadow: V3) {
        let meshes = [floor] + (blocker.map { [$0] } ?? [])
        let input = TraceScene(
            meshes: meshes, materials: [TraceMaterial(pigment: white)],
            medium: TraceMedium(
                absorption: V3(repeating: sigma), boundaryY: boundaryY, distantLightDistance: 8, refractiveIndex: index),
            surfaceWaves: waves.map { value in { value } },
            instances: {
                meshes.indices.map {
                    TraceInstance(
                        mesh: $0, tag: 0, materialBase: 0, translation: .zero,
                        linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: UInt64($0))
                }
            },
            lighting: { TraceLighting(direction: sun ?? direction, skyLow: .zero, skyHigh: .zero, directional: white) })
        let tracer = try renderer.makePathTracer(
            input: input,
            settings: PathTracingSettings(
                denoise: .off, sampling: RaytraceSampling(samples: samples, bounces: 1), diagnostics: true))
        try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: style, pass: pass, present: nil))
        let frame = try readTraceDiagnostics(tracer, device: device)
        let raw = frame[6].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * 16, as: SIMD4<Float>.self) }
        let effects = frame[4].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * 16, as: SIMD4<Float>.self) }
        return (V3(raw.x, raw.y, raw.z) * raw.w, V3(effects.x, effects.y, effects.w))
    }
    let sine = direction.x / index
    let cosine = sqrt(1 - sine * sine)
    let rs = (direction.y - index * cosine) / (direction.y + index * cosine)
    let rp = (index * direction.y - cosine) / (index * direction.y + cosine)
    let expected = white * (direction.y * (1 - (rs * rs + rp * rp) / 2) * exp(-sigma * (1 + 2 / cosine)))
    try traceCheck(
        error(try render(flat).radiance, expected) < 0.0001,
        "A flat interface matches analytical Snell/Fresnel directional energy and optical distance")
    let shallow = try render(flat, sun: up, boundaryY: 0.002)
    let broad = try render(nil, sun: up, boundaryY: 0.002)
    try traceCheck(
        shallow.radiance.x.isFinite && shallow.radiance.x > 0 && shallow.shadow.y == broad.shadow.y,
        "A focused connection ending within the shadow bias keeps finite light without a visibility query")
    let bent = try render(flat, blocker: plate(y: 0.9, x: 0.9 * sine / cosine, span: 0.06, tag: 0x404))
    try traceCheck(
        bent.radiance == .zero && bent.shadow.x == 4 && bent.shadow.y == 1,
        "The finite bent shadow ray detects the actual blocker exactly once")
    for y: Float in [0.9, 2.5] {
        let x = y < 2 ? y * direction.x / direction.y : y * sine / cosine
        try traceCheck(
            error(try render(flat, blocker: plate(y: y, x: x, span: 0.06, tag: 0x404)).radiance, expected) < 0.0001,
            "Blockers on the straight leg or beyond the entry do not block the focused light")
    }
    let sun = simd_normalize(V3(1, 0.2, 0))
    try traceCheck(
        try render(flat, sun: sun).radiance == render(nil, sun: sun).radiance,
        "At grazing incidence the tracer smoothly returns to the broad directional model")
    let trough = TraceSurfaceWaves(first: SIMD4(4, 0, 0.02, 0.4), second: .zero, third: .zero)
    let crest = TraceSurfaceWaves(first: SIMD4(4, 0, 0.02, 3.5), second: .zero, third: .zero)
    let a = try render(trough).radiance
    let b = try render(crest).radiance
    try traceCheck(
        error(a, b) > 0.01 && a == (try render(trough, samples: 4).radiance),
        "Changing the wave phase changes focused irradiance independently of trace sample count")
    print(
        "Flat-interface optics, bent geometry visibility, angular fallback, and deterministic caustic phase checks passed."
    )
}

private func checkTemporalHistory(device: MTLDevice) throws {
    let size = CGSize(width: 165, height: 110)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let pass = try traceFixturePass(size, device: device)
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let scene = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2)
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols
    let vertices = [V3(-2, 0, -2), V3(-2, 0, 4), V3(4, 0, -2)].map {
        TraceVertex(position: $0, normal: V3(0, 1, 0))
    }
    let mesh = TraceMesh(vertices: vertices, indices: [0, 1, 2], faces: [TraceFace()])
    func instance(_ id: UInt64, _ pos: V3 = .zero, _ linear: simd_float3x3 = matrix_identity_float3x3)
        -> TraceInstance
    {
        TraceInstance(
            mesh: 0, tag: 0x102, materialBase: 0, translation: pos,
            linear: linear, normal: linear.inverse.transpose, id: id)
    }
    // Force a transform upload larger than Metal's 4 KiB inline binding limit.
    var instances = [instance(7)] + (1...64).map { instance(UInt64(100 + $0), V3(Float($0) + 10, 0, 0)) }
    let input = TraceScene(
        meshes: [mesh], materials: [TraceMaterial(pigment: V3(repeating: 0.5))], instanceCapacity: 66,
        instances: { instances },
        lighting: {
            TraceLighting(
                direction: V3(0, 1, 0), skyLow: V3(repeating: 0.2),
                skyHigh: V3(repeating: 0.2), directional: V3(repeating: 0.4))
        })
    let settings = PathTracingSettings(
        denoise: .off, sampling: RaytraceSampling(samples: 2), diagnostics: true, temporal: .bounded)
    let tracer = try renderer.makePathTracer(input: input, settings: settings)
    let otherRenderer = try traceFixtureRenderer(device, grid: grid)
    let otherPass = try traceFixturePass(size, device: device)
    let other = try otherRenderer.makePathTracer(input: input, settings: settings)
    var camera = Camera(
        pos: V3(0, 2, 0), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: V3(0, -1, 0),
        focal: 12, aspect: 2, cx: Float(grid.cols) / 2, cy: Float(grid.rows) / 2, orthographic: true)

    func read(
        _ camera: Camera, renderer: SceneRenderer, tracer: PathTracer, pass: MTLRenderPassDescriptor
    ) throws -> (SIMD4<Float>, UInt32) {
        try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: scene.style, pass: pass, present: nil))
        let layers = try readTraceDiagnostics(tracer, device: device)
        return (
            layers[9].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * 16, as: SIMD4<Float>.self) },
            layers[10].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * 4, as: UInt32.self) }
        )
    }

    func draw(_ camera: Camera) throws -> (SIMD4<Float>, UInt32) {
        try read(camera, renderer: renderer, tracer: tracer, pass: pass)
    }

    let first = try draw(camera)
    try traceCheck(first.0.x == 1 && first.0.y == 2 && first.0.w == 0, "Temporal bootstrap")
    camera.pos.x += 1 / (camera.focal * camera.aspect)
    let translatedCamera = try draw(camera)
    try traceCheck(translatedCamera.0.x == 2 && translatedCamera.0.y == 4, "Reproject a one-cell camera pan")
    let independent = try read(camera, renderer: otherRenderer, tracer: other, pass: otherPass)
    try traceCheck(independent.0 == first.0, "Each viewport starts with independent history")
    instances[0] = instance(7, V3(0.125, 0, 0))
    try traceCheck(try draw(camera).0.x == 3, "Reproject rigid translation with 65 instances")
    let rotation = simd_float3x3(simd_quatf(angle: 0.36, axis: V3(1, 0, 0)))
    instances[0] = instance(7, V3(0.125, 0, 0), rotation)
    try traceCheck(try draw(camera).0.x == 4, "Validate a rotated normal in the prior space")

    instances.append(instance(9, V3(0, 0.5, 0)))
    try traceCheck(try draw(camera).0.w == 0, "Reject history for a newly occluding object")
    instances.removeLast()
    let revealed = try draw(camera)
    try traceCheck(revealed.0.x == 1 && revealed.0.w == 0, "Reject disoccluded receiver history")

    var below = camera
    below.pos.y = -2
    below.fwd = -camera.fwd
    let back = try draw(below)
    try traceCheck(back.0 == .zero && back.1 == 11, "Tagged backfaces do not accumulate paths")
    let cut = try draw(camera)
    try traceCheck(cut.0.x == 1 && cut.1 == (2 | 2 << 8), "A camera cut starts fresh")
    tracer.resetHistory()
    try traceCheck(try draw(camera).0.x == 1, "Explicit reset clears viewport history")
    try traceCheck(
        try read(camera, renderer: otherRenderer, tracer: other, pass: otherPass).0.x == 2,
        "A different viewport validates its own previous pose after world changes")
    print("Temporal camera, rigid motion, 65-instance upload, disocclusion, and viewport checks passed.")
}

private func checkReefDeformation(device: MTLDevice) throws {
    let size = CGSize(width: 960, height: 600)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let pass = try traceFixturePass(size, device: device)
    let scene = ReefScene(cols: grid.cols, rows: grid.rows, cellAspect: 2, seed: 7, clock: .fixed(43_200))
    scene.advance(7.25)
    let camera = scene.cam
    let settings = PathTracingSettings(diagnostics: true, temporal: .bounded)
    var input = try scene.makeTraceInput(device: device)
    guard let waves = input.surfaceWaves else { throw offscreenFailure("Missing Reef surface waves.") }
    var invalidWaves = false
    input.surfaceWaves = {
        invalidWaves ? TraceSurfaceWaves(first: SIMD4(0, 0, -1, 0), second: .zero, third: .zero) : waves()
    }
    let tracer = try renderer.makePathTracer(input: input, settings: settings)
    func draw(_ tracer: PathTracer, camera: Camera) throws -> [[UInt8]] {
        try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: scene.style, pass: pass, present: nil))
        return try readTraceDiagnostics(tracer, device: device)
    }
    func read<T>(_ layer: [UInt8], _ type: T.Type) -> [T] {
        stride(from: 0, to: layer.count, by: MemoryLayout<T>.stride).map { offset in
            layer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: type) }
        }
    }
    let first = try draw(tracer, camera: camera)
    var shifted = camera
    shifted.pos.x += 0.01
    _ = try draw(tracer, camera: shifted)
    try traceCheck(
        tracer.acceleration.deformRefits == 0 && tracer.acceleration.refits == 0
            && tracer.acceleration.rebuilds == 0, "Reef camera motion leaves frozen geometry alone")

    scene.advance(1 / 60)
    invalidWaves = true
    do {
        _ = try draw(tracer, camera: camera)
        throw offscreenFailure("Expected invalid Reef waves to reject the frame.")
    } catch let error as PathTracingError {
        try traceCheck(error.localizedDescription == "Invalid path tracing surface waves.", "Reject invalid live waves")
    }
    try traceCheck(tracer.acceleration.deformRefits == 0, "A rejected frame leaves the deformation pose untouched")
    invalidWaves = false
    var last = try draw(tracer, camera: camera)
    for _ in 1..<8 {
        scene.advance(1 / 60)
        last = try draw(tracer, camera: camera)
    }
    try traceCheck(
        tracer.acceleration.deformRefits == 8 && tracer.acceleration.refits == 8
            && tracer.acceleration.rebuilds == 0, "One dynamic mesh and instance refit per Reef tick")

    let firstTags = read(first[1], UInt32.self)
    let lastTags = read(last[1], UInt32.self)
    let firstSurface = read(first[0], SIMD4<Float>.self)
    let lastSurface = read(last[0], SIMD4<Float>.self)
    let events = read(last[10], UInt32.self)
    let groups: [(String, (UInt32) -> Bool)] = [
        ("fish", { $0 == 1 }), ("coral", { (20..<100).contains($0) }), ("tentacle", { $0 >= 100 }),
    ]
    for (name, includes) in groups {
        let stable = lastTags.indices.filter { firstTags[$0] == lastTags[$0] && includes(lastTags[$0] >> 8) }
        let changed = stable.filter { abs(firstSurface[$0].w - lastSurface[$0].w) > 0.0001 }
        try traceCheck(!changed.isEmpty, "Reef \(name) intersections move while the camera is fixed")
        try traceCheck(changed.contains { events[$0] == 0 }, "Reef \(name) deformed hits reuse valid history")
        print(
            "Reef \(name): \(changed.count) moved same-owner hits, \(changed.filter { events[$0] == 0 }.count) accepted."
        )
    }
    try traceCheck(
        lastTags.indices.contains {
            firstTags[$0] == 0x902 && lastTags[$0] == 0x902
                && firstSurface[$0].w == lastSurface[$0].w && events[$0] == 0
        }, "Reef sand retains geometry and history during the refit")

    let fresh = try renderer.makePathTracer(input: scene.makeTraceInput(device: device), settings: settings)
    let rebuilt = try draw(fresh, camera: camera)
    try traceCheck(last[1] == rebuilt[1], "Reef refit and fresh build agree on visible owners")
    let rebuiltSurface = read(rebuilt[0], SIMD4<Float>.self)
    try traceCheck(
        zip(lastSurface, rebuiltSurface).allSatisfy { a, b in
            simd_reduce_max(abs(a - b)) < 0.0001
        }, "Reef refit and fresh build agree on visible surface normals and depth")
}

private func checkDeformingGlyphs(device: MTLDevice) throws {
    let size = CGSize(width: 165, height: 110)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let pass = try traceFixturePass(size, device: device)
    let style = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2).style
    let camera = Camera(
        pos: V3(0, 2, 0), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: V3(0, -1, 0),
        focal: 12, aspect: 2, cx: Float(grid.cols) / 2, cy: Float(grid.rows) / 2, orthographic: true)
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols
    let library = try device.makeLibrary(
        source: """
            #include <metal_stdlib>
            using namespace metal;
            struct Vertex { float3 position, normal; };
            kernel void slide(const device Vertex *rest [[buffer(0)]], device Vertex *posed [[buffer(1)]],
                              constant float4 &pose [[buffer(3)]], uint i [[thread_position_in_grid]]) {
                Vertex v = rest[i];
                v.position.x += pose.x;
                posed[i] = v;
            }
            """, options: nil)
    guard let parameters = device.makeBuffer(length: 16) else { throw offscreenFailure("Missing slide parameters.") }
    let pipeline = try library.computePipeline("slide")
    let settings = PathTracingSettings(diagnostics: true, temporal: .bounded)
    let oldGlyph = ch("=") - 32, brightGlyph = ch("+") - 32
    func run(tracking: Bool, shift: Float, split: Bool = false) throws -> (glyph: UInt8, transport: [[UInt8]]) {
        let points =
            split
            ? [
                V3(-2, 0, -1), V3(0.003, 0, 6), V3(0.003, 0, -1),
                V3(0.003, 0, -1), V3(0.003, 0, 6), V3(2, 0, -1),
            ]
            : [V3(-2, 0, -1), V3(-2, 0, 6), V3(4, 0, -1)]
        let mesh = TraceMesh(
            vertices: points.map { TraceVertex(position: $0, normal: V3(0, 1, 0)) },
            indices: points.indices.map(UInt32.init), faces: Array(repeating: TraceFace(), count: points.count / 3))
        var pose: Float = 0
        var strength: Float = 0.49
        let input = TraceScene(
            meshes: [mesh], materials: [TraceMaterial(pigment: V3(repeating: 1))],
            deformation: TraceDeformation(
                mesh: 0, pose: { SIMD4(pose, 0, 0, 0) }, pipeline: pipeline, parameters: parameters,
                tracksGlyphMotion: tracking),
            instances: {
                [
                    TraceInstance(
                        mesh: 0, tag: 0x102, materialBase: 0, translation: .zero,
                        linear: matrix_identity_float3x3, normal: matrix_identity_float3x3)
                ]
            },
            lighting: {
                TraceLighting(
                    direction: V3(0, 1, 0), skyLow: .zero, skyHigh: .zero, directional: V3(repeating: strength))
            })
        let tracer = try renderer.makePathTracer(input: input, settings: settings)
        func draw() throws -> [[UInt8]] {
            try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: style, pass: pass, present: nil))
            return try readTraceDiagnostics(tracer, device: device)
        }
        let first = try draw()
        try traceCheck(first[2][center * 4 + 3] == oldGlyph, "Start below the glyph threshold")
        pose = shift
        strength = 0.51
        let last = try draw()
        let tag = last[1].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * 4, as: UInt32.self) }
        let event = last[10].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: center * 4, as: UInt32.self) }
        try traceCheck(tag == 0x102 && event == 0, "The sampled triangle remains covered and reuses radiance history")
        return (last[2][center * 4 + 3], [last[6], last[8]])
    }

    let frozen = try run(tracking: true, shift: 0)
    let legacy = try run(tracking: false, shift: 2.0 / 24)
    let moved = try run(tracking: true, shift: 2.0 / 24)
    try traceCheck(
        frozen.glyph == oldGlyph && legacy.glyph == oldGlyph && moved.glyph == brightGlyph,
        "Deforming glyphs retain hysteresis when still and release it during fast movement")
    try traceCheck(legacy.transport == moved.transport, "Glyph motion leaves temporal radiance unchanged")

    let neighbor = try run(tracking: false, shift: -0.02, split: true)
    let crossed = try run(tracking: true, shift: -0.02, split: true)
    try traceCheck(
        neighbor.glyph == oldGlyph && crossed.glyph == brightGlyph,
        "A neighboring primitive match cannot authorize reusing the old glyph in this cell")
    print("Deforming glyph motion, stationary hold, and same-cell primitive checks passed.")
}

private func checkDeformingHistory(device: MTLDevice, queue: MTLCommandQueue) throws {
    let size = CGSize(width: 165, height: 110)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let pass = try traceFixturePass(size, device: device)
    let style = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2).style
    var camera = Camera(
        pos: V3(0, 2, 0), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: V3(0, -1, 0),
        focal: 12, aspect: 2, cx: Float(grid.cols) / 2, cy: Float(grid.rows) / 2, orthographic: true)
    let row = grid.rows / 2
    let center = grid.cols / 2
    func vertex(_ x: Float, _ y: Float, _ z: Float) -> TraceVertex {
        TraceVertex(position: V3(x, y, z), normal: V3(0, 1, 0))
    }
    let ground = TraceMesh(
        vertices: [vertex(-3, -1, -2), vertex(-3, -1, 4), vertex(4, -1, -2)],
        indices: [0, 1, 2], faces: [TraceFace()])
    // The lower triangle shares the upper triangle's tag, material and instance ID.
    let receiver = [vertex(-0.91, -0.035, -0.4), vertex(-0.91, -0.035, 1.2), vertex(0.8, -0.035, -0.4)]
    let card = [vertex(-0.19, 0, 0.36), vertex(0.36, 0, -0.3), vertex(-0.19, 0, -0.3)]
    let folded = TraceMesh(vertices: receiver + card, indices: [0, 1, 2, 5, 3, 4], faces: [TraceFace(), TraceFace()])
    let replacement = TraceMesh(vertices: card, indices: [2, 0, 1], faces: [TraceFace()])
    let library = try device.makeLibrary(
        source: """
            #include <metal_stdlib>
            using namespace metal;
            struct Vertex { float3 position, normal; };
            kernel void morph(const device Vertex *rest [[buffer(0)]], device Vertex *posed [[buffer(1)]],
                              constant float4 &pose [[buffer(3)]], uint i [[thread_position_in_grid]]) {
                Vertex v = rest[i];
                if (i >= 3) {
                    v.position.x += pose.x * (1.0f + 0.5f * v.position.z);
                    v.position.y += pose.y * v.position.z;
                    v.normal = normalize(float3(pose.z, 1.0f, -pose.y));
                    if (pose.w > 0.0f) v.position.yz = float2(0.0f);
                }
                posed[i] = v;
            }
            """, options: nil)
    guard let parameters = device.makeBuffer(length: 16) else { throw offscreenFailure("Missing morph parameters.") }
    var pose = SIMD4<Float>(-0.42, 0, 0, 0)
    func instance(_ mesh: Int, id: UInt64, translation: V3 = .zero, angle: Float = 0) -> TraceInstance {
        let rotation = simd_float3x3(simd_quatf(angle: angle, axis: V3(1, 0, 0)))
        return TraceInstance(
            mesh: mesh, tag: mesh == 0 ? 0x102 : 0x202, materialBase: 0, translation: translation,
            linear: rotation, normal: rotation, id: id)
    }
    var cardInstance = instance(1, id: 2)
    let input = TraceScene(
        meshes: [ground, folded, replacement], materials: [TraceMaterial(pigment: V3(repeating: 0.5))],
        deformation: TraceDeformation(
            mesh: 1, pose: { pose }, pipeline: try library.computePipeline("morph"), parameters: parameters),
        instances: { [instance(0, id: 1), cardInstance] },
        lighting: {
            TraceLighting(
                direction: V3(0, 1, 0), skyLow: V3(repeating: 0.2),
                skyHigh: V3(repeating: 0.2), directional: .zero)
        })
    let settings = PathTracingSettings(
        denoise: .off, sampling: RaytraceSampling(samples: 2), diagnostics: true, temporal: .bounded)
    let tracer = try renderer.makePathTracer(input: input, settings: settings)

    func draw() throws -> [[UInt8]] {
        try waitForRaytrace(renderer.drawTrace(tracer, camera: camera, style: style, pass: pass, present: nil))
        return try readTraceDiagnostics(tracer, device: device)
    }
    func entry<T>(_ frame: [[UInt8]], _ layer: Int, _ col: Int, _: T.Type) -> T {
        let offset = (row * grid.cols + col) * MemoryLayout<T>.stride
        return frame[layer].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: T.self) }
    }
    func stats(_ frame: [[UInt8]], _ col: Int) -> SIMD4<Float> { entry(frame, 9, col, SIMD4<Float>.self) }
    func event(_ frame: [[UInt8]], _ col: Int) -> UInt32 { entry(frame, 10, col, UInt32.self) }
    let first = try draw()
    try traceCheck(stats(first, center - 10).x == 1, "No previous vertices on the first draw")
    try traceCheck(entry(first, 0, center - 10, SIMD4<Float>.self).w < 2.01, "The old card covered the test cell")
    try traceCheck(entry(first, 0, center + 2, SIMD4<Float>.self).w > 2.01, "The old card did not cover the target")

    // An update with no draw must not displace the vertices paired with the previous history.
    pose.x = 0.45
    guard let prep = queue.makeCommandBuffer() else { throw offscreenFailure("Missing morph preparation command.") }
    try traceCheck(try tracer.encodeAccelerationUpdate(prep), "An isolated pose update refits the card")
    prep.commit()
    try waitForRaytrace(prep)
    pose = SIMD4(0.025, 0.16, 0, 0)
    camera.pos.x = 2 / (camera.focal * camera.aspect)
    cardInstance = instance(1, id: 2, translation: V3(0.02, 0.02, 0.01), angle: 0.12)
    let moved = try draw()
    try traceCheck(entry(moved, 0, center, SIMD4<Float>.self).w < 2.01, "The moved card covered the target")
    try traceCheck(
        stats(moved, center).x == 2 && event(moved, center) == 0,
        "Reproject rendered vertices with camera motion and an independent instance transform")
    let revealed = center - 12
    try traceCheck(
        stats(moved, revealed).x == 1 && event(moved, revealed) == 5 | 2 << 8,
        "Reject a nearly coplanar same-tag primitive revealed by deformation")
    try traceCheck(stats(moved, center + 11).x == 2, "Keep static history during a mesh refit")

    pose.z = 1
    let relit = try draw()
    try traceCheck(
        stats(relit, center).x == 1 && event(relit, center) == 7 | 2 << 8,
        "Reject large shading-normal drift even without a direct light change")
    cardInstance = instance(1, id: 3, translation: V3(0.02, 0.02, 0.01), angle: 0.12)
    try traceCheck(try event(draw(), center) == 5 | 2 << 8, "Reject a replacement instance")
    cardInstance = instance(2, id: 3)
    try traceCheck(try event(draw(), center) == 5 | 2 << 8, "Reject a different topology reusing the instance ID")
    cardInstance = instance(1, id: 3, translation: V3(0.02, 0.02, 0.01), angle: 0.12)
    tracer.resetHistory()
    try traceCheck(try stats(draw(), center).x == 1, "A reset starts fresh with the current vertices")
    try traceCheck(try stats(draw(), center).x == 2, "Reprojection resumes from the reset frame")
    pose.w = 1
    _ = try draw()
    pose.w = 0
    try traceCheck(try event(draw(), center) == 7 | 2 << 8, "Reject a degenerate previous triangle")
    print("Deformable temporal correspondence, refit pairing, disocclusion and replacement checks passed.")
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
    let scene = try OceanDriveScene(
        cols: grid.cols, rows: grid.rows, cellAspect: 1, seed: 7, lens: lens, trafficEnabled: false,
        geometry: OceanDriveGeometry(mesh: mesh), clock: .fixed(0))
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
    var geometry = OceanDriveGeometry(mesh: mesh)
    geometry.appendStreetLamps(try OceanDriveGeometry.checkedAsset(OceanDriveStreetLamp.assetPath))
    let scene = try OceanDriveScene(
        cols: grid.cols, rows: grid.rows, cellAspect: 2, seed: 7,
        lens: OceanDriveLens(eye: .zero, direction: V3(0, 0, -1)), trafficEnabled: false,
        geometry: geometry, clock: .fixed(evening))
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let input = try scene.makeTraceInput(device: device)
    let lampEmitters = input.meshes.dropFirst().filter(\.samplesEmission)
        .flatMap(\.faces).count { input.materials[Int($0.material)].emission != nil }
    try traceCheck(lampEmitters > 0, "The window fixture includes street-lamp emitters")
    let tracer = try renderer.makePathTracer(
        input: input, settings: PathTracingSettings(denoise: .off, diagnostics: true))
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols
    func check(_ finish: OceanDriveGeometry.Finish, lampsOn: Bool = true) throws {
        try waitForRaytrace(renderer.drawTrace(tracer, camera: scene.cam, style: scene.style, pass: pass, present: nil))
        let hit = try TraceFixtureReadback(readTraceDiagnostics(tracer, device: device))
        try traceCheck(hit.tag(center) == 10 << 8 | UInt32(finish.rawValue), "Live Ocean Drive window finish")
        let expectedEmitters = (lampsOn ? lampEmitters : 0) + (finish == .window ? 1 : 0)
        try traceCheck(tracer.areaLightCount == expectedEmitters, "Live Ocean Drive window and street-lamp sampling")
        try traceCheck(
            tracer.acceleration.refits == 0 && tracer.acceleration.rebuilds == 0, "Lighting update preserves BVH")
    }
    try check(.window)
    scene.clock = .fixed(13_500)
    try check(.glass)
    scene.clock = .fixed(evening)
    try check(.window)
    scene.advance(120)
    try check(.glass)

    scene.clock = .cycle
    for (seconds, lampsOn) in [(Float(30), false), (60, true)] {
        scene.advance(seconds)
        let lit = scene.windowFrame.isLit(scene.windowIndex(for: key))
        try check(lit ? .window : .glass, lampsOn: lampsOn)
    }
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
        let requested = RenderConfiguration(technique: .pathTracing, backend: .gpu)
        renderer.selectConfiguration(requested, sceneSupportsPathTracing: scene.pathTracing != nil)
        try traceCheck(renderer.technique == .pathTracing, "Production Spheres selected Metal path tracing")
        guard let target = actual.colorAttachments[0].texture, let reference = expected.colorAttachments[0].texture
        else { throw GridSetupError() }
        for _ in 0..<2 {
            let tracer = try renderer.makePathTracer(
                input: scene.makeTraceInput(device: device), settings: PathTracingSettings(temporal: .bounded))
            for _ in 0..<3 {
                try waitForRaytrace(
                    renderer.drawTrace(tracer, camera: scene.cam, style: scene.style, pass: expected, present: nil))
                guard let frame = renderer.draw(scene: scene, pass: actual, present: nil) else {
                    throw GridSetupError()
                }
                try waitForRaytrace(frame)
                let images = try readOffscreen([target, reference], queue: queue)
                try traceCheck(images[0] == images[1], "Production Spheres matches the bounded temporal sequence")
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
    // At tick 292 the orange sphere is centered at approximately
    // (1.769, 0.635, -0.4), radius 0.8. The orthographic camera projects
    // its center to (82.46,20.70) in the continuous 160x40 grid.
    // These interior cells straddle the display seam at column 80; their
    // transverse distance from the sphere axis is <0.17 world units.
    // Tag 0x202 identifies the first sphere (ground is 0x102).
    for (col, split) in [(78, first), (82, second)] {
        let i = 20 * continuous.grid.cols + col
        let j = 20 * split.grid.cols + col % split.grid.cols
        try traceCheck(
            continuous.pixels.tag(i) == 0x202 && split.pixels.tag(j) == 0x202,
            "Split-grid interior orange sphere occupancy at column \(col)")
        try traceCheck(
            continuous.pixels.depth(i).isFinite && continuous.pixels.depth(i) > 0,
            "Split-grid interior sphere has positive forward depth")
    }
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
        denoise: .off, sampling: RaytraceSampling(samples: 64, bounces: 1), accumulate: true, diagnostics: true)
    let size = CGSize(width: 165, height: 110)
    let grid = GridMetrics(pixels: size, cellWidth: 5)
    let pass = try traceFixturePass(size, device: device)
    let scene = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2)
    let camera = Camera(
        pos: V3(0, 1, 0), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: V3(0, -1, 0),
        focal: 12, aspect: 2, cx: Float(grid.cols) / 2, cy: Float(grid.rows) / 2)
    let corners = [V3(-0.6, 2, -0.6), V3(0.6, 2, -0.6), V3(-0.6, 2, 0.6)]
    let smaller = [V3(0.65, 2, -0.6), V3(1.25, 2, -0.6), V3(0.65, 2, 0.6)]
    let smallest = [V3(-1.3, 2, -0.45), V3(-0.7, 2, -0.45), V3(-1.3, 2, 0.35)]
    let points = [V3(-2, 0, -2), V3(-2, 0, 4), V3(4, 0, -2)] + corners + smaller + smallest
    let vertices = points.enumerated().map { TraceVertex(position: $1, normal: V3(0, $0 < 3 ? 1 : -1, 0)) }
    let mesh = TraceMesh(
        vertices: vertices, indices: [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11],
        faces: [
            TraceFace(tag: 0x102), TraceFace(tag: 0x202, material: 1),
            TraceFace(tag: 0x302, material: 2),
            TraceFace(tag: 0x402, material: 3),
        ], samplesEmission: true)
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
            TraceMaterial(pigment: V3(0, 1, 0), emission: TraceEmission(channel: 2)),
            TraceMaterial(pigment: V3(0.25, 0.25, 1), emission: TraceEmission(channel: 3)),
        ],
        exportsSpotlightIrradiance: true, instances: { [instance] }, lighting: { light })
    let renderer = try traceFixtureRenderer(device, grid: grid)
    let tracer = try renderer.makePathTracer(input: input, settings: settings)
    let center = grid.cols / 2 + (grid.rows / 2) * grid.cols
    func draw(_ active: PathTracer? = nil, samples: UInt32? = nil) throws {
        try waitForRaytrace(
            renderer.drawTrace(
                active ?? tracer, camera: camera, style: scene.style, pass: pass, present: nil, samples: samples))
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

    func integral(_ triangle: [V3], glossy: Bool = false) -> Float {
        let a = triangle[0], b = triangle[1], c = triangle[2]
        let area = 0.5 * simd_length(simd_cross(b - a, c - a))
        let height: Float = glossy ? 1.998 : 2
        let exponent: Float = 2 / (0.38 * 0.38) - 2
        var sum: Float = 0
        for u in 0..<96 {
            for v in 0..<96 {
                let radius = sqrt((Float(u) + 0.5) / 96)
                let target = simd_mix(a, simd_mix(b, c, V3(repeating: (Float(v) + 0.5) / 96)), V3(repeating: radius))
                let d2 = target.x * target.x + height * height + target.z * target.z
                let cosOut = height / sqrt(d2)
                let scatter =
                    glossy ? (0.965 / .pi + 0.035 * (exponent + 1) * pow(cosOut, exponent) / (2 * .pi)) : (1 / .pi)
                sum += scatter * cosOut * cosOut / d2
            }
        }
        return sum * area / (96 * 96)
    }
    light.emissionScale = SIMD4(0, 10, 4, 1)
    let expected =
        V3(repeating: integral(corners)) + V3(0, 10 * integral(smaller), 0) + V3(1, 1, 4) * integral(smallest)
    let reordered = TraceScene(
        meshes: [
            TraceMesh(
                vertices: vertices, indices: [0, 1, 2, 9, 10, 11, 6, 7, 8, 3, 4, 5],
                faces: [mesh.faces[0], mesh.faces[3], mesh.faces[2], mesh.faces[1]], samplesEmission: true)
        ],
        materials: input.materials, instances: input.instances, lighting: input.lighting)
    var pooledSettings = settings
    pooledSettings.areaSampling = .area
    let areaTracer = try renderer.makePathTracer(input: reordered, settings: pooledSettings)
    let reorderedTracer = try renderer.makePathTracer(input: reordered, settings: settings)
    for (path, samples, batches): (PathTracer, UInt32, Int) in [
        (tracer, 4, 1024), (areaTracer, 64, 512), (reorderedTracer, 1, 4096),
    ] {
        path.resetHistory()
        for _ in 0..<batches { try draw(path, samples: samples) }
        let measured = try TraceFixtureReadback(readTraceDiagnostics(path, device: device)).rgb(center)
        try traceCheck(
            simd_length(measured - expected) < 0.007,
            "Area-light energy agrees with quadrature at batch size \(samples) (\(measured) vs \(expected))")
    }
    light.emissionScale = SIMD4(0, 0, 0, 1)

    // Replay the same two sample batches with compression enabled only for the last resolve.
    light.emissionScale.w = 10
    tracer.resetHistory()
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

    let temporal = try renderer.makePathTracer(
        input: input, settings: PathTracingSettings(denoise: .off, diagnostics: true, temporal: .bounded))
    func temporalReceiver() throws -> Float {
        let layers = try readTraceDiagnostics(temporal, device: device)
        let readback = try TraceFixtureReadback(Array(layers.prefix(7)))
        try traceCheck(readback.tag(center) == 0x102, "Indirect lighting changes keep the same receiver")
        return readback.rgb(center).x
    }
    light.toneCompression = 0
    light.emissionScale.w = 0.10
    for _ in 0..<16 { try draw(temporal) }
    let lit = try temporalReceiver()
    light.emissionScale.w = 0
    try draw(temporal)
    let afterOne = try temporalReceiver()
    for _ in 1..<18 { try draw(temporal) }
    let afterEighteen = try temporalReceiver()
    try traceCheck(
        lit > 0 && abs(afterOne / lit - 0.875) < 0.001 && afterEighteen / lit < 0.1,
        "Subthreshold indirect light changes decay on a stationary receiver")
    light.emissionScale.w = 1
    try draw(temporal)
    try traceCheck(try temporalReceiver() > lit, "Large indirect light changes reset history before blending")
    light.emissionScale.w = 0
    try draw(temporal)
    try traceCheck(try temporalReceiver() == 0, "Large indirect light loss is visible in the first frame")
    print(
        "Temporal indirect-light step: first-frame residual \(afterOne / lit), after 18 frames \(afterEighteen / lit).")

    // The downward-facing triangle at y=2 blocks the higher spotlight.
    guard let queue = device.makeCommandQueue() else {
        throw offscreenFailure("Missing spotlight irradiance fixture resources.")
    }
    func centerUnderSpot(
        height: Float, exportedCount: Int = 1, padding: Int = 0, using activeTracer: PathTracer = tracer
    ) throws -> (radiance: V3, irradiance: V3, event: UInt32?) {
        light.spotLights = [
            SpotLight(
                positionAndRange: SIMD4(-0.1, height, -0.1, 8),
                directionAndOuterCos: SIMD4(0, -1, 0, 0.95),
                intensityAndInnerCos: SIMD4(1, 0, 0, 0.98)),
            SpotLight(
                positionAndRange: SIMD4(-0.1, 1.5, -0.1, 8),
                directionAndOuterCos: SIMD4(0, -1, 0, 0.95),
                intensityAndInnerCos: SIMD4(0, 0, 1, 0.98)),
        ]
        if padding > 0 {
            // Leave the exported red headlight first and move the blue light past the inline boundary.
            let inert = SpotLight(positionAndRange: .zero, directionAndOuterCos: .zero, intensityAndInnerCos: .zero)
            light.spotLights.insert(contentsOf: Array(repeating: inert, count: padding), at: 1)
        }
        light.exportedSpotlightCount = exportedCount
        try draw(activeTracer)
        let layers = try readTraceDiagnostics(activeTracer, device: device)
        let result = try TraceFixtureReadback(Array(layers.prefix(7)))
        try traceCheck(result.tag(center) == 0x102, "The spotlight shadow leaves the camera hit visible")
        guard let irradiance = activeTracer.spotlightIrradiance
        else { throw offscreenFailure("Missing spotlight irradiance texture.") }
        let exported = try readOffscreen([irradiance], queue: queue)[0].withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: center * 16, as: SIMD4<Float>.self)
        }
        let event =
            layers.count == 11
            ? layers[10].withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: center * 4, as: UInt32.self)
            } : nil
        return (result.rgb(center), V3(exported.x, exported.y, exported.z), event)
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
    let inline = try centerUnderSpot(height: 1.5, padding: 83)
    let buffered = try centerUnderSpot(height: 1.5, padding: 84)
    try traceCheck(
        inline.radiance == clear.radiance && buffered.radiance == clear.radiance
            && inline.irradiance == clear.irradiance && buffered.irradiance == clear.irradiance,
        "Spotlight records preserve both the exported prefix and last light across the 4 KiB upload boundary")
    _ = try centerUnderSpot(height: 1.5, using: temporal)
    let temporalShadow = try centerUnderSpot(height: 3, using: temporal)
    try traceCheck(
        temporalShadow.event == (8 | 2 << 8) && temporalShadow.radiance.x < 0.001 && temporalShadow.radiance.z > 0.3,
        "A moving shadow rejects old RGB lighting on the first changed frame")

    light.spotLights = []
    light.emissionScale.w = 1
    light.gloss = TraceGloss(coverage: 1, roughness: 0.38, dryRoughness: 0.38)
    var glossyMaterials = input.materials
    glossyMaterials[0].reflection = .variableGloss
    let glossyInput = TraceScene(
        meshes: [mesh], materials: glossyMaterials, instances: input.instances, lighting: input.lighting)
    let glossyTracer = try renderer.makePathTracer(input: glossyInput, settings: settings)
    for _ in 0..<128 { try draw(glossyTracer) }
    let glossy = try TraceFixtureReadback(readTraceDiagnostics(glossyTracer, device: device)).rgb(center)
    let expectedGlossy = integral(corners, glossy: true)
    try traceCheck(
        simd_length(glossy - V3(repeating: expectedGlossy)) < 0.004,
        "MIS energy agrees with independent glossy quadrature (\(glossy) vs \(expectedGlossy))")

    glossyMaterials[0].reflection = .mirror(1)
    let mirrorInput = TraceScene(
        meshes: [mesh], materials: glossyMaterials, instances: input.instances, lighting: input.lighting)
    let mirror = try renderer.makePathTracer(input: mirrorInput, settings: settings)
    var mirrorCamera = camera
    mirrorCamera.pos.x = -0.2
    try waitForRaytrace(renderer.drawTrace(mirror, camera: mirrorCamera, style: scene.style, pass: pass, present: nil))
    let reflected = try TraceFixtureReadback(readTraceDiagnostics(mirror, device: device)).rgb(center)
    try traceCheck(reflected == V3(repeating: 1), "MIS retains the full emission of a delta mirror hit")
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
    let scene = try OceanDriveScene(
        cols: grid.cols, rows: grid.rows, cellAspect: 2, seed: 7, lens: lens, traffic: traffic, clock: .fixed(0))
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

package func readTraceDiagnostics(_ tracer: PathTracer, device: MTLDevice) throws -> [[UInt8]] {
    guard let queue = device.makeCommandQueue()
    else { throw offscreenFailure("Could not create a diagnostic readback queue.") }
    return try readOffscreen(tracer.diagnosticTextures, queue: queue)
}
