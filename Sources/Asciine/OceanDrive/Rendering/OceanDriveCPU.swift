import QuartzCore
import simd

final class OceanDriveCPU: CPURasterAdapter {
    let output: CPUGrid
    private let scene: OceanDriveScene
    private var posed: [OceanDriveIndexedMesh.Vertex]
    private var staticFaces: [(primitive: Int, polygons: [Projection])] = []
    private var movingPalms: [Int] = []
    private var lighting: OceanDriveEnvironment
    private var windows: OceanDriveWindows.Frame
    private var staticCount = 0

    private struct Projection {
        let screen, weights: V3
    }

    private struct Triangle {
        var a, b, c: Vtx
        let material: UInt8
        let owner: UInt16
    }

    private var triangles: [Triangle] = []
    private static let ramp = Array(".:-=+*#%@".utf8)
    private static let perspectiveLight: UInt8 = 128

    init(scene: OceanDriveScene) {
        self.scene = scene
        lighting = scene.environment
        windows = scene.windowFrame
        let mesh = scene.geometry.mesh
        posed = mesh.vertices
        output = CPUGrid(cols: scene.cols, rows: scene.rows) { material, color in
            guard
                material == OceanDriveGeometry.Finish.neon.rawValue
                    || material == OceanDriveGeometry.Finish.window.rawValue
            else {
                return 0
            }
            return smooth(OceanDriveScene.bloomThreshold, 1, color.max())
        }
        for i in scene.geometry.streetTriangles {
            let source = mesh.triangles[i]
            if mesh.hasDeformation(source) {
                movingPalms.append(i)
                continue
            }
            let polygon = project(source)
            guard polygon.count >= 3 else { continue }
            submit(source, polygon: polygon, car: nil, environment: lighting, useSurfaceNormal: true)
            staticFaces.append((i, polygon))
        }
        staticCount = triangles.count
    }

    private func project(_ source: OceanDriveIndexedMesh.Triangle) -> [Projection] {
        let camera = scene.cam
        let i = source.indices
        let points = [posed[Int(i.x)].position, posed[Int(i.y)].position, posed[Int(i.z)].position]
        let weights = [V3(1, 0, 0), V3(0, 1, 0), V3(0, 0, 1)]
        let depths = points.map { simd_dot($0 - camera.pos, camera.fwd) }
        func projected(_ p: V3, _ w: V3) -> Projection {
            var screen = camera.project(p)
            screen.z = -1 / screen.z
            return Projection(screen: screen, weights: w)
        }
        if depths.allSatisfy({ $0 >= Camera.nearDistance }) {
            return (0..<3).map { projected(points[$0], weights[$0]) }
        }
        let normal = posed[Int(i.x)].normal
        if normal == posed[Int(i.y)].normal && normal == posed[Int(i.z)].normal {
            return camera.clippedToNearPlane(points).map { projected($0, weights[0]) }
        }
        // Carry the source-corner weights through the same world-space near-plane
        // intersections used by Camera.clippedToNearPlane.
        var polygon: [Projection] = []
        for current in 0..<3 {
            let previous = (current + 2) % 3
            let a = depths[previous], b = depths[current]
            if (a >= Camera.nearDistance) != (b >= Camera.nearDistance) {
                let t = (Camera.nearDistance - a) / (b - a)
                polygon.append(
                    projected(lerp(points[previous], points[current], t), lerp(weights[previous], weights[current], t)))
            }
            if b >= Camera.nearDistance { polygon.append(projected(points[current], weights[current])) }
        }
        return polygon
    }

    private func shading(
        _ source: OceanDriveIndexedMesh.Triangle, car: StreetCar?, environment: OceanDriveEnvironment,
        useSurfaceNormal: Bool, paint: V3
    ) -> (tag: UInt32, color: V3, light: V3) {
        let ids = source.indices
        let a = posed[Int(ids.x)], b = posed[Int(ids.y)], c = posed[Int(ids.z)]
        let surface = source.surface.map { scene.geometry.mesh.surfaces[$0] }
        let anchor = surface?.center ?? (a.position + b.position + c.position) / 3
        let flat = useSurfaceNormal ? surface?.normal : nil
        let roomLit = source.windowKey == 0 ? nil : windows.isLit(scene.windowIndex(for: source.windowKey))
        let facadeSpill = car == nil ? scene.geometry.facadeSpills[source.owner] : nil
        func shade(_ normal: V3) -> OceanDriveSurface {
            OceanDriveSurface(
                normal: normal, midpoint: anchor, pigment: source.material.color(paint: paint),
                tag: source.owner << 8 | UInt32(source.material.finish.rawValue), car: car,
                headlight: source.lamp?.isHeadlight == true, roomLit: roomLit,
                facadeSpill: facadeSpill, environment: environment)
        }
        let first = shade(flat ?? a.normal)
        let color = first.attributes
        let light =
            flat != nil || (a.normal == b.normal && a.normal == c.normal)
            ? V3(repeating: color.w) : V3(color.w, shade(b.normal).attributes.w, shade(c.normal).attributes.w)
        return (first.tag, V3(color.x, color.y, color.z), light)
    }

    private func submit(
        _ source: OceanDriveIndexedMesh.Triangle, polygon: [Projection], car: StreetCar?,
        environment: OceanDriveEnvironment, useSurfaceNormal: Bool, paint: V3 = .zero
    ) {
        guard polygon.count >= 3 else { return }
        let shade = shading(
            source, car: car, environment: environment, useSurfaceNormal: useSurfaceNormal, paint: paint)
        let finish = UInt8(truncatingIfNeeded: shade.tag)
        let material =
            finish == OceanDriveGeometry.Finish.canopyLamp.rawValue ? OceanDriveGeometry.Finish.neon.rawValue : finish
        let smooth = shade.light.x != shade.light.y || shade.light.x != shade.light.z
        func corner(_ point: Projection) -> Vtx {
            let light = smooth ? simd_dot(shade.light, point.weights) * -point.screen.z : shade.light.x
            return Vtx(s: point.screen, lum: light, p: shade.color)
        }
        let a = corner(polygon[0])
        for i in 2..<polygon.count {
            triangles.append(
                Triangle(
                    a: a, b: corner(polygon[i - 1]), c: corner(polygon[i]),
                    material: material | (smooth ? Self.perspectiveLight : 0), owner: UInt16(shade.tag >> 8)))
        }
    }

    // Keep the clipped projection when the sun moves or room lights toggle.
    private func relightStreet() {
        let frame = scene.windowFrame
        guard lighting != scene.environment || windows.revision != frame.revision else { return }
        lighting = scene.environment
        windows = frame
        // Reuse the draw array's capacity and the stored geometry projections.
        triangles.removeAll(keepingCapacity: true)
        for face in staticFaces {
            submit(
                scene.geometry.mesh.triangles[face.primitive], polygon: face.polygons, car: nil,
                environment: lighting, useSurfaceNormal: true)
        }
    }

    private func projectMovingFaces() {
        triangles.removeLast(triangles.count - staticCount)
        scene.posePalms { posed[$0] = $1 }
        let mesh = scene.geometry.mesh
        for i in movingPalms {
            let source = mesh.triangles[i]
            submit(source, polygon: project(source), car: nil, environment: scene.environment, useSurfaceNormal: false)
        }
        for car in scene.traffic.cars {
            let pose = car.pose(in: scene.traffic.settings.lanes[car.lane])
            let model = scene.mesh(for: car)
            let camera = scene.cam
            let relative = pose.origin - camera.pos
            // Reject a bounding sphere outside the near or horizontal clip planes.
            let depth = simd_dot(relative, camera.fwd)
            let halfSlope = Float(scene.cols) / (2 * camera.focal * camera.aspect)
            let side = simd_dot(relative, camera.right)
            let margin = model.radius * sqrt(1 + halfSlope * halfSlope)
            if depth < -model.radius || (camera.cx == Float(scene.cols) / 2 && abs(side) > depth * halfSlope + margin) {
                continue
            }
            for i in model.vertices {
                let v = mesh.vertices[i]
                posed[i] = .init(position: pose.position(v.position), normal: pose.rotation * v.normal)
            }
            for i in model.triangles {
                let source = mesh.triangles[i]
                submit(
                    source, polygon: project(source), car: car, environment: scene.environment, useSurfaceNormal: false,
                    paint: model.paint)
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
        let (lamps, headlightCount) = scene.vehicleSpotLights()
        let road = RasterRoadLighting(scene: scene, lightCount: lamps.count)
        for i in 0..<buf.count where buf.mat[i] != 0 {
            if buf.mat[i] & Self.perspectiveLight != 0 {
                buf.lum[i] /= -buf.depth[i]
                buf.mat[i] &= ~Self.perspectiveLight
            }
            buf.depth[i] = -1 / buf.depth[i]
            let light = buf.lum[i]
            buf.color[i] = buf.par[i] * light
            switch OceanDriveGeometry.Finish(rawValue: buf.mat[i]) {
            case .paving:
                buf.glyph[i] = ch(".")
                if !lamps.isEmpty {
                    let reflected = road.reflectedLight(
                        x: i % scene.cols, y: i / scene.cols, depth: buf.depth[i], albedo: buf.par[i], lamps: lamps[...]
                    )
                    buf.color[i] += reflected
                    buf.glyph[i] = Self.ramp[Int(clamp01(reflected.max() / 0.85) * 7)]
                }
            case .paint: buf.glyph[i] = ch("=")
            case .glass: buf.glyph[i] = ch(":")
            case .window: buf.glyph[i] = ch("#")
            case .neon: buf.glyph[i] = ch("@")
            default: buf.glyph[i] = Self.ramp[Int(clamp01(light) * 8)]
            }
        }
        scene.shadeWeather(buf, headlights: lamps.prefix(headlightCount))
        if let profile {
            profile.softwareRaster += resolveCPU - cpuStart
            profile.resolve += threadCPUTime() - resolveCPU
        }
        return (resolve - start, measure ? CACurrentMediaTime() - resolve : 0)
    }
}
