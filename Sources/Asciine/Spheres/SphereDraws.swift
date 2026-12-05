import Metal
import simd

/// Immutable vertex and index buffers. Only camera, light and per-object
/// constants are submitted with the frame's existing raster encoder.
struct SphereDraws {
    private struct Mesh {
        let vertices, indices: MTLBuffer
        let count: Int

        init?(device: MTLDevice, mesh: SphereMesh) {
            guard
                let vertices = device.makeBuffer(
                    bytes: mesh.vertices, length: mesh.vertices.count * MemoryLayout<SphereMesh.Vertex>.stride),
                let indices = device.makeBuffer(
                    bytes: mesh.indices, length: mesh.indices.count * MemoryLayout<UInt32>.stride)
            else { return nil }
            self.vertices = vertices
            self.indices = indices
            count = mesh.indices.count
        }

        func draw(
            on encoder: MTLRenderCommandEncoder, center: V3, radius: Float, color: V3, id: Int
        ) {
            var object = (SIMD4(center, radius), SIMD4(color, Float(id)))
            encoder.setVertexBuffer(vertices, offset: 0, index: 1)
            encoder.setVertexBytes(&object, length: MemoryLayout.size(ofValue: object), index: 2)
            encoder.drawIndexedPrimitives(
                type: .triangle, indexCount: count, indexType: .uint32, indexBuffer: indices, indexBufferOffset: 0)
        }
    }

    private final class Geometry {
        let sphere, ground: Mesh
        init?(device: MTLDevice) {
            guard let sphere = Mesh(device: device, mesh: .sphere), let ground = Mesh(device: device, mesh: .ground)
            else { return nil }
            self.sphere = sphere
            self.ground = ground
        }
    }

    // Views on one Metal device share immutable mesh buffers while they are in use.
    private static let meshes = NSMapTable<AnyObject, Geometry>.weakToWeakObjects()
    private let geometry: Geometry

    init?(device: MTLDevice, scene: SphereScene) {
        projection = Self.projection(scene)
        guard let meshes = Self.meshes.object(forKey: device) ?? Geometry(device: device) else { return nil }
        Self.meshes.setObject(meshes, forKey: device)
        geometry = meshes
    }

    private let projection: simd_float4x4

    private static func projection(_ scene: SphereScene) -> simd_float4x4 {
        let cam = scene.cam
        func row(_ direction: V3) -> SIMD4<Float> {
            SIMD4(direction, -simd_dot(direction, cam.pos))
        }
        let x = row(cam.right * (2 * cam.focal * cam.aspect / Float(scene.cols)))
        let y = row(cam.up * (2 * cam.focal / Float(scene.rows)))
        let depth = row(cam.fwd)
        let w = cam.orthographic ? SIMD4<Float>(0, 0, 0, 1) : depth
        // The raster vertex function maps forward distance to the grid depth range.
        return simd_float4x4(rows: [
            x + w * (2 * cam.cx / Float(scene.cols) - 1), y + w * (1 - 2 * cam.cy / Float(scene.rows)), depth, w,
        ])
    }

    func encode(scene: SphereScene, on encoder: MTLRenderCommandEncoder) {
        var projection = projection
        var light = SphereScene.light
        encoder.setVertexBytes(&projection, length: MemoryLayout<simd_float4x4>.stride, index: 0)
        encoder.setVertexBytes(&light, length: MemoryLayout<V3>.stride, index: 3)
        geometry.ground.draw(on: encoder, center: .zero, radius: 1, color: SphereScene.groundColor, id: 1)
        for (index, ball) in SphereScene.balls.enumerated() {
            geometry.sphere.draw(
                on: encoder, center: scene.center(at: index), radius: ball.radius, color: ball.color, id: index + 2)
        }
    }
}
