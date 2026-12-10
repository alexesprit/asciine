import simd

/// Camera basis vectors are in world space. View-space z is forward depth.
/// Projected x and y are in character columns and rows, with rows increasing downward.
struct Camera: Equatable {
    static let nearDistance: Float = 0.05
    var pos = V3(0, 0.45, 5.6)
    var right = V3(1, 0, 0)
    var up = V3(0, 1, 0)
    var fwd = V3(0, 0, -1)
    var focal: Float = 100  // rows per world unit at distance 1
    var aspect: Float = 2  // cell height / cell width
    var cx: Float = 0
    var cy: Float = 0

    var orthographic = false

    @inline(__always) func viewPosition(_ point: V3) -> V3 {
        let delta = point - pos
        return V3(simd_dot(delta, right), simd_dot(delta, up), simd_dot(delta, fwd))
    }

    /// XY uses a safe denominator. Z always retains the unbiased geometry for clipping.
    @inline(__always) func projectView(_ view: V3, near: Float = Camera.nearDistance) -> V3 {
        let scale = orthographic ? focal : focal / max(view.z, near)
        return V3(cx + view.x * scale * aspect, cy - view.y * scale, view.z)
    }

    @inline(__always) func project(_ point: V3) -> V3 {
        var screen = projectView(viewPosition(point))
        screen.z = max(screen.z, Self.nearDistance)
        return screen
    }

    /// Reconstruct view-space coordinates from grid x/y and forward depth.
    @inline(__always) func viewFromProjected(_ screen: V3, near: Float) -> V3 {
        let w = orthographic ? 1 : max(screen.z, near)
        return V3((screen.x - cx) * w / (focal * aspect), (cy - screen.y) * w / focal, screen.z)
    }
}

/// Maps world coordinates to homogeneous grid x/y and forward depth. Divide x/y by w for NDC.
/// Rasterization encodes z for the depth attachment, while reprojection uses forward depth directly.
func gridProjection(_ cam: Camera, cols: Int, rows: Int) -> simd_float4x4 {
    func row(_ direction: V3) -> SIMD4<Float> {
        SIMD4(direction, -simd_dot(direction, cam.pos))
    }
    let x = row(cam.right * (2 * cam.focal * cam.aspect / Float(cols)))
    let y = row(cam.up * (2 * cam.focal / Float(rows)))
    let depth = row(cam.fwd)
    let w = cam.orthographic ? SIMD4<Float>(0, 0, 0, 1) : depth
    // The raster vertex function maps forward distance to the grid depth range.
    return simd_float4x4(rows: [
        x + w * (2 * cam.cx / Float(cols) - 1), y + w * (1 - 2 * cam.cy / Float(rows)), depth, w,
    ])
}

/// World-space basis for rays through cell centers, matching `CameraRay` in `Camera.h` (80 bytes).
/// The near and far limits are forward depths. The trace shader converts them to ray distances.
struct CameraRay: Equatable {
    let positionAndNear: SIMD4<Float>
    let forwardAndFar: SIMD4<Float>
    let firstCell: SIMD4<Float>
    let stepX: SIMD4<Float>
    let stepY: SIMD4<Float>

    init(_ camera: Camera) {
        let delta = SIMD2(0.5 - camera.cx, 0.5 - camera.cy)
        let right = camera.right / (camera.focal * camera.aspect)
        let down = -camera.up / camera.focal
        positionAndNear = SIMD4(camera.pos, Camera.nearDistance)
        forwardAndFar = SIMD4(camera.fwd, 64)
        firstCell = SIMD4(right * delta.x + down * delta.y, camera.orthographic ? 1 : 0)
        stepX = SIMD4(right, 0)
        stepY = SIMD4(down, 0)
    }
}
