import simd

extension StreetCar.HeadlightTint {
    var pigment: V3 {
        // Keep the two swatches at approximately the same luminance.
        switch self {
        case .warm: return V3(1, 0.87, 0.56)
        case .cool: return V3(0.62, 0.9385, 1)
        }
    }
}

extension OceanDriveScene {
    func vehicleSpotLights() -> (lights: [TraceSpotLight], headlightCount: Int) {
        var headlights: [TraceSpotLight] = []
        var tailLights: [TraceSpotLight] = []
        let spotGain = environment.vehicleSpotGain
        for car in traffic.cars {
            let pose = car.pose(in: traffic.settings.lanes[car.lane])
            for lamp in lamps.cars[car.appearance] {
                let rear = lamp.finish == .tailLamp
                let forward: Float = rear ? -1 : 1
                let direction = pose.rotation * norm(V3(forward, rear ? -0.50 : -0.32, 0))
                // Start outside the lens so it cannot shadow its own projected light.
                let origin = pose.position(lamp.center + V3(0.12 * forward, 0, 0))
                let pigment = rear ? lamp.pigment : car.headlightTint?.pigment ?? lamp.pigment
                let intensity = pigment * (rear ? 10 * car.tailIntensity : 85 * car.lampGain) * spotGain
                let light = TraceSpotLight(
                    positionAndRange: SIMD4(origin, rear ? 4 : 16),
                    directionAndOuterCos: SIMD4(direction, rear ? 0.65 : 0.95),
                    intensityAndInnerCos: SIMD4(intensity, rear ? 0.9 : 0.98))
                if rear {
                    tailLights.append(light)
                } else {
                    headlights.append(light)
                }
            }
        }
        return (headlights + tailLights, headlights.count)
    }
}

// Camera rays through cell centers and the road profile used by both raster resolve passes.
struct RasterRoadLighting {
    let eyeAndExposure: SIMD4<Float>
    let firstRay, stepX, stepY: V3
    let lightCount: UInt32
    let crest: Float = OceanDriveGeometry.crest
    let grade: Float = OceanDriveGeometry.downhillGrade
    let headlightCount: UInt32

    init(scene: OceanDriveScene, lightCount: Int, headlightCount: Int = 0) {
        let camera = scene.cam
        stepX = camera.right / (camera.focal * camera.aspect)
        stepY = -camera.up / camera.focal
        firstRay = camera.fwd + (0.5 - camera.cx) * stepX + (0.5 - camera.cy) * stepY
        eyeAndExposure = SIMD4(camera.pos, scene.environment.roadLightExposure)
        self.lightCount = UInt32(lightCount)
        self.headlightCount = UInt32(headlightCount)
    }

    var origin: V3 { V3(eyeAndExposure.x, eyeAndExposure.y, eyeAndExposure.z) }

    func rayDirection(x: Int, y: Int) -> V3 {
        simd_normalize(firstRay + Float(x) * stepX + Float(y) * stepY)
    }

    func worldPointAndDistance(x: Int, y: Int, depth: Float) -> (point: V3, distance: Float) {
        let ray = firstRay + Float(x) * stepX + Float(y) * stepY
        return (origin + ray * depth, depth * simd_length(ray))
    }

    func reflectedLight(x: Int, y: Int, depth: Float, albedo: V3, lamps: ArraySlice<TraceSpotLight>) -> V3 {
        let ray = firstRay + Float(x) * stepX + Float(y) * stepY
        let point = V3(eyeAndExposure.x, eyeAndExposure.y, eyeAndExposure.z) + ray * depth
        let normal = point.x > crest ? norm(V3(grade, 1, 0)) : V3(0, 1, 0)
        var incoming = V3.zero
        for lamp in lamps {
            let source = lamp.positionAndRange
            let offset = V3(source.x, source.y, source.z) - point
            let distanceSquared = simd_length_squared(offset)
            let rangeSquared = source.w * source.w
            if distanceSquared < 0.000004 || distanceSquared >= rangeSquared { continue }
            let toward = offset / sqrt(distanceSquared)
            let axis = lamp.directionAndOuterCos
            let cosine = -simd_dot(toward, V3(axis.x, axis.y, axis.z))
            if cosine <= axis.w { continue }
            let intensity = lamp.intensityAndInnerCos
            let cone = smooth(axis.w, intensity.w, cosine)
            let fade = 1 - distanceSquared / rangeSquared
            let weight = max(0, simd_dot(normal, toward)) * cone * fade * fade / max(distanceSquared, 0.01)
            incoming += V3(intensity.x, intensity.y, intensity.z) * weight
        }
        let reflected = albedo * incoming
        return reflected * (eyeAndExposure.w / (1 + reflected.max()))
    }
}
