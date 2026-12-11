import simd
import Testing

@testable import AsciineEngine

struct CameraRasterTests {
    private let camera = Camera(pos: .zero, focal: 10, aspect: 1, cx: 8, cy: 8)

    @Test func perspectiveDepthHasIndependentAnalyticalVisibilityOracle() {
        let buffer = CellBuffer(
            cols: 8, rows: 8, depth: .reciprocal, range: RasterRange(far: 64))
        let raster = CameraRaster(buffer: buffer, camera: camera)
        func vertex(_ x: Float, _ y: Float, _ z: Float, _ light: Float) -> Vtx {
            Vtx(s: V3(x, y, z), lum: light, p: V3(repeating: light))
        }
        raster.tri(vertex(0, 0, 4, 0), vertex(4.5, 0, 4, 0), vertex(0, 4.5, 4, 0), mat: 2, oid: 1)
        raster.tri(vertex(0, 0, 1, 0), vertex(4.5, 0, 10, 0.5), vertex(0, 4.5, 10, 1), mat: 2, oid: 2)
        // At (1.5,1.5), screen barycentrics are thirds: 1 / ((1 + .1 + .1) / 3) = 2.5.
        #expect(buffer.oid[9] == 2)
        #expect(abs(buffer.linearDepth(at: 9) - 2.5) < 0.000001)
        #expect(abs(buffer.lum[9] - 0.5) < 0.000001)
        #expect(abs(buffer.par[9].x - 0.5) < 0.000001)
    }

    @Test func orthographicDepthRemainsAffine() {
        var camera = camera
        camera.orthographic = true
        let buffer = CellBuffer(
            cols: 8, rows: 8, depth: .linear, range: RasterRange(far: 64))
        let raster = CameraRaster(buffer: buffer, camera: camera)
        func vertex(_ x: Float, _ y: Float, _ z: Float) -> Vtx { Vtx(s: V3(x, y, z), lum: 1, p: .zero) }
        raster.tri(vertex(0, 0, 1), vertex(4.5, 0, 10), vertex(0, 4.5, 10), mat: 2, oid: 1)
        #expect(abs(buffer.linearDepth(at: 9) - 7) < 0.000001)
    }

    @Test func segmentDepthUsesReciprocalGeometryAndPreservesAffineLight() {
        let buffer = CellBuffer(
            cols: 8, rows: 8, depth: camera.orthographic ? .linear : .reciprocal, range: RasterRange(far: 64))
        let raster = CameraRaster(buffer: buffer, camera: camera)
        raster.filament(V3(1, 1, 1), V3(5, 1, 9), oid: 7, lumA: 0, lumB: 1, par: .zero)
        #expect(abs(buffer.linearDepth(at: 11) - 1.81) < 0.000001)
        #expect(buffer.lum[11] == 0.5)
        buffer.clear()
        raster.stroke(V3(1, 1, 1), V3(5, 1, 9), .zero, mat: 1, oid: 7)
        #expect(abs(buffer.linearDepth(at: 11) - 1.8) < 0.000001)
    }

    @Test func pointVisibilityUsesUnbiasedHalfOpenGeometricRange() {
        let buffer = CellBuffer(cols: 16, rows: 16, depth: .reciprocal, range: RasterRange(far: 64))
        let raster = CameraRaster(buffer: buffer, camera: camera)
        for (z, bias, visible) in [
            (Float(-1), Float(0), false), (0.045, 0.01, false), (0.05, -0.012, true),
            (0.055, -0.012, true), (63.999, 0.01, true), (64, -0.01, false), (65, -2, false),
        ] {
            buffer.clear()
            raster.plot(raster.project(V3(0, 0, -z)), 42, .zero, mat: 1, oid: 1, bias: bias)
            #expect(buffer.mat.contains(1) == visible)
            if visible { #expect(buffer.linearDepth(at: 8 * 16 + 8) < 64) }
        }
    }

    @Test func toleratedTriangleEdgeDoesNotExtrapolateDepthPastNearPlane() {
        let buffer = CellBuffer(cols: 8, rows: 8, depth: .reciprocal, range: RasterRange(far: 64))
        let raster = CameraRaster(buffer: buffer, camera: camera)
        let corners = [V3(0, 0.7502, 0.05), V3(2, -0.2498, 0.05), V3(2, 4, 12)]
        let vertices = corners.map { Vtx(s: $0, lum: 1, p: .zero) }
        raster.tri(vertices[0], vertices[1], vertices[2], mat: 2, oid: 1)
        #expect(buffer.oid[0] == 1)
        #expect(buffer.linearDepth(at: 0) == 0.05)
    }

    @Test func clippedTrianglesMatchRayPlaneIntersections() {
        let buffer = CellBuffer(cols: 16, rows: 16, depth: .reciprocal, range: RasterRange(far: 64))
        let raster = CameraRaster(buffer: buffer, camera: camera)
        for points in [
            [V3(-0.3, -0.3, -1), V3(0.3, -0.3, -1), V3(0, 0.1, 0.1)],
            [V3(-100, -100, -50), V3(100, -100, -80), V3(0, 100, -50)],
        ] {
            buffer.clear()
            let vertices = points.map { Vtx(s: raster.project($0), lum: 1, p: .zero) }
            raster.tri(vertices[0], vertices[1], vertices[2], mat: 2, oid: 1)
            let a = SIMD3<Double>(points[0]), b = SIMD3<Double>(points[1]), c = SIMD3<Double>(points[2])
            let normal = simd_cross(b - a, c - a)
            #expect(buffer.mat.contains(2))
            for i in buffer.mat.indices where buffer.mat[i] != 0 {
                let ray = SIMD3<Double>((Double(i % 16) + 0.5 - 8) / 10, (8 - Double(i / 16) - 0.5) / 10, -1)
                let expected = simd_dot(normal, a) / simd_dot(normal, ray)
                #expect(expected >= 0.05 && expected < 64)
                // Float clip intersections and raster weights accumulate at most a few ULPs here.
                #expect(abs(Double(buffer.linearDepth(at: i)) - expected) < 0.0001)
            }
        }
    }

    @Test(arguments: [Float(-1), 0.049, 64, 80])
    func fullyRejectedPrimitivesLeaveBufferEmpty(z: Float) {
        let buffer = CellBuffer(cols: 16, rows: 16, depth: .reciprocal, range: RasterRange(far: 64))
        let raster = CameraRaster(buffer: buffer, camera: camera)
        let points = [V3(-1, -1, -z), V3(1, -1, -z), V3(0, 1, -z)].map(raster.project)
        let vertices = points.map { Vtx(s: $0, lum: 1, p: .zero) }
        raster.tri(vertices[0], vertices[1], vertices[2], mat: 2, oid: 1)
        raster.stroke(points[0], points[1], .zero, mat: 1, oid: 1)
        raster.filament(points[0], points[1], oid: 1, lumA: 0, lumB: 1, par: .zero)
        raster.plot(points[2], 42, .zero, mat: 1, oid: 1)
        #expect(buffer.mat.allSatisfy { $0 == 0 })
    }

    @Test func clippedFinDirectionIsChosenAfterClipping() {
        let camera = Camera(pos: .zero, focal: 100, aspect: 1, cx: 40, cy: 40)
        let buffer = CellBuffer(cols: 80, rows: 80, depth: .reciprocal, range: RasterRange(far: 64))
        let raster = CameraRaster(buffer: buffer, camera: camera)
        raster.stroke(
            raster.project(V3(-0.01, 0, 0.1)), raster.project(V3(0.01, 0.1, -1)), .zero,
            mat: 1, oid: 1, explicitDirection: true)
        let occupied = buffer.mat.indices.filter { buffer.mat[$0] != 0 }
        #expect(!occupied.isEmpty)
        #expect(occupied.allSatisfy { buffer.glyph[$0] == ch("\\") | explicitGlyphBit })
    }

    @Test func filamentDirectionUsesClippedGeometry() {
        let camera = Camera(pos: .zero, focal: 100, aspect: 1, cx: 40, cy: 40)
        let buffer = CellBuffer(cols: 80, rows: 80, depth: .reciprocal, range: RasterRange(far: 64))
        let raster = CameraRaster(buffer: buffer, camera: camera)
        raster.filament(
            raster.project(V3(-0.01, 0, 0.1)), raster.project(V3(0.01, 0.1, -1)),
            oid: 7, lumA: 0, lumB: 1, par: V3(0.5, 1, -1))
        let occupied = buffer.mat.indices.filter { buffer.mat[$0] != 0 }
        #expect(!occupied.isEmpty)
        #expect(occupied.allSatisfy { buffer.par[$0].y > 0 && buffer.par[$0].z > 0 })
    }

    @Test func extrapolatedLightHasDefinedGlyphRampEndpoints() {
        let scene = ReefScene(cols: 8, rows: 8, cellAspect: 2, seed: 7, clock: .fixed(12 * 3600))
        let cpu = ReefCPU(scene: scene)
        for material in [Mat.body, Mat.crevice] {
            for i in cpu.buf.mat.indices {
                cpu.buf.mat[i] = material
                cpu.buf.oid[i] = 7
                cpu.buf.lum[i] = -0.125
                cpu.buf.par[i] = .zero
            }
            _ = cpu.resolve()
            let expected = material == Mat.body ? Fish.ramp[0] : Anemone.ramp[0]
            #expect(cpu.buf.glyph.allSatisfy { $0 == expected })
        }
    }

    @Test(arguments: SceneChoice.allCases)
    func resetRestoresAuthoredCPURendering(choice: SceneChoice) throws {
        let scene = try choice.make(cols: 64, rows: 40, cellAspect: 2, seed: 7, options: SceneOptions(clock: .fixed(0)))
        let adjustable = try #require(scene as? DevelopmentCameraScene)
        let adapter = try #require(scene.cpuBackend?.makeCPU())
        _ = adapter.render(measure: false, profile: nil)
        let mat = adapter.output.buf.mat, depth = adapter.output.buf.depth, glyph = adapter.output.buf.glyph
        let authored = scene.cam
        var pose = CameraPose(authored)
        adjustable.developmentCameraPose = pose
        #expect(scene.cam == authored)
        _ = adapter.render(measure: false, profile: nil)
        #expect(adapter.output.buf.mat == mat)
        #expect(adapter.output.buf.depth == depth)
        #expect(adapter.output.buf.glyph == glyph)
        pose.position += V3(1, 1, -3)
        adjustable.developmentCameraPose = pose
        _ = adapter.render(measure: false, profile: nil)
        adjustable.developmentCameraPose = nil
        _ = adapter.render(measure: false, profile: nil)
        #expect(adapter.output.buf.mat == mat)
        #expect(adapter.output.buf.depth == depth)
        #expect(adapter.output.buf.glyph == glyph)
    }
}
