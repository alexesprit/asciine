import simd

/// Indexed surfaces assembled by the Reef path tracing adapter.
struct ReefTraceMesh {
    private(set) var vertices: [TraceVertex] = []
    private(set) var indices: [UInt32] = []
    private(set) var faces: [TraceFace] = []

    var mesh: TraceMesh { TraceMesh(vertices: vertices, indices: indices, faces: faces) }

    mutating func add(_ position: V3, _ normal: V3) -> UInt32 {
        let index = UInt32(vertices.count)
        vertices.append(TraceVertex(position: position, normal: normal))
        return index
    }

    mutating func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32, _ material: UInt32, tag: UInt32 = 0) {
        indices.append(contentsOf: [a, b, c])
        faces.append(TraceFace(tag: tag, material: material))
    }

    /// The replayable tube topology includes an index for each simulation-driven
    /// ring and two cap vertices. Positions and normals are filled by Metal.
    mutating func tube(
        shape: Int, rings: Int, sides: Int, tag: UInt32, materials: [UInt32]
    ) -> [SIMD4<Float>] {
        let start = UInt32(vertices.count)
        let last = rings - 1
        func ring(_ node: Int, _ side: Int) -> UInt32 { start + UInt32(node * sides + side % sides) }
        var recipes: [SIMD4<Float>] = []
        for node in 0..<rings {
            for side in 0..<sides {
                let angle = Float(side) / Float(sides) * TAU
                _ = add(.zero, .zero)
                recipes.append(SIMD4(Float(shape), Float(node), cos(angle), sin(angle)))
            }
        }
        let base = add(.zero, .zero)
        let end = add(.zero, .zero)
        recipes += [SIMD4(Float(shape), -1, 0, 0), SIMD4(Float(shape), -2, 0, 0)]
        for j in 0..<sides {
            triangle(base, ring(0, j + 1), ring(0, j), materials[0], tag: tag)
            for i in 0..<last {
                let a = ring(i, j), b = ring(i, j + 1), c = ring(i + 1, j), d = ring(i + 1, j + 1)
                triangle(a, b, c, materials[i], tag: tag)
                triangle(b, d, c, materials[i], tag: tag)
            }
            triangle(ring(last, j), ring(last, j + 1), end, materials[last], tag: tag)
        }
        return recipes
    }
}
