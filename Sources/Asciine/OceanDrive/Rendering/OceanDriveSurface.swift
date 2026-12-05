import simd

/// Flat shading is constant across each face. Both adapters prepare the same
/// surface inputs once, leaving the original world materials and normals intact.
struct OceanDriveSurface {
    let position: V3
    let attributes: SIMD4<Float>
    let tag: UInt32

    init(
        _ vertex: OceanDriveGeometry.Vertex, position: V3, normal: V3, midpoint: V3, car: StreetCar? = nil,
        environment: OceanDriveEnvironment = .midnight
    ) {
        self.position = position
        let tail = UInt8(truncatingIfNeeded: vertex.tag) == OceanDriveGeometry.Finish.tailLamp.rawValue
        if let car {
            tag = car.owner << 8 | (tail ? UInt32(OceanDriveGeometry.Finish.neon.rawValue) : vertex.tag & 255)
        } else {
            tag = vertex.tag
        }
        var color = vertex.pigment
        let finish = OceanDriveGeometry.Finish(rawValue: UInt8(truncatingIfNeeded: tag))
        let cosine = simd_dot(normal, environment.direction)
        let diffuse = finish?.isTwoSided == true ? abs(cosine) : max(0, cosine)
        var light = environment.ambient + 0.52 * diffuse
        switch finish {
        case .neon: light = car.map { (tail ? $0.tailIntensity : 1) * environment.vehicleLamps } ?? environment.neon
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

    static func prepare(_ geometry: OceanDriveGeometry) -> [Self] {
        var result: [Self] = []
        result.reserveCapacity(geometry.vertices.count)
        for i in stride(from: 0, to: geometry.vertices.count, by: 4) {
            let face = geometry.vertices[i..<i + 4]
            let center = face.reduce(V3.zero) { $0 + $1.position } / 4
            result.append(contentsOf: face.map { Self($0, position: $0.position, normal: $0.normal, midpoint: center) })
        }
        return result
    }
}
