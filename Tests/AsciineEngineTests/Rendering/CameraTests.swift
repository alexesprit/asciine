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
