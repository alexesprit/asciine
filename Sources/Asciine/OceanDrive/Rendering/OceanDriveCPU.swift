import QuartzCore
import simd

final class OceanDriveCPU: CPURasterAdapter {
    let output: CPUGrid
    private let scene: OceanDriveScene
    private var posed: [OceanDriveIndexedMesh.Vertex]
    private var staticFaces: [(primitive: Int, polygons: [OceanDriveRasterInterpolation.Corner])] = []
    private var movingPalms: [Int] = []
    private var lighting: OceanDriveEnvironment
    private var windows: OceanDriveWindows.Frame
    private var staticCount = 0
    private var projectedCamera: Camera?

    private struct Triangle {
        var a, b, c: Vtx
        let material: UInt8
        let owner: UInt16
    }

    private var triangles: [Triangle] = []

    init(scene: OceanDriveScene) {
        self.scene = scene
        lighting = scene.environment
        windows = scene.windowFrame
        let mesh = scene.geometry.mesh
        posed = mesh.vertices
        output = CPUGrid(cols: scene.cols, rows: scene.rows, depth: .reciprocal, range: OceanDriveScene.rasterRange) {
            material, color in
            guard
                material == OceanDriveGeometry.Finish.neon.rawValue
                    || material == OceanDriveGeometry.Finish.window.rawValue
            else {
                return 0
            }
            return smooth(OceanDriveScene.bloomThreshold, 1, color.max())
        }
        rebuildStreetProjection()
    }

    private func rebuildStreetProjection() {
        projectedCamera = scene.cam
        staticFaces.removeAll(keepingCapacity: true)
        movingPalms.removeAll(keepingCapacity: true)
        triangles.removeAll(keepingCapacity: true)
        let mesh = scene.geometry.mesh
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

    private func project(_ source: OceanDriveIndexedMesh.Triangle) -> [OceanDriveRasterInterpolation.Corner] {
        let i = source.indices
        return OceanDriveRasterInterpolation.project(
            posed[Int(i.x)].position, posed[Int(i.y)].position, posed[Int(i.z)].position, camera: scene.cam)
    }

    private func shading(
        _ source: OceanDriveIndexedMesh.Triangle, car: StreetCar?, environment: OceanDriveEnvironment,
        useSurfaceNormal: Bool, paint: V3
    ) -> OceanDriveRasterInterpolation.FaceShading {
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
        let ca = V3(first.attributes.x, first.attributes.y, first.attributes.z)
        if flat != nil || (a.normal == b.normal && a.normal == c.normal) {
            return (first.tag, ca, ca, ca, V3(repeating: first.attributes.w))
        }
        let second = shade(b.normal).attributes
        let third = shade(c.normal).attributes
        return (
            first.tag, ca, V3(second.x, second.y, second.z), V3(third.x, third.y, third.z),
            V3(first.attributes.w, second.w, third.w)
        )
    }

    private func submit(
        _ source: OceanDriveIndexedMesh.Triangle, polygon: [OceanDriveRasterInterpolation.Corner], car: StreetCar?,
        environment: OceanDriveEnvironment, useSurfaceNormal: Bool, paint: V3 = .zero
    ) {
        guard polygon.count >= 3 else { return }
        let shade = shading(
            source, car: car, environment: environment, useSurfaceNormal: useSurfaceNormal, paint: paint)
        let finish = UInt8(truncatingIfNeeded: shade.tag)
        let material =
            finish == OceanDriveGeometry.Finish.canopyLamp.rawValue ? OceanDriveGeometry.Finish.neon.rawValue : finish
        let smooth =
            shade.light.x != shade.light.y || shade.light.x != shade.light.z
            || shade.colorA != shade.colorB || shade.colorA != shade.colorC
        func corner(_ point: OceanDriveRasterInterpolation.Corner) -> Vtx {
            point.rasterVertex(shade: shade, smooth: smooth)
        }
        let a = corner(polygon[0])
        for i in 2..<polygon.count {
            triangles.append(
                Triangle(
                    a: a, b: corner(polygon[i - 1]), c: corner(polygon[i]),
                    material: material | (smooth ? OceanDriveRasterInterpolation.preweightedAttributes : 0),
                    owner: UInt16(shade.tag >> 8)))
        }
    }

    // Keep the clipped projection when lighting or room lights change.
    private func relightStreet() {
        let frame = scene.windowFrame
        guard lighting.needsCPURelight(comparedTo: scene.environment) || windows.revision != frame.revision else {
            return
        }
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
        if projectedCamera != scene.cam { rebuildStreetProjection() }
        relightStreet()
        projectMovingFaces()
        buf.clear()
        for triangle in triangles {
            buf.tri(triangle.a, triangle.b, triangle.c, mat: triangle.material, oid: triangle.owner)
        }
        let resolve = measure ? CACurrentMediaTime() : 0
        let resolveCPU = profile != nil ? threadCPUTime() : 0
        resolveOceanDriveCPU(scene: scene, buffer: buf)
        if let profile {
            profile.softwareRaster += resolveCPU - cpuStart
            profile.resolve += threadCPUTime() - resolveCPU
        }
        return (resolve - start, measure ? CACurrentMediaTime() - resolve : 0)
    }
}
