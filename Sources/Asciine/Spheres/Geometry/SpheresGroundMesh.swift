extension SpheresScene {
    static let groundMesh = IndexedTriangleMesh(
        vertices: [V3(-9, 0, 3), V3(9, 0, 3), V3(9, 0, -10), V3(-9, 0, -10)].map {
            IndexedTriangleMesh.Vertex(position: $0, normal: V3(0, 1, 0))
        },
        indices: [0, 1, 2, 0, 2, 3])
}
