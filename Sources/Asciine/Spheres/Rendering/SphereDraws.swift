import Metal
import simd

/// Immutable vertex and index buffers. Only camera, light and per-object
/// constants are submitted with the frame's existing raster encoder.
struct SphereDraws {
    private final class Geometry {
        let sphere, ground: IndexedBuffers
        init?(device: MTLDevice) {
            guard
                let sphere = IndexedBuffers(
                    device: device, vertices: SphereMesh.sphere.vertices, indices: SphereMesh.sphere.indices),
                let ground = IndexedBuffers(
                    device: device, vertices: SpheresScene.groundMesh.vertices, indices: SpheresScene.groundMesh.indices
                )
            else { return nil }
            self.sphere = sphere
            self.ground = ground
        }
    }

    // Views on one Metal device share immutable mesh buffers while they are in use.
    private static let meshes = NSMapTable<AnyObject, Geometry>.weakToWeakObjects()
    private let geometry: Geometry

    init?(device: MTLDevice) {
        guard let meshes = Self.meshes.object(forKey: device) ?? Geometry(device: device) else { return nil }
        Self.meshes.setObject(meshes, forKey: device)
        geometry = meshes
    }

    func encode(scene: SpheresScene, depth: MetalRasterDepth, on encoder: MTLRenderCommandEncoder) {
        var projection = gridProjection(scene.cam, cols: scene.cols, rows: scene.rows)
        var light = SpheresScene.light
        var depthParameters = depth.shaderParameters
        encoder.setVertexBytes(&projection, length: MemoryLayout<simd_float4x4>.stride, index: 0)
        encoder.setVertexBytes(&light, length: MemoryLayout<V3>.stride, index: 3)
        encoder.setVertexBytes(&depthParameters, length: MemoryLayout.size(ofValue: depthParameters), index: 4)
        func draw(_ mesh: IndexedBuffers, center: V3, radius: Float, color: V3, id: Int) {
            var object = (SIMD4(center, radius), SIMD4(color, Float(id)))
            encoder.setVertexBytes(&object, length: MemoryLayout.size(ofValue: object), index: 2)
            mesh.draw(on: encoder)
        }
        draw(geometry.ground, center: .zero, radius: 1, color: SpheresScene.groundColor, id: 1)
        for (index, ball) in SphereBall.defaults.enumerated() {
            draw(
                geometry.sphere, center: scene.center(at: index), radius: ball.radius, color: ball.color, id: index + 2)
        }
    }
}
