import AsciineRenderToolSupport
import Foundation
import Metal
import Testing
import simd

@testable import AsciineEngine

@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["ASCIINE_RUN_METAL"] == "1"))
struct SpheresLightingTests {
    private struct Fixture {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let grid = GridMetrics(pixels: CGSize(width: 165, height: 110), cellWidth: 5)
        let edits = SpheresLightingEdits()

        init() throws {
            device = try #require(MTLCreateSystemDefaultDevice())
            queue = try #require(device.makeCommandQueue())
        }

        var camera: Camera {
            Camera(
                pos: V3(0, 1, 0), right: V3(1, 0, 0), up: V3(0, 0, -1), fwd: V3(0, -1, 0),
                focal: 5, aspect: 2, cx: Float(grid.cols) / 2, cy: Float(grid.rows) / 2, orthographic: true)
        }

        func tracer(
            meshes: [TraceMesh], materials: [TraceMaterial], materialEdits: TraceMaterialSource? = nil,
            progressive: Bool = false
        ) throws -> PathTracer {
            let scene = SpheresIndependentScene(cols: grid.cols, rows: grid.rows, cellAspect: 2)
            scene.lightingEdits = edits
            let spheres = scene.makeTraceInput(device: device)
            let input = TraceScene(
                meshes: meshes, materials: materials, needsHistoryReset: spheres.needsHistoryReset,
                materialEdits: materialEdits,
                instances: {
                    meshes.indices.map { slot in
                        TraceInstance(
                            mesh: slot, tag: UInt32(slot + 1) << 8 | 2, materialBase: UInt32(slot),
                            translation: .zero, linear: matrix_identity_float3x3, normal: matrix_identity_float3x3,
                            id: UInt64(slot))
                    }
                },
                lighting: spheres.lighting)
            return try PathTracer(
                device: device, queue: queue, input: input, metrics: grid,
                settings: PathTracingSettings(
                    denoise: .stable, sampling: RaytraceSampling(samples: 4, bounces: 1),
                    accumulate: progressive, diagnostics: true, temporal: progressive ? .off : .bounded))
        }

        func draw(_ tracer: PathTracer) throws -> [[UInt8]] {
            let cmd = try #require(queue.makeCommandBuffer())
            try tracer.encode(
                camera: camera, style: ASCIICompositeStyle(top: .zero, bottom: .zero, glowStrength: 0),
                command: cmd, timings: nil, samples: nil)
            cmd.commit()
            try waitForRaytrace(cmd)
            return try readTraceDiagnostics(tracer, device: device)
        }

        func cell(x: Float) -> Int {
            Int(camera.project(V3(x, 0, 0)).x) + grid.rows / 2 * grid.cols
        }
    }

    private func patch(center: V3, halfWidth: Float, tilt: Float = 0, down: Bool = false) -> TraceMesh {
        let across = V3(cos(tilt), -sin(tilt), 0) * halfWidth
        let depth = V3(0, 0, halfWidth)
        let normal = V3(sin(tilt), cos(tilt), 0) * (down ? -1 : 1)
        let corners = [
            center - across - depth, center - across + depth, center + across + depth, center + across - depth,
        ]
        return TraceMesh(
            vertices: corners.map { TraceVertex(position: $0, normal: normal) },
            indices: down ? [0, 2, 1, 0, 3, 2] : [0, 1, 2, 0, 2, 3], faces: [TraceFace(), TraceFace()])
    }

    private func rgba(_ layers: [[UInt8]], plane: Int, cell: Int) -> SIMD4<Float> {
        layers[plane].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cell * 16, as: SIMD4<Float>.self) }
    }

    private func radiance(_ layers: [[UInt8]], _ cell: Int) -> V3 {
        let a = rgba(layers, plane: 6, cell: cell)
        return V3(a.x, a.y, a.z) * a.w
    }

    private func tag(_ layers: [[UInt8]], _ cell: Int) -> UInt32 {
        layers[1].withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cell * 4, as: UInt32.self) }
    }

    @Test(arguments: [false, true])
    func directionalAndEnvironmentEditsReplaceReflectedRadiance(progressive: Bool) throws {
        let fixture = try Fixture()
        let edits = fixture.edits
        try edits.apply([
            "primary": ["azimuth": 90, "elevation": -45, "color": [1, 0, 0], "intensity": 2],
            "secondary": ["enabled": true, "azimuth": 270, "elevation": -45, "color": [0, 1, 0], "intensity": 2],
            "environment": ["skyLow": [0, 0, 0], "skyHigh": [0, 0, 1], "intensity": 3],
        ])
        var material = TraceMaterialSnapshot(revision: 0, overrides: [:])
        let tracer = try fixture.tracer(
            meshes: [patch(center: .zero, halfWidth: 1.5), patch(center: V3(0, 2, 0), halfWidth: 0.45, down: true)],
            materials: [
                TraceMaterial(pigment: V3(repeating: 1), reflection: .mirror(1)),
                TraceMaterial(pigment: V3(repeating: 0.5)),
            ],
            materialEdits: TraceMaterialSource(editableSlots: [1], snapshot: { material }), progressive: progressive)
        let structure = tracer.acceleration.structure
        let center = fixture.cell(x: 0), outsideCeiling = fixture.cell(x: 1)
        let halfRootTwo: Float = 0.70710678
        let first = try fixture.draw(tracer)
        #expect(tag(first, center) == 0x102 && tag(first, outsideCeiling) == 0x102)
        #expect(simd_distance(radiance(first, center), V3(halfRootTwo, halfRootTwo, 0)) < 1e-5)
        #expect(simd_distance(radiance(first, outsideCeiling), V3(0, 0, 3)) < 1e-5)
        func age(_ image: [[UInt8]]) -> Float { rgba(image, plane: 9, cell: center).x }
        let warm = try fixture.draw(tracer)
        if !progressive { #expect(age(warm) == 2) }

        // Multiple requests before encode use the latest light values, with the
        // final material change applied to the ceiling hit by the mirror ray.
        try edits.apply(["primary": ["intensity": 2.02]])
        try edits.apply(["primary": ["intensity": 2.04]])
        material = TraceMaterialSnapshot(
            revision: 1, overrides: [1: TraceMaterialOverride(pigment: V3(0.25, 0.75, 0.5), reflection: .mirror(0))])
        let combined = try fixture.draw(tracer)
        #expect(tracer.materialRevision == 1 && tracer.acceleration.structure === structure)
        #expect(simd_distance(radiance(combined, center), V3(2.04 * 0.25, 2 * 0.75, 0) * halfRootTwo) < 1e-5)
        if !progressive { #expect(age(combined) == 1) }

        // A sub-threshold secondary-light edit alone must invalidate history.
        try edits.apply(["secondary": ["intensity": 2.02]])
        let small = try fixture.draw(tracer)
        #expect(simd_distance(radiance(small, center), V3(2.04 * 0.25, 2.02 * 0.75, 0) * halfRootTwo) < 1e-5)
        if !progressive { #expect(age(small) == 1 && small[7] == small[8]) }
        try edits.apply(["secondary": ["intensity": 5]])
        try edits.apply(["secondary": ["intensity": 2.02]])
        let reverted = try fixture.draw(tracer)
        if !progressive { #expect(age(reverted) == 2) }

        try edits.apply(["primary": ["enabled": false]])
        let primaryOff = try fixture.draw(tracer)
        #expect(simd_distance(radiance(primaryOff, center), V3(0, 2.02 * 0.75 * halfRootTwo, 0)) < 1e-5)
        if !progressive { #expect(age(primaryOff) == 1) }
        try edits.apply(["primary": ["azimuth": 180, "intensity": 5]])
        let sameEffectiveLighting = try fixture.draw(tracer)
        #expect(radiance(sameEffectiveLighting, center) == radiance(primaryOff, center))
        if !progressive { #expect(age(sameEffectiveLighting) == 2) }
        let unchanged = try fixture.draw(tracer)
        if !progressive { #expect(age(unchanged) == 3) }

        try edits.apply(["secondary": ["enabled": false]])
        let bothOff = try fixture.draw(tracer)
        #expect(radiance(bothOff, center) == .zero)
        #expect(simd_distance(radiance(bothOff, outsideCeiling), V3(0, 0, 3)) < 1e-5)
        try edits.apply(["environment": ["enabled": false]])
        let allOff = try fixture.draw(tracer)
        #expect(radiance(allOff, outsideCeiling) == .zero)
        #expect(tracer.acceleration.structure === structure && tracer.acceleration.refits == 0)
    }

    @Test(arguments: [false, true])
    func movingDirectionalLightMovesDiffuseIlluminationAndGGXHighlights(ggx: Bool) throws {
        let fixture = try Fixture()
        let tilt = Float.pi / 8
        let material = TraceMaterial(
            pigment: V3(repeating: 1), reflection: ggx ? .ggx(roughness: 0.3, f0: V3(repeating: 0.2)) : .mirror(0))
        let tracer = try fixture.tracer(
            meshes: [
                patch(center: V3(-0.9, 0, 0), halfWidth: 0.43, tilt: -tilt),
                patch(center: V3(0.9, 0, 0), halfWidth: 0.43, tilt: tilt),
            ], materials: [material, material])
        try fixture.edits.apply(["primary": ["enabled": false], "environment": ["enabled": false]])
        let source = ggx ? "secondary" : "primary"
        try fixture.edits.apply([
            source: ["enabled": true, "azimuth": 90, "elevation": 45, "color": [1, 1, 1], "intensity": 1]
        ])
        let left = fixture.cell(x: -0.9), right = fixture.cell(x: 0.9)
        let east = try fixture.draw(tracer)
        #expect(tag(east, left) == 0x102 && tag(east, right) == 0x202)
        let bright = radiance(east, right).x, dim = radiance(east, left).x
        if ggx {
            // The half vector is 22.5° toward +X and exactly aligns with the right-hand normal.
            #expect(bright > 1 && dim < 0.01)
        } else {
            #expect(abs(bright - 0.92387953) < 1e-5 && abs(dim - 0.38268343) < 1e-5)
        }

        try fixture.edits.apply([source: ["intensity": 2]])
        let stronger = try fixture.draw(tracer)
        #expect(abs(radiance(stronger, right).x - 2 * bright) < 1e-4)
        try fixture.edits.apply([source: ["intensity": 1, "azimuth": 270]])
        let west = try fixture.draw(tracer)
        #expect(abs(radiance(west, left).x - bright) < 1e-4)
        #expect(abs(radiance(west, right).x - dim) < 1e-4)
        try fixture.edits.apply([source: ["enabled": false]])
        let off = try fixture.draw(tracer)
        #expect(radiance(off, left) == .zero && radiance(off, right) == .zero)
    }
}
