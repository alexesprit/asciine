/// Accepted forward depths in scene units, including the near plane and excluding the far plane.
struct RasterRange {
    var near: Float = Camera.nearDistance
    var far: Float = .infinity

    @inline(__always) func contains(_ z: Float) -> Bool { z >= near && z < far }
}

/// CPU visibility interpolates -1/z for perspective and z for orthographic projection.
/// Here z is forward depth and smaller encoded values are nearer.
enum RasterDepth {
    case reciprocal, linear

    @inline(__always) func encode(_ z: Float) -> Float { self == .reciprocal ? -1 / z : z }

    @inline(__always) func decode(_ depth: Float) -> Float { self == .reciprocal ? -1 / depth : depth }

    /// Applies a signed offset in forward-depth units after clipping. Negative values
    /// pull a detail toward the eye and may place it inside the near plane.
    @inline(__always) func biased(_ depth: Float, by bias: Float, in range: RasterRange) -> Float {
        if bias == 0 { return depth }
        let z = max(decode(depth), range.near)
        guard z < range.far else { return encode(range.far) }
        return encode(clampf(z + bias, 0, range.far.nextDown))
    }
}

struct RasterPlane {
    let z: Float
    var isNear = true

    // Keep the far boundary while constructing clipped edges. RasterRange governs submission.
    @inline(__always) func contains(_ depth: Float) -> Bool { isNear ? depth >= z : depth <= z }

    @inline(__always) func fraction(from a: Float, to b: Float) -> Float { (z - a) / (b - a) }

    /// Clips an ordered polygon against one view-depth half-space, preserving vertex order.
    /// The intersection callback receives the fraction along the edge from its first vertex.
    func clip<Vertex>(
        _ polygon: [Vertex], depth: (Vertex) -> Float, intersection: (Vertex, Vertex, Float) -> Vertex
    ) -> [Vertex] {
        guard var previous = polygon.last else { return [] }
        var previousZ = depth(previous)
        var result: [Vertex] = []
        result.reserveCapacity(polygon.count + 1)
        for vertex in polygon {
            let z = depth(vertex)
            let inside = contains(z), previousInside = contains(previousZ)
            if inside != previousInside {
                result.append(intersection(previous, vertex, fraction(from: previousZ, to: z)))
            }
            if inside { result.append(vertex) }
            previous = vertex
            previousZ = z
        }
        return result
    }
}
