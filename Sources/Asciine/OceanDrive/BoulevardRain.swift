import simd

/// Projected light center and inverse extents in grid cells. Shared with boulevard_resolve.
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

struct BoulevardLamps {
    struct Lamp {
        let center, pigment: V3
        let finish: Boulevard.Finish
        let width, height: Float
        let vehicle: Bool
    }

    let street: [Lamp]
    let cars: [[Lamp]]

    init(world: Boulevard) {
        // Group a hotel's tubes and canopy separately, and each car's four lamp clusters separately.
        func lamps(_ range: Range<Int>, vehicle: Bool) -> [Lamp] {
            var groups: [Int: [Boulevard.Vertex]] = [:]
            for i in stride(from: range.lowerBound, to: range.upperBound, by: 4) {
                let vertex = world.vertices[i]
                let finish = Boulevard.Finish(rawValue: UInt8(truncatingIfNeeded: vertex.tag))
                guard finish == .neon || finish == .tailLamp || finish == .canopyLamp else { continue }
                let side = vehicle && vertex.position.z < 0 ? 1 : 0
                groups[Int(vertex.tag) * 2 + side, default: []].append(contentsOf: world.vertices[i..<i + 4])
            }
            return groups.keys.sorted().compactMap { key in
                guard let face = groups[key], let first = face.first,
                    let finish = Boulevard.Finish(rawValue: UInt8(truncatingIfNeeded: first.tag))
                else { return nil }
                let lo = face.reduce(first.position) { simd_min($0, $1.position) }
                let hi = face.reduce(first.position) { simd_max($0, $1.position) }
                return Lamp(
                    center: (lo + hi) / 2, pigment: first.pigment, finish: finish,
                    width: vehicle ? (hi.z - lo.z) / 2 : 0.25 + (hi.x - lo.x) * 0.42,
                    height: vehicle ? (lo.y + hi.y) / 2 : 0.8 + (hi.y - lo.y) * 0.6, vehicle: vehicle)
            }
        }
        street = lamps(0..<(world.carMeshes.first?.vertices.lowerBound ?? world.vertices.count), vehicle: false)
        cars = world.carMeshes.map { lamps($0.vertices, vehicle: true) }
    }

    func project(_ scene: BoulevardScene) -> [WetFootprint] {
        var marks: [WetFootprint] = []
        func stamp(_ lamp: Lamp, at source: V3, intensity: Float) {
            var mirror = source
            mirror.y = 2 * Boulevard.roadHeight(at: source.x) - source.y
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
                    color: SIMD4(lamp.pigment * intensity, lamp.vehicle ? 1 : 0)))
        }
        for lamp in street {
            stamp(
                lamp, at: lamp.center,
                intensity: lamp.finish == .neon ? scene.environment.neon : scene.environment.streetLamps)
        }
        for car in scene.traffic.cars {
            let pose = car.pose(in: scene.traffic.settings.lanes[car.lane])
            for lamp in cars[car.appearance] {
                let source = V3(
                    pose.x + pose.w * lamp.center.x, pose.y + lamp.center.y, pose.z + pose.w * lamp.center.z)
                let tail = lamp.finish == .tailLamp
                let towardEye = SIMD2(scene.cam.pos.x - source.x, scene.cam.pos.z - source.z)
                let facing = towardEye.x * pose.w * (tail ? -1 : 1) / max(0.001, simd_length(towardEye))
                guard facing > 0 else { continue }
                stamp(
                    lamp, at: source,
                    intensity: scene.environment.vehicleLamps * (tail ? car.tailIntensity : 1) * smooth(0, 0.5, facing))
            }
        }
        return marks
    }
}

extension BoulevardScene {
    func shadeWeather(_ buf: CellBuffer) {
        if weather.wetness > 0 { shadeRoad(buf) }
        if weather.hasDrops {
            let tile = RainGeneration.tile(rows: rows, aspect: cam.aspect)
            for birth in weather.births where birth.intensity > 0 {
                RainGeneration(birth, weather: weather, right: SIMD2(cam.right.x, cam.right.z)).draw(
                    in: buf, tile: tile, seed: weather.seed)
            }
        }
    }

    private func shadeRoad(_ buf: CellBuffer) {
        let lights = lamps.project(self)
        for i in 0..<buf.count {
            let x = i % cols, y = i / cols
            if buf.mat[i] == Boulevard.Finish.paving.rawValue {
                var reflected = V3.zero
                // A fixed, aperiodic row pattern keeps the wet asphalt still as the lights pass.
                let ripple = Float((UInt32(y) &* 0x85EB_CA6B ^ UInt32(y * y) &* 0x27D4_EB2D) >> 24) / 255
                for light in lights {
                    let strength = light.strength(x: Float(x) + 0.5, y: Float(y) + 0.5, ripple: ripple)
                    reflected += V3(light.color.x, light.color.y, light.color.z) * strength
                }
                let grain = Float((x * 13 ^ y * 83 ^ x * y) & 7) / 7
                buf.color[i] =
                    buf.color[i] * (1 - 0.34 * weather.wetness) + reflected * (weather.wetness * (0.22 + grain * 0.67))
                if reflected.max() * weather.wetness > 0.13 { buf.glyph[i] = grain > 0.55 ? ch("=") : ch("-") }
            }
        }
    }
}

extension RainGeneration {
    func draw(in buf: CellBuffer, tile: SIMD2<Int>, seed: UInt32) {
        let shift = offset(tile: tile)
        let glyph = sample.z < -0.012 ? ch("/") : (sample.z > 0.012 ? ch("\\") : ch("|"))
        for ty in 0...((buf.rows - 1 + shift.y) / tile.y) {
            for tx in 0...((buf.cols - 1 + shift.x) / tile.x) {
                guard let drop = drop(tileX: tx, tileY: ty, tile: tile, seed: seed) else { continue }
                let x = tx * tile.x - shift.x + drop.x
                guard (0..<buf.cols).contains(x) else { continue }
                for k in 0..<drop.length {
                    let y = ty * tile.y - shift.y + drop.head - k
                    guard (0..<buf.rows).contains(y) else { continue }
                    let i = y * buf.cols + x
                    guard buf.mat[i] == 0 || buf.mat[i] == Boulevard.Finish.paving.rawValue else { continue }
                    buf.color[i] += V3(0.22, 0.27, 0.34) * (drop.light / Float(1 + k))
                    buf.glyph[i] = glyph
                }
            }
        }
    }
}
