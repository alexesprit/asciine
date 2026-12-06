import QuartzCore
import simd

final class OceanDriveCPU: CPURasterAdapter {
    let output: CPUGrid
    private let scene: OceanDriveScene
    private var surfaces: [OceanDriveSurface]
    private var staticFaces: [(index: Int, triangles: Range<Int>)] = []
    private var lighting = OceanDriveEnvironment.midnight
    private var staticCount = 0
    private struct Triangle {
        var a, b, c: Vtx
        let material: UInt8
        let owner: UInt16
    }

    private var triangles: [Triangle] = []
    private static let ramp = Array(".:-=+*#%@".utf8)

    init(scene: OceanDriveScene) {
        self.scene = scene
        surfaces = OceanDriveSurface.prepare(scene.geometry)
        output = CPUGrid(cols: scene.cols, rows: scene.rows) { material, color in
            guard
                material == OceanDriveGeometry.Finish.neon.rawValue
                    || material == OceanDriveGeometry.Finish.window.rawValue
            else {
                return 0
            }
            return smooth(OceanDriveScene.bloomThreshold, 1, color.max())
        }
        let moving = Set(scene.geometry.palms.flatMap(\.movingVertices))
        let indices = scene.geometry.indices
        for i in stride(from: 0, to: indices.count, by: 6) {
            if surfaces[Int(indices[i])].tag >> 8 >= OceanDriveGeometry.firstCarOwner
                || moving.contains(Int(indices[i]))
            {
                continue
            }
            let index = Int(indices[i])
            let start = triangles.count
            for offset in [i, i + 3] {
                let face = indices[offset..<offset + 3].map { surfaces[Int($0)].position }
                prepare(scene.cam.clippedToNearPlane(face), surface: surfaces[index], camera: scene.cam)
            }
            if triangles.count > start { staticFaces.append((index, start..<triangles.count)) }
        }
        staticCount = triangles.count
    }

    private func prepare(_ points: [V3], surface: OceanDriveSurface, camera: Camera) {
        guard points.count >= 3 else { return }
        let finish = UInt8(truncatingIfNeeded: surface.tag)
        let material =
            finish == OceanDriveGeometry.Finish.canopyLamp.rawValue ? OceanDriveGeometry.Finish.neon.rawValue : finish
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
                    material: material,
                    owner: UInt16(surface.tag >> 8)))
        }
    }

    // Keep clipped screen coordinates and update only flat material attributes.
    private func relightStreet() {
        guard lighting != scene.environment else { return }
        lighting = scene.environment
        for (index, range) in staticFaces {
            let v = scene.geometry.vertices[index]
            let face = scene.geometry.vertices[index..<index + 4]
            let center = face.reduce(V3.zero) { $0 + $1.position } / 4
            let a = OceanDriveSurface(
                v, position: v.position, normal: v.normal, midpoint: center, environment: lighting
            )
            .attributes
            let color = V3(a.x, a.y, a.z)
            for i in range {
                triangles[i].a.lum = a.w
                triangles[i].b.lum = a.w
                triangles[i].c.lum = a.w
                triangles[i].a.p = color
                triangles[i].b.p = color
                triangles[i].c.p = color
            }
        }
    }

    private func projectMovingFaces() {
        triangles.removeLast(triangles.count - staticCount)
        scene.posePalms { surfaces[$0] = $1 }
        for palm in scene.geometry.palms { project(palm.movingVertices) }
        for car in scene.traffic.cars {
            let pose = car.pose(in: scene.traffic.settings.lanes[car.lane])
            let mesh = scene.mesh(for: car)
            let center = pose.origin
            let camera = scene.cam
            let relative = center - camera.pos
            // Reject a bounding sphere outside the near or horizontal clip planes.
            let depth = simd_dot(relative, camera.fwd)
            let halfSlope = Float(scene.cols) / (2 * camera.focal * camera.aspect)
            let side = simd_dot(relative, camera.right)
            let margin = mesh.radius * sqrt(1 + halfSlope * halfSlope)
            if depth < -mesh.radius || (camera.cx == Float(scene.cols) / 2 && abs(side) > depth * halfSlope + margin) {
                continue
            }
            for i in mesh.vertices {
                let vertex = scene.geometry.vertices[i]
                let p = pose.position(vertex.position)
                surfaces[i] = OceanDriveSurface(
                    vertex, position: p, normal: pose.rotation * vertex.normal, midpoint: p, car: car,
                    environment: scene.environment)
            }
            project(mesh.vertices)
        }
    }

    private func project(_ range: Range<Int>) {
        let camera = scene.cam
        for i in stride(from: range.lowerBound, to: range.upperBound, by: 4) {
            let face = surfaces[i..<i + 4]
            let surface = surfaces[i]
            let rgb = surface.attributes
            func projected(_ index: Int) -> Vtx {
                var p = camera.project(surfaces[index].position)
                p.z = -1 / p.z
                return Vtx(s: p, lum: rgb.w, p: V3(rgb.x, rgb.y, rgb.z))
            }
            if face.contains(where: { simd_dot($0.position - camera.pos, camera.fwd) < Camera.nearDistance }) {
                for corner in 1...2 {
                    let points = [
                        surface.position, surfaces[i + corner].position, surfaces[i + corner + 1].position,
                    ]
                    prepare(camera.clippedToNearPlane(points), surface: surface, camera: camera)
                }
            } else {
                let a = projected(i), b = projected(i + 1), c = projected(i + 2), d = projected(i + 3)
                let material = UInt8(truncatingIfNeeded: surface.tag), owner = UInt16(surface.tag >> 8)
                triangles.append(Triangle(a: a, b: b, c: c, material: material, owner: owner))
                triangles.append(Triangle(a: a, b: c, c: d, material: material, owner: owner))
            }
        }
    }

    func render(measure: Bool, profile: CPUFrameProfile?) -> (geometry: Double, resolve: Double) {
        let start = measure ? CACurrentMediaTime() : 0
        let cpuStart = profile != nil ? threadCPUTime() : 0
        let buf = output.buf
        relightStreet()
        projectMovingFaces()
        buf.clear()
        for triangle in triangles {
            buf.tri(triangle.a, triangle.b, triangle.c, mat: triangle.material, oid: triangle.owner)
        }
        let resolve = measure ? CACurrentMediaTime() : 0
        let resolveCPU = profile != nil ? threadCPUTime() : 0
        for i in 0..<buf.count where buf.mat[i] != 0 {
            buf.depth[i] = -1 / buf.depth[i]
            let light = buf.lum[i]
            switch OceanDriveGeometry.Finish(rawValue: buf.mat[i]) {
            case .paving: buf.glyph[i] = ch(".")
            case .paint: buf.glyph[i] = ch("=")
            case .glass: buf.glyph[i] = ch(":")
            case .window: buf.glyph[i] = ch("#")
            case .neon: buf.glyph[i] = ch("@")
            default: buf.glyph[i] = Self.ramp[Int(clamp01(light) * 8)]
            }
            buf.color[i] = buf.par[i] * light
        }
        if scene.weather.wetness > 0 || scene.weather.hasDrops { scene.shadeWeather(buf) }
        if let profile {
            profile.softwareRaster += resolveCPU - cpuStart
            profile.resolve += threadCPUTime() - resolveCPU
        }
        return (resolve - start, measure ? CACurrentMediaTime() - resolve : 0)
    }
}
