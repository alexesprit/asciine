import simd

/// Uses an orthonormal world-space basis supplied by the scene. View-space x points right,
/// y points up, and z measures forward depth in scene units. Projected coordinates count
/// character columns and rows from the top left. Cell centers are at half-integer positions.
struct Camera: Equatable {
    static let nearDistance: Float = 0.05
    var pos = V3(0, 0.45, 5.6)
    var right = V3(1, 0, 0)
    var up = V3(0, 1, 0)
    var fwd = V3(0, 0, -1)
    /// Rows per world unit in orthographic mode, or at unit forward depth in perspective.
    var focal: Float = 100
    var aspect: Float = 2  // cell height / cell width
    var cx: Float = 0
    var cy: Float = 0

    var orthographic = false

    @inline(__always) func viewPosition(_ point: V3) -> V3 {
        let delta = point - pos
        return V3(simd_dot(delta, right), simd_dot(delta, up), simd_dot(delta, fwd))
    }

    /// Projects a view-space point into grid coordinates. Perspective x/y use at least
    /// `near` as the divisor so points near or behind the eye can be submitted for clipping.
    /// The returned z retains the original forward depth.
    @inline(__always) func projectView(_ view: V3, near: Float = Camera.nearDistance) -> V3 {
        let scale = orthographic ? focal : focal / max(view.z, near)
        return V3(cx + view.x * scale * aspect, cy - view.y * scale, view.z)
    }

    /// Projects a world-space point and clamps the returned forward depth to the near plane.
    @inline(__always) func project(_ point: V3) -> V3 {
        var screen = projectView(viewPosition(point))
        screen.z = max(screen.z, Self.nearDistance)
        return screen
    }

    /// World-space increments per grid column and row on the unit-depth camera plane.
    /// Consumers combine them with their own first cell-center and forward terms.
    var cellRaySteps: (x: V3, y: V3) {
        (right / (focal * aspect), -up / focal)
    }

    /// Inverts `projectView` using the same near plane and the original, unclamped z.
    @inline(__always) func viewFromProjected(_ screen: V3, near: Float) -> V3 {
        let w = orthographic ? 1 : max(screen.z, near)
        return V3((screen.x - cx) * w / (focal * aspect), (cy - screen.y) * w / focal, screen.z)
    }
}

/// Maps a world point to homogeneous grid coordinates. Dividing x/y by w produces y-up NDC.
/// The result carries forward depth in z before division. The raster shader replaces it
/// with clip-space depth, while temporal reprojection reads it directly. Perspective w
/// equals forward depth. Orthographic w is one.
func gridProjection(_ cam: Camera, cols: Int, rows: Int) -> simd_float4x4 {
    func row(_ direction: V3) -> SIMD4<Float> {
        SIMD4(direction, -simd_dot(direction, cam.pos))
    }
    let x = row(cam.right * (2 * cam.focal * cam.aspect / Float(cols)))
    let y = row(cam.up * (2 * cam.focal / Float(rows)))
    let depth = row(cam.fwd)
    let w = cam.orthographic ? SIMD4<Float>(0, 0, 0, 1) : depth
    return simd_float4x4(rows: [
        x + w * (2 * cam.cx / Float(cols) - 1), y + w * (1 - 2 * cam.cy / Float(rows)), depth, w,
    ])
}

/// World-space basis for rays through cell centers, matching `CameraRay` in `Camera.h` (80 bytes).
/// The near and far limits are forward depths. The trace shader converts them to ray distances.
struct CameraRay: Equatable {
    let positionAndNear: SIMD4<Float>
    let forwardAndFar: SIMD4<Float>
    /// XYZ offsets the first cell center in the camera plane at unit depth. W flags orthographic projection.
    let firstCell: SIMD4<Float>
    /// World-space displacement per column (x) or row (y) at unit depth. W is padding.
    let stepX: SIMD4<Float>
    let stepY: SIMD4<Float>

    init(_ camera: Camera) {
        let delta = SIMD2(0.5 - camera.cx, 0.5 - camera.cy)
        let (right, down) = camera.cellRaySteps
        positionAndNear = SIMD4(camera.pos, Camera.nearDistance)
        forwardAndFar = SIMD4(camera.fwd, 64)
        firstCell = SIMD4(right * delta.x + down * delta.y, camera.orthographic ? 1 : 0)
        stepX = SIMD4(right, 0)
        stepY = SIMD4(down, 0)
    }
}
