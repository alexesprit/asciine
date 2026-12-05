import QuartzCore
import simd

final class BoulevardCPU: SceneCPU {
    let output: CPUGrid
    private let scene: BoulevardScene
    private var surfaces: [BoulevardSurface]
    private var staticCount = 0
    private struct Triangle {
        let a, b, c: Vtx
        let material: UInt8
        let owner: UInt16
    }

    private var triangles: [Triangle] = []
    private static let ramp = Array(".:-=+*#%@".utf8)
    static let near: Float = 0.05

    init(scene: BoulevardScene) {
        self.scene = scene
        surfaces = BoulevardSurface.prepare(scene.world)
        output = CPUGrid(cols: scene.cols, rows: scene.rows) { material, color in
            guard material == Boulevard.Finish.neon.rawValue || material == Boulevard.Finish.window.rawValue else {
                return 0
            }
            return smooth(BoulevardScene.bloomThreshold, 1, color.max())
        }
        let moving = Set(scene.world.palms.flatMap(\.movingVertices))
        let indices = scene.world.indices
        for i in stride(from: 0, to: indices.count, by: 3) {
            if moving.contains(Int(indices[i])) { continue }
            let face = indices[i..<i + 3].map { surfaces[Int($0)].position }
            prepare(Self.clipped(face, camera: scene.cam), surface: surfaces[Int(indices[i])], camera: scene.cam)
        }
        staticCount = triangles.count
    }

    // Clip in world space before Camera.project clamps forward distance.
    static func clipped(_ points: [V3], camera: Camera) -> [V3] {
        var result: [V3] = []
        var previous = points[points.count - 1]
        var previousDepth = simd_dot(previous - camera.pos, camera.fwd)
        for point in points {
            let depth = simd_dot(point - camera.pos, camera.fwd)
            if (depth >= near) != (previousDepth >= near) {
                result.append(lerp(previous, point, (near - previousDepth) / (depth - previousDepth)))
            }
            if depth >= near { result.append(point) }
            previous = point
            previousDepth = depth
        }
        return result
    }

    private func prepare(_ points: [V3], surface: BoulevardSurface, camera: Camera) {
        guard points.count >= 3 else { return }
        let rgb = surface.attributes
        let vertices = points.map { point in
            var p = camera.project(point)
            // Reciprocal eye depth interpolates linearly in screen space.
            p.z = -1 / p.z
            return Vtx(s: p, lum: rgb.w, p: V3(rgb.x, rgb.y, rgb.z))
        }
        for i in 2..<vertices.count {
            triangles.append(
                Triangle(
                    a: vertices[0], b: vertices[i - 1], c: vertices[i],
                    material: UInt8(truncatingIfNeeded: surface.tag),
                    owner: UInt16(surface.tag >> 8)))
        }
    }

    private func projectPalms() {
        triangles.removeLast(triangles.count - staticCount)
        scene.posePalms { surfaces[$0] = $1 }
        let camera = scene.cam
        for palm in scene.world.palms {
            for i in stride(from: palm.movingVertices.lowerBound, to: palm.movingVertices.upperBound, by: 4) {
                let face = surfaces[i..<i + 4]
                let surface = surfaces[i]
                let rgb = surface.attributes
                func projected(_ index: Int) -> Vtx {
                    var p = camera.project(surfaces[index].position)
                    p.z = -1 / p.z
                    return Vtx(s: p, lum: rgb.w, p: V3(rgb.x, rgb.y, rgb.z))
                }
                if face.contains(where: { simd_dot($0.position - camera.pos, camera.fwd) < Self.near }) {
                    for corner in 1...2 {
                        let points = [
                            surface.position, surfaces[i + corner].position, surfaces[i + corner + 1].position,
                        ]
                        prepare(Self.clipped(points, camera: camera), surface: surface, camera: camera)
                    }
                } else {
                    let a = projected(i), b = projected(i + 1), c = projected(i + 2), d = projected(i + 3)
                    let material = UInt8(truncatingIfNeeded: surface.tag), owner = UInt16(surface.tag >> 8)
                    triangles.append(Triangle(a: a, b: b, c: c, material: material, owner: owner))
                    triangles.append(Triangle(a: a, b: c, c: d, material: material, owner: owner))
                }
            }
        }
    }

    func render(measure: Bool, profile: CPUFrameProfile?) -> (geometry: Double, resolve: Double) {
        let start = measure ? CACurrentMediaTime() : 0
        let cpuStart = profile != nil ? threadCPUTime() : 0
        let buf = output.buf
        projectPalms()
        buf.clear()
        for triangle in triangles {
            buf.tri(triangle.a, triangle.b, triangle.c, mat: triangle.material, oid: triangle.owner)
        }
        let resolve = measure ? CACurrentMediaTime() : 0
        let resolveCPU = profile != nil ? threadCPUTime() : 0
        for i in 0..<buf.count where buf.mat[i] != 0 {
            buf.depth[i] = -1 / buf.depth[i]
            let light = buf.lum[i]
            switch Boulevard.Finish(rawValue: buf.mat[i]) {
            case .paving: buf.glyph[i] = ch(".")
            case .paint: buf.glyph[i] = ch("=")
            case .glass: buf.glyph[i] = ch(":")
            case .window: buf.glyph[i] = ch("#")
            case .neon: buf.glyph[i] = ch("@")
            default: buf.glyph[i] = Self.ramp[Int(clamp01(light) * 8)]
            }
            buf.color[i] = buf.par[i] * light
        }
        if let profile {
            profile.softwareRaster += resolveCPU - cpuStart
            profile.resolve += threadCPUTime() - resolveCPU
        }
        return (resolve - start, measure ? CACurrentMediaTime() - resolve : 0)
    }
}
