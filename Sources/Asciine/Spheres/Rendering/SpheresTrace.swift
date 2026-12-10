import Metal
import simd

extension SpheresScene: PathTracingScene {
    var pathTracing: PathTracingScene? { self }

    private static func traceTag(_ index: Int) -> UInt32 { (UInt32(index + 1) << 8) | 2 }

    func makeTraceInput(device _: MTLDevice) -> TraceScene {
        let meshes = [Self.groundMesh, UnitSphere.mesh].map { mesh in
            TraceMesh(
                vertices: mesh.vertices.map { TraceVertex(position: $0.position, normal: $0.normal) },
                indices: mesh.indices, faces: Array(repeating: TraceFace(), count: mesh.indices.count / 3))
        }
        let colors = [SpheresScene.groundColor] + SphereBall.defaults.map(\.color)
        let reflections: [Float] = [0.48, 0, 0.30, 0.37]
        let materials = colors.indices.map {
            TraceMaterial(
                pigment: colors[$0], reflection: .mirror(reflections[$0]), glyph: $0 == 0 ? .fixed(46) : .ramp)
        }
        return TraceScene(
            meshes: meshes, materials: materials,
            instances: {
                colors.indices.map { index in
                    let radius = index == 0 ? 1 : SphereBall.defaults[index - 1].radius
                    return TraceInstance(
                        mesh: index == 0 ? 0 : 1, tag: Self.traceTag(index),
                        materialBase: UInt32(index),
                        translation: index == 0 ? .zero : self.center(at: index - 1),
                        linear: matrix_identity_float3x3 * radius, normal: matrix_identity_float3x3, id: UInt64(index))
                }
            },
            lighting: { TraceLighting(direction: SpheresScene.light) })
    }
}
