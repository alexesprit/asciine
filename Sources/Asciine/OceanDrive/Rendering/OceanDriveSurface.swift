import simd

/// Evaluates the scene's raster lighting at a vertex or a logical surface sample.
struct OceanDriveSurface {
    let attributes: SIMD4<Float>
    let tag: UInt32

    init(
        normal: V3, midpoint: V3, pigment: V3, tag sourceTag: UInt32, car: StreetCar? = nil,
        headlight: Bool = false,
        environment: OceanDriveEnvironment = .midnight
    ) {
        let tail = UInt8(truncatingIfNeeded: sourceTag) == OceanDriveGeometry.Finish.tailLamp.rawValue
        if let car {
            tag = car.owner << 8 | (tail ? UInt32(OceanDriveGeometry.Finish.neon.rawValue) : sourceTag & 255)
        } else {
            tag = sourceTag
        }
        var color = pigment
        let finish = OceanDriveGeometry.Finish(rawValue: UInt8(truncatingIfNeeded: tag))
        let cosine = simd_dot(normal, environment.direction)
        let diffuse = finish?.isTwoSided == true ? abs(cosine) : max(0, cosine)
        var light = environment.ambient + 0.52 * diffuse
        switch finish {
        case .neon:
            if let car {
                light = environment.vehicleLamps
                if tail { light *= car.tailIntensity }
                if headlight {
                    light *= car.lampGain
                    color = car.headlightTint?.pigment ?? pigment
                }
            } else {
                light = environment.neon
            }
        case .canopyLamp: light = environment.streetLamps
        case .window: light = environment.windows
        case .stucco where (10...13).contains(tag >> 8):
            let hotel = Int(tag >> 8) - 10
            let blade = Float(10 * hotel - 6) + (hotel == 1 ? 2.72 : 6.72)
            let spill = max(0, 1 - abs(midpoint.x - blade) / 3.6) * max(0, 1 - abs(midpoint.z) / 2)
            color = lerp(color, hotel == 1 ? rgb(58, 241, 224) : rgb(255, 106, 164), spill * 0.58)
        default: break
        }
        attributes = SIMD4(
            finish == .neon || finish == .canopyLamp || finish == .window ? color : color * environment.tint, light)
    }

}
