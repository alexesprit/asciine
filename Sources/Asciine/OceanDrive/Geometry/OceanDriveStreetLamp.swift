import simd

struct OceanDriveStreetLamp {
    static let assetPath = "Street/StreetLamp"
    static let lensReflectance: Float = 0.12
    static let referenceSize = SIMD2<Float>(1.24, 0.78)
    static let authoredSize = referenceSize * SIMD2<Float>(0.2 / 1.34, 0.6 / 0.88)
    private static let authoredHeight: Float = 3.5
    private static let authoredTilt: Float = 12

    var base = V3(3, 0.18, 2)
    var height = Self.authoredHeight
    var intensity: Float = 50
    var color: V3?
    var size = Self.authoredSize
    var tilt = Self.authoredTilt
    var yaw: Float = 0

    func placedMesh(_ source: OceanDriveIndexedMesh) -> OceanDriveIndexedMesh {
        let head = source.triangles.filter { $0.material.finish == .paint || $0.lamp == .canopy }
        let headVertices = Set(head.flatMap { [Int($0.indices.x), Int($0.indices.y), Int($0.indices.z)] })
        let authoredRotation = simd_quatf(angle: -Self.authoredTilt * .pi / 180, axis: V3(1, 0, 0))
        let rotation = simd_quatf(angle: -tilt * .pi / 180, axis: V3(1, 0, 0))
        // Yaw orients the complete fixture about its base; tilt articulates only the head.
        let orientation = simd_quatf(angle: yaw * .pi / 180, axis: V3(0, 1, 0))
        let authoredPanel = V3(0, Self.authoredHeight, 0.75) - authoredRotation.act(V3(0, 0.09, 0))
        let panel = V3(0, height, 0.75) - rotation.act(V3(0, 0.09, 0))
        let resize = simd_float3x3(diagonal: V3(size.x / Self.authoredSize.x, 1, size.y / Self.authoredSize.y))
        let headTransform = simd_float3x3(rotation) * resize * simd_float3x3(authoredRotation).transpose
        let headNormal = headTransform.inverse.transpose
        let heightScale = height / Self.authoredHeight
        let vertices = source.vertices.enumerated().map { index, vertex in
            if headVertices.contains(index) {
                return OceanDriveIndexedMesh.Vertex(
                    position: base + orientation.act(panel + headTransform * (vertex.position - authoredPanel)),
                    normal: norm(orientation.act(headNormal * vertex.normal)))
            }
            return OceanDriveIndexedMesh.Vertex(
                position: base + orientation.act(vertex.position * V3(1, heightScale, 1)),
                normal: norm(orientation.act(vertex.normal * V3(1, 1 / heightScale, 1))))
        }

        // Use the transformed vertex normals for raster lighting across the articulated head.
        let triangles = source.triangles.map { triangle in
            var placed = triangle
            placed.surface = nil
            return placed
        }
        return OceanDriveIndexedMesh(vertices: vertices, triangles: triangles)
    }
}
