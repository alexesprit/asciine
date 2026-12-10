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
