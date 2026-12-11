import simd

/// CPU raster road lighting and the uniforms mirrored in OceanDriveRoadLighting.h.
struct RasterRoadLighting {
    let eyeAndExposure: SIMD4<Float>
    // Perspective only. The first ray already includes unit forward, unlike CameraRay's
    // plane offset. Multiply this forward-scaled vector by decoded forward depth.
    let firstRay, stepX, stepY: V3
    let lightCount: UInt32
    let crest: Float = OceanDriveGeometry.crest
    let grade: Float = OceanDriveGeometry.downhillGrade
    let headlightCount: UInt32

    init(scene: OceanDriveScene, lightCount: Int, headlightCount: Int = 0) {
        let camera = scene.cam
        let steps = camera.cellRaySteps
        stepX = steps.x
        stepY = steps.y
        firstRay = camera.fwd + (0.5 - camera.cx) * stepX + (0.5 - camera.cy) * stepY
        eyeAndExposure = SIMD4(camera.pos, scene.environment.roadLightExposure)
        self.lightCount = UInt32(lightCount)
        self.headlightCount = UInt32(headlightCount)
    }

    var origin: V3 { V3(eyeAndExposure.x, eyeAndExposure.y, eyeAndExposure.z) }

    func rayDirection(x: Int, y: Int) -> V3 {
        simd_normalize(firstRay + Float(x) * stepX + Float(y) * stepY)
    }

    /// Depth is the decoded raster z in scene units. Distance is along the eye-to-point ray.
    func worldPointAndDistance(x: Int, y: Int, depth: Float) -> (point: V3, distance: Float) {
        let ray = firstRay + Float(x) * stepX + Float(y) * stepY
        return (origin + ray * depth, depth * simd_length(ray))
    }

    func reflectedLight(x: Int, y: Int, depth: Float, albedo: V3, lamps: ArraySlice<SpotLight>) -> V3 {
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
