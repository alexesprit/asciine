import simd

/// Projected light center and inverse extents in grid cells. Shared with oceanDrive_resolve.
struct WetFootprint {
    let ellipse: SIMD4<Float>  // center, inverse radii
    let color: SIMD4<Float>  // RGB radiance, w = 1 for a vehicle lens

    func strength(x: Float, y: Float, ripple: Float) -> Float {
        let dx = (x - ellipse.x) * ellipse.z
        let dy = (y - ellipse.y) * ellipse.w
        if color.w == 0 { return max(0, 1 - dx * dx - dy * dy) }
        // Each row catches a different sliver of the lens. Leave gaps between the glints.
        guard dy > -0.22, dy < 1, dy < 0.15 || ripple > 0.18 else { return 0 }
        let cross = abs(dx + (ripple - 0.5) * 0.65)
        let band = clamp01((0.6 + ripple * 0.75 - cross) * 2)
        let along = min(1 + dy / 0.22, 1 - dy)
        return band * along * (0.85 + 0.5 * ripple)
    }
}

struct LampReflections {
    struct Lamp {
        let center, pigment: V3
        let finish: OceanDriveGeometry.Finish
        let width, height: Float
        let vehicle: Bool
    }

    let street: [Lamp]
    let cars: [[Lamp]]

    init(geometry: OceanDriveGeometry) {
        let mesh = geometry.mesh
        struct Bounds {
            var lo, hi, pigment: V3
            let finish: OceanDriveGeometry.Finish
        }

        func lamps(_ range: Range<Int>, vehicle: Bool) -> [Lamp] {
            var groups: [Int: Bounds] = [:]
            for triangle in mesh.triangles[range] {
                guard let group = triangle.lamp, let pigment = triangle.material.pigment else { continue }
                let key = Int(triangle.owner) * 8 + group.rawValue
                let indices = triangle.indices
                let first = mesh.vertices[Int(indices.x)].position
                var bounds = groups[key] ?? Bounds(lo: first, hi: first, pigment: pigment, finish: group.finish)
                for corner in 0..<3 {
                    let point = mesh.vertices[Int(indices[corner])].position
                    bounds.lo = simd_min(bounds.lo, point)
                    bounds.hi = simd_max(bounds.hi, point)
                }
                // Each channel uses the brightest value contributed by the group.
                bounds.pigment = simd_max(bounds.pigment, pigment)
                groups[key] = bounds
            }
            return groups.keys.sorted().map { key in
                let bounds = groups[key]!
                let lo = bounds.lo, hi = bounds.hi
                return Lamp(
                    center: (lo + hi) / 2, pigment: bounds.pigment, finish: bounds.finish,
                    width: vehicle ? (hi.z - lo.z) / 2 : 0.25 + (hi.x - lo.x) * 0.42,
                    height: vehicle ? (lo.y + hi.y) / 2 : 0.8 + (hi.y - lo.y) * 0.6, vehicle: vehicle)
            }
        }

        street = lamps(geometry.streetTrianglesBeforeLamps, vehicle: false)
        cars = geometry.carMeshes.map { lamps($0.triangles, vehicle: true) }
    }

    func project(_ scene: OceanDriveScene) -> [WetFootprint] {
        var marks: [WetFootprint] = []
        func stamp(_ lamp: Lamp, at source: V3, pigment: V3, intensity: Float) {
            var mirror = source
            mirror.y = 2 * OceanDriveGeometry.roadHeight(at: source.x) - source.y
            guard simd_dot(mirror - scene.cam.pos, scene.cam.fwd) > 0.1 else { return }
            let p = scene.cam.project(mirror)
            let scale = scene.cam.focal / p.z
            var rx = max(1, lamp.width * scale * scene.cam.aspect)
            let ry = lamp.vehicle ? max(3, 1.5 * lamp.height * scale) : max(1, lamp.height * scale)
            if lamp.vehicle {
                let side = V3(0, 0, lamp.width)
                let apparentWidth = abs(scene.cam.project(mirror + side).x - scene.cam.project(mirror - side).x) / 2
                rx = max(1.5, apparentWidth + scale * scene.cam.aspect * 0.17)
            }
            let extent = lamp.vehicle ? 1.7 * rx : rx
            guard p.x + extent >= 0, p.x - extent < Float(scene.cols), p.y + ry >= 0, p.y - ry < Float(scene.rows)
            else { return }
            marks.append(
                WetFootprint(
                    ellipse: SIMD4(p.x, p.y, 1 / rx, 1 / ry),
                    color: SIMD4(pigment * intensity, lamp.vehicle ? 1 : 0)))
        }
        for lamp in street {
            stamp(
                lamp, at: lamp.center, pigment: lamp.pigment,
                intensity: lamp.finish == .neon ? scene.environment.neon : scene.environment.streetLamps)
        }
        for car in scene.traffic.cars {
            let pose = car.pose(in: scene.traffic.settings.lanes[car.lane])
            for lamp in cars[car.appearance] {
                let source = pose.position(lamp.center)
                let tail = lamp.finish == .tailLamp
                let towardEye = SIMD2(scene.cam.pos.x - source.x, scene.cam.pos.z - source.z)
                let facing =
                    towardEye.x * pose.rotation.columns.2.z * (tail ? -1 : 1) / max(0.001, simd_length(towardEye))
                guard facing > 0 else { continue }
                stamp(
                    lamp, at: source, pigment: tail ? lamp.pigment : car.headlightTint?.pigment ?? lamp.pigment,
                    intensity: scene.environment.vehicleLamps * (tail ? car.tailIntensity : car.lampGain)
                        * smooth(0, 0.5, facing))
            }
        }
        return marks
    }
}
