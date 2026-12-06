import simd

struct VehiclePose {
    let origin: V3
    let rotation: simd_float3x3

    func position(_ local: V3) -> V3 { origin + rotation * local }

    static let identity = VehiclePose(origin: .zero, rotation: matrix_identity_float3x3)
}

extension StreetCar {
    func pose(in lane: TrafficLane) -> VehiclePose {
        let x = lane.longitudinal(at: distance - OceanDriveGeometry.nose)
        let height =
            (OceanDriveGeometry.roadHeight(at: x + OceanDriveGeometry.wheelbase / 2)
                + OceanDriveGeometry.roadHeight(at: x - OceanDriveGeometry.wheelbase / 2)) / 2
        let grade =
            OceanDriveGeometry.downhillGrade
            * clamp01((x - OceanDriveGeometry.crest) / OceanDriveGeometry.wheelbase + 0.5)
        let forward = norm(V3(lane.direction, -lane.direction * grade, 0))
        let rotation = simd_float3x3(columns: (forward, V3(grade, 1, 0) * abs(forward.x), V3(0, 0, lane.direction)))
        return VehiclePose(origin: V3(x, height, lane.lateral), rotation: rotation)
    }

    // Keep the red lens below display saturation until the brake reaches full intensity.
    var tailIntensity: Float { min(lampGain, 1) * (0.76 + 0.24 * clamp01(-acceleration / 1.5)) }

    // Grid ownership is 16-bit; the simulation keeps the full trip identity.
    var owner: UInt32 {
        OceanDriveGeometry.firstCarOwner + UInt32(id % UInt64(65536 - OceanDriveGeometry.firstCarOwner))
    }
}
