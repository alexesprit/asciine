import Metal
import QuartzCore
import simd

extension SphereScene: RenderScene, CPUScene, GPUScene {
    var cpuBackend: CPUScene? { self }
    var gpuBackend: GPUScene? { self }
    var style: ASCIICompositeStyle {
        ASCIICompositeStyle(top: V3(0.025, 0.025, 0.032), bottom: V3(0.008, 0.008, 0.012), glowStrength: 0.22)
    }
    var debugDescription: String { String(format: "t=%.1f, three spheres", time) }
    var program: GridProgram { Self.shaders }
    private static let shaders = GridProgram(source: gridShaderSource + "\n" + sphereShaderSource)
    func makeCPU() -> SceneCPU { SphereCPU(scene: self) }
    func makeGPU(device: MTLDevice, library: MTLLibrary) throws -> SceneGPU {
        try SphereGPU(scene: self, device: device, library: library)
    }
}

private final class SphereGPU: SceneGPU, GridFrame {
    let scene: SphereScene
    let draws: SphereDraws
    let raster: MTLRenderPipelineState
    let resolve: MTLComputePipelineState
    var scenePreparationTime: CFTimeInterval { 0 }

    init(scene: SphereScene, device: MTLDevice, library: MTLLibrary) throws {
        self.scene = scene
        guard let draws = SphereDraws(device: device, scene: scene),
            let function = library.makeFunction(name: "sphere_resolve")
        else { throw GridSetupError() }
        self.draws = draws
        resolve = try device.makeComputePipelineState(function: function)
        raster = try gridPipeline("sphere", device: device, library: library)
    }

    func prepare(
        command _: MTLCommandBuffer, timings _: GPUStageTimings?, measureGeometry _: Bool, collectStatus _: Bool,
        cpuProfile _: CPUFrameProfile?
    ) -> GridFrame? { self }

    func draw(on encoder: MTLRenderCommandEncoder) {
        encoder.setRenderPipelineState(raster)
        draws.encode(scene: scene, on: encoder)
    }

    func bindResolve(_: MTLComputeCommandEncoder) {}
}

private final class SphereCPU: SceneCPU {
    let scene: SphereScene
    let output: CPUGrid
    private var vertices = [Vtx](repeating: Vtx(s: .zero, lum: 0, p: .zero), count: SphereMesh.sphere.vertices.count)
    private static let ramp = Array(".:-=+*#%@".utf8)

    init(scene: SphereScene) {
        self.scene = scene
        output = CPUGrid(cols: scene.cols, rows: scene.rows)
    }

    private func draw(_ mesh: SphereMesh, center: V3, radius: Float, color: V3, id: UInt16) {
        for (i, vertex) in mesh.vertices.enumerated() {
            vertices[i] = Vtx(
                s: scene.cam.project(center + vertex.position * radius),
                lum: 0.18 + 0.82 * max(0, simd_dot(vertex.normal, SphereScene.light)), p: color)
        }
        let indices = mesh.indices
        for i in stride(from: 0, to: indices.count, by: 3) {
            output.buf.tri(
                vertices[Int(indices[i])], vertices[Int(indices[i + 1])], vertices[Int(indices[i + 2])], mat: 2, oid: id
            )
        }
    }

    func render(measure: Bool, profile: CPUFrameProfile?) -> (geometry: Double, resolve: Double) {
        let start = measure ? CACurrentMediaTime() : 0
        let cpuStart = profile != nil ? threadCPUTime() : 0
        let buf = output.buf
        buf.clear()
        draw(.ground, center: .zero, radius: 1, color: SphereScene.groundColor, id: 1)
        for (i, ball) in SphereScene.balls.enumerated() {
            draw(.sphere, center: scene.center(of: ball), radius: ball.radius, color: ball.color, id: UInt16(i + 2))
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
