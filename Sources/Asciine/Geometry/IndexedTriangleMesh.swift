/// Object-space positions and normals with three UInt32 indices per triangle.
struct IndexedTriangleMesh {
    struct Vertex {
        let position, normal: V3
    }
    let vertices: [Vertex]
    let indices: [UInt32]
}
