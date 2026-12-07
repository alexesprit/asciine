import simd

/// Ocean Drive source geometry. Indices address mesh-local vertices. Material
/// and object ownership belong to triangles, so vertices can be shared across
/// both. Rigid transforms belong to the instances that reference a mesh.
struct OceanDriveIndexedMesh {
    struct Vertex: Decodable, Equatable {
        let position, normal: V3
        var deformationPart: Int?
    }

    struct Triangle: Equatable {
        let indices: SIMD3<UInt32>
        let material: Material
        var owner: UInt32 = 0
        var surface: Int?
        var lamp: LampGroup?
        var windowKey: UInt32 = 0
    }

    struct Material: Decodable, Equatable {
        let finish: OceanDriveGeometry.Finish
        let pigment: V3?
        var role: String?
        var windowTower: Int?

        var windowNumber: Int? { roleNumber(prefix: "window-") }
        var towerNumber: Int? { roleNumber(prefix: "tower-") }

        private func roleNumber(prefix: String) -> Int? {
            guard let role, role.hasPrefix(prefix), let number = Int(role.dropFirst(prefix.count)), number >= 0
            else { return nil }
            return number
        }

        var paintFactor: Float { pigment == nil ? (role == "doorHandle" ? 0.48 : 1) : 0 }

        func color(paint: V3 = .zero) -> V3 { pigment ?? paint * paintFactor }
    }

    enum LampGroup: Int, Decodable {
        case streetNeon, frontPositiveZ, frontNegativeZ, rearPositiveZ, rearNegativeZ, canopy

        var isHeadlight: Bool { self == .frontPositiveZ || self == .frontNegativeZ }

        var finish: OceanDriveGeometry.Finish {
            switch self {
            case .streetNeon, .frontPositiveZ, .frontNegativeZ: return .neon
            case .rearPositiveZ, .rearNegativeZ: return .tailLamp
            case .canopy: return .canopyLamp
            }
        }
    }

    /// Optional raster lighting sample shared by any number of triangles.
    /// Shading normals and geometric orientation come from the mesh itself.
    struct Surface: Decodable, Equatable {
        let center, normal: V3
    }

    var vertices: [Vertex] = []
    var triangles: [Triangle] = []
    var surfaces: [Surface] = []

    func hasDeformation(_ triangle: Triangle) -> Bool {
        let ids = triangle.indices
        return vertices[Int(ids.x)].deformationPart != nil || vertices[Int(ids.y)].deformationPart != nil
            || vertices[Int(ids.z)].deformationPart != nil
    }

    mutating func append(_ source: Self, owner: UInt32) {
        let vertex = UInt32(vertices.count), surface = surfaces.count
        vertices.append(contentsOf: source.vertices)
        surfaces.append(contentsOf: source.surfaces)
        triangles.append(
            contentsOf: source.triangles.map {
                .init(
                    indices: $0.indices &+ SIMD3(repeating: vertex), material: $0.material, owner: owner,
                    surface: $0.surface.map { $0 + surface }, lamp: $0.lamp, windowKey: $0.windowKey)
            })
    }

    mutating func appendQuad(
        _ a: V3, _ b: V3, _ c: V3, _ d: V3, material: Material, owner: UInt32 = 0,
        deformationPart: Int? = nil, lamp: LampGroup? = nil, windowKey: UInt32 = 0
    ) {
        let base = UInt32(vertices.count)
        let normal = norm(simd_cross(b - a, c - a))
        let surface = surfaces.count
        surfaces.append(Surface(center: (V3.zero + a + b + c + d) / 4, normal: normal))
        vertices.append(
            contentsOf: [a, b, c, d].map { Vertex(position: $0, normal: normal, deformationPart: deformationPart) })
        triangles.append(
            Triangle(
                indices: SIMD3(base, base + 1, base + 2), material: material, owner: owner, surface: surface,
                lamp: lamp, windowKey: windowKey
            ))
        triangles.append(
            Triangle(
                indices: SIMD3(base, base + 2, base + 3), material: material, owner: owner, surface: surface,
                lamp: lamp, windowKey: windowKey
            ))
    }
}
