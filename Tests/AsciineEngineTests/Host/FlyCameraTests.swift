import Foundation
import simd
import Testing

@testable import AsciineEngine

struct FlyCameraTests {
    @Test func releaseWhileSceneIsBeingReplacedClearsHeldInput() {
        var diagnostics = DevelopmentSceneDiagnostics()
        let scene = SpheresIndependentScene(cols: 64, rows: 40, cellAspect: 2)
        diagnostics.updateCamera(["action": "start"], scene: scene)
        diagnostics.updateCamera(["action": "input", "forward": 1], scene: scene)
        let pose = diagnostics.flyCamera.pose
        diagnostics.updateCamera(["action": "release"], scene: nil)
        diagnostics.advanceCamera(elapsed: 0.1, scene: scene)
        #expect(diagnostics.flyCamera.pose == pose)
    }
    @Test(arguments: SceneChoice.allCases) func resetAndSceneReplacementKeepOwnership(choice: SceneChoice) throws {
        var diagnostics = DevelopmentSceneDiagnostics()
        diagnostics.selectCameraScene(choice)
        let scene = try choice.make(cols: 64, rows: 40, cellAspect: 2, seed: 7, options: SceneOptions())
        let cameraScene = try #require(scene as? DevelopmentCameraScene)
        let authored = scene.cam
        diagnostics.updateCamera(["action": "start"], scene: scene)
        diagnostics.updateCamera(["action": "input", "forward": 1], scene: scene)
        diagnostics.advanceCamera(elapsed: 0.1, scene: scene)
        let pose = try #require(diagnostics.flyCamera.pose)
        #expect(scene.cam.pos != authored.pos)
        diagnostics.updateCamera(["action": "release"], scene: scene)
        diagnostics.advanceCamera(elapsed: 10, scene: scene)
        #expect(diagnostics.flyCamera.pose == pose)
        scene.advance(1)
        #expect(scene.cam.pos == pose.position)
        let replacement = try choice.make(cols: 100, rows: 50, cellAspect: 2, seed: 7, options: SceneOptions())
        let replacementLens = replacement.cam.focal
        diagnostics.advanceCamera(elapsed: 0, scene: replacement)
        #expect(replacement.cam.pos == pose.position && replacement.cam.focal == replacementLens)
        diagnostics.updateCamera(["action": "reset"], scene: scene)
        #expect(cameraScene.developmentCameraPose == nil)
        #expect(scene.cam.pos != pose.position)
        diagnostics.updateCamera(["action": "start"], scene: scene)
        diagnostics.selectCameraScene(choice == .spheres ? .aquarium : .spheres)
        #expect(diagnostics.flyCamera.pose == nil && diagnostics.flyCamera.movement == .zero)
    }

    @Test func oceanCPURefreshMatchesFreshAdapterAfterTurningAndReset() throws {
        let scene = try OceanDriveScene(
            cols: 64, rows: 40, cellAspect: 2, seed: 7, trafficEnabled: false, clock: .fixed(0))
        let cached = OceanDriveCPU(scene: scene)
        var pose = CameraPose(scene.cam)
        pose.position += V3(3, 0, -8)
        pose.forward = norm(V3(-1, -0.1, -0.3))
        pose.up = norm(simd_cross(norm(simd_cross(pose.forward, V3(0, 1, 0))), pose.forward))
        for override in [pose, nil] {
            scene.developmentCameraPose = override
            _ = cached.render(measure: false, profile: nil)
            let fresh = OceanDriveCPU(scene: scene)
            _ = fresh.render(measure: false, profile: nil)
            #expect(cached.output.buf.mat == fresh.output.buf.mat)
            #expect(cached.output.buf.depth == fresh.output.buf.depth)
            #expect(cached.output.buf.glyph == fresh.output.buf.glyph)
        }
    }

    @Test func diagnosticRasterClipsBehindEyeAndNearPlaneCrossings() {
        let camera = Camera(pos: .zero, focal: 10, aspect: 1, cx: 10, cy: 10)
        let buffer = CellBuffer(cols: 20, rows: 20, depth: .reciprocal, range: RasterRange(far: 64))
        let raster = CameraRaster(buffer: buffer, camera: camera)
        func vertex(_ point: V3) -> Vtx { Vtx(s: raster.project(point), lum: 1, p: .zero) }
        raster.tri(vertex(V3(-1, -1, 1)), vertex(V3(1, -1, 1)), vertex(V3(0, 1, 1)), mat: 2, oid: 1)
        #expect(buffer.mat.allSatisfy { $0 == 0 })
        raster.tri(vertex(V3(-0.5, -0.5, -1)), vertex(V3(0.5, -0.5, -1)), vertex(V3(0, 0.1, 0.1)), mat: 2, oid: 1)
        #expect(buffer.mat.contains(2))
        #expect(
            buffer.mat.indices.allSatisfy {
                buffer.mat[$0] == 0 || buffer.linearDepth(at: $0) >= Camera.nearDistance - 0.00001
            })
    }

    @Test func startsAtCurrentViewAndMovesInWorldSpace() throws {
        let camera = Camera(pos: V3(17, 3, -8), right: V3(0, 0, 1), up: V3(0, 1, 0), fwd: V3(1, 0, 0))
        var fly = FlyCamera()
        fly.start(from: camera)
        #expect(fly.pose == CameraPose(camera))
        fly.movement = V3(0, 0, 1)
        fly.advance(elapsed: 0.1)
        #expect(simd_distance(try #require(fly.pose).position, camera.pos + V3(0.2, 0, 0)) < 0.00001)
        fly.clearInput()
        let stopped = fly.pose
        fly.advance(elapsed: 1)
        #expect(fly.pose == stopped)
    }

    @Test func movementIsNormalizedAndShiftIsFaster() throws {
        var fly = FlyCamera()
        fly.start(from: Camera())
        fly.movement = V3(1, 1, 1)
        fly.fast = true
        fly.advance(elapsed: 0.1)
        #expect(abs(simd_distance(try #require(fly.pose).position, Camera().pos) - 0.8) < 0.00001)
    }

    @Test func mouseLookStaysOrthonormalAndLimitsPitch() throws {
        var fly = FlyCamera()
        fly.start(from: Camera())
        fly.look(dx: 100, dy: -100000)
        let pose = try #require(fly.pose)
        #expect(pose.forward.x > 0)
        #expect(pose.forward.y > 0.99 && pose.forward.y < 1)
        #expect(abs(simd_dot(pose.forward, pose.up)) < 0.00001)
        #expect(abs(simd_length(pose.up) - 1) < 0.00001)
    }

    @Test func poseKeepsLensAndExportsAbsoluteRoundTripFloats() {
        let pose = CameraPose(
            position: V3(Float.pi, Float.leastNormalMagnitude, -12345.678),
            forward: V3(0.6, 0, -0.8), up: V3(0, 1, 0))
        let base = Camera(focal: 42, aspect: 1.7, cx: 10, cy: 12)
        let applied = pose.applying(to: base)
        #expect(applied.pos == pose.position && applied.fwd == pose.forward && applied.up == pose.up)
        #expect(
            applied.focal == base.focal && applied.aspect == base.aspect && applied.cx == base.cx
                && applied.cy == base.cy)
        let text = pose.instruction(scene: .oceanDrive)
        #expect(text.contains("Update the authored default camera for scene `ocean-drive`"))
        #expect(text.contains("absolute world-space"))
        let values = text.components(separatedBy: "position: SIMD3<Float>(")[1].components(separatedBy: ")")[0]
            .components(separatedBy: ", ").compactMap(Float.init)
        #expect(values == [pose.position.x, pose.position.y, pose.position.z])
    }
}
