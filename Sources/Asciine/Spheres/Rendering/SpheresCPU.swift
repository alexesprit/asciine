import QuartzCore
import simd

final class SpheresCPU: CPURasterAdapter {
    let scene: SpheresScene
    let output: CPUGrid
    private var vertices = [Vtx](repeating: Vtx(s: .zero, lum: 0, p: .zero), count: UnitSphere.mesh.vertices.count)
    private static let ramp = Array(".:-=+*#%@".utf8)

    init(scene: SpheresScene) {
        self.scene = scene
        output = CPUGrid(
            cols: scene.cols, rows: scene.rows, depth: scene.cam.orthographic ? .linear : .reciprocal,
            range: SpheresScene.rasterRange)
    }

    private func draw(_ mesh: IndexedTriangleMesh, center: V3, radius: Float, color: V3, id: UInt16) {
        let raster = CameraRaster(
            buffer: output.buf, camera: scene.cam)
        for (i, vertex) in mesh.vertices.enumerated() {
            vertices[i] = Vtx(
                s: raster.project(center + vertex.position * radius),
                lum: 0.18 + 0.82 * max(0, simd_dot(vertex.normal, SpheresScene.light)), p: color)
        }
        let indices = mesh.indices
        for i in stride(from: 0, to: indices.count, by: 3) {
            raster.tri(
                vertices[Int(indices[i])], vertices[Int(indices[i + 1])], vertices[Int(indices[i + 2])], mat: 2, oid: id
            )
        }
    }

    func render(measure: Bool, profile: CPUFrameProfile?) -> (geometry: Double, resolve: Double) {
        let start = measure ? CACurrentMediaTime() : 0
        let cpuStart = profile != nil ? threadCPUTime() : 0
        let buf = output.buf
        buf.clear()
        draw(SpheresScene.groundMesh, center: .zero, radius: 1, color: SpheresScene.groundColor, id: 1)
        for (i, ball) in SphereBall.defaults.enumerated() {
            draw(
                UnitSphere.mesh, center: scene.center(at: i), radius: ball.radius, color: ball.color, id: UInt16(i + 2))
        }
        let resolveStart = measure ? CACurrentMediaTime() : 0
        let resolveCPU = profile != nil ? threadCPUTime() : 0
        for i in 0..<buf.count where buf.mat[i] != 0 {
            let l = clamp01(buf.lum[i])
            buf.glyph[i] = buf.oid[i] == 1 ? ch(".") : Self.ramp[Int(l * 8)]
            buf.color[i] = buf.par[i] * l
        }
        if let profile {
            profile.softwareRaster += resolveCPU - cpuStart
            profile.resolve += threadCPUTime() - resolveCPU
        }
        return (resolveStart - start, measure ? CACurrentMediaTime() - resolveStart : 0)
    }
}
