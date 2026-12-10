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
    private var projectedCamera: Camera?

    private struct Projection {
        let position, sourceWeights: V3
    }

    private struct Triangle {
        var a, b, c: Vtx
        let material: UInt8
        let owner: UInt16
    }

    private var triangles: [Triangle] = []
    private static let ramp = Array(".:-=+*#%@".utf8)
    private static let preweightedAttributes: UInt8 = 128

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

    private func project(_ source: OceanDriveIndexedMesh.Triangle) -> [Projection] {
        let camera = scene.cam
        let i = source.indices
        // Clip in view space and carry weights relative to the original triangle's vertices.
        let points = [
            Projection(position: camera.viewPosition(posed[Int(i.x)].position), sourceWeights: V3(1, 0, 0)),
            Projection(position: camera.viewPosition(posed[Int(i.y)].position), sourceWeights: V3(0, 1, 0)),
            Projection(position: camera.viewPosition(posed[Int(i.z)].position), sourceWeights: V3(0, 0, 1)),
        ]
        let near = OceanDriveScene.rasterRange.near
        let polygon: [Projection]
        if points.allSatisfy({ $0.position.z >= near }) {
            polygon = points
        } else {
            polygon = RasterPlane(z: near).clip(points, depth: { $0.position.z }) { a, b, t in
                var view = lerp(a.position, b.position, t)
                view.z = near
                return Projection(position: view, sourceWeights: lerp(a.sourceWeights, b.sourceWeights, t))
            }
        }
        // From here, x/y are grid coordinates and z is negative reciprocal forward depth.
        return polygon.map {
            var screen = camera.projectView($0.position, near: near)
            screen.z = RasterDepth.reciprocal.encode(screen.z)
            return Projection(position: screen, sourceWeights: $0.sourceWeights)
        }
    }

    private func shading(
        _ source: OceanDriveIndexedMesh.Triangle, car: StreetCar?, environment: OceanDriveEnvironment,
        useSurfaceNormal: Bool, paint: V3
    ) -> (tag: UInt32, colorA: V3, colorB: V3, colorC: V3, light: V3) {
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
        _ source: OceanDriveIndexedMesh.Triangle, polygon: [Projection], car: StreetCar?,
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
        func corner(_ point: Projection) -> Vtx {
            if smooth {
                // CellBuffer interpolates attribute/z and -1/z affinely across the grid.
                let w = point.sourceWeights
                let inverseForwardDepth = -point.position.z
                let light = simd_dot(shade.light, w) * inverseForwardDepth
                let color = (shade.colorA * w.x + shade.colorB * w.y + shade.colorC * w.z) * inverseForwardDepth
                return Vtx(s: point.position, lum: light, p: color)
            }
            return Vtx(s: point.position, lum: shade.light.x, p: shade.colorA)
        }
        let a = corner(polygon[0])
        for i in 2..<polygon.count {
            triangles.append(
                Triangle(
                    a: a, b: corner(polygon[i - 1]), c: corner(polygon[i]),
                    material: material | (smooth ? Self.preweightedAttributes : 0), owner: UInt16(shade.tag >> 8)))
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
        let (lamps, headlightCount) = scene.vehicleSpotLights()
        let road = RasterRoadLighting(scene: scene, lightCount: lamps.count)
        let env = scene.environment
        let sky = env.skyField(cloudShadowStrength: env.cloudShadowStrength)
        let atmo = OceanDriveRasterAtmosphere(env)
        let applyCloudShadow = sky.cloudShadowStrength > 0.001
        let sunDir = V3(atmo.sunDirAndWeight.x, atmo.sunDirAndWeight.y, atmo.sunDirAndWeight.z)
        let moonDir = V3(atmo.moonDirAndWeight.x, atmo.moonDirAndWeight.y, atmo.moonDirAndWeight.z)
        let sunWeight = atmo.sunDirAndWeight.w
        let moonWeight = atmo.moonDirAndWeight.w
        let skyOrigin = road.origin
        for i in 0..<buf.count {
            if buf.mat[i] == 0 {
                let x = i % scene.cols, y = i / scene.cols
                if let cell = ASCIISky.resolve(sky: sky, origin: skyOrigin, direction: road.rayDirection(x: x, y: y)) {
                    buf.glyph[i] = cell.glyph
                    buf.color[i] = cell.color
                }
                continue
            }
            if buf.mat[i] & Self.preweightedAttributes != 0 {
                // Recover the perspective-correct attribute by dividing by interpolated 1/z.
                // StreetVaryings in OceanDrive.metal performs this interpolation on Metal.
                let inverseForwardDepth = -buf.depth[i]
                buf.lum[i] /= inverseForwardDepth
                buf.par[i] /= inverseForwardDepth
                buf.mat[i] &= ~Self.preweightedAttributes
            }
            let depth = buf.linearDepth(at: i)
            let finish = OceanDriveGeometry.Finish(rawValue: buf.mat[i])
            let emissive = finish == .window || finish == .neon
            var light = buf.lum[i]
            if applyCloudShadow && !emissive {
                let (point, _) = road.worldPointAndDistance(x: i % scene.cols, y: i / scene.cols, depth: depth)
                let sunT = sunWeight > 0.001 ? sky.cloudTransmittance(point: point, lightDirection: sunDir) : 1
                let moonT = moonWeight > 0.001 ? sky.cloudTransmittance(point: point, lightDirection: moonDir) : 1
                let shadow = 1 - (1 - sunT) * sunWeight - (1 - moonT) * moonWeight
                light *= shadow
            }
            buf.color[i] = buf.par[i] * light
            switch finish {
            case .paving:
                buf.glyph[i] = ch(".")
                if !lamps.isEmpty {
                    let reflected = road.reflectedLight(
                        x: i % scene.cols, y: i / scene.cols, depth: depth, albedo: buf.par[i], lamps: lamps[...]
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
        scene.shadeRoadSurface(buf, headlights: lamps.prefix(headlightCount))
        let hazeDensity = atmo.hazeColorAndDensity.w
        let hazeMax = atmo.hazeMaxAndEmissionKeep.x
        if hazeDensity > 0 && hazeMax > 0 {
            let hazeColor = V3(atmo.hazeColorAndDensity.x, atmo.hazeColorAndDensity.y, atmo.hazeColorAndDensity.z)
            let emissionKeep = atmo.hazeMaxAndEmissionKeep.y
            for i in 0..<buf.count where buf.mat[i] != 0 {
                let (_, dist) = road.worldPointAndDistance(
                    x: i % scene.cols, y: i / scene.cols, depth: buf.linearDepth(at: i))
                let haze = hazeMax * (1 - exp(-hazeDensity * dist))
                let finish = OceanDriveGeometry.Finish(rawValue: buf.mat[i])
                let emissive = finish == .window || finish == .neon
                let transmit = lerp(1 - haze, 1, emissive ? emissionKeep : 0)
                buf.color[i] = buf.color[i] * transmit + hazeColor * haze
            }
        }
        scene.drawRainDrops(buf)
        if let profile {
            profile.softwareRaster += resolveCPU - cpuStart
            profile.resolve += threadCPUTime() - resolveCPU
        }
        return (resolve - start, measure ? CACurrentMediaTime() - resolve : 0)
    }
}
