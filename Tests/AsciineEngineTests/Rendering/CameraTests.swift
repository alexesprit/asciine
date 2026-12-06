import simd
import Testing

@testable import AsciineEngine

struct CameraTests {

    @Test func clipsVisibleHiddenAndCrossingTriangles() throws {
        let camera = Camera()
        let clipped = camera.clippedToNearPlane(
            [camera.pos, camera.pos + camera.fwd + camera.up, camera.pos + camera.fwd + camera.right])
        let visible = [
            camera.pos + camera.fwd, camera.pos + camera.fwd + camera.right, camera.pos + camera.fwd + camera.up,
        ]
        guard camera.clippedToNearPlane(visible) == visible,
            camera.clippedToNearPlane(visible.map { $0 - camera.fwd * 2 }).isEmpty,
            clipped.count == 4,
            clipped.allSatisfy({ simd_dot($0 - camera.pos, camera.fwd) >= Camera.nearDistance - 0.0001 })
        else { throw VerificationFailure("Near-plane crossing failed.") }

    }
}

extension CameraTests {
    @Test(arguments: [false, true]) func projectionUsesCameraAxesAndCellAspect(orthographic: Bool) {
        let camera = Camera(
            pos: V3(7, 2, 9), right: V3(0, 0, 1), up: V3(0, 1, 0), fwd: V3(1, 0, 0),
            focal: 20, aspect: 2, cx: 30, cy: 12, orthographic: orthographic)
        #expect(camera.project(V3(11, 3, 10)) == (orthographic ? V3(70, -8, 4) : V3(40, 7, 4)))
        #expect(camera.project(V3(15, 3, 10)) == (orthographic ? V3(70, -8, 8) : V3(35, 9.5, 8)))
        #expect(camera.project(V3(11, 1, 8)) == (orthographic ? V3(-10, 32, 4) : V3(20, 17, 4)))
    }

    @Test func crossingPreservesWindingAndIntersectsAtKnownCoordinates() {
        let camera = Camera(pos: .zero)
        let hidden = V3(0, 0, 0), right = V3(2, 0, -0.1), top = V3(0, 2, -0.1)
        #expect(
            camera.clippedToNearPlane([hidden, right, top]) == [
                V3(0, 1, -0.05), V3(1, 0, -0.05), right, top,
            ])
        let secondHidden = V3(0, 2, 0)
        #expect(
            camera.clippedToNearPlane([hidden, right, secondHidden]) == [
                V3(1, 0, -0.05), right, V3(1, 1, -0.05),
            ])
        let boundary = V3(1, 2, -0.05)
        #expect(camera.clippedToNearPlane([boundary, right, top]) == [boundary, right, top])
        #expect(camera.clippedToNearPlane([]).isEmpty)
        #expect(camera.clippedToNearPlane([boundary, boundary, boundary]) == [boundary, boundary, boundary])
    }
}
