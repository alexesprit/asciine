import simd

struct OceanDriveLens {
    var eye = V3(-6.8, 3.25, 13)
    var direction = V3(0.85, 0.015, -1)
    var focalHeight: Float = 0.94
    var center = SIMD2<Float>(0.5, 0.50)

    func camera(cols: Int, rows: Int, aspect: Float) -> Camera {
        let forward = norm(direction)
        let right = norm(simd_cross(forward, V3(0, 1, 0)))
        return Camera(
            pos: eye, right: right, up: simd_cross(right, forward), fwd: forward,
            focal: Float(rows) * focalHeight, aspect: aspect, cx: Float(cols) * center.x, cy: Float(rows) * center.y)
    }
}
