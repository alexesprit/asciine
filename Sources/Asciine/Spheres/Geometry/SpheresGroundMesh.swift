extension SpheresScene {
    static let groundMesh = SphereMesh(
        vertices: [V3(-9, 0, 3), V3(9, 0, 3), V3(9, 0, -10), V3(-9, 0, -10)].map {
            SphereMesh.Vertex(position: $0, normal: V3(0, 1, 0))
        },
        indices: [0, 1, 2, 0, 2, 3])
}
