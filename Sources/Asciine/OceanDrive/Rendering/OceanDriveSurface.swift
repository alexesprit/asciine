import simd

/// Evaluates the scene's raster lighting at a vertex or a logical surface sample.
struct OceanDriveSurface {
    let attributes: SIMD4<Float>
    let tag: UInt32

    init(
        normal: V3, midpoint: V3, pigment: V3, tag sourceTag: UInt32, car: StreetCar? = nil,
        headlight: Bool = false, roomLit: Bool? = nil, facadeSpill: OceanDriveGeometry.FacadeSpill? = nil,
        environment: OceanDriveEnvironment? = .midnight
    ) {
        let tail = UInt8(truncatingIfNeeded: sourceTag) == OceanDriveGeometry.Finish.tailLamp.rawValue
        var resolvedTag: UInt32
        if let car {
            resolvedTag = car.owner << 8 | (tail ? UInt32(OceanDriveGeometry.Finish.neon.rawValue) : sourceTag & 255)
        } else {
            resolvedTag = sourceTag
        }
        var color = pigment
        let finish = OceanDriveGeometry.Finish(rawValue: UInt8(truncatingIfNeeded: resolvedTag))
        let shaded = environment?.rasterLight(normal: normal, twoSided: finish?.isTwoSided == true)
        var light = shaded?.intensity ?? 1
        var emissive = false
        switch finish {
        case .neon:
            emissive = true
            if let car {
                light = environment?.vehicleLamps ?? 1
                if tail { light *= car.tailIntensity }
                if headlight {
                    light *= car.lampGain
                    color = car.headlightTint?.pigment ?? pigment
                }
            } else {
                light = environment?.neon ?? 1
            }
        case .canopyLamp:
            if let environment, OceanDriveGeometry.isStreetLampOwner(sourceTag >> 8) && !environment.roadLampsOn {
                resolvedTag = (resolvedTag & ~255) | UInt32(OceanDriveGeometry.Finish.glass.rawValue)
                color *= OceanDriveStreetLamp.lensReflectance
            } else {
                emissive = true
                light = environment?.streetLamps ?? 1
            }
        case .window:
            if roomLit == false {
                resolvedTag = (resolvedTag & ~255) | UInt32(OceanDriveGeometry.Finish.glass.rawValue)
            } else {
                if roomLit == true { color = rgb(252, 180, 116) }
                emissive = true
                light = environment?.windows ?? 1
            }
        case .stucco:
            if let facadeSpill {
                let delta = SIMD2(midpoint.x, midpoint.z) - facadeSpill.anchor
                let spill = max(0, 1 - abs(delta.x) / 3.6) * max(0, 1 - abs(delta.y) / 2)
                color = lerp(color, facadeSpill.pigment, spill * 0.58)
            }
        default: break
        }
        tag = resolvedTag
        attributes = SIMD4(emissive || shaded == nil ? color : color * shaded!.tint, light)
    }

}
