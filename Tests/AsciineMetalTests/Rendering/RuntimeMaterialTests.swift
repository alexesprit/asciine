import AsciineRenderToolSupport
import Foundation
import Metal
import simd
import Testing

@testable import AsciineEngine

@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ASCIINE_RUN_METAL"] == "1"))
struct RuntimeMaterialTests {
    @Test(arguments: [CellScale.normal, .denser])
    func spheresMaterialsRenderWithTheProductionPreset(density: CellScale) throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let renderer = try #require(SceneRenderer(device: device, pixelFormat: .bgra8Unorm))
        let size = CGSize(width: 832, height: 512)
        renderer.layout(pixels: size, scale: 1, cellScale: density)
        renderer.hud.showStatus = false
        var settings = PathTracingSettings.saverPreset
        settings.diagnostics = true
        renderer.selectPathTracingSettings(settings)
        renderer.selectConfiguration(
            RenderConfiguration(technique: .pathTracing, backend: .gpu), sceneSupportsPathTracing: true)
        #expect(renderer.technique == .pathTracing && renderer.pathTracingSelection.effective.sampling.samples == 4)
        let scene = SpheresIndependentScene(cols: renderer.cols, rows: renderer.rows, cellAspect: renderer.cellAspect)
        scene.advance(7.25)
        let reference = try renderer.makePathTracer(input: scene.makeTraceInput(device: device), settings: settings)
        let edits = SpheresMaterialEdits()
        scene.materialEdits = edits
        var previousRequest = edits.snapshot()
        var controlInput = scene.makeTraceInput(device: device)
        controlInput.materialEdits = TraceMaterialSource(editableSlots: [0], snapshot: { previousRequest })
        let control = try renderer.makePathTracer(input: controlInput, settings: settings)

        let pass = MTLRenderPassDescriptor()
        let target = device.makeTexture(
            descriptor: MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: Int(size.width), height: Int(size.height), mipmapped: false))
        pass.colorAttachments[0].texture = try #require(target)
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        func drawReference() throws -> [[UInt8]] {
            try waitForRaytrace(
                renderer.drawTrace(reference, camera: scene.cam, style: scene.style, pass: pass, present: nil))
            return try readTraceDiagnostics(reference, device: device)
        }

        func draw() throws -> [[UInt8]] {
            let frame = try #require(renderer.draw(scene: scene, pass: pass, present: nil))
            try waitForRaytrace(frame)
            _ = try drawReference()
            try waitForRaytrace(
                renderer.drawTrace(control, camera: scene.cam, style: scene.style, pass: pass, present: nil))
            let tracer = try #require(renderer.pathTracer)
            #expect(tracer.materialRevision == edits.revision)
            return try readTraceDiagnostics(tracer, device: device)
        }

        let first = try draw()
        #expect(first == (try readTraceDiagnostics(reference, device: device)))
        let tracer = try #require(renderer.pathTracer)
        let structure = tracer.acceleration.structure
        let counts = [tracer.acceleration.rebuilds, tracer.acceleration.refits, tracer.acceleration.deformRefits]
        let groundCells = (0..<(renderer.cols * renderer.rows)).filter { cell in
            first[1].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cell * 4, as: UInt32.self) == 0x102 }
        }
        #expect(groundCells.count > 200)

        let warmed = try draw()
        func age(_ layers: [[UInt8]], _ cell: Int) -> Float {
            layers[9].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cell * 16, as: Float.self) }
        }
        #expect(groundCells.contains { age(warmed, $0) > 1 })

        func compare(_ form: [String: Any]) throws {
            previousRequest = edits.snapshot()
            edits.update(form)
            control.resetHistory()
            let image = try draw()
            let previous = try readTraceDiagnostics(control, device: device)
            #expect(renderer.pathTracer === tracer && tracer.acceleration.structure === structure)
            #expect(
                [tracer.acceleration.rebuilds, tracer.acceleration.refits, tracer.acceleration.deformRefits] == counts)
            #expect(image[1] == first[1] && image[5] == first[5])
            #expect(image[7] == image[8])
            #expect(groundCells.allSatisfy { age(image, $0) == 1 })
            let changed = groundCells.filter { cell in
                let start = cell * 4
                return (0..<3).contains { channel in
                    abs(Int(previous[2][start + channel]) - Int(image[2][start + channel])) >= 4
                }
            }
            #expect(changed.count > 30)
        }

        let pigment = [0.8, 0.18, 0.33]
        try compare([
            "surface": "ground", "mode": "diffuse", "pigment": (0..<3).map { Double(SpheresScene.groundColor[$0]) },
        ])
        try compare(["surface": "ground", "mode": "diffuse", "pigment": pigment])
        try compare(["surface": "ground", "mode": "mirror", "pigment": pigment, "probability": 0.25])
        try compare(["surface": "ground", "mode": "mirror", "pigment": pigment, "probability": 0.8])
        func ggx(_ roughness: Double, _ f0: [Double]) -> [String: Any] {
            ["surface": "ground", "mode": "ggx", "pigment": pigment, "roughness": roughness, "f0": f0]
        }
        let neutral = [0.65, 0.65, 0.65]
        let colored = [0.05, 0.45, 0.85]
        try compare(ggx(0.35, neutral))
        try compare(ggx(0.8, neutral))
        try compare(ggx(0.8, colored))
        try compare(ggx(0.06, colored))
        edits.update(ggx(0.003, neutral))
        _ = try draw()
        edits.update(ggx(0.009, neutral))
        let samePacked = try draw()
        #expect(groundCells.contains { age(samePacked, $0) > 1 })
        edits.update(ggx(0.009, neutral))
        let sameRevision = try draw()
        #expect(groundCells.contains { age(sameRevision, $0) > 2 })

        func mixed(_ pigment: [Double], _ roughness: Double, _ f0: [Double]) -> [String: Any] {
            ["surface": "ground", "mode": "diffuse-ggx", "pigment": pigment, "roughness": roughness, "f0": f0]
        }
        let darker = [0.21, 0.06, 0.11]
        try compare(mixed(pigment, 0.65, [0.02, 0.06, 0.12]))
        try compare(mixed(darker, 0.65, [0.02, 0.06, 0.12]))
        try compare(mixed(darker, 0.65, colored))
        try compare(mixed(darker, 0.05, colored))
        edits.update(mixed(darker, 0.003, neutral))
        _ = try draw()
        edits.update(mixed(darker, 0.009, neutral))
        let sameMixedPacked = try draw()
        #expect(groundCells.contains { age(sameMixedPacked, $0) > 1 })

        edits.update(["action": "resetAll"])
        reference.resetHistory()
        let restored = try draw()
        #expect(restored == (try readTraceDiagnostics(reference, device: device)))
        #expect(scene.time == 7.25)
    }

    @Test(arguments: [false, true])
    func reflectedRadianceResetsAndRejectedSnapshotsKeepHistory(progressive: Bool) throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let grid = GridMetrics(pixels: CGSize(width: 165, height: 110), cellWidth: 5)
        let camera = Camera(
            pos: V3(0, 1, 0), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: V3(0, -1, 0),
            focal: 80, aspect: 2, cx: Float(grid.cols) / 2, cy: Float(grid.rows) / 2)
        func plane(height: Float, extent: Float, down: Bool) -> TraceMesh {
            let corners = [
                V3(-extent, height, -extent), V3(-extent, height, extent),
                V3(extent, height, extent), V3(extent, height, -extent),
            ]
            return TraceMesh(
                vertices: corners.map { TraceVertex(position: $0, normal: V3(0, down ? -1 : 1, 0)) },
                indices: down ? [0, 2, 1, 0, 3, 2] : [0, 1, 2, 0, 2, 3],
                faces: [TraceFace(), TraceFace()])
        }
        let next = TraceMaterialOverride(pigment: V3(repeating: 0.631), reflection: .mirror(0))
        var snapshot = TraceMaterialSnapshot(revision: 0, overrides: [:])
        let input = TraceScene(
            meshes: [plane(height: 0, extent: 0.5, down: false), plane(height: 2, extent: 2, down: true)],
            materials: [
                TraceMaterial(pigment: V3(repeating: 1), reflection: .mirror(1)),
                TraceMaterial(pigment: V3(repeating: 0.62)),
            ],
            materialEdits: TraceMaterialSource(editableSlots: [1], snapshot: { snapshot }),
            instances: {
                (0...1).map { slot in
                    TraceInstance(
                        mesh: slot, tag: UInt32(slot + 1) << 8 | 2, materialBase: UInt32(slot), translation: .zero,
                        linear: matrix_identity_float3x3, normal: matrix_identity_float3x3, id: UInt64(slot))
                }
            },
            lighting: {
                TraceLighting(
                    direction: V3(0.8, -0.6, 0), skyLow: .zero, skyHigh: .zero, directional: V3(repeating: 1 / 0.6))
            })
        let style = ASCIICompositeStyle(top: .zero, bottom: .zero, glowStrength: 0)
        let settings = PathTracingSettings(
            denoise: .stable, sampling: RaytraceSampling(samples: 4, bounces: 1), accumulate: progressive,
            diagnostics: true, temporal: progressive ? .off : .bounded)
        let tracer = try PathTracer(device: device, queue: queue, input: input, metrics: grid, settings: settings)
        func encode(_ tracer: PathTracer) throws -> MTLCommandBuffer {
            let cmd = try #require(queue.makeCommandBuffer())
            try tracer.encode(camera: camera, style: style, command: cmd, timings: nil, samples: nil)
            return cmd
        }
        func complete(_ cmd: MTLCommandBuffer, using tracer: PathTracer) throws -> [[UInt8]] {
            cmd.commit()
            try waitForRaytrace(cmd)
            return try readTraceDiagnostics(tracer, device: device)
        }
        let cell = grid.cols / 2 + grid.rows / 2 * grid.cols
        func radiance(_ layers: [[UInt8]]) -> V3 {
            let a = layers[6].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cell * 16, as: SIMD4<Float>.self) }
            return V3(a.x, a.y, a.z) * a.w
        }
        func age(_ layers: [[UInt8]]) -> Float {
            layers[9].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cell * 16, as: Float.self) }
        }
        let first = try complete(encode(tracer), using: tracer)
        let receiver = first[1].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cell * 4, as: UInt32.self) }
        #expect(receiver == 0x102)
        #expect(abs(radiance(first).x - 0.62) < 0.0001)
        let warmed = try complete(encode(tracer), using: tracer)
        if !progressive { #expect(age(warmed) == 2) }

        snapshot = TraceMaterialSnapshot(revision: 1, overrides: [0: next, 1: next])
        let rejected = try complete(encode(tracer), using: tracer)
        #expect(tracer.materialRevision == 0 && tracer.materialRejection?.revision == 1)
        #expect(radiance(rejected) == radiance(first))
        if !progressive { #expect(age(rejected) == 3) }

        snapshot = TraceMaterialSnapshot(revision: 2, overrides: [1: next])
        let edited = try complete(encode(tracer), using: tracer)
        #expect(tracer.materialRevision == 2 && tracer.materialRejection == nil)
        #expect(abs(radiance(edited).x - 0.631) < 0.0001)
        if !progressive { #expect(age(edited) == 1 && edited[7] == edited[8]) }

        let fresh = try PathTracer(device: device, queue: queue, input: input, metrics: grid, settings: settings)
        let oldTableCommand = try encode(fresh)
        let restored = TraceMaterialSnapshot(revision: 3, overrides: [:])
        #expect(try fresh.acceleration.updateMaterials(restored, device: device))
        let oldTableFrame = try complete(oldTableCommand, using: fresh)
        #expect(radiance(oldTableFrame) == radiance(edited))
        #expect(oldTableFrame[2] == edited[2])
        #expect(first[2][cell * 4 + 3] != edited[2][cell * 4 + 3])

        snapshot = restored
        let reset = try complete(encode(tracer), using: tracer)
        #expect(radiance(reset) == radiance(first))

        let pigment = V3(0.72, 0.42, 0.29), f0 = V3(0.09, 0.32, 0.7)
        let mixed = TraceMaterialOverride(pigment: pigment, reflection: .diffuseGGX(roughness: 0, f0: f0))
        snapshot = TraceMaterialSnapshot(revision: 4, overrides: [1: mixed])
        let mixedFrame = try complete(encode(tracer), using: tracer)
        let scale = Float(28 / 23.0 * DiffuseGGXReference.attenuation(1) * DiffuseGGXReference.attenuation(0.6))
        #expect(simd_distance(radiance(mixedFrame), pigment * (1 - f0) * scale) < 1e-5)
        if !progressive { #expect(age(mixedFrame) == 1) }
        let invalid = TraceMaterialOverride(
            pigment: pigment, reflection: .diffuseGGX(roughness: 0, f0: V3(0.09, .nan, 0.7)))
        snapshot = TraceMaterialSnapshot(revision: 5, overrides: [1: invalid])
        let stillMixed = try complete(encode(tracer), using: tracer)
        #expect(tracer.materialRevision == 4 && tracer.materialRejection?.revision == 5)
        #expect(radiance(stillMixed) == radiance(mixedFrame))
        if !progressive { #expect(age(stillMixed) == 2) }

        snapshot = TraceMaterialSnapshot(revision: 4, overrides: [1: mixed])
        let retained = try PathTracer(device: device, queue: queue, input: input, metrics: grid, settings: settings)
        let pending = try encode(retained)
        #expect(try retained.acceleration.updateMaterials(restored, device: device))
        let retainedFrame = try complete(pending, using: retained)
        #expect(radiance(retainedFrame) == radiance(mixedFrame) && retainedFrame[2] == mixedFrame[2])
        snapshot = TraceMaterialSnapshot(revision: 6, overrides: [:])
        let restoredFrame = try complete(encode(tracer), using: tracer)
        #expect(radiance(restoredFrame) == radiance(first) && tracer.materialRevision == 6)
    }
}
