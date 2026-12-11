import Metal
import simd

struct SpheresTraceSurface {
    enum ID: String {
        case ground, coral, blue, gold
    }

    let id: ID
    let name: String
    let sphere: Int?
    let material: TraceMaterial

    static let authored = [
        Self(id: .ground, name: "Ground", sphere: nil, pigment: SpheresScene.groundColor, mirror: 0.48),
        Self(id: .coral, name: "Coral Sphere", sphere: 0, pigment: SphereBall.defaults[0].color, mirror: 0),
        Self(id: .blue, name: "Blue Sphere", sphere: 1, pigment: SphereBall.defaults[1].color, mirror: 0.30),
        Self(id: .gold, name: "Gold Sphere", sphere: 2, pigment: SphereBall.defaults[2].color, mirror: 0.37),
    ]

    private init(id: ID, name: String, sphere: Int?, pigment: V3, mirror: Float) {
        self.id = id
        self.name = name
        self.sphere = sphere
        material = TraceMaterial(
            pigment: pigment, reflection: .mirror(mirror), glyph: sphere == nil ? .fixed(46) : .ramp)
    }
}

extension SpheresScene: PathTracingScene {
    var pathTracing: PathTracingScene? { self }

    private static func traceTag(_ index: Int) -> UInt32 { (UInt32(index + 1) << 8) | 2 }

    func makeTraceInput(device _: MTLDevice) -> TraceScene {
        let meshes = [Self.groundMesh, UnitSphere.mesh].map { mesh in
            TraceMesh(
                vertices: mesh.vertices.map { TraceVertex(position: $0.position, normal: $0.normal) },
                indices: mesh.indices, faces: Array(repeating: TraceFace(), count: mesh.indices.count / 3))
        }
        let surfaces = SpheresTraceSurface.authored
        let edits = (self as? SpheresIndependentScene)?.materialEdits
        return TraceScene(
            meshes: meshes, materials: surfaces.map(\.material),
            materialEdits: edits.map { edits in
                TraceMaterialSource(editableSlots: Set(surfaces.indices), snapshot: edits.snapshot)
            },
            instances: {
                surfaces.enumerated().map { index, surface in
                    let radius = surface.sphere.map { SphereBall.defaults[$0].radius } ?? 1
                    return TraceInstance(
                        mesh: surface.sphere == nil ? 0 : 1, tag: Self.traceTag(index),
                        materialBase: UInt32(index),
                        translation: surface.sphere.map { self.center(at: $0) } ?? .zero,
                        linear: matrix_identity_float3x3 * radius, normal: matrix_identity_float3x3, id: UInt64(index))
                }
            },
            lighting: { TraceLighting(direction: SpheresScene.light) })
    }
}
